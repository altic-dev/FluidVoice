import Foundation

/// Unsaved text belongs to its session, including when another surface changes selection.
struct CommandSessionDrafts {
    private var values: [String: String] = [:]

    func text(for sessionID: String?) -> String {
        guard let sessionID else { return "" }
        return self.values[sessionID] ?? ""
    }

    mutating func set(_ text: String, for sessionID: String?) {
        guard let sessionID else { return }
        self.values[sessionID] = text.isEmpty ? nil : text
    }

    mutating func retain(sessionIDs: [String]) {
        let retained = Set(sessionIDs)
        self.values = self.values.filter { retained.contains($0.key) }
    }
}

enum CommandWorkspaceLayout {
    static let sidebarWidth: CGFloat = 272
    static let dockedHistoryMinimumWidth: CGFloat = 900

    static func showsDockedHistory(width: CGFloat, preferred: Bool) -> Bool {
        preferred && width >= self.dockedHistoryMinimumWidth
    }
}

/// Existing chats store provider errors as text. Inspect only the prefix to decide how to
/// present them. Keep short, actionable messages (such as cancellation) visible as written.
enum CommandFailurePresentation {
    static func summary(for message: String) -> String? {
        let prefix = message.prefix(180).lowercased()
        if prefix.hasPrefix("error: network error:") || prefix.hasPrefix("network error:") {
            return "Couldn’t reach the model provider"
        }
        if prefix.hasPrefix("error: http ") || prefix.hasPrefix("http ") {
            return "The model provider returned an error"
        }
        if prefix.hasPrefix("error:") || prefix.contains("\n") || message.prefix(181).count > 180 {
            return "Couldn’t complete this step"
        }
        return nil
    }
}
