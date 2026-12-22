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
    private var tinylid: OpaquePointer?
    private var tinylidHasVAD = false
    private var ready = false
    private var loadedPackID: String?
    private var preparedSelectionKey: String?
    private var routeCache: RouteCache?

    private struct RouteCache {
        let prefix: [Float]
        let packID: String
    }

    /// Enough audio to run `tinylid` reliably for a live preview; the final pass
    /// also routes shorter clips.
    private static let routingMinSamplesPreview = 16_000
    private static let routingMinSamplesFinal = 3200
    /// Prefix kept to recognize the same utterance across growing streaming calls.
    private static let routingPrefixSamples = 16_000
    private static let routingConfidenceThreshold: Float = 0.15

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
        if let tinylid {
            tinylid_free(tinylid)
        }
    }

    var isReady: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.ready
    }

    // MARK: - Pack and asset locations

    private func selectedPacks() -> [TinyASRSpeechModelCatalog.PackDescriptor] {
        if let packOverride { return [packOverride] }
        return TinyASRSpeechModelCatalog.resolvedPacks(forIDs: SettingsStore.shared.selectedTinyASRPackIDs)
    }

    private func pinnedLanguageCode() -> String? {
        self.languageCodeOverride ?? SettingsStore.shared.selectedTinyASRLanguageCode
    }

    /// The primary pack is used for single-pack decoding and as the fallback when
    /// `tinylid` cannot decide between several downloaded packs.
    private func primaryPack(in packs: [TinyASRSpeechModelCatalog.PackDescriptor]) -> TinyASRSpeechModelCatalog.PackDescriptor {
        if let code = self.pinnedLanguageCode(),
           let pack = TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: code, in: packs)
        {
            return pack
        }
        return packs.first ?? TinyASRSpeechModelCatalog.resolvedPack(forID: nil)
    }

    /// Upstream treats `langs` as a candidate filter for the file pass; it does
    /// not force the decoder language, so it is only passed for an explicit pin.
    private func resolvedLanguageRestriction(for pack: TinyASRSpeechModelCatalog.PackDescriptor) -> String? {
        guard let code = self.pinnedLanguageCode(), pack.contains(languageCode: code) else { return nil }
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

    private var tinylidURL: URL {
        self.modelDirectory.appendingPathComponent("tinylid.bin")
    }

    func modelsExistOnDisk() -> Bool {
        let root = self.overriddenModelDirectory ?? self.modelDirectory
        return Self.artifactsExist(packIDs: self.selectedPacks().map(\.id), modelsRoot: root)
    }

    /// Non-empty model + VAD files for a pack under the TinyASRModels root.
    /// Deep validation happens in `tinyasr_load_file` during preparation,
    /// which rejects corrupt files.
    static func packArtifactsExist(packID: String, modelsRoot: URL) -> Bool {
        let modelURL = modelsRoot.appendingPathComponent(packID, isDirectory: true).appendingPathComponent("model.tzf")
        let vadURL = modelsRoot.appendingPathComponent("silero_vad.onnx")
        return self.fileExistsWithBytes(modelURL) && self.fileExistsWithBytes(vadURL)
    }

    /// Every selected pack is present, plus `tinylid` when more than one pack is
    /// selected and the app must route by spoken language.
    static func artifactsExist(packIDs: [String], modelsRoot: URL) -> Bool {
        let packs = TinyASRSpeechModelCatalog.resolvedPacks(forIDs: packIDs)
        guard packs.allSatisfy({ self.packArtifactsExist(packID: $0.id, modelsRoot: modelsRoot) }) else {
            return false
        }
        if TinyASRSpeechModelCatalog.needsLanguageID(forPacks: packs) {
            return self.fileExistsWithBytes(modelsRoot.appendingPathComponent("tinylid.bin"))
        }
        return true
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
        let packs = self.selectedPacks()
        let selectionKey = packs.map(\.id).joined(separator: ",")

        self.stateLock.lock()
        let alreadyReady = self.ready
            && self.preparedSelectionKey == selectionKey
            && self.models != nil
            && (packs.count <= 1 || self.tinylid != nil)
        self.stateLock.unlock()
        guard !alreadyReady else { return }

        try FileManager.default.createDirectory(at: self.modelDirectory, withIntermediateDirectories: true)
        try await self.ensureAssets(for: packs, progressHandler: progressHandler)
        try Task.checkCancellation()

        progressHandler?(.loading)
        self.decodeLock.lock()
        defer { self.decodeLock.unlock() }
        self.unloadLocked()
        self.loadLanguageIDModelLocked()
        let primary = self.primaryPack(in: packs)
        try self.loadPackLocked(primary)
        self.stateLock.lock()
        self.preparedSelectionKey = selectionKey
        self.ready = true
        self.stateLock.unlock()
    }

    /// Loads (or switches to) one pack's model. The caller must hold `decodeLock`.
    /// A failed load removes the pack file so the next preparation re-downloads it:
    /// `tinyasr_load_file` validates the file and never crashes on corrupt input.
    private func loadPackLocked(_ pack: TinyASRSpeechModelCatalog.PackDescriptor) throws {
        self.stateLock.lock()
        let isLoaded = self.models != nil && self.loadedPackID == pack.id
        self.stateLock.unlock()
        guard !isLoaded else { return }

        self.unloadModelsLocked()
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
        self.stateLock.unlock()
        DebugLogger.shared.info(
            "TinyASRProvider: Loaded pack \(pack.id) (\(pack.languageSupport)) with \(threads) thread(s)",
            source: "TinyASRProvider"
        )
    }

    private func unloadModelsLocked() {
        self.stateLock.lock()
        let loaded = self.models
        self.models = nil
        self.loadedPackID = nil
        self.stateLock.unlock()
        if let loaded {
            tinyasr_free(loaded)
        }
    }

    /// Releases everything loaded. The caller must hold `decodeLock`.
    private func unloadLocked() {
        self.unloadModelsLocked()
        self.stateLock.lock()
        let langID = self.tinylid
        self.tinylid = nil
        self.tinylidHasVAD = false
        self.ready = false
        self.preparedSelectionKey = nil
        self.stateLock.unlock()
        self.routeCache = nil
        if let langID {
            tinylid_free(langID)
        }
    }

    /// Loads `tinylid` for spoken-language routing when several packs are enabled.
    /// The caller must hold `decodeLock`.
    private func loadLanguageIDModelLocked() {
        self.stateLock.lock()
        let already = self.tinylid != nil
        self.stateLock.unlock()
        guard !already else { return }

        guard let data = try? Data(contentsOf: self.tinylidURL) else {
            DebugLogger.shared.warning(
                "TinyASRProvider: Language identification model missing at \(self.tinylidURL.path); routing falls back to the primary pack",
                source: "TinyASRProvider"
            )
            return
        }
        let loaded: OpaquePointer? = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return tinylid_load(base, raw.count)
        }
        guard let loaded else {
            DebugLogger.shared.warning(
                "TinyASRProvider: Language identification model could not be loaded; routing falls back to the primary pack",
                source: "TinyASRProvider"
            )
            return
        }
        let threads = Self.performanceCoreCount()
        if threads > 1 {
            tinylid_set_threads(loaded, threads)
        }
        if let vadData = try? Data(contentsOf: self.vadURL) {
            let applied: Int32 = vadData.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return tinylid_set_vad(loaded, base, raw.count)
            }
            if applied != 0 {
                DebugLogger.shared.warning("TinyASRProvider: VAD not accepted by tinylid; routing sees unweighted audio", source: "TinyASRProvider")
            } else {
                self.tinylidHasVAD = true
            }
        }
        self.stateLock.lock()
        self.tinylid = loaded
        self.stateLock.unlock()
        DebugLogger.shared.info("TinyASRProvider: Loaded language identification model with \(threads) thread(s)", source: "TinyASRProvider")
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
        for packs: [TinyASRSpeechModelCatalog.PackDescriptor],
        progressHandler: ((ModelPreparationProgress) -> Void)?
    ) async throws {
        var assets = packs.map { pack in
            Asset(
                archiveURL: pack.archiveURL,
                destinationURL: self.modelURL(for: pack),
                expectedDownloadBytes: pack.expectedDownloadBytes,
                label: "language pack (\(pack.languageSupport))"
            )
        }
        assets.append(
            Asset(
                archiveURL: TinyASRSpeechModelCatalog.vadArchiveURL,
                destinationURL: self.vadURL,
                expectedDownloadBytes: TinyASRSpeechModelCatalog.vadExpectedDownloadBytes,
                label: "voice activity model"
            )
        )
        assets.append(
            Asset(
                archiveURL: TinyASRSpeechModelCatalog.paraArchiveURL,
                destinationURL: self.paraURL,
                expectedDownloadBytes: TinyASRSpeechModelCatalog.paraExpectedDownloadBytes,
                label: "paragraph model"
            )
        )
        if TinyASRSpeechModelCatalog.needsLanguageID(forPacks: packs) {
            assets.append(
                Asset(
                    archiveURL: TinyASRSpeechModelCatalog.tinylidArchiveURL,
                    destinationURL: self.tinylidURL,
                    expectedDownloadBytes: TinyASRSpeechModelCatalog.tinylidExpectedDownloadBytes,
                    label: "language identification model"
                )
            )
        }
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
        // A pack selection change since the last preparation reloads here, so
        // dictation never decodes with packs the user no longer selected.
        let packs = self.selectedPacks()
        let selectionKey = packs.map(\.id).joined(separator: ",")
        self.stateLock.lock()
        let needsPrepare = !self.ready || self.preparedSelectionKey != selectionKey || self.models == nil
        self.stateLock.unlock()
        if needsPrepare {
            try await self.prepare()
        }
        return try await Task.detached(priority: .userInitiated) { [self] in
            try self.decodeBlocking(samples: samples, packs: packs, beam: beam)
        }.value
    }

    /// Returns the pack to decode these samples with. With several selected packs
    /// and no pinned language, `tinylid` picks the pack by spoken language.
    /// The caller must hold `decodeLock`.
    private func routedPackLocked(
        samples: [Float],
        packs: [TinyASRSpeechModelCatalog.PackDescriptor],
        beam: UInt32
    ) -> TinyASRSpeechModelCatalog.PackDescriptor {
        let resolved = packs.isEmpty ? [TinyASRSpeechModelCatalog.resolvedPack(forID: nil)] : packs
        if resolved.count == 1 { return resolved[0] }
        if let code = self.pinnedLanguageCode(),
           let pack = TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: code, in: resolved)
        {
            return pack
        }
        let prefixLength = min(samples.count, Self.routingPrefixSamples)
        let prefix = Array(samples.prefix(prefixLength))
        if let cache = self.routeCache,
           cache.prefix.count <= samples.count,
           Array(samples.prefix(cache.prefix.count)) == cache.prefix,
           let cachedPack = resolved.first(where: { $0.id == cache.packID })
        {
            return cachedPack
        }
        let minimum = beam > 1 ? Self.routingMinSamplesFinal : Self.routingMinSamplesPreview
        guard samples.count >= minimum else { return resolved[0] }
        self.stateLock.lock()
        let model = self.tinylid
        let hasVAD = self.tinylidHasVAD
        self.stateLock.unlock()
        guard let model,
              let routed = self.routePack(model: model, hasVAD: hasVAD, samples: samples, packs: resolved, exact: beam > 1 ? 1 : 0)
        else {
            return resolved[0]
        }
        self.routeCache = RouteCache(prefix: prefix, packID: routed.id)
        return routed
    }

    /// Runs `tinylid` on the utterance and picks the most focused selected pack
    /// that covers the winning spoken language.
    private func routePack(
        model: OpaquePointer,
        hasVAD: Bool,
        samples: [Float],
        packs: [TinyASRSpeechModelCatalog.PackDescriptor],
        exact: Int32
    ) -> TinyASRSpeechModelCatalog.PackDescriptor? {
        let languageCount = Int(tinylid_num_languages(model))
        guard languageCount > 0 else { return nil }

        var audio = samples
        if hasVAD {
            var speech = [Float](repeating: 0, count: samples.count)
            let written = samples.withUnsafeBufferPointer { input in
                speech.withUnsafeMutableBufferPointer { output in
                    tinylid_speech(model, input.baseAddress, input.count, output.baseAddress)
                }
            }
            if written >= 1600 {
                audio = Array(speech.prefix(Int(written)))
            }
        }

        var probabilities = [Float](repeating: 0, count: languageCount)
        let status: Int32 = audio.withUnsafeBufferPointer { input in
            probabilities.withUnsafeMutableBufferPointer { output in
                tinylid_predict_parallel(model, input.baseAddress, input.count, 16_000, exact, output.baseAddress)
            }
        }
        guard status == 0 else { return nil }

        let allowedCodes = Set(packs.flatMap(\.languageCodes))
        var bestCode: String?
        var bestProbability: Float = 0
        for index in 0..<languageCount {
            guard let pointer = tinylid_language(model, UInt32(index)) else { continue }
            let code = Self.normalizedLanguageCode(String(cString: pointer))
            guard allowedCodes.contains(code) else { continue }
            let probability = probabilities[index]
            if probability > bestProbability {
                bestProbability = probability
                bestCode = code
            }
        }
        guard let bestCode, bestProbability >= Self.routingConfidenceThreshold else { return nil }
        return TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: bestCode, in: packs)
    }

    /// Maps `tinylid` tags such as `uz-Cyrl` or `ku-Sorani` to the base catalog code.
    private static func normalizedLanguageCode(_ raw: String) -> String {
        let lower = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        return lower.split(separator: "-").first.map(String.init) ?? lower
    }

    private func decodeBlocking(
        samples: [Float],
        packs: [TinyASRSpeechModelCatalog.PackDescriptor],
        beam: UInt32
    ) throws -> (result: ASRTranscriptionResult, words: [ASRWordTiming]) {
        self.decodeLock.lock()
        defer { self.decodeLock.unlock() }
        // The selection may have changed while this decode was queued.
        let pack = self.routedPackLocked(samples: samples, packs: packs, beam: beam)
        try self.loadPackLocked(pack)
        self.stateLock.lock()
        let loaded = self.models
        self.stateLock.unlock()
        guard let loaded else {
            throw NSError(domain: "TinyASRProvider", code: -1, userInfo: [NSLocalizedDescriptionKey: "TinyASR model not loaded"])
        }
        let languageRestriction = self.resolvedLanguageRestriction(for: pack)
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
