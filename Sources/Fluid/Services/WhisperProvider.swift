import Foundation
import TranscribeCpp

/// TranscriptionProvider implementation using transcribe.cpp for Whisper and Qwen GGUF models.
final class WhisperProvider: TranscriptionProvider {
    let name = "Whisper (Universal)"

    var isAvailable: Bool {
        guard case .success = Self.backendInitialization else { return false }
        if CPUArchitecture.isAppleSilicon {
            return Transcribe.backendAvailable(.metal)
        }
        return Transcribe.backendAvailable(.cpu)
    }

    private static let backendInitialization: Result<Void, Error> = Result {
        try Transcribe.initBackends()
    }

    private let stateLock = NSLock()
    private var model: Model?
    private var session: Session?
    private var ready = false
    private var loadedModelName: String?

    private let overriddenModelDirectory: URL?
    private let urlSession: URLSession
    private let languageCodeOverride: String?
    private let availableMemoryGB: () -> Double

    var modelOverride: SettingsStore.SpeechModel?

    init(
        modelDirectory: URL? = nil,
        urlSession: URLSession = .shared,
        modelOverride: SettingsStore.SpeechModel? = nil,
        languageCodeOverride: String? = nil,
        availableMemoryGB: @escaping () -> Double = WhisperProvider.readAvailableMemoryGB
    ) {
        self.overriddenModelDirectory = modelDirectory
        self.urlSession = urlSession
        self.modelOverride = modelOverride
        self.languageCodeOverride = languageCodeOverride
        self.availableMemoryGB = availableMemoryGB
    }

    deinit {
        self.unloadModel()
    }

