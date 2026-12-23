import Foundation

#if arch(arm64)
import CoreML
import FluidAudio

extension CohereV2SpeechModelCatalog {
    /// Whether this Mac can run Fast mode (macOS 26, an M3 or later GPU). Checked once; it compiles nothing.
    static let fastModeIsSupported = CohereV2Engine.metalIsSupported
}

extension CohereV2SpeechModelCatalog.Descriptor {
    /// On macOS 27.2.1 the 2B Core ML decoder retains an IOSurface per GPU step (#1516).
    /// Keep the encoder and timing heads GPU-enabled. Elsewhere, use the model's defaults.
    func coreMLComputeUnits(on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> CohereV2ComputeUnits? {
        guard self.variant == .standard, self.engine == .coreML,
              version.majorVersion == 27, version.minorVersion == 2, version.patchVersion == 1
        else { return nil }
        var units = CohereV2ComputeUnits.gpu
        units.decoder = .cpuOnly
        return units
    }
}

@available(macOS 15.0, *)
final class CohereV2Provider: TranscriptionProvider, IncrementalStreamingPreviewProvider {
    nonisolated deinit {}

    let name: String

    var isAvailable: Bool {
        true
    }

    private(set) var isReady: Bool = false

    var prefersNativeFileTranscription: Bool {
        true
    }

    var supportsWordTimings: Bool {
        true
    }

    var shouldClearCacheAfterCancellation: Bool {
        false
    }

    var preservesInstalledWeights: Bool {
        true
    }

    var usesGPUDuringTranscription: Bool {
        self.isLoadedEngineMetal() || self.descriptor.variant == .standard
    }

    var activeDescriptor: CohereV2SpeechModelCatalog.Descriptor {
        if self.isLoadedEngineMetal(), let metal = self.descriptor.metal {
            return metal
        }
        return self.descriptor
    }

    var streamingPreviewIntervalSeconds: Double {
        self.activeDescriptor.streamingPreviewIntervalSeconds
    }

    var minimumStreamingPreviewSeconds: Double {
        self.activeDescriptor.minimumStreamingPreviewSeconds
    }

    private let descriptor: CohereV2SpeechModelCatalog.Descriptor
    private let modelsDirectoryOverride: URL?
    private let languageProvider: () -> SettingsStore.CohereV2Language
    private let fastModeProvider: () -> Bool?
    private let fastModeSetup: CohereV2SpeechModelCatalog.FastModeSetup?
    private let streamStateLock = NSLock()
    private var manager: CohereV2AsrManager?
    private var loadedEngineIsMetal: Bool = false
    private var activeStreamSampleCount: Int = 0
    private var activeStreamLanguage: String?
    private var lastStreamPartialText: String = ""

    init(
        model: SettingsStore.SpeechModel,
        modelsDirectory: URL? = nil,
        languageProvider: @escaping () -> SettingsStore.CohereV2Language = { SettingsStore.shared.selectedCohereV2Language },
        fastModeProvider: (() -> Bool?)? = nil,
        fastModeSetup: CohereV2SpeechModelCatalog.FastModeSetup? = nil
    ) {
        let descriptor = model.cohereV2Descriptor ?? CohereV2SpeechModelCatalog.standard
        self.descriptor = descriptor
        self.name = descriptor.displayName
        self.modelsDirectoryOverride = modelsDirectory
        self.languageProvider = languageProvider
        self.fastModeSetup = fastModeSetup
        self.fastModeProvider = fastModeProvider ?? { SettingsStore.shared.cohereV2FastModePreference(for: model) }
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard self.isReady == false else { return }

        guard let modelsRoot = self.modelsRootDirectory() else {
            throw Self.makeError("Unable to resolve the model cache directory for \(self.descriptor.displayName).")
        }
        let relay = ModelPreparationProgressRelay(progressHandler)

        // An explicit activation must prove Metal works before saving the user's choice.
        // A normal dictation can still fall back to Core ML.
        if let setup = self.fastModeSetup {
            guard let metal = self.descriptor.metal, CohereV2SpeechModelCatalog.fastModeIsSupported else {
                throw Self.makeError("Fast mode isn’t available on this Mac.")
            }
            let directory = try await self.ensureFiles(metal, in: modelsRoot, relay: relay, allowDownload: setup == .download)
            try await self.load(from: directory, engine: .metal, relay: relay)
            return
        }

        // Load the chosen engine first. A working Fast mode install needs no second download.
        if let metal = self.descriptor.metal, CohereV2SpeechModelCatalog.fastModeIsSupported,
           await self.descriptor.prefersFastMode(in: modelsRoot, saved: self.fastModeProvider())
        {
            try Task.checkCancellation()
            do {
                let metalDirectory = try await self.ensureFiles(metal, in: modelsRoot, relay: relay)
                try await self.load(from: metalDirectory, engine: .metal, relay: relay)
                return
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                DebugLogger.shared.error(
                    "CohereV2Provider: Fast mode could not start for \(self.descriptor.modelID), using Core ML: \(error.localizedDescription)",
                    source: "CohereV2Provider"
                )
            }
        }
        let coreMLDirectory = try await self.ensureFiles(self.descriptor, in: modelsRoot, relay: relay)
        try await self.load(from: coreMLDirectory, engine: .coreML(self.descriptor.coreMLComputeUnits()), relay: relay)
    }

