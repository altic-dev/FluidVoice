import Foundation

nonisolated struct HuggingFaceGGUFFile: Equatable, Hashable {
    let path: String
    let byteCount: Int64?
}

nonisolated struct HuggingFaceGGUFListing: Equatable {
    let files: [HuggingFaceGGUFFile]
    let license: String?
}

/// The downloader surface the settings controller needs; a protocol so tests avoid the network.
@MainActor
protocol CustomSpeechModelDownloading: AnyObject {
    func listGGUFFiles(repo: String, revision: String) async throws -> HuggingFaceGGUFListing
    func download(
        repo: String, revision: String, path: String, license: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CustomSpeechModel
    func fetchFile(
        repo: String, revision: String, path: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (temporaryURL: URL, sourceURL: URL)
}

/// Downloads `.gguf` files from Hugging Face into `CustomSpeechModelLibrary`.
@MainActor
final class CustomSpeechModelDownloader: CustomSpeechModelDownloading {
    private let library: CustomSpeechModelLibrary
    private let configuration: URLSessionConfiguration

    init(library: CustomSpeechModelLibrary, configuration: URLSessionConfiguration = .default) {
        self.library = library
        self.configuration = configuration
    }

    func listGGUFFiles(repo: String, revision: String) async throws -> HuggingFaceGGUFListing {
        // Re-validate through the parser so callers cannot bypass the host/segment checks.
        let tree = "https://\(HuggingFaceGGUFReference.host)/\(repo)/tree/\(revision)"
        guard HuggingFaceGGUFReference.parse(tree) == .repository(repo: repo, revision: revision),
              let url = URL(string: "https://\(HuggingFaceGGUFReference.host)/api/models/\(repo)/revision/\(revision)?blobs=true")
        else { throw CustomSpeechModelError.invalidReference }
        let (data, response) = try await URLSession(configuration: self.configuration).data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(
                domain: "CustomSpeechModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Hugging Face returned HTTP \(http.statusCode) for \(repo)."]
            )
        }
        return try Self.decodeListing(data)
    }

    func download(
        repo: String,
        revision: String,
        path: String,
        license: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CustomSpeechModel {
        let (temporaryURL, sourceURL) = try await self.fetchFile(repo: repo, revision: revision, path: path, progress: progress)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        let name = (path as NSString).lastPathComponent
        // The library's GGUF magic check rejects HTML error pages served with 200.
        return try await self.library.importFile(
            at: temporaryURL,
            displayName: (name as NSString).deletingPathExtension,
            sourceURL: sourceURL,
            license: license,
            moveInsteadOfCopy: true
        )
    }

    /// Downloads one file to a temporary location the caller owns, plus the URL it came from.
    func fetchFile(
        repo: String,
        revision: String,
        path: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (temporaryURL: URL, sourceURL: URL) {
        let reference = HuggingFaceGGUFReference.file(repo: repo, revision: revision, path: path)
        // Re-validate through the parser so callers cannot bypass the host/segment checks.
        guard let url = reference.fileDownloadURL,
              HuggingFaceGGUFReference.parse(url.absoluteString) == reference
        else { throw CustomSpeechModelError.invalidReference }
        let (temporaryURL, response) = try await ProgressiveFileDownloader.download(
            from: url,
            configuration: self.configuration
        ) { written, expected in
            guard expected > 0 else { return }
            progress(Double(written) / Double(expected))
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw NSError(
                domain: "CustomSpeechModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Hugging Face returned HTTP \(http.statusCode) for \(path)."]
            )
        }
        do {
            try Self.verifySize(of: temporaryURL, expected: response.expectedContentLength)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
        return (temporaryURL, url)
    }

    /// Rejects an empty or truncated download before native code parses it, like the Whisper
    /// downloader. `expected` is the response's Content-Length; -1 when the server sent none.
    nonisolated static func verifySize(of fileURL: URL, expected: Int64) throws {
        let actual = ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard actual > 0, expected <= 0 || actual == expected else {
            throw CustomSpeechModelError.downloadSizeMismatch
        }
    }

    nonisolated static func decodeListing(_ data: Data) throws -> HuggingFaceGGUFListing {
        struct Payload: Decodable {
            struct Sibling: Decodable {
                let rfilename: String
                let size: Int64?
            }

            struct CardData: Decodable {
                let license: String?
            }

            // swiftlint:disable:next discouraged_optional_collection
            let siblings: [Sibling]? // Hugging Face omits the key for empty repos.
            let cardData: CardData?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let files = (payload.siblings ?? [])
            .filter { $0.rfilename.lowercased().hasSuffix(".gguf") }
            .map { HuggingFaceGGUFFile(path: $0.rfilename, byteCount: $0.size) }
        return HuggingFaceGGUFListing(files: files, license: payload.cardData?.license)
    }
}
