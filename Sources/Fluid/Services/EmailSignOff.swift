import Foundation

/// The Mac account's name, the one the Dashboard greets and an email signs with.
nonisolated enum MacUser {
    static var firstName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }
}

/// The email format signs with a `[Name]` line; the app fills it with the user's name, or drops the line.
nonisolated enum EmailSignOff {
    static let placeholder = "[Name]"

    static func fill(_ text: String, name: String) -> String {
        guard text.contains(self.placeholder) else { return text }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return text.replacingOccurrences(of: self.placeholder, with: name) }
        return text.components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces) != self.placeholder }
            .joined(separator: "\n")
            .replacingOccurrences(of: self.placeholder, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
