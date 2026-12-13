import Foundation

/// Minimal `multipart/form-data` reader for the OpenAI-compatible transcription route.
/// Hummingbird has no multipart support, and the route only needs part names, filenames and bytes.
nonisolated enum LocalAPIMultipart {
    struct Part: Equatable {
        let name: String
        let filename: String?
        let data: Data
    }

    struct InvalidBody: Error {}

    /// Real clients send a handful of fields; the cap bounds parsing work for hostile bodies.
    static let maxParts = 1000

    /// Returns the parts in order; throws when the content type or body is not valid multipart.
    static func parts(body: Data, contentType: String?) throws -> [Part] {
        guard let contentType, let boundary = self.boundary(from: contentType) else { throw InvalidBody() }
        let delimiter = Data("--\(boundary)".utf8)
        let lineBreak = Data("\r\n".utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        let closing = Data("--".utf8)
        let nextDelimiter = lineBreak + delimiter

        guard let first = body.range(of: delimiter) else { throw InvalidBody() }
        var cursor = first.upperBound
        var parts: [Part] = []
        while true {
            let rest = body[cursor...]
            if rest.starts(with: closing) { return parts }
            guard rest.starts(with: lineBreak) else { throw InvalidBody() }

            let headerStart = cursor + lineBreak.count
            guard let headers = body.range(of: headerEnd, in: headerStart..<body.endIndex),
                  let end = body.range(of: nextDelimiter, in: headers.upperBound..<body.endIndex),
                  let headerText = String(data: body[headerStart..<headers.lowerBound], encoding: .utf8),
                  case let disposition = self.contentDisposition(in: headerText),
                  let name = disposition["name"]
            else { throw InvalidBody() }

            parts.append(Part(
                name: name,
                filename: disposition["filename"],
                data: Data(body[headers.upperBound..<end.lowerBound])
            ))
            guard parts.count <= self.maxParts else { throw InvalidBody() }
            cursor = end.upperBound
        }
    }

    static func boundary(from contentType: String) -> String? {
        let parameters = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parameters.first?.lowercased() == "multipart/form-data" else { return nil }
        for parameter in parameters.dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "boundary" else { continue }
            let value = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    // shortcut: splits on ";" without honoring quotes, so a filename containing ";" loses its tail; only the extension is used.
    private static func contentDisposition(in headers: String) -> [String: String] {
        for line in headers.components(separatedBy: "\r\n") {
            let header = line.split(separator: ":", maxSplits: 1)
            guard header.count == 2,
                  header[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-disposition"
            else { continue }

            var values: [String: String] = [:]
            for parameter in header[1].split(separator: ";").dropFirst() {
                let pair = parameter.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
                values[key] = pair[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            return values
        }
        return [:]
    }
}