    /// The descriptor's folder, downloading its pinned archive when the files are not there yet.
    private func ensureFiles(
        _ descriptor: CohereV2SpeechModelCatalog.Descriptor,
        in modelsRoot: URL,
        relay: ModelPreparationProgressRelay,
        allowDownload: Bool = true
    ) async throws -> URL {
        let directory = descriptor.cacheDirectory(in: modelsRoot)
        if !descriptor.artifactsAreComplete(at: directory) {
            guard allowDownload, descriptor.hasPinnedArchive else {
                throw Self.makeError("\(descriptor.displayName) model files were not found in \(directory.path).")
            }
            _ = try await CohereV2ArchiveDownloader.ensurePresent(
                descriptor: descriptor,
                in: modelsRoot,
                progressHandler: { relay.report($0) }
            )
        }
        try Task.checkCancellation()
        return directory
    }

    private func load(from directory: URL, engine: CohereV2Engine, relay: ModelPreparationProgressRelay) async throws {
        let manager = CohereV2AsrManager()
        relay.report(.loading)
        let startedAt = Date()
        // The first Core ML load builds the model for this Mac's Neural Engine, which can take a minute; report how
        // far it is.
        try await manager.loadModels(from: directory, engine: engine, timing: true) { fraction in
            relay.report(ModelPreparationProgress(phase: .loading, fractionCompleted: fraction))
        }
        try Task.checkCancellation()

        self.manager = manager
        if case .metal = engine {
            self.setLoadedEngineIsMetal(true)
        } else {
            self.setLoadedEngineIsMetal(false)
        }
        self.setActiveStreamState(sampleCount: 0, language: nil)
        self.lastStreamPartialText = ""
        self.isReady = true
        DebugLogger.shared.info(
            "CohereV2Provider: ready for \(self.descriptor.modelID) on \(engine) in \(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s",
            source: "CohereV2Provider"
        )
    }

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        try await self.transcribeFinal(samples)
    }

    nonisolated static func incrementalPreviewDeltaStart(
        activeStreamLanguage: String?,
        currentLanguage: String,
        acceptedSampleCount: Int,
        totalSampleCount: Int
    ) -> Int? {
        guard let activeStreamLanguage,
              activeStreamLanguage == currentLanguage,
              acceptedSampleCount > 0,
              totalSampleCount > acceptedSampleCount
        else { return nil }
        return acceptedSampleCount
    }

    func incrementalPreviewDeltaStart(totalSampleCount: Int) -> Int? {
        let state = self.activeStreamStateSnapshot()
        return Self.incrementalPreviewDeltaStart(
            activeStreamLanguage: state.language,
            currentLanguage: self.currentLanguageCode(),
            acceptedSampleCount: state.sampleCount,
            totalSampleCount: totalSampleCount
        )
    }

    func transcribeStreamingDelta(_ newSamples: [Float], totalSampleCount: Int) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        let language = self.currentLanguageCode()
        let state = self.activeStreamStateSnapshot()
        guard state.language == language,
              state.sampleCount > 0,
              state.sampleCount + newSamples.count == totalSampleCount
        else {
            await self.cancelActiveStreamIfNeeded(manager: manager)
            throw Self.makeError("Cohere streaming delta no longer matches the active session.")
        }

