import Foundation

nonisolated struct HuggingFaceGGUFFile: Equatable, Hashable, Sendable {
    let path: String
    let byteCount: Int64?
}

nonisolated struct HuggingFaceGGUFListing: Equatable, Sendable {
    let files: [HuggingFaceGGUFFile]
    let license: String?
}

/// Downloads `.gguf` files from Hugging Face into `CustomSpeechModelLibrary`.
@MainActor
final class CustomSpeechModelDownloader {
    private let library: CustomSpeechModelLibrary
    private let configuration: URLSessionConfiguration

    init(library: CustomSpeechModelLibrary, configuration: URLSessionConfiguration = .default) {
        self.library = library
        self.configuration = configuration
    }

    func listGGUFFiles(repo: String) async throws -> HuggingFaceGGUFListing {
        guard case .repository = HuggingFaceGGUFReference.parse(repo),
              let url = URL(string: "https://\(HuggingFaceGGUFReference.host)/api/models/\(repo)?blobs=true")
        else { throw CustomSpeechModelError.invalidReference }
        let (data, response) = try await URLSession(configuration: self.configuration).data(from: url)
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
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
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            throw NSError(
                domain: "CustomSpeechModelDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Hugging Face returned HTTP \(http.statusCode) for \(path)."]
            )
        }
        let name = (path as NSString).lastPathComponent
        // The library's GGUF magic check rejects HTML error pages served with 200.
        return try await self.library.importFile(
            at: temporaryURL,
            displayName: (name as NSString).deletingPathExtension,
            sourceURL: url,
            license: license,
            moveInsteadOfCopy: true
        )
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

            let siblings: [Sibling]?
            let cardData: CardData?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let files = (payload.siblings ?? [])
            .filter { $0.rfilename.lowercased().hasSuffix(".gguf") }
            .map { HuggingFaceGGUFFile(path: $0.rfilename, byteCount: $0.size) }
        return HuggingFaceGGUFListing(files: files, license: payload.cardData?.license)
    }
}
