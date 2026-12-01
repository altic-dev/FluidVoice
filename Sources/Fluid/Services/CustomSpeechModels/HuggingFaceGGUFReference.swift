import Foundation

/// A user-entered Hugging Face repository or `.gguf` file. Parsing is the trust boundary for
/// downloads: only `https://huggingface.co` with plain path segments is accepted, so a pasted
/// link can never point the downloader at another host or outside the repository.
nonisolated enum HuggingFaceGGUFReference: Equatable {
    case repository(repo: String, revision: String)
    case file(repo: String, revision: String, path: String)

    static let host = "huggingface.co"

    var repo: String {
        switch self {
        case let .repository(repo, _), let .file(repo, _, _): return repo
        }
    }

    var fileDownloadURL: URL? {
        guard case let .file(repo, revision, path) = self else { return nil }
        return URL(string: "https://\(Self.host)/\(repo)/resolve/\(revision)/\(path)")
    }

    static func parse(_ input: String) -> HuggingFaceGGUFReference? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let segments: [String]
        if trimmed.contains("://") {
            guard let components = URLComponents(string: trimmed),
                  components.scheme == "https",
                  components.host == Self.host,
                  components.port == nil,
                  components.user == nil,
                  components.password == nil
            else { return nil }
            var parts = components.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.first == "" { parts.removeFirst() } // leading "/"
            if parts.last == "" { parts.removeLast() } // trailing "/" in `owner/repo/`
            segments = parts
        } else {
            segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard segments.count == 2 else { return nil }
        }

        guard segments.count >= 2, segments.allSatisfy(Self.isSafeSegment) else { return nil }
        let repo = "\(segments[0])/\(segments[1])"
        let rest = Array(segments.dropFirst(2))
        if rest.isEmpty {
            return .repository(repo: repo, revision: "main")
        }
        switch rest[0] {
        case "tree" where rest.count <= 2:
            return .repository(repo: repo, revision: rest.count == 2 ? rest[1] : "main")
        case "resolve", "blob":
            guard rest.count >= 3 else { return nil }
            let path = rest.dropFirst(2).joined(separator: "/")
            guard path.lowercased().hasSuffix(".gguf") else { return nil }
            return .file(repo: repo, revision: rest[1], path: path)
        default:
            return nil
        }
    }

    private static func isSafeSegment(_ segment: String) -> Bool {
        guard !segment.isEmpty, segment != ".", segment != ".." else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return segment.unicodeScalars.allSatisfy { allowed.contains($0) && $0.isASCII }
    }
}
