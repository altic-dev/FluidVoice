import AppKit
import SwiftUI

/// Shared sidebar and title-bar chrome with an inset content panel.
enum MainWindowChrome {
    static let margin: CGFloat = 10
    static let cornerRadius: CGFloat = 12
}

/// Continues the solid sidebar color through the title bar outside onboarding.
struct MainWindowChromeConfigurator: NSViewRepresentable {
    let enabled: Bool
    let backgroundColor: NSColor

    func makeNSView(context: Context) -> MainWindowChromeConfiguratorView {
        let view = MainWindowChromeConfiguratorView()
        self.updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MainWindowChromeConfiguratorView, context _: Context) {
        view.enabled = self.enabled
        view.chromeColor = self.backgroundColor
    }
}

final class MainWindowChromeConfiguratorView: NSView {
    var enabled = false {
        didSet {
            guard self.enabled != oldValue else { return }
            self.scheduleApply()
        }
    }

    var chromeColor = NSColor.windowBackgroundColor {
        didSet {
            guard self.chromeColor != oldValue else { return }
            self.scheduleApply()
        }
    }

    private var isScheduled = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.scheduleApply()
    }

    private func scheduleApply() {
        guard !self.isScheduled else { return }
        self.isScheduled = true
        // Style-mask changes must not happen inside SwiftUI's layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isScheduled = false
            self.apply()
        }
    }

    private func apply() {
        guard let window else { return }
        if self.enabled {
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            // The title bar and toolbar move the window. The page doesn't, so a slider, drag or text selection in it
            // never drags the window instead.
            window.isMovableByWindowBackground = false
            window.isOpaque = true
            window.backgroundColor = self.chromeColor
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        } else {
            window.styleMask.remove(.fullSizeContentView)
            window.titlebarAppearsTransparent = false
            window.titlebarSeparatorStyle = .automatic
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.isMovableByWindowBackground = false
        }
    }
}

private struct MainWindowContentPanelModifier: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(self.theme.palette.contentBackground)
            .clipShape(RoundedRectangle(cornerRadius: MainWindowChrome.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MainWindowChrome.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(self.colorScheme == .dark ? 0.10 : 0.06), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(self.colorScheme == .dark ? 0.28 : 0.08),
                radius: 12,
                y: 2
            )
            .padding(MainWindowChrome.margin)
    }
}

extension View {
    func mainWindowContentPanel() -> some View {
        self.modifier(MainWindowContentPanelModifier())
    }
}