    var isReady: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.ready
    }

    /// Qwen3-ASR attends over the whole request, so file windows stay near 30 seconds.
    var maxFileChunkSeconds: Double {
        Self.maxFileChunkSeconds(for: self.selectedModel)
    }

    private var selectedModel: SettingsStore.SpeechModel {
        self.modelOverride ?? SettingsStore.shared.selectedSpeechModel
    }

    private var modelName: String {
        self.selectedModel.whisperModelFile ?? "whisper-base-Q8_0.gguf"
    }

    private var legacyModelName: String? {
        self.selectedModel.legacyWhisperModelFile
    }

    private var modelURL: URL {
        self.modelDirectory.appendingPathComponent(self.modelName)
    }

    private var legacyModelURL: URL? {
        self.legacyModelName.map { self.modelDirectory.appendingPathComponent($0) }
    }

    private var modelDirectory: URL {
        if let overriddenModelDirectory {
            return overriddenModelDirectory
        }
        guard let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            preconditionFailure("Could not find caches directory")
        }
        return cacheDir.appendingPathComponent("WhisperModels")
    }

    private var modelDownloadURL: URL? {
        let modelName = self.modelName
        let suffix = "-Q8_0.gguf"
        guard modelName.hasSuffix(suffix) else { return nil }
        let repoName = String(modelName.dropLast(suffix.count))
        return URL(string: "https://huggingface.co/handy-computer/\(repoName)-gguf/resolve/main/\(modelName)")
    }

    private var backend: Backend {
        CPUArchitecture.isAppleSilicon ? .metal : .cpu
    }

    private func unloadModel() {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        self.session = nil
        self.model = nil
        self.ready = false
        self.loadedModelName = nil
    }

    private func currentLoadedModelName() -> String? {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.loadedModelName
    }

    private func installModel(_ model: Model, session: Session, modelName: String) {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        self.model = model
        self.session = session
        self.loadedModelName = modelName
        self.ready = true
    }

    private func activeSession() -> Session? {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.session
    }

    private func removeLegacyModelIfNeeded() {
        for legacyFile in SettingsStore.SpeechModel.legacyWhisperModelFiles {
            let url = self.modelDirectory.appendingPathComponent(legacyFile)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try FileManager.default.removeItem(at: url)
                DebugLogger.shared.info("WhisperProvider: Removed legacy Whisper cache \(legacyFile)", source: "WhisperProvider")
            } catch {
                DebugLogger.shared.warning(
                    "WhisperProvider: Failed to remove legacy Whisper cache \(legacyFile): \(error.localizedDescription)",
                    source: "WhisperProvider"
                )
            }
        }
    }

    private func isModelFileValid(at url: URL, for targetModel: SettingsStore.SpeechModel) -> Bool {
        guard let expectedModelFile = targetModel.whisperModelFile,
              url.lastPathComponent == expectedModelFile
        else {
            return false
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber
        else {
            return false
        }
        return size.int64Value == targetModel.expectedDownloadBytes
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()

        let targetModel = self.selectedModel
        let currentModelName = targetModel.whisperModelFile ?? "whisper-base-Q8_0.gguf"

        let loadedModelName = self.currentLoadedModelName()
        if self.isReady, loadedModelName != currentModelName {
            DebugLogger.shared.info(
                "WhisperProvider: Model changed from \(loadedModelName ?? "nil") to \(currentModelName), forcing reload",
                source: "WhisperProvider"
            )
            self.unloadModel()
        }

        guard !self.isReady else { return }

        try self.checkMemory(for: targetModel)
        try Self.backendInitialization.get()
        try self.validateBackendAvailability(for: targetModel)

        try FileManager.default.createDirectory(at: self.modelDirectory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: self.modelURL.path),
           !self.isModelFileValid(at: self.modelURL, for: targetModel)
        {
            DebugLogger.shared.warning(
                "WhisperProvider: Found invalid model file at \(self.modelURL.path); removing to force re-download",
                source: "WhisperProvider"
            )
            try? FileManager.default.removeItem(at: self.modelURL)
        }

        let needsDownload = !FileManager.default.fileExists(atPath: self.modelURL.path)
        if needsDownload {
            DebugLogger.shared.info("WhisperProvider: Downloading \(targetModel.displayName) GGUF model...", source: "WhisperProvider")
            progressHandler?(.preparingDownload)
            try await self.downloadModel { progress in
                progressHandler?(.downloading(progress))
            }
            try Task.checkCancellation()
        }

        guard self.isModelFileValid(at: self.modelURL, for: targetModel) else {
            try? FileManager.default.removeItem(at: self.modelURL)
            throw NSError(
                domain: "WhisperProvider",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "\(targetModel.displayName) model file is missing or corrupted. Please re-download the model."]
            )
        }
        // A download can take minutes. Keep the completed file if memory fell meanwhile.
        if needsDownload { try self.checkMemory(for: targetModel) }
        if targetModel.isWhisperModel {
            self.removeLegacyModelIfNeeded()
        }

        DebugLogger.shared.info("WhisperProvider: Loading \(currentModelName) with \(self.backend)", source: "WhisperProvider")
        progressHandler?(.loading)

        let loadedModel = try Model(
            path: self.modelURL.path,
            options: ModelOptions(backend: self.backend)
        )
        let runtimeBackend = loadedModel.backend.lowercased()
        if CPUArchitecture.isAppleSilicon,
           !runtimeBackend.contains("metal"),
           !runtimeBackend.contains("mtl")
        {
            throw NSError(
                domain: "WhisperProvider",
                code: -7,
                userInfo: [NSLocalizedDescriptionKey: "\(targetModel.displayName) loaded on \(loadedModel.backend), but Metal is required on Apple Silicon."]
            )
        }
        let loadedSession = try loadedModel.session()

        try Task.checkCancellation()
        self.installModel(loadedModel, session: loadedSession, modelName: currentModelName)
        DebugLogger.shared.info(
            "WhisperProvider: Model ready (\(currentModelName), backend=\(loadedModel.backend), arch=\(loadedModel.arch), maxAudioMs=\(loadedModel.capabilities.maxAudioMs))",
            source: "WhisperProvider"
        )
    }

    private func validateBackendAvailability(for model: SettingsStore.SpeechModel) throws {
        if CPUArchitecture.isAppleSilicon, !Transcribe.backendAvailable(.metal) {
            throw NSError(
                domain: "WhisperProvider",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "\(model.displayName) requires the Metal transcription backend on Apple Silicon."]
            )
        }

        if !CPUArchitecture.isAppleSilicon, !Transcribe.backendAvailable(.cpu) {
            throw NSError(
                domain: "WhisperProvider",
                code: -6,
                userInfo: [NSLocalizedDescriptionKey: "Whisper CPU backend is unavailable on this Mac."]
            )
        }
    }

    struct InsufficientMemoryError: CustomNSError {
        let message: String
        static let errorDomain = "WhisperProvider"
        let errorCode = -4
        var errorUserInfo: [String: Any] {
            [NSLocalizedDescriptionKey: self.message]
        }
    }

    private func checkMemory(for targetModel: SettingsStore.SpeechModel) throws {
        let requiredMemoryGB = targetModel.requiredMemoryGB
        let availableMemoryGB = self.availableMemoryGB()
        DebugLogger.shared.info(
            "WhisperProvider: Memory check - Required: \(String(format: "%.1f", requiredMemoryGB))GB, Available: \(String(format: "%.1f", availableMemoryGB))GB",
            source: "WhisperProvider"
        )

        if availableMemoryGB < requiredMemoryGB {
            let errorMessage = """
            Insufficient memory for \(targetModel.displayName).
            Required: \(String(format: "%.1f", requiredMemoryGB)) GB
            Available: \(String(format: "%.1f", availableMemoryGB)) GB

            Please try a smaller model or close other applications to free up memory.
            """
            DebugLogger.shared.error("WhisperProvider: \(errorMessage)", source: "WhisperProvider")
            throw InsufficientMemoryError(message: errorMessage)
        }
    }

    private static func readAvailableMemoryGB() -> Double {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &vmStats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPointer, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            DebugLogger.shared.warning("WhisperProvider: Failed to get memory stats, assuming sufficient memory", source: "WhisperProvider")
            return 16.0
        }

        let freePages = UInt64(vmStats.free_count)
        let inactivePages = UInt64(vmStats.inactive_count)
        let purgablePages = UInt64(vmStats.purgeable_count)
        let availableBytes = (freePages + inactivePages + purgablePages) * UInt64(pageSize)
        return Double(availableBytes) / (1024 * 1024 * 1024)
    }

    private static let sampleRate = 16_000
    private static let quietSplitSearchSamples = 4 * sampleRate
    private static let quietSplitAnalysisWindowSamples = 1280
    private static let quietSplitAnalysisStrideSamples = 320
    private static let minimumTruncationSplitSamples = 4 * sampleRate
    private static let maxTruncationSplitDepth = 3

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        try await self.transcribe(samples, languageCode: nil)
    }

    func transcribe(_ samples: [Float], languageCode: String?) async throws -> ASRTranscriptionResult {
        let targetModel = self.selectedModel
        let minSamples = Self.sampleRate
        guard samples.count >= minSamples else {
            throw NSError(
                domain: "WhisperProvider",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Audio too short for \(targetModel.displayName) transcription"]
            )
        }

        guard let session = self.activeSession() else {
            throw NSError(
                domain: "WhisperProvider",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "\(targetModel.displayName) model not loaded"]
            )
        }

        let resolvedLanguageCode = languageCode
            ?? self.languageCodeOverride
        let options = Self.runOptions(
            languageCode: resolvedLanguageCode,
            model: targetModel,
            whisperLanguageCode: SettingsStore.shared.selectedWhisperLanguageCode
        )
        let maxSamples = Int(Self.maxFileChunkSeconds(for: targetModel) * Double(Self.sampleRate))
        if targetModel == .qwen3Asr17B, samples.count > maxSamples {
            var texts: [String] = []
            for piece in Self.splitSamples(samples, maxSamples: maxSamples, minimumSamples: minSamples) {
                try Task.checkCancellation()
                let result = try await self.transcribeSingleWindow(
                    piece,
                    session: session,
                    options: options
                )
                if !result.text.isEmpty {
                    texts.append(result.text)
                }
            }
            return ASRTranscriptionResult(text: texts.joined(separator: " "), confidence: 1.0)
        }

        return try await self.transcribeSingleWindow(
            samples,
            session: session,
            options: options
        )
    }

    static func maxFileChunkSeconds(for model: SettingsStore.SpeechModel) -> Double {
        model == .qwen3Asr17B ? 30 : 20 * 60
    }

    static func splitSamples(
        _ samples: [Float],
        maxSamples: Int,
        minimumSamples: Int = WhisperProvider.sampleRate
    ) -> [[Float]] {
        guard maxSamples > 0, !samples.isEmpty else { return [] }
        if samples.count <= maxSamples {
            var piece = samples
            if piece.count < minimumSamples {
                piece.append(contentsOf: repeatElement(Float(0), count: minimumSamples - piece.count))
            }
            return [piece]
        }

        let floorSamples = max(1, min(minimumSamples, maxSamples))
        var pieces: [[Float]] = []
        var offset = 0
        while offset < samples.count {
            let remaining = samples.count - offset
            let end: Int
            if remaining <= maxSamples {
                end = samples.count
            } else {
                let maxEnd = offset + maxSamples
                let upperBound = maxSamples >= floorSamples * 2
                    ? min(maxEnd, samples.count - floorSamples)
                    : maxEnd
                let lowerBound = max(offset + floorSamples, upperBound - Self.quietSplitSearchSamples)
                end = lowerBound < upperBound
                    ? Self.quietestSplitIndex(
                        in: samples,
                        lowerBound: lowerBound,
                        upperBound: upperBound,
                        preferred: upperBound
                    )
                    : upperBound
            }
            var piece = Array(samples[offset..<end])
            if piece.count < minimumSamples {
                piece.append(contentsOf: repeatElement(Float(0), count: minimumSamples - piece.count))
            }
            pieces.append(piece)
            offset = end
        }
        return pieces
    }

    private static func quietestSplitIndex(
        in samples: [Float],
        lowerBound: Int,
        upperBound: Int,
        preferred: Int
    ) -> Int {
        let clampedPreferred = min(max(preferred, lowerBound), upperBound)
        let span = max(1, upperBound - lowerBound)
        let analysisWindow = min(Self.quietSplitAnalysisWindowSamples, span)
        let halfWindow = max(1, analysisWindow / 2)

        func score(at boundary: Int) -> Float {
            let windowStart = max(0, boundary - halfWindow)
            let windowEnd = min(samples.count, boundary + halfWindow)
            var energy: Float = 0
            for index in windowStart..<windowEnd {
                energy += abs(samples[index])
            }
            let sampleCount = max(1, windowEnd - windowStart)
            let distancePenalty = Float(abs(boundary - clampedPreferred)) / Float(span) * 0.0001
            return energy / Float(sampleCount) + distancePenalty
        }

        var bestBoundary = clampedPreferred
        var bestScore = score(at: clampedPreferred)
        var boundary = lowerBound
        while boundary <= upperBound {
            let candidate = score(at: boundary)
            if candidate < bestScore {
                bestScore = candidate
                bestBoundary = boundary
            }
            boundary += Self.quietSplitAnalysisStrideSamples
        }
        return bestBoundary
    }

    static func transcribeRecoveringTruncation(
        samples: [Float],
        maxSplitDepth: Int = WhisperProvider.maxTruncationSplitDepth,
        run: ([Float]) async throws -> ASRTranscriptionResult
    ) async throws -> ASRTranscriptionResult {
        do {
            return try await run(samples)
        } catch let error as TranscribeError {
            guard case let .outputTruncated(_, partial) = error else { throw error }
            if maxSplitDepth > 0, samples.count >= Self.minimumTruncationSplitSamples {
                try Task.checkCancellation()
                let midpoint = samples.count / 2
                let searchRadius = min(Self.sampleRate * 2, midpoint - Self.sampleRate)
                let splitIndex = searchRadius > 0
                    ? Self.quietestSplitIndex(
                        in: samples,
                        lowerBound: midpoint - searchRadius,
                        upperBound: midpoint + searchRadius,
                        preferred: midpoint
                    )
                    : midpoint
                DebugLogger.shared.warning(
                    "Transcription output truncated; retrying as two shorter windows",
                    source: "WhisperProvider"
                )
                let left = try await Self.transcribeRecoveringTruncation(
                    samples: Array(samples[..<splitIndex]),
                    maxSplitDepth: maxSplitDepth - 1,
                    run: run
                )
                let right = try await Self.transcribeRecoveringTruncation(
                    samples: Array(samples[splitIndex...]),
                    maxSplitDepth: maxSplitDepth - 1,
                    run: run
                )
                let text = [left.text, right.text]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                return ASRTranscriptionResult(text: text, confidence: 1.0)
            }

            let partialText = partial?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !partialText.isEmpty {
                DebugLogger.shared.warning(
                    "Transcription output truncated; keeping partial text",
                    source: "WhisperProvider"
                )
                return ASRTranscriptionResult(text: partialText, confidence: 1.0)
            }
            throw error
        }
    }

    private func transcribeSingleWindow(
        _ samples: [Float],
        session: Session,
        options: RunOptions
    ) async throws -> ASRTranscriptionResult {
        try await Self.transcribeRecoveringTruncation(samples: samples) { window in
            let transcript = try await session.run(window, options: options)
            let fullText = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return ASRTranscriptionResult(text: fullText, confidence: 1.0)
        }
    }

    static func runOptions(
        languageCode: String?,
        model: SettingsStore.SpeechModel = .whisperBase,
        whisperLanguageCode: String? = nil
    ) -> RunOptions {
        // Qwen3-ASR decodes text only and rejects timestamp requests.
        let timestamps: TimestampKind = model == .qwen3Asr17B ? .none : .segment
        let language = languageCode ?? (model.isWhisperModel ? whisperLanguageCode : nil)
        return RunOptions(timestamps: timestamps, language: language)
    }

    func modelsExistOnDisk() -> Bool {
        return self.isModelFileValid(at: self.modelURL, for: self.selectedModel)
    }

    func clearCache() async throws {
        self.unloadModel()
        let files = [self.modelURL, self.legacyModelURL].compactMap { $0 }
        let directory = self.modelDirectory
        try await Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            for file in files where manager.fileExists(atPath: file.path) {
                try manager.removeItem(at: file)
            }
            if manager.fileExists(atPath: directory.path),
               try manager.contentsOfDirectory(atPath: directory.path).isEmpty
            {
                try manager.removeItem(at: directory)
            }
        }.value
    }

    private func downloadModel(progressHandler: ((Double) -> Void)?) async throws {
        guard let url = self.modelDownloadURL else {
            throw NSError(
                domain: "WhisperProvider",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid \(self.selectedModel.displayName) model URL"]
            )
        }

        DebugLogger.shared.info("WhisperProvider: Downloading from \(url.absoluteString)", source: "WhisperProvider")

        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            do {
                if attempt == 1 {
                    progressHandler?(0.0)
                }
                try await self.downloadFile(from: url, to: self.modelURL, progressHandler: progressHandler)
                DebugLogger.shared.info("WhisperProvider: Model downloaded successfully", source: "WhisperProvider")
                return
            } catch let error as NSError {
                if Task.isCancelled
                    || (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
                {
                    throw CancellationError()
                }

                let isLastAttempt = attempt == maxAttempts
                if error.domain == NSURLErrorDomain {
                    let message: String
                    switch error.code {
                    case NSURLErrorNotConnectedToInternet:
                        message = "No internet connection. Please connect to the internet to download \(self.selectedModel.displayName)."
                    case NSURLErrorTimedOut:
                        message = "Download timed out. Please check your internet connection and try again."
                    case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost:
                        message = "Cannot reach download server. Please check your internet connection."
                    default:
                        message = "Network error: \(error.localizedDescription)"
                    }

                    if isLastAttempt {
                        throw NSError(
                            domain: "WhisperProvider",
                            code: error.code,
                            userInfo: [NSLocalizedDescriptionKey: message]
                        )
                    }
                    DebugLogger.shared.warning(
                        "WhisperProvider: Download attempt \(attempt)/\(maxAttempts) failed (\(message)). Retrying...",
                        source: "WhisperProvider"
                    )
                } else {
                    if isLastAttempt { throw error }
                    DebugLogger.shared.warning(
                        "WhisperProvider: Download attempt \(attempt)/\(maxAttempts) failed (\(error.localizedDescription)). Retrying...",
                        source: "WhisperProvider"
                    )
                }

                let delayNanos = UInt64(1_000_000_000) << UInt64(attempt - 1)
                try await Task.sleep(nanoseconds: delayNanos)
            }
        }
    }

    private func downloadFile(from url: URL, to destination: URL, progressHandler: ((Double) -> Void)?) async throws {
        var temporaryURL: URL?
        do {
            let (downloadedURL, response) = try await ProgressiveFileDownloader.download(
                from: url,
                configuration: self.urlSession.configuration
            ) { totalBytesWritten, totalBytesExpectedToWrite in
                guard totalBytesExpectedToWrite > 0 else { return }
                let pct = min(0.999, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
                progressHandler?(pct)
            }
            temporaryURL = downloadedURL
            try Task.checkCancellation()

            guard let httpResponse = response as? HTTPURLResponse else {
                throw NSError(
                    domain: "WhisperProvider",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid server response"]
                )
            }
            guard httpResponse.statusCode == 200 else {
                throw NSError(
                    domain: "WhisperProvider",
                    code: httpResponse.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to download model (HTTP \(httpResponse.statusCode))"]
                )
            }

            let attributes = try FileManager.default.attributesOfItem(atPath: downloadedURL.path)
            let actualBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard actualBytes > 0 else {
                throw NSError(
                    domain: "WhisperProvider",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Downloaded model is empty. Please try again."]
                )
            }
            if httpResponse.expectedContentLength > 0,
               actualBytes != httpResponse.expectedContentLength
            {
                throw NSError(
                    domain: "WhisperProvider",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Downloaded model size mismatch. Please try again."]
                )
            }

            try Task.checkCancellation()
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: downloadedURL, to: destination)
            temporaryURL = nil
            try Task.checkCancellation()
        } catch {
            if let temporaryURL {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
            let nsError = error as NSError
            if Task.isCancelled
                || error is CancellationError
                || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
            {
                throw CancellationError()
            }
            throw error
        }
        try Task.checkCancellation()
        progressHandler?(1.0)
    }
}
