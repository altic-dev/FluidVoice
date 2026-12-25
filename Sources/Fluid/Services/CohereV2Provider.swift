import Foundation

#if arch(arm64)
import CoreML
import FluidAudio

extension CohereV2SpeechModelCatalog {
    /// Whether this Mac can run Fast mode (macOS 26 or later on Apple silicon). Checked once; it compiles nothing.
    static let fastModeIsSupported = CohereV2Engine.metalIsSupported
}

/// Cohere can write whole sentences for sounds that hold no speech, such as a loud mains hum, without answering
/// "no speech" for them. Silero hears no voice in those, so dictation does not use what Cohere writes.
actor CohereVoiceGate {
    /// Gives the speech probability of each stretch of the audio.
    typealias Detector = @Sendable ([Float]) async throws -> [Float]

    /// Above what hums score once the detector has history (0.33 at most) and below most speech (0.99).
    static let minimumProbability: Float = 0.4
    /// The audio behind each reading.
    static let chunkSamples = 4096
    /// About 10 s in whole chunks, so speech is found without reading a long recording to its end.
    static let sliceSamples = 40 * 4096
    /// An edge reading this high counts by itself. Hums reached 0.94.
    static let certainProbability: Float = 0.97

    private let load: @Sendable () async throws -> Detector
    private var detector: Detector?
    private var loading: Task<Void, Never>?

    init(load: @escaping @Sendable () async throws -> Detector = {
        let manager = try await VadManager()
        return { try await manager.process($0).map(\.probability) }
    }) {
        self.load = load
    }

    /// Starts loading and returns at once: a slow or blocked model download must not hold Cohere back.
    @discardableResult
    func prepare() -> Task<Void, Never> {
        if let loading = self.loading { return loading }
        let load = self.load
        let task = Task { self.finishLoading(try? await load()) }
        self.loading = task
        return task
    }

    private func finishLoading(_ detector: Detector?) {
        self.detector = detector
        // A failed load is tried again the next time the model loads.
        if detector == nil { self.loading = nil }
    }

    /// Nil when the detector cannot answer, so that nothing is dropped for want of it.
    ///
    /// The first reading has no history behind it, and a last chunk the audio does not fill is padded by the
    /// detector. A hum can score high on both, so for a whole recording they count only when all but certain, and
    /// the first one also when the recording gets quieter afterwards, as after a word.
    func containsVoice(_ samples: [Float], isWholeRecording: Bool = true) async -> Bool? {
        guard let detector = self.detector, !samples.isEmpty else { return nil }
        // The app pads a short recording with digital silence, which would make a hum look like a word ending.
        guard let firstSound = samples.firstIndex(where: { $0 != 0 }),
              let lastSound = samples.lastIndex(where: { $0 != 0 })
        else { return false }
        let samples = Array(samples[firstSound...lastSound])
        for start in stride(from: 0, to: samples.count, by: Self.sliceSamples) {
            // A later slice starts one chunk early, so that its own first chunk has history.
            let from = max(0, start - Self.chunkSamples)
            let slice = Array(samples[from..<min(start + Self.sliceSamples, samples.count)])
            guard let probabilities = try? await detector(slice), let first = probabilities.first else { return nil }
            let whole = probabilities.prefix(max(1, slice.count / Self.chunkSamples))
            if whole.dropFirst().contains(where: { $0 >= Self.minimumProbability }) { return true }
            guard isWholeRecording else { continue }
            if probabilities.dropFirst(whole.count).contains(where: { $0 >= Self.certainProbability }) { return true }
            guard start == 0 else { continue }
            if first >= Self.certainProbability { return true }
            if first >= Self.minimumProbability, Self.getsQuieter(samples) { return true }
        }
        return false
    }

    /// What the next look at a growing recording needs: the last whole chunk, as its history, and what follows.
    static func unread(_ samples: [Float]) -> [Float] {
        let whole = samples.count / Self.chunkSamples
        return whole > 1 ? Array(samples.dropFirst((whole - 1) * Self.chunkSamples)) : samples
    }

    /// Whether a later stretch is clearly quieter than the first one.
    static func getsQuieter(_ samples: [Float]) -> Bool {
        func level(from start: Int) -> Float {
            let chunk = samples[start..<min(start + Self.chunkSamples, samples.count)]
            return (chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot()
        }
        let first = level(from: 0)
        // A last sliver says nothing about loudness, so at least half a chunk is needed.
        return stride(from: Self.chunkSamples, through: samples.count - Self.chunkSamples / 2, by: Self.chunkSamples)
            .contains { level(from: $0) < 0.7 * first }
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

    /// The standard Core ML decoder retains GPU surfaces on every token even with
    /// reusable output buffers. The encoder still uses the GPU. Nano has its own
    /// compute plan in its manifest, and Fast mode bypasses Core ML entirely.
    static func coreMLComputeUnits(for variant: CohereV2SpeechModelCatalog.Variant) -> CohereV2ComputeUnits? {
        guard variant == .standard else { return nil }
        return CohereV2ComputeUnits(encoder: .cpuAndGPU, timingHeads: .cpuAndGPU, decoder: .cpuAndNeuralEngine)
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
    private let voiceGate = CohereVoiceGate()
    /// Whether the live preview has heard a voice; captions stay empty until it has.
    private var previewHeardVoice = false
    /// The preview audio the voice check has yet to hear out.
    private var previewAudio: [Float] = []
    private var loadedEngineIsMetal: Bool = false
    private var activeStreamSampleCount: Int = 0
    private var activeStreamLanguage: String?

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
        let units = Self.coreMLComputeUnits(for: self.descriptor.variant)
        try await self.load(from: coreMLDirectory, engine: .coreML(units), relay: relay)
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
            _ = try await PinnedSpeechArchiveDownloader.ensurePresent(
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
        await self.voiceGate.prepare()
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
        return try await self.appendPreview(newSamples, manager: manager)
    }

    func transcribeStreaming(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let manager = try self.requireManager()
        let language = self.currentLanguageCode()
        try await self.ensureStreamMatches(samplesCount: samples.count, language: language, manager: manager)

        let acceptedSamples = self.activeStreamStateSnapshot().sampleCount
        let delta = Array(samples.dropFirst(acceptedSamples))
        self.setActiveStreamState(sampleCount: samples.count, language: language)
        return try await self.appendPreview(delta, manager: manager)
    }

    private func appendPreview(_ samples: [Float], manager: CohereV2AsrManager) async throws -> ASRTranscriptionResult {
        guard !samples.isEmpty else { return Self.previewResult(newText: nil) }
        do {
            let partial: CohereV2Partial?
            if self.usesGPUDuringTranscription {
                partial = try await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: false) {
                    try await manager.appendStream(samples)
                }
            } else {
                partial = try await manager.appendStream(samples)
            }
            let showsCaption = await self.previewMayShowCaption(adding: samples)
            return Self.previewResult(newText: showsCaption ? partial?.text : nil)
        } catch {
            // A failed append may have dropped audio. Drop the stream so Stop transcribes the whole recording.
            await self.cancelActiveStreamIfNeeded(manager: manager)
            throw error
        }
    }

    /// An empty result leaves the last caption visible without telling Spoken Send that
    /// recognition covered new speech. A fresh decode can legitimately repeat the same words.
    static func previewResult(newText: String?) -> ASRTranscriptionResult {
        guard let newText, !newText.isEmpty else { return ASRTranscriptionResult(text: "", confidence: 0) }
        return ASRTranscriptionResult(text: newText)
    }

    /// Only dictation is checked for a voice: a file or a meeting is transcribed as it is.
    func transcribeDictation(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        guard await self.voiceGate.containsVoice(samples) == false else {
            return try await self.transcribeFinal(samples)
        }
        await self.cancelStreamingSession()
        DebugLogger.shared.info("CohereV2Provider: no voice heard, nothing to transcribe", source: "CohereV2Provider")
        return ASRTranscriptionResult(text: "", confidence: 0)
    }

    private func previewMayShowCaption(adding samples: [Float]) async -> Bool {
        if self.previewHeardVoice { return true }
        self.previewAudio += samples
        let heard = await self.voiceGate.containsVoice(self.previewAudio, isWholeRecording: false)
        if heard == true {
            self.previewHeardVoice = true
            self.previewAudio = []
            return true
        }
        self.previewAudio = CohereVoiceGate.unread(self.previewAudio)
        // A detector that cannot answer yet hides nothing, and is asked again next time.
        return heard == nil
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
        }
    }

    private func cancelActiveStreamIfNeeded(manager: CohereV2AsrManager) async {
        let state = self.activeStreamStateSnapshot()
        if state.language != nil || state.sampleCount > 0 {
            await manager.cancelStream()
        }
        self.setActiveStreamState(sampleCount: 0, language: nil)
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
        if sampleCount == 0 {
            self.previewHeardVoice = false
            self.previewAudio = []
        }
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