        self.setActiveStreamState(sampleCount: totalSampleCount, language: language)
        if !newSamples.isEmpty {
            do {
                let partial: CohereV2Partial?
                if self.usesGPUDuringTranscription {
                    partial = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: false) {
                        try await manager.appendStream(newSamples)
                    }
                } else {
                    partial = try await manager.appendStream(newSamples)
                }
                if let partial {
                    self.lastStreamPartialText = partial.text
                }
            } catch {
                await self.cancelActiveStreamIfNeeded(manager: manager)
                throw error
            }
        }
        return ASRTranscriptionResult(text: self.lastStreamPartialText, confidence: self.lastStreamPartialText.isEmpty ? 0 : 1)
    }

    func transcribeStreaming(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        let language = self.currentLanguageCode()
        try await self.ensureStreamMatches(samplesCount: samples.count, language: language, manager: manager)

        let acceptedSamples = self.activeStreamStateSnapshot().sampleCount
        let delta = Array(samples.dropFirst(acceptedSamples))
        self.setActiveStreamState(sampleCount: samples.count, language: language)
        if !delta.isEmpty {
            do {
                let partial: CohereV2Partial?
                if self.usesGPUDuringTranscription {
                    partial = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: false) {
                        try await manager.appendStream(delta)
                    }
                } else {
                    partial = try await manager.appendStream(delta)
                }
                if let partial {
                    self.lastStreamPartialText = partial.text
                }
            } catch {
                // A failed append may have dropped audio. Drop the stream so Stop transcribes the whole recording.
                await self.cancelActiveStreamIfNeeded(manager: manager)
                throw error
            }
        }
        return ASRTranscriptionResult(text: self.lastStreamPartialText, confidence: self.lastStreamPartialText.isEmpty ? 0 : 1)
    }

    func transcribeFinal(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        let language = self.currentLanguageCode()
        let startedAt = Date()
        let finalText: String

        let streamState = self.activeStreamStateSnapshot()
        if streamState.language == language, streamState.sampleCount > 0, samples.count >= streamState.sampleCount {
            let remaining = Array(samples.dropFirst(streamState.sampleCount))
            self.setActiveStreamState(sampleCount: 0, language: nil)
            self.lastStreamPartialText = ""
            if self.usesGPUDuringTranscription {
                finalText = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: true) {
                    try await manager.finishStream(appending: remaining, timed: false).text
                }
            } else {
                finalText = try await manager.finishStream(appending: remaining, timed: false).text
            }
        } else {
            await self.cancelActiveStreamIfNeeded(manager: manager)
            let singleWindowLimit = await manager.manifest?.windowSamples ?? 0
            let canSkipTiming = !samples.isEmpty && singleWindowLimit > 0 && samples.count <= singleWindowLimit
            if canSkipTiming {
                if self.usesGPUDuringTranscription {
                    finalText = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: true) {
                        try await manager.transcribeWindow(samples: samples, language: language, timed: false).text
                    }
                } else {
                    finalText = try await manager.transcribeWindow(samples: samples, language: language, timed: false).text
                }
            } else if self.usesGPUDuringTranscription {
                finalText = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: true) {
                    try await manager.transcribe(audioSamples: samples, language: language).text
                }
            } else {
                finalText = try await manager.transcribe(audioSamples: samples, language: language).text
            }
        }

        let elapsed = Date().timeIntervalSince(startedAt)
        let audioSeconds = Double(samples.count) / 16_000.0
        let rtf = audioSeconds > 0 ? elapsed / audioSeconds : 0
        DebugLogger.shared.info(
            "CohereV2Provider: final transcription finished in \(String(format: "%.2f", elapsed))s " +
                "[model=\(self.descriptor.modelID), lang=\(language), audioSeconds=\(String(format: "%.2f", audioSeconds)), rtf=\(String(format: "%.2fx", rtf)), chars=\(finalText.count)]",
            source: "CohereV2Provider"
        )
        return ASRTranscriptionResult(text: finalText, confidence: finalText.isEmpty ? 0 : 1)
    }

    func transcribeDictionaryTraining(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        await self.cancelActiveStreamIfNeeded(manager: manager)
        let language = self.currentLanguageCode()
        let transcription = try await manager.transcribe(audioSamples: samples, language: language)
        return ASRTranscriptionResult(text: transcription.text, confidence: transcription.text.isEmpty ? 0 : 1)
    }

    func transcribeWithWordTimings(_ samples: [Float]) async throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        let manager = try self.requireManager()
        await self.cancelActiveStreamIfNeeded(manager: manager)
        let language = self.currentLanguageCode()
        let transcription = try await manager.transcribe(audioSamples: samples, language: language)
        let result = ASRTranscriptionResult(text: transcription.text, confidence: transcription.text.isEmpty ? 0 : 1)
        let words = transcription.words.map { ASRWordTiming(text: $0.text, start: $0.start, end: $0.end) }
        return (result, words)
    }

    func transcribeFile(at fileURL: URL) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        await self.cancelActiveStreamIfNeeded(manager: manager)
        let language = self.currentLanguageCode()
        let startedAt = Date()
        let transcription = try await manager.transcribe(audioFileAt: fileURL, language: language)
        let elapsed = Date().timeIntervalSince(startedAt)
        DebugLogger.shared.info(
            "CohereV2Provider: file transcription finished in \(String(format: "%.2f", elapsed))s " +
                "[model=\(self.descriptor.modelID), lang=\(language), file=\(fileURL.lastPathComponent), chars=\(transcription.text.count)]",
            source: "CohereV2Provider"
        )
        return ASRTranscriptionResult(text: transcription.text, confidence: transcription.text.isEmpty ? 0 : 1)
    }

    func cancelStreamingSession() async {
        guard let manager = self.manager else {
            self.setActiveStreamState(sampleCount: 0, language: nil)
            self.lastStreamPartialText = ""
            return
        }
        await self.cancelActiveStreamIfNeeded(manager: manager)
    }

    func modelsExistOnDisk() -> Bool {
        guard let root = self.modelsRootDirectory() else { return false }
        return self.descriptor.isInstalled(in: root, fastMode: self.fastModeProvider() != false && CohereV2SpeechModelCatalog.fastModeIsSupported)
    }

    func clearCache() async throws {
        self.isReady = false
        self.setLoadedEngineIsMetal(false)
        self.setActiveStreamState(sampleCount: 0, language: nil)
        self.lastStreamPartialText = ""
        if let manager = self.manager {
            await manager.cancelStream()
            await manager.unload()
        }
        self.manager = nil
        guard let modelsRoot = self.modelsRootDirectory() else { return }
        // Removing the model removes its Fast mode files too.
        let directories = [self.descriptor, self.descriptor.metal].compactMap { $0?.cacheDirectory(in: modelsRoot) }
        try await Task.detached(priority: .userInitiated) {
            for directory in directories where FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }.value
    }

    private func ensureStreamMatches(samplesCount: Int, language: String, manager: CohereV2AsrManager) async throws {
        let state = self.activeStreamStateSnapshot()
        let needsRestart = state.language == nil
            || state.language != language
            || samplesCount < state.sampleCount
        if needsRestart {
            await self.cancelActiveStreamIfNeeded(manager: manager)
            try await manager.startStream(
                language: language,
                mode: .verbatim,
                partialIntervalSeconds: self.activeDescriptor.streamPartialIntervalSeconds
            )
            self.setActiveStreamState(sampleCount: 0, language: language)
            self.lastStreamPartialText = ""
        }
    }

    private func cancelActiveStreamIfNeeded(manager: CohereV2AsrManager) async {
        let state = self.activeStreamStateSnapshot()
        if state.language != nil || state.sampleCount > 0 {
            await manager.cancelStream()
        }
        self.setActiveStreamState(sampleCount: 0, language: nil)
        self.lastStreamPartialText = ""
    }

    private func isLoadedEngineMetal() -> Bool {
        self.streamStateLock.lock()
        defer { self.streamStateLock.unlock() }
        return self.loadedEngineIsMetal
    }

    private func setLoadedEngineIsMetal(_ isMetal: Bool) {
        self.streamStateLock.lock()
        self.loadedEngineIsMetal = isMetal
        self.streamStateLock.unlock()
    }

    private func activeStreamStateSnapshot() -> (sampleCount: Int, language: String?) {
        self.streamStateLock.lock()
        defer { self.streamStateLock.unlock() }
        return (self.activeStreamSampleCount, self.activeStreamLanguage)
    }

    private func setActiveStreamState(sampleCount: Int, language: String?) {
        self.streamStateLock.lock()
        self.activeStreamSampleCount = sampleCount
        self.activeStreamLanguage = language
        self.streamStateLock.unlock()
    }

    private func currentLanguageCode() -> String {
        self.languageProvider().rawValue
    }

    private func modelsRootDirectory() -> URL? {
        self.modelsDirectoryOverride ?? CohereV2SpeechModelCatalog.defaultModelsDirectory()
    }

    private func requireManager() throws -> CohereV2AsrManager {
        guard let manager = self.manager else {
            throw Self.makeError("\(self.descriptor.displayName) is not loaded.")
        }
        return manager
    }

    private static func makeError(_ message: String) -> NSError {
        NSError(
            domain: "CohereV2Provider",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

#else

extension CohereV2SpeechModelCatalog {
    static let fastModeIsSupported = false
}

final class CohereV2Provider: TranscriptionProvider {
    let name: String
    let isAvailable = false
    let isReady = false
    let preservesInstalledWeights = true

    func cancelStreamingSession() async {}

    init(
        model: SettingsStore.SpeechModel,
        modelsDirectory: URL? = nil,
        languageProvider: @escaping () -> SettingsStore.CohereV2Language = { SettingsStore.shared.selectedCohereV2Language },
        fastModeSetup _: CohereV2SpeechModelCatalog.FastModeSetup? = nil
    ) {
        self.name = model.cohereV2Descriptor?.displayName ?? "Cohere v2"
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        throw NSError(
            domain: "CohereV2Provider",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "\(self.name) is only supported on Apple Silicon Macs."]
        )
    }

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        throw NSError(
            domain: "CohereV2Provider",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "\(self.name) is only supported on Apple Silicon Macs."]
        )
    }
}

#endif
