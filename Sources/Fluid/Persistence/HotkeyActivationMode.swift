import Foundation

enum HotkeyActivationMode: String, Codable, CaseIterable, Identifiable {
    case toggle, hold, automatic

    var id: String {
        self.rawValue
    }

    var displayName: String {
        switch self {
        case .toggle: return "Toggle"
        case .hold: return "Hold"
        case .automatic: return "Automatic (Both)"
        }
    }

    /// Fits the narrow Press column beside each shortcut.
    var shortName: String {
        switch self {
        case .toggle: return "Toggle"
        case .hold: return "Hold"
        case .automatic: return "Both"
        }
    }

    var description: String {
        switch self {
        case .toggle: return "Tap once to start, tap again to stop."
        case .hold: return "Record only while the shortcut is held."
        case .automatic: return "Tap to toggle, hold for push-to-talk."
        }
    }
}

extension Notification.Name {
    /// Posted by `SettingsStore` when removing shortcuts drops their saved press styles.
    static let shortcutActivationModesChanged = Notification.Name("ShortcutActivationModesChanged")
}

/// How each recording shortcut starts and stops. A shortcut with no entry uses the
/// app-wide `SettingsStore.hotkeyMode`, so settings saved before per-shortcut modes keep working.
struct ShortcutActivationModePreferences {
    static let key = "ShortcutActivationModes"

    struct Entry: Codable, Equatable {
        let shortcut: HotkeyShortcut
        let mode: HotkeyActivationMode
    }

    let defaults: UserDefaults

    var entries: [Entry] {
        get {
            guard let data = self.defaults.data(forKey: Self.key),
                  let value = try? JSONDecoder().decode([Entry].self, from: data)
            else { return [] }
            return value
        }
        nonmutating set {
            guard let data = try? JSONEncoder().encode(Self.normalized(newValue)) else { return }
            self.defaults.set(data, forKey: Self.key)
        }
    }

    func mode(for shortcut: HotkeyShortcut?) -> HotkeyActivationMode? {
        Self.mode(for: shortcut, in: self.entries)
    }

    /// Drops styles of shortcuts that are no longer configured. Returns true when anything was dropped.
    @discardableResult
    func retain(_ configured: [HotkeyShortcut]) -> Bool {
        let previous = self.entries
        let retained = previous.filter { configured.contains($0.shortcut) }
        guard retained != previous else { return false }
        self.entries = retained
        return true
    }

    static func mode(for shortcut: HotkeyShortcut?, in entries: [Entry]) -> HotkeyActivationMode? {
        guard let shortcut else { return nil }
        return entries.last(where: { $0.shortcut == shortcut })?.mode
    }

    /// One entry per shortcut; a later entry replaces an earlier one.
    static func normalized(_ entries: [Entry]) -> [Entry] {
        var unique: [Entry] = []
        for entry in entries {
            unique.removeAll { $0.shortcut == entry.shortcut }
            unique.append(entry)
        }
        return unique
    }
}
