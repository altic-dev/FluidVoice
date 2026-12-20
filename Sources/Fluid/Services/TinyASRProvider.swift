import Foundation
import TinyASRBridge
import zlib

/// TranscriptionProvider implementation using TinyASR, Telegram's on-device ASR engine.
///
/// Voice packs are downloaded from Hugging Face (`TelegramMessenger/TinyASR`) as
/// gzipped INT4 models, inflated with zlib, and decoded with tinyasr's full-context
/// file pass (constant-memory sliding window, punctuation and capitalization built
/// in). The memory footprint is ~40–46 MB loaded, so unlike Whisper there is no
/// free-memory gate. TinyASR calls are serialized behind one lock because a tinyasr
/// object is not thread-safe per object; dictation is single-stream anyway.
final class TinyASRProvider: TranscriptionProvider {
    let name = "TinyASR (Telegram)"

    var isAvailable: Bool {
        tinyasr_version() > 0
    }

    var supportsWordTimings: Bool {
        // tinyasr's file pass returns per-word `text`/`start`/`end` pieces.
        true
    }

    private let stateLock = NSLock()
    private let decodeLock = NSLock()
    private var models: OpaquePointer?
    private var ready = false
    private var loadedPackID: String?

    private let packOverride: TinyASRSpeechModelCatalog.PackDescriptor?
    private let overriddenModelDirectory: URL?
    private let urlSession: URLSession
    private let languageCodeOverride: String?

    init(
        packOverride: TinyASRSpeechModelCatalog.PackDescriptor? = nil,
        modelDirectory: URL? = nil,
        urlSession: URLSession = .shared,
        languageCodeOverride: String? = nil
    ) {
        self.packOverride = packOverride
        self.overriddenModelDirectory = modelDirectory
        self.urlSession = urlSession
        self.languageCodeOverride = languageCodeOverride
    }

    deinit {
        if let models {
            tinyasr_free(models)
        }
    }

