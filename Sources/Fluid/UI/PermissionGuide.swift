import AppKit
import SwiftUI

/// How to grant one permission in System Settings.
struct PermissionGuide {
    enum Method: Equatable {
        /// Drag the app's icon from the guide into the page's app list.
        case dragIntoList(named: String)
        /// Follow these steps in order. Each may use Markdown bold for the names of controls.
        case steps([String])
    }

    /// The Privacy & Security page to open, such as `Privacy_ScreenCapture`.
    let settingsAnchor: String
    let method: Method
}

/// Where the guide sits next to the System Settings window.
enum PermissionGuidePlacement {
    case below
    case beside

    private static let gap: CGFloat = 14
    private static let screenMargin: CGFloat = 16

    func frame(size: NSSize, settings: NSRect?, visible: NSRect) -> NSRect {
        let area = visible.insetBy(dx: Self.screenMargin, dy: Self.screenMargin)
        var origin = NSPoint(x: area.midX - size.width / 2, y: area.minY + 100)
        if let settings {
            switch self {
            case .below:
                origin = NSPoint(x: settings.midX - size.width / 2, y: settings.minY - Self.gap - size.height)
            case .beside:
                let right = settings.maxX + Self.gap
                let left = settings.minX - Self.gap - size.width
                origin = NSPoint(x: right + size.width > area.maxX && left >= area.minX ? left : right, y: settings.maxY - size.height)
            }
        }
        origin.x = max(area.minX, min(area.maxX - size.width, origin.x))
        origin.y = max(area.minY, min(area.maxY - size.height, origin.y))
        return NSRect(origin: origin, size: size)
    }
}

/// Opens a Privacy & Security page and keeps a floating guide next to it until access is granted.
@MainActor
final class PermissionGuideController {
    static let shared = PermissionGuideController()

    private static let settingsBundleID = "com.apple.systempreferences"
    private static let pollInterval = Duration.milliseconds(300)
    /// Polls to wait for System Settings to open, and to be sure it has closed.
    private static let openingPolls = 14
    private static let closedPolls = 9

    private var panel: NSPanel?
    private var monitorTask: Task<Void, Never>?
    private var onEnd: () -> Void = {}

    private init() {}

    /// `onEnd` runs once when the guide goes away, granted or not.
    func present(
        _ guide: PermissionGuide,
        isGranted: @escaping () -> Bool,
        onGranted: @escaping () -> Void = {},
        onEnd: @escaping () -> Void = {}
    ) {
        self.dismiss()
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(guide.settingsAnchor)") else { return }
        self.onEnd = onEnd
        NSWorkspace.shared.open(url)
        self.monitorTask = Task { [weak self] in
            var hasSeenSettings = false
            var missingPolls = 0
            while !Task.isCancelled {
                guard let self else { return }
                if isGranted() {
                    self.dismiss()
                    onGranted()
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }
                let settingsFrame = Self.settingsWindowFrame()
                missingPolls = settingsFrame == nil ? missingPolls + 1 : 0
                if settingsFrame != nil, !hasSeenSettings {
                    hasSeenSettings = true
                    NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsBundleID).first?.activate()
                }
                if hasSeenSettings, missingPolls >= Self.closedPolls {
                    self.returnToApp()
                    return
                }
                if settingsFrame != nil || missingPolls == Self.openingPolls {
                    self.showPanel(guide, settingsFrame: settingsFrame)
                }
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func dismiss() {
        self.monitorTask?.cancel()
        self.monitorTask = nil
        self.panel?.close()
        self.panel = nil
        let onEnd = self.onEnd
        self.onEnd = {}
        onEnd()
    }

    private func returnToApp() {
        self.dismiss()
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.windows.first { $0.isVisible && $0.title == "FluidVoice" } ?? NSApp.keyWindow)?
            .makeKeyAndOrderFront(nil)
    }

    private func showPanel(_ guide: PermissionGuide, settingsFrame: NSRect?) {
        let panel = self.panel ?? self.makePanel(guide)
        let screen = settingsFrame.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main
        let placement: PermissionGuidePlacement = switch guide.method {
        case .dragIntoList: .below
        case .steps: .beside
        }
        let frame = placement.frame(
            size: panel.contentView?.fittingSize ?? panel.frame.size,
            settings: settingsFrame,
            visible: screen?.visibleFrame ?? panel.frame
        )
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        self.panel = panel
    }

    private func makePanel(_ guide: PermissionGuide) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(
            rootView: PermissionGuideView(method: guide.method, onClose: { [weak self] in self?.returnToApp() })
        )
        return panel
    }

    private static func settingsWindowFrame() -> NSRect? {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: self.settingsBundleID).first?.processIdentifier,
              let primaryScreen = NSScreen.screens.first
        else { return nil }
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty
            else { continue }
            // Window lists measure down from the top of the primary screen; AppKit measures up from its bottom.
            return NSRect(x: frame.minX, y: primaryScreen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
        return nil
    }
}

struct PermissionGuideView: View {
    let method: PermissionGuide.Method
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var theme: AppTheme {
        AppTheme.adaptive(accent: SettingsStore.shared.accentColor, colorScheme: self.colorScheme)
    }

    var body: some View {
        let look = self.theme.look
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(self.title)
                    .font(.fluidSystem(size: 15, weight: .medium))
                    .foregroundStyle(look.text)
                Spacer()
                FluidCloseButton(title: "Close guide", action: self.onClose)
            }
            switch self.method {
            case .dragIntoList:
                PermissionGuideAppToken()
            case let .steps(steps):
                PermissionGuideSteps(steps: steps)
            }
        }
        .padding(16)
        .frame(width: self.width)
        .background(shape.fill(look.sheet).overlay(shape.strokeBorder(look.edge)))
        .appTheme(self.theme)
    }

    private var title: String {
        switch self.method {
        case let .dragIntoList(name): "Drag \(Bundle.main.fluidAppDisplayName) into the \(name) list"
        case .steps: "Finish in System Settings"
        }
    }

    private var width: CGFloat {
        switch self.method {
        case .dragIntoList: 560
        case .steps: 300
        }
    }
}

private struct PermissionGuideSteps: View {
    @Environment(\.theme) private var theme
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(self.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.fluidSystem(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(self.theme.look.secondaryText)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(self.theme.look.quietFill))
                    Text(LocalizedStringKey(step))
                        .font(.fluidSystem(size: 13))
                        .foregroundStyle(self.theme.look.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The app's icon and name, ready to drop into a System Settings list.
private struct PermissionGuideAppToken: View {
    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var appURL: URL {
        Bundle.main.bundleURL
    }

    var body: some View {
        let look = self.theme.look
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: self.appURL.path))
                .resizable()
                .frame(width: 34, height: 34)
            Text(Bundle.main.fluidAppDisplayName)
                .font(.fluidSystem(size: 15, weight: .medium))
                .foregroundStyle(look.text)
            Spacer()
            Image(systemName: "line.3.horizontal")
                .font(.fluidSystem(size: 14, weight: .medium))
                .foregroundStyle(look.tertiaryText)
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
        .background(shape.fill(look.quietFill).overlay(shape.strokeBorder(self.isHovered ? look.tertiaryText : look.edge)))
        .contentShape(shape)
        .onHover { self.isHovered = $0 }
        .onDrag { NSItemProvider(object: self.appURL as NSURL) }
        .accessibilityLabel("Drag \(Bundle.main.fluidAppDisplayName) into the list")
    }
}
