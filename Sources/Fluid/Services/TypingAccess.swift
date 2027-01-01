import ApplicationServices
import Foundation

/// Whether macOS lets FluidVoice notice shortcuts and type in other apps.
enum TypingAccess: Equatable {
    case needed
    /// macOS 27.3 and later: allowed for a few chosen apps, so shortcuts and typing fail everywhere else.
    case limited
    case allowed

    init(isTrusted: Bool, canPostEvents: Bool, pane: TypingAccessPane) {
        guard isTrusted else {
            self = .needed
            return
        }
        // With "Choose Apps", macOS reports the app as trusted but still refuses its key events.
        self = pane == .protectionOverride && !canPostEvents ? .limited : .allowed
    }

    static var current: TypingAccess {
        TypingAccess(isTrusted: AXIsProcessTrusted(), canPostEvents: CGPreflightPostEventAccess(), pane: .current)
    }
}

/// The System Settings page that grants typing access. Its name and steps depend on the macOS version.
enum TypingAccessPane: Equatable {
    /// macOS 26 and earlier.
    case accessibility
    /// macOS 27.0 to 27.2.
    case deviceControl
    /// macOS 27.3 and later.
    case protectionOverride

    init(version: OperatingSystemVersion) {
        switch (version.majorVersion, version.minorVersion) {
        case (...26, _): self = .accessibility
        case (27, ...2): self = .deviceControl
        default: self = .protectionOverride
        }
    }

    static let current = TypingAccessPane(version: ProcessInfo.processInfo.operatingSystemVersion)

    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// Asks macOS for access, which lists FluidVoice under "Recently Requested" in the page's + menu for a few minutes.
    /// Earlier versions show an alert over System Settings instead, so they rely on the guide alone.
    func requestListing() {
        guard self == .protectionOverride else { return }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func guide(for access: TypingAccess, appName: String) -> PermissionGuide {
        PermissionGuide(settingsAnchor: "Privacy_Accessibility", method: self.method(for: access, appName: appName))
    }

    private func method(for access: TypingAccess, appName: String) -> PermissionGuide.Method {
        switch self {
        case .accessibility, .deviceControl:
            return .dragIntoList(named: self.title)
        case .protectionOverride:
            let add = [
                "Click **+** below the app list and choose **\(appName)**.",
                "Click **Override System Protections**, not Choose Apps.",
                "Click **OK** for each warning, then **Allow System & App Protection Override**.",
                "Enter your password.",
            ]
            switch access {
            case .limited: return .steps(["Select **\(appName)** in the list and click **−** to remove it."] + add)
            case .needed, .allowed: return .steps(add)
            }
        }
    }
}