    var isReady: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.ready
    }

    // MARK: - Pack and asset locations

    private func resolvedPack() -> TinyASRSpeechModelCatalog.PackDescriptor {
        self.packOverride
            ?? TinyASRSpeechModelCatalog.resolvedPack(forID: SettingsStore.shared.selectedTinyASRPackID)
    }

    /// Note: upstream treats `langs` as a candidate filter for the file pass; in
    /// local checks it did not force the decoder language (Russian could still be
    /// detected as Ukrainian and vice versa). Kept as the documented API surface
    /// until a session/`tinylid`-based language choice lands.
    private func resolvedLanguageRestriction(for pack: TinyASRSpeechModelCatalog.PackDescriptor) -> String? {
        let code = self.languageCodeOverride ?? SettingsStore.shared.selectedTinyASRLanguageCode
        guard let code, pack.contains(languageCode: code) else { return nil }
        return code
    }

    private var modelDirectory: URL {
        if let overriddenModelDirectory {
            return overriddenModelDirectory
        }
        guard let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            preconditionFailure("Could not find caches directory")
        }
        return cacheDir.appendingPathComponent("TinyASRModels")
    }

    private func packDirectory(for pack: TinyASRSpeechModelCatalog.PackDescriptor) -> URL {
        self.modelDirectory.appendingPathComponent(pack.id, isDirectory: true)
    }

    private func modelURL(for pack: TinyASRSpeechModelCatalog.PackDescriptor) -> URL {
        self.packDirectory(for: pack).appendingPathComponent("model.tzf")
    }

    private var vadURL: URL {
        self.modelDirectory.appendingPathComponent("silero_vad.onnx")
    }

    private var paraURL: URL {
        self.modelDirectory.appendingPathComponent("tinypar.tpar")
    }

    func modelsExistOnDisk() -> Bool {
        let root = self.overriddenModelDirectory ?? self.modelDirectory
        return Self.packArtifactsExist(packID: self.resolvedPack().id, modelsRoot: root)
    }

    /// Non-empty model + VAD files for a pack under the TinyASRModels root.
    /// Deep validation happens in `tinyasr_load_file` during preparation,
    /// which rejects corrupt files.
    static func packArtifactsExist(packID: String, modelsRoot: URL) -> Bool {
        let modelURL = modelsRoot.appendingPathComponent(packID, isDirectory: true).appendingPathComponent("model.tzf")
        let vadURL = modelsRoot.appendingPathComponent("silero_vad.onnx")
        return self.fileExistsWithBytes(modelURL) && self.fileExistsWithBytes(vadURL)
    }

    private static func fileExistsWithBytes(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber
        else {
            return false
        }
        return size.int64Value > 0
    }

    // MARK: - Preparation (download, inflate, load)

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        let pack = self.resolvedPack()

        self.stateLock.lock()
        let alreadyReady = self.ready && self.loadedPackID == pack.id
        self.stateLock.unlock()
        guard !alreadyReady else { return }

        try FileManager.default.createDirectory(at: self.modelDirectory, withIntermediateDirectories: true)
        try await self.ensureAssets(for: pack, progressHandler: progressHandler)
        try Task.checkCancellation()

        progressHandler?(.loading)
        self.decodeLock.lock()
        defer { self.decodeLock.unlock() }
        try self.loadLocked(pack: pack)
    }

    /// Loads (or reloads) the pack's models. The caller must hold `decodeLock`.
    /// A failed load removes the pack file so the next preparation re-downloads it:
    /// `tinyasr_load_file` validates the file and never crashes on corrupt input.
    private func loadLocked(pack: TinyASRSpeechModelCatalog.PackDescriptor) throws {
        self.stateLock.lock()
        let isLoaded = self.ready && self.loadedPackID == pack.id && self.models != nil
        self.stateLock.unlock()
        guard !isLoaded else { return }

        self.unloadLocked()
        let modelPath = self.modelURL(for: pack).path
        let vadPath = self.vadURL.path
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let loaded: OpaquePointer? = modelPath.withCString { modelCString in
            vadPath.withCString { vadCString in
                errorBuffer.withUnsafeMutableBufferPointer { buffer in
                    tinyasr_load_file(modelCString, vadCString, buffer.baseAddress, buffer.count)
                }
            }
        }
        guard let loaded else {
            let reason = String(cString: errorBuffer)
            try? FileManager.default.removeItem(at: self.modelURL(for: pack))
            throw NSError(
                domain: "TinyASRProvider",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "TinyASR (\(pack.languageSupport)) model failed to load: \(reason) Please download the model again."]
            )
        }

        // Paragraph segmentation is optional; a missing or unreadable file must not fail the load.
        if FileManager.default.fileExists(atPath: self.paraURL.path) {
            var paraError = [CChar](repeating: 0, count: 512)
            let paraPath = self.paraURL.path
            let applied: Int32 = paraPath.withCString { paraCString in
                paraError.withUnsafeMutableBufferPointer { buffer in
                    tinyasr_set_para_file(loaded, paraCString, buffer.baseAddress, buffer.count)
                }
            }
            if applied == 0 {
                DebugLogger.shared.warning(
                    "TinyASRProvider: Paragraph model rejected (\(String(cString: paraError))); continuing without it",
                    source: "TinyASRProvider"
                )
            }
        }

        let threads = Self.performanceCoreCount()
        if threads > 1 {
            tinyasr_set_threads(loaded, threads)
        }

        self.stateLock.lock()
        self.models = loaded
        self.loadedPackID = pack.id
        self.ready = true
        self.stateLock.unlock()
        DebugLogger.shared.info(
            "TinyASRProvider: Loaded pack \(pack.id) (\(pack.languageSupport)) with \(threads) thread(s)",
            source: "TinyASRProvider"
        )
    }

    /// Releases the loaded models. The caller must hold `decodeLock`.
    private func unloadLocked() {
        self.stateLock.lock()
        let loaded = self.models
        self.models = nil
        self.loadedPackID = nil
        self.ready = false
        self.stateLock.unlock()
        if let loaded {
            tinyasr_free(loaded)
        }
    }

    private static func performanceCoreCount() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 else {
            return 1
        }
        return UInt32(min(count, 8))
    }

    private struct Asset {
        let archiveURL: URL?
        let destinationURL: URL
        let expectedDownloadBytes: Int64
        let label: String
    }

    private func ensureAssets(
        for pack: TinyASRSpeechModelCatalog.PackDescriptor,
        progressHandler: ((ModelPreparationProgress) -> Void)?
    ) async throws {
        var assets = [
            Asset(
                archiveURL: pack.archiveURL,
                destinationURL: self.modelURL(for: pack),
                expectedDownloadBytes: pack.expectedDownloadBytes,
                label: "language pack (\(pack.languageSupport))"
            ),
            Asset(
                archiveURL: TinyASRSpeechModelCatalog.vadArchiveURL,
                destinationURL: self.vadURL,
                expectedDownloadBytes: TinyASRSpeechModelCatalog.vadExpectedDownloadBytes,
                label: "voice activity model"
            ),
            Asset(
                archiveURL: TinyASRSpeechModelCatalog.paraArchiveURL,
                destinationURL: self.paraURL,
                expectedDownloadBytes: TinyASRSpeechModelCatalog.paraExpectedDownloadBytes,
                label: "paragraph model"
            ),
        ]
        assets = assets.filter { !Self.fileExistsWithBytes($0.destinationURL) }
        guard !assets.isEmpty else { return }

        let totalBytes = assets.reduce(Int64(0)) { $0 + $1.expectedDownloadBytes }
        var completedBytes: Int64 = 0
        progressHandler?(.preparingDownload)
        for asset in assets {
            try Task.checkCancellation()
            guard let archiveURL = asset.archiveURL else {
                throw NSError(
                    domain: "TinyASRProvider",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid TinyASR \(asset.label) download URL."]
                )
            }
            DebugLogger.shared.info("TinyASRProvider: Downloading \(asset.label) from \(archiveURL.absoluteString)", source: "TinyASRProvider")
            let downloadedURL = try await self.downloadAsset(
                from: archiveURL,
                expectedBytes: asset.expectedDownloadBytes,
                alreadyCompletedBytes: completedBytes,
                totalBytes: totalBytes,
                progressHandler: progressHandler
            )
            defer { try? FileManager.default.removeItem(at: downloadedURL) }
            progressHandler?(.optimizing)
            try Self.gunzip(at: downloadedURL, to: asset.destinationURL)
            completedBytes += asset.expectedDownloadBytes
            progressHandler?(.downloading(totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 1.0))
        }
    }

    private func downloadAsset(
        from url: URL,
        expectedBytes: Int64,
        alreadyCompletedBytes: Int64,
        totalBytes: Int64,
        progressHandler: ((ModelPreparationProgress) -> Void)?
    ) async throws -> URL {
        let maxAttempts = 3
        var lastError: Error?
        for attempt in 1...maxAttempts {
            do {
                let (downloadedURL, response) = try await ProgressiveFileDownloader.download(
                    from: url,
                    configuration: self.urlSession.configuration
                ) { totalBytesWritten, _ in
                    guard totalBytes > 0 else { return }
                    let combined = alreadyCompletedBytes + totalBytesWritten
                    progressHandler?(.downloading(min(0.999, Double(combined) / Double(totalBytes))))
                }
                try Task.checkCancellation()
                guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                    try? FileManager.default.removeItem(at: downloadedURL)
                    throw NSError(
                        domain: "TinyASRProvider",
                        code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                        userInfo: [NSLocalizedDescriptionKey: "Failed to download the TinyASR model (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))."]
                    )
                }
                let attributes = try FileManager.default.attributesOfItem(atPath: downloadedURL.path)
                let actualBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard actualBytes == expectedBytes else {
                    try? FileManager.default.removeItem(at: downloadedURL)
                    throw NSError(
                        domain: "TinyASRProvider",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Downloaded TinyASR model size mismatch. Please try again."]
                    )
                }
                return downloadedURL
            } catch let error as NSError {
                if Task.isCancelled || (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) {
                    throw CancellationError()
                }
                lastError = error
                if attempt == maxAttempts { throw error }
                let delayNanos = UInt64(1_000_000_000) << UInt64(attempt - 1)
                try await Task.sleep(nanoseconds: delayNanos)
            }
        }
        throw lastError ?? NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "TinyASR model download failed."])
    }

    /// Streaming gzip inflate via zlib (windowBits 31 = gzip wrapper detection).
    /// Writes to a sibling temporary file and moves it into place on success.
    static func gunzip(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporaryURL = destinationURL.appendingPathExtension("inflating")
        if FileManager.default.fileExists(atPath: temporaryURL.path) {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "Could not create the TinyASR model file."])
        }
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        let input = try FileHandle(forReadingFrom: sourceURL)
        let output = try FileHandle(forWritingTo: temporaryURL)
        defer {
            try? input.close()
            try? output.close()
        }

        var stream = z_stream()
        var result = inflateInit2_(&stream, 15 + 16, zlibVersion(), Int32(MemoryLayout<z_stream>.size))
        guard result == Z_OK else {
            throw NSError(domain: "TinyASRProvider", code: Int(result), userInfo: [NSLocalizedDescriptionKey: "Could not initialize TinyASR model decompression."])
        }
        defer { inflateEnd(&stream) }

        var outBuffer = [UInt8](repeating: 0, count: 256 * 1024)
        let outCount = outBuffer.count
        var finished = false
        while !finished {
            try Task.checkCancellation()
            let chunk = input.readData(ofLength: 256 * 1024)
            if chunk.isEmpty { break }
            var inBytes = [UInt8](chunk)
            let inCount = inBytes.count
            inBytes.withUnsafeMutableBufferPointer { inBuffer in
                stream.next_in = inBuffer.baseAddress
                stream.avail_in = uInt(inCount)
                while stream.avail_in > 0 {
                    var produced = 0
                    outBuffer.withUnsafeMutableBufferPointer { outBufferPointer in
                        stream.next_out = outBufferPointer.baseAddress
                        stream.avail_out = uInt(outCount)
                        let before = stream.total_out
                        result = inflate(&stream, Z_NO_FLUSH)
                        produced = Int(stream.total_out - before)
                    }
                    if produced > 0 {
                        output.write(Data(outBuffer.prefix(produced)))
                    }
                    if result == Z_STREAM_END {
                        finished = true
                        break
                    }
                    if result != Z_OK {
                        return
                    }
                }
            }
            if result != Z_OK, result != Z_STREAM_END {
                throw NSError(domain: "TinyASRProvider", code: Int(result), userInfo: [NSLocalizedDescriptionKey: "Downloaded TinyASR model is corrupted. Please try again."])
            }
        }
        guard finished else {
            throw NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "Downloaded TinyASR model is truncated. Please try again."])
        }
        try output.synchronize()
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
    }

    // MARK: - Transcription

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        try await self.decode(samples, beam: 4).result
    }

    func transcribeStreaming(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        // Greedy beam for live preview; the final pass uses the full-context beam below.
        try await self.decode(samples, beam: 1).result
    }

    func transcribeFinal(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        try await self.decode(samples, beam: 4).result
    }

    func transcribeWithWordTimings(_ samples: [Float]) async throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        try await self.decode(samples, beam: 4)
    }

    private func decode(_ samples: [Float], beam: UInt32) async throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        guard samples.count >= 1600 else {
            throw NSError(
                domain: "TinyASRProvider",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Audio too short for TinyASR transcription"]
            )
        }
        // A pack switch since the last preparation reloads here, so dictation never
        // decodes with a pack the user no longer selected.
        let pack = self.resolvedPack()
        self.stateLock.lock()
        let needsPrepare = !self.ready || self.loadedPackID != pack.id
        self.stateLock.unlock()
        if needsPrepare {
            try await self.prepare()
        }
        let languageRestriction = self.resolvedLanguageRestriction(for: pack)
        return try await Task.detached(priority: .userInitiated) { [self] in
            try self.decodeBlocking(samples: samples, pack: pack, languageRestriction: languageRestriction, beam: beam)
        }.value
    }

    private func decodeBlocking(
        samples: [Float],
        pack: TinyASRSpeechModelCatalog.PackDescriptor,
        languageRestriction: String?,
        beam: UInt32
    ) throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        self.decodeLock.lock()
        defer { self.decodeLock.unlock() }
        // The pack may have changed (and models reloaded) while this decode was queued.
        try self.loadLocked(pack: pack)
        self.stateLock.lock()
        let loaded = self.models
        self.stateLock.unlock()
        guard let loaded else {
            throw NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "TinyASR model not loaded"])
        }

        let fileHandle: OpaquePointer? = if let languageRestriction {
            languageRestriction.withCString { tinyasr_file_new(loaded, $0, beam) }
        } else {
            tinyasr_file_new(loaded, nil, beam)
        }
        guard let fileHandle else {
            throw NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "TinyASR could not create a transcription session"])
        }
        defer { tinyasr_file_free(fileHandle) }

        var words: [ASRWordTiming] = []
        func drainReadyPieces() {
            while let pieceJSON = tinyasr_file_next(fileHandle) {
                words.append(contentsOf: Self.words(fromFilePieceJSON: String(cString: pieceJSON)))
            }
        }

        try samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                throw NSError(domain: "TinyASRProvider", code: -2, userInfo: [NSLocalizedDescriptionKey: "Audio too short for TinyASR transcription"])
            }
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let chunkCount = min(16_000, buffer.count - offset)
                tinyasr_file_push(fileHandle, baseAddress + offset, chunkCount)
                drainReadyPieces()
                offset += chunkCount
            }
        }
        tinyasr_file_finish(fileHandle)
        drainReadyPieces()

        let text = Self.joinedText(words: words)
        return (ASRTranscriptionResult(text: text, confidence: 1.0), words)
    }

    /// Parses one `tinyasr_file_next` payload: a JSON array of
    /// `{"text": ..., "start": ..., "end": ...}` word objects in seconds.
    static func words(fromFilePieceJSON json: String) -> [ASRWordTiming] {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let pieces = raw as? [[String: Any]]
        else {
            return []
        }
        return pieces.compactMap { piece in
            guard let text = piece["text"] as? String,
                  let start = (piece["start"] as? NSNumber)?.doubleValue,
                  let end = (piece["end"] as? NSNumber)?.doubleValue
            else {
                return nil
            }
            return ASRWordTiming(text: text, start: start, end: end)
        }
    }

    /// Joins word pieces with single spaces, keeping paragraph line-break pieces
    /// (`\n` / `\n\n` from tinypar) attached to the preceding word.
    static func joinedText(words: [ASRWordTiming]) -> String {
        var text = ""
        for word in words {
            if word.text == "\n" || word.text == "\n\n" {
                text += word.text
            } else if text.isEmpty || text.hasSuffix("\n") {
                text += word.text
            } else {
                text += " " + word.text
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes every downloaded TinyASR pack: the speech model entry represents
    /// TinyASR generally, so "remove downloaded files" clears all packs at once.
    func clearCache() async throws {
        self.decodeLock.lock()
        self.unloadLocked()
        self.decodeLock.unlock()
        let directory = self.modelDirectory
        try await Task.detached(priority: .userInitiated) {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }.value
    }
}
