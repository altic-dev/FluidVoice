import Foundation

#if arch(arm64)
import FluidAudio

extension CohereV2SpeechModelCatalog {
    /// Whether this Mac can run Fast mode (macOS 26, an M3 or later GPU). Checked once; it compiles nothing.
    static let fastModeIsSupported = CohereV2Engine.metalIsSupported
}

@available(macOS 15.0, *)
final class CohereV2Provider: TranscriptionProvider {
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

    private let descriptor: CohereV2SpeechModelCatalog.Descriptor
    private let modelsDirectoryOverride: URL?
    private let languageProvider: () -> SettingsStore.CohereV2Language
    private let fastModeProvider: () -> Bool
    private var manager: CohereV2AsrManager?
    private var activeStreamSampleCount: Int = 0
    private var activeStreamLanguage: String?
    private var lastStreamPartialText: String = ""

    init(
        model: SettingsStore.SpeechModel,
        modelsDirectory: URL? = nil,
        languageProvider: @escaping () -> SettingsStore.CohereV2Language = { SettingsStore.shared.selectedCohereV2Language },
        fastModeProvider: (() -> Bool)? = nil
    ) {
        let descriptor = model.cohereV2Descriptor ?? CohereV2SpeechModelCatalog.standard
        self.descriptor = descriptor
        self.name = descriptor.displayName
        self.modelsDirectoryOverride = modelsDirectory
        self.languageProvider = languageProvider
        self.fastModeProvider = fastModeProvider ?? { SettingsStore.shared.isCohereV2FastModeOn(for: model) }
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard self.isReady == false else { return }

        guard let modelsRoot = self.modelsRootDirectory() else {
            throw Self.makeError("Unable to resolve the model cache directory for \(self.descriptor.displayName).")
        }
        let relay = ModelPreparationProgressRelay(progressHandler)

        // The Core ML model is always the installed base: it is what "installed" means for this model and what Fast
        // mode falls back to, so the fallback never needs a download.
        let coreMLDirectory = try await self.ensureFiles(self.descriptor, in: modelsRoot, relay: relay)

        // Fast mode runs the Metal kernels when the user turned it on and this Mac can run them; it downloads its own
        // files the first time. Any failure falls back to Core ML, so dictation keeps working.
        if let metal = self.descriptor.metal, self.fastModeProvider(), CohereV2SpeechModelCatalog.fastModeIsSupported {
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
        try await self.load(from: coreMLDirectory, engine: .coreML(nil), relay: relay)
    }

    /// The descriptor's folder, downloading its pinned archive when the files are not there yet.
    private func ensureFiles(
        _ descriptor: CohereV2SpeechModelCatalog.Descriptor,
        in modelsRoot: URL,
        relay: ModelPreparationProgressRelay
    ) async throws -> URL {
        let directory = descriptor.cacheDirectory(in: modelsRoot)
        if !descriptor.artifactsAreComplete(at: directory) {
            guard descriptor.hasPinnedArchive else {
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
        self.activeStreamSampleCount = 0
        self.activeStreamLanguage = nil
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

    func transcribeStreaming(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        let language = self.currentLanguageCode()
        try await self.ensureStreamMatches(samplesCount: samples.count, language: language, manager: manager)

        let delta = Array(samples.dropFirst(self.activeStreamSampleCount))
        self.activeStreamSampleCount = samples.count
        if !delta.isEmpty {
            do {
                if let partial = try await manager.appendStream(delta) {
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
        let transcription: CohereV2Transcription

        if self.activeStreamLanguage == language, self.activeStreamSampleCount > 0, samples.count >= self.activeStreamSampleCount {
            let remaining = Array(samples.dropFirst(self.activeStreamSampleCount))
            self.activeStreamSampleCount = 0
            self.activeStreamLanguage = nil
            self.lastStreamPartialText = ""
            if !remaining.isEmpty {
                _ = try await manager.appendStream(remaining)
            }
            transcription = try await manager.finishStream()
        } else {
            await self.cancelActiveStreamIfNeeded(manager: manager)
            transcription = try await manager.transcribe(audioSamples: samples, language: language)
        }

        let elapsed = Date().timeIntervalSince(startedAt)
        let audioSeconds = Double(samples.count) / 16_000.0
        let rtf = audioSeconds > 0 ? elapsed / audioSeconds : 0
        DebugLogger.shared.info(
            "CohereV2Provider: final transcription finished in \(String(format: "%.2f", elapsed))s " +
                "[model=\(self.descriptor.modelID), lang=\(language), audioSeconds=\(String(format: "%.2f", audioSeconds)), rtf=\(String(format: "%.2fx", rtf)), chars=\(transcription.text.count)]",
            source: "CohereV2Provider"
        )
        return ASRTranscriptionResult(text: transcription.text, confidence: transcription.text.isEmpty ? 0 : 1)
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
            self.activeStreamSampleCount = 0
            self.activeStreamLanguage = nil
            self.lastStreamPartialText = ""
            return
        }
        await self.cancelActiveStreamIfNeeded(manager: manager)
    }

    func modelsExistOnDisk() -> Bool {
        guard let directory = self.modelDirectory() else { return false }
        return self.descriptor.artifactsAreComplete(at: directory)
    }

    func clearCache() async throws {
        self.isReady = false
        self.activeStreamSampleCount = 0
        self.activeStreamLanguage = nil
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
        let needsRestart = self.activeStreamLanguage == nil
            || self.activeStreamLanguage != language
            || samplesCount < self.activeStreamSampleCount
        if needsRestart {
            await self.cancelActiveStreamIfNeeded(manager: manager)
            try await manager.startStream(
                language: language,
                mode: .verbatim,
                partialIntervalSeconds: self.descriptor.streamingPreviewIntervalSeconds
            )
            self.activeStreamLanguage = language
            self.activeStreamSampleCount = 0
            self.lastStreamPartialText = ""
        }
    }

    private func cancelActiveStreamIfNeeded(manager: CohereV2AsrManager) async {
        if self.activeStreamLanguage != nil || self.activeStreamSampleCount > 0 {
            await manager.cancelStream()
        }
        self.activeStreamSampleCount = 0
        self.activeStreamLanguage = nil
        self.lastStreamPartialText = ""
    }

    private func currentLanguageCode() -> String {
        self.languageProvider().rawValue
    }

    private func modelsRootDirectory() -> URL? {
        self.modelsDirectoryOverride ?? CohereV2SpeechModelCatalog.defaultModelsDirectory()
    }

    private func modelDirectory() -> URL? {
        self.modelsRootDirectory().map { self.descriptor.cacheDirectory(in: $0) }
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
        languageProvider: @escaping () -> SettingsStore.CohereV2Language = { SettingsStore.shared.selectedCohereV2Language }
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
