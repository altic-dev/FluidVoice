import Foundation
import TranscribeCpp

/// Runs one user-added GGUF model through transcribe.cpp. The entry is fixed at init and the
/// provider never reads settings, so a cached provider can never run a different custom model.
final class CustomGGUFProvider: TranscriptionProvider {
    let model: CustomSpeechModel
    private let fileURL: URL
    private let languageCodeOverride: String?

    private let stateLock = NSLock()
    private var loadedModel: Model?
    private var session: Session?

    init(model: CustomSpeechModel, fileURL: URL, languageCodeOverride: String? = nil) {
        self.model = model
        self.fileURL = fileURL
        self.languageCodeOverride = languageCodeOverride
    }

    deinit {
        self.unloadModel()
    }

    var name: String {
        self.model.displayName
    }

    var isAvailable: Bool {
        guard (try? Transcribe.initBackends()) != nil else { return false }
        return Transcribe.backendAvailable(self.backend)
    }

    var isReady: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.session != nil
    }

    var supportsWordTimings: Bool {
        self.model.providesWordTimings
    }

    private var backend: Backend {
        CPUArchitecture.isAppleSilicon ? .metal : .cpu
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        guard !self.isReady else { return }
        switch CustomSpeechModelLibrary.fileStatus(of: self.model, at: self.fileURL) {
        case .missing: throw CustomSpeechModelError.fileMissing(name: self.model.displayName)
        case .damaged: throw CustomSpeechModelError.fileDamaged(name: self.model.displayName)
        case .present: break
        }
        try Transcribe.initBackends()
        guard Transcribe.backendAvailable(self.backend) else {
            throw NSError(
                domain: "CustomGGUFProvider",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "\(self.model.displayName) needs the \(self.backend) transcription backend, which is unavailable."]
            )
        }
        progressHandler?(.loading)
        let path = self.fileURL.path
        let backend = self.backend
        let loaded = try await Task.detached(priority: .userInitiated) {
            try Model(path: path, options: ModelOptions(backend: backend))
        }.value
        let runtimeBackend = loaded.backend.lowercased()
        if CPUArchitecture.isAppleSilicon, !runtimeBackend.contains("metal"), !runtimeBackend.contains("mtl") {
            throw NSError(
                domain: "CustomGGUFProvider",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "\(self.model.displayName) loaded on \(loaded.backend), but Metal is required on Apple Silicon."]
            )
        }
        let session = try loaded.session()
        try Task.checkCancellation()
        self.install(loaded, session: session)
        DebugLogger.shared.info(
            "CustomGGUFProvider: ready (\(self.model.displayName), arch=\(loaded.arch), backend=\(loaded.backend))",
            source: "CustomGGUFProvider"
        )
    }

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let (text, _) = try await self.runChunked(samples, timestamps: .none)
        return ASRTranscriptionResult(text: text)
    }

    func transcribeWithWordTimings(_ samples: [Float]) async throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        guard self.supportsWordTimings else {
            return try (await self.transcribe(samples), [])
        }
        let (text, words) = try await self.runChunked(
            samples, timestamps: self.model.timestampGranularity == .word ? .word : .token
        )
        return (ASRTranscriptionResult(text: text), words)
    }

    /// Samples in the model's declared audio limit at 16 kHz; 0 (one window) when there is no limit
    /// or the file declares one too large to count, so a crafted value cannot overflow and crash.
    static func maxSamples(forMilliseconds milliseconds: Int64?) -> Int {
        guard let milliseconds, milliseconds > 0 else { return 0 }
        let (samples, overflow) = milliseconds.multipliedReportingOverflow(by: 16)
        return overflow ? 0 : Int(samples)
    }

    /// Consecutive windows no longer than `maxSamples` (0 = one window for everything).
    static func chunkRanges(sampleCount: Int, maxSamples: Int) -> [Range<Int>] {
        guard maxSamples > 0, sampleCount > maxSamples else { return [0..<sampleCount] }
        return stride(from: 0, to: sampleCount, by: maxSamples).map { $0..<min($0 + maxSamples, sampleCount) }
    }

    /// Splits audio at the model's declared length limit, then joins text and shifts word times
    /// back onto the caller's timeline.
    private func runChunked(_ samples: [Float], timestamps: TimestampKind) async throws -> (String, [ASRWordTiming]) {
        let maxSamples = Self.maxSamples(forMilliseconds: self.model.maxAudioMilliseconds)
        var texts: [String] = []
        var words: [ASRWordTiming] = []
        for range in Self.chunkRanges(sampleCount: samples.count, maxSamples: maxSamples) {
            try Task.checkCancellation()
            let transcript = try await self.run(Array(samples[range]), timestamps: timestamps)
            let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { texts.append(text) }
            let offset = Double(range.lowerBound) / 16_000
            words += Self.wordTimings(transcript.words.map { (text: $0.text, t0Ms: $0.t0Ms, t1Ms: $0.t1Ms) })
                .map { ASRWordTiming(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
        }
        return (texts.joined(separator: " "), words)
    }

    static func wordTimings(_ words: [(text: String, t0Ms: Int64, t1Ms: Int64)]) -> [ASRWordTiming] {
        words.compactMap { word in
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ASRWordTiming(text: text, start: Double(word.t0Ms) / 1000, end: Double(word.t1Ms) / 1000)
        }
    }

    func modelsExistOnDisk() -> Bool {
        FileManager.default.fileExists(atPath: self.fileURL.path)
    }

    /// Unloads only; deleting the file belongs to `CustomSpeechModelLibrary.remove`.
    func clearCache() async throws {
        self.unloadModel()
    }

    var shouldClearCacheAfterCancellation: Bool {
        false
    }

    private func run(_ samples: [Float], timestamps: TimestampKind) async throws -> Transcript {
        guard let session = self.currentSession() else {
            throw NSError(
                domain: "CustomGGUFProvider",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "\(self.model.displayName) model not loaded"]
            )
        }
        let options = RunOptions(timestamps: timestamps, language: self.model.runLanguage(requested: self.languageCodeOverride))
        return try await session.run(samples, options: options)
    }

    private func install(_ model: Model, session: Session) {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        self.loadedModel = model
        self.session = session
    }

    private func currentSession() -> Session? {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.session
    }

    private func unloadModel() {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        // Session before model: the session borrows the model's weights.
        self.session = nil
        self.loadedModel = nil
    }
}
