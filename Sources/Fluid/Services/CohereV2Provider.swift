import Foundation

#if arch(arm64)
import FluidAudio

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
    private var manager: CohereV2AsrManager?
    private var activeStreamSampleCount: Int = 0
    private var activeStreamLanguage: String?
    private var lastStreamPartialText: String = ""

    init(
        model: SettingsStore.SpeechModel,
        modelsDirectory: URL? = nil,
        languageProvider: @escaping () -> SettingsStore.CohereV2Language = { SettingsStore.shared.selectedCohereV2Language }
    ) {
        let descriptor = model.cohereV2Descriptor ?? CohereV2SpeechModelCatalog.standard
        self.descriptor = descriptor
        self.name = descriptor.displayName
        self.modelsDirectoryOverride = modelsDirectory
        self.languageProvider = languageProvider
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard self.isReady == false else { return }

        guard let modelsRoot = self.modelsRootDirectory() else {
            throw Self.makeError("Unable to resolve the model cache directory for \(self.descriptor.displayName).")
        }
        let directory = self.descriptor.cacheDirectory(in: modelsRoot)
        let relay = ModelPreparationProgressRelay(progressHandler)

        if !self.descriptor.artifactsAreComplete(at: directory) {
            if self.descriptor.hasPinnedArchive {
                _ = try await CohereV2ArchiveDownloader.ensurePresent(
                    descriptor: self.descriptor,
                    in: modelsRoot,
                    progressHandler: { relay.report($0) }
                )
            } else {
                throw Self.makeError(
                    "\(self.descriptor.displayName) model files were not found in \(directory.path)."
                )
            }
        }
        try Task.checkCancellation()

        let manager = CohereV2AsrManager()
        relay.report(.loading)
        let startedAt = Date()
        // The first load builds the model for this Mac's Neural Engine, which can take a minute; report how far it is.
        try await manager.loadModels(from: directory, computeUnits: nil, timing: true) { fraction in
            relay.report(ModelPreparationProgress(phase: .loading, fractionCompleted: fraction))
        }
        try Task.checkCancellation()

        self.manager = manager
        self.activeStreamSampleCount = 0
        self.activeStreamLanguage = nil
        self.lastStreamPartialText = ""
        self.isReady = true
        DebugLogger.shared.info(
            "CohereV2Provider: ready for \(self.descriptor.modelID) in \(String(format: "%.2f", Date().timeIntervalSince(startedAt)))s",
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
        guard let directory = self.modelDirectory() else { return }
        try await Task.detached(priority: .userInitiated) {
            if FileManager.default.fileExists(atPath: directory.path) {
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
