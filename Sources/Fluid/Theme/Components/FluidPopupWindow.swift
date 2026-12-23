import AppKit
import SwiftUI

/// Shows a pop-up in its own window over the main one instead of a sheet. macOS blocks the app for
/// about 270 ms while a sheet slides in and has no setting for it; this opens as soon as it is built.
struct FluidPopupPresenter: NSViewRepresentable {
    @Binding var isPresented: Bool
    var size: FluidPopupSize = .standard
    let dismissesOnOutsideClick: Bool
    /// Gets none of the presenter's environment, so it must bring its own theme and objects.
    let content: () -> AnyView

    func makeCoordinator() -> FluidPopupController {
        FluidPopupController()
    }

    func makeNSView(context: Context) -> NSView {
        let view = FluidPopupAnchor()
        let controller = context.coordinator
        view.onWindowChange = { [weak controller] in controller?.anchorMoved() }
        controller.anchor = view
        return view
    }

    func updateNSView(_: NSView, context: Context) {
        let controller = context.coordinator
        let isPresented = self.$isPresented
        controller.size = self.size
        controller.dismissesOnOutsideClick = self.dismissesOnOutsideClick
        controller.onDismiss = { isPresented.wrappedValue = false }
        if self.isPresented {
            controller.show(self.content())
        } else {
            controller.close()
        }
    }

    static func dismantleNSView(_: NSView, coordinator: FluidPopupController) {
        coordinator.close()
    }
}

@MainActor
final class FluidPopupController {
    weak var anchor: NSView?
    var size: FluidPopupSize = .standard
    var dismissesOnOutsideClick = true {
        didSet { self.scrim?.setAccessibilityElement(self.dismissesOnOutsideClick) }
    }

    var onDismiss: (() -> Void)?
    private(set) var window: NSWindow?

    /// Asked to open before its page was in a window; opens once it is.
    private var pendingContent: AnyView?
    private var host: FluidPopupHostingView?
    private var scrim: FluidPopupScrim?
    private var observers: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?

    func show(_ content: AnyView) {
        if let host {
            host.rootView = content
            return
        }
        guard let parent = self.anchor?.window else {
            self.pendingContent = content
            return
        }

        let host = FluidPopupHostingView(rootView: content)
        // A standard pop-up has a set size; measuring the content would lay every page out twice.
        host.sizingOptions = self.size == .fitted ? .intrinsicContentSize : []
        host.wantsLayer = true
        host.layer?.cornerRadius = FluidPopupLayout.cornerRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true

        let window = FluidPopupWindow(contentRect: self.frame(over: parent, fitting: host), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.collectionBehavior = .fullScreenAuxiliary
        window.appearance = parent.effectiveAppearance
        window.setAccessibilitySubrole(.dialog)
        window.setAccessibilityModal(true)
        window.contentView = host
        window.onEscape = { [weak self] in self?.dismissFromOutside() }
        self.host = host
        self.window = window

        self.addScrim(to: parent)
        parent.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        // This also shows a hidden parent, which macOS may then move or shrink to fit the screen.
        window.setFrame(self.frame(over: parent, fitting: host), display: true)
        if self.size == .fitted {
            host.onContentSizeChange = { [weak self, weak parent] in
                guard let self, let parent else { return }
                self.follow(parent)
            }
        }
        self.watch(parent)
    }

    /// Pages are kept outside the window while another one shows, so one can open its pop-up before
    /// it arrives, or leave with one open.
    func anchorMoved() {
        // Not during AppKit's own view move.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.anchor?.window != nil {
                guard let content = self.pendingContent else { return }
                self.pendingContent = nil
                self.show(content)
            } else if self.window != nil {
                self.close()
                self.onDismiss?()
            }
        }
    }

    func close() {
        self.pendingContent = nil
        guard let window else { return }
        self.observers.forEach(NotificationCenter.default.removeObserver)
        self.observers = []
        self.appearanceObservation = nil
        self.scrim?.removeFromSuperview()
        self.scrim = nil
        self.host?.onContentSizeChange = nil
        self.host = nil
        self.window = nil

        let parent = window.parent
        parent?.contentView?.setAccessibilityHidden(false)
        let wasKey = window.isKeyWindow
        parent?.removeChildWindow(window)
        window.orderOut(nil)
        if wasKey, let parent, parent.isVisible, !parent.isMiniaturized { parent.makeKey() }
        // The click or key that closed it may still be running inside this window.
        DispatchQueue.main.async { withExtendedLifetime(window) {} }
    }

    /// Centered in the page area, at the shared pop-up size or the content's own.
    private func frame(over parent: NSWindow, fitting host: NSView) -> NSRect {
        let page = parent.convertToScreen(parent.contentLayoutRect)
        let layout = FluidPopupLayout(windowContentSize: page.size)
        var size = NSSize(width: layout.width, height: layout.height)
        if self.size == .fitted {
            let content = host.fittingSize
            // Only the window limits it, so a tall form still shows its buttons in a small window.
            size = NSSize(width: min(content.width, page.width - 16), height: min(content.height, page.height - 16))
        }
        return NSRect(
            x: (page.midX - size.width / 2).rounded(),
            y: (page.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    private func dismissFromOutside() {
        guard self.dismissesOnOutsideClick, let window, window.attachedSheet == nil else { return }
        // A pop-up opened from this one closes first.
        guard window.childWindows?.contains(where: { $0 is FluidPopupWindow }) != true else { return }
        self.onDismiss?()
    }

    /// Covers the whole window, title bar included, as a sheet's dimming does.
    private func addScrim(to parent: NSWindow) {
        guard let frameView = parent.contentView?.superview else { return }
        let scrim = FluidPopupScrim(frame: frameView.bounds)
        scrim.autoresizingMask = [.width, .height]
        scrim.onClick = { [weak self] in self?.dismissFromOutside() }
        // VoiceOver must not offer a Close that does nothing.
        scrim.setAccessibilityElement(self.dismissesOnOutsideClick)
        if parent is FluidPopupWindow {
            scrim.layer?.cornerRadius = FluidPopupLayout.cornerRadius
            scrim.layer?.cornerCurve = .continuous
        }
        frameView.addSubview(scrim, positioned: .above, relativeTo: nil)
        self.scrim = scrim
        // Clicks stop at the scrim; this keeps VoiceOver off the page behind it too.
        parent.contentView?.setAccessibilityHidden(true)
    }

    private func watch(_ parent: NSWindow) {
        self.appearanceObservation = parent.observe(\.effectiveAppearance) { [weak self] parent, _ in
            MainActor.assumeIsolated { self?.window?.appearance = parent.effectiveAppearance }
        }
        self.observe(NSWindow.didResizeNotification, of: parent) { $0.follow($1) }
        self.observe(NSWindow.didEndLiveResizeNotification, of: parent) { $0.follow($1) }
        self.observe(NSWindow.willCloseNotification, of: parent) { controller, _ in controller.onDismiss?() }
        // Coming back to the app makes the main window key; typing belongs in the pop-up.
        self.observe(NSWindow.didBecomeKeyNotification, of: parent) { controller, _ in
            DispatchQueue.main.async { [weak controller] in
                guard let window = controller?.window else { return }
                (window.attachedSheet ?? window).makeKey()
            }
        }
    }

    private func observe(_ name: Notification.Name, of parent: NSWindow, _ action: @escaping @MainActor (FluidPopupController, NSWindow) -> Void) {
        self.observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self, weak parent] _ in
            MainActor.assumeIsolated {
                guard let self, let parent else { return }
                action(self, parent)
            }
        })
    }

    /// Shrinks with the window at once so it never hangs outside; grows only when the drag ends.
    private func follow(_ parent: NSWindow) {
        guard let window, let host else { return }
        var frame = self.frame(over: parent, fitting: host)
        if parent.inLiveResize {
            let size = NSSize(width: min(frame.width, window.frame.width), height: min(frame.height, window.frame.height))
            frame = NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
        }
        window.setFrame(frame, display: true)
    }
}

private final class FluidPopupHostingView: NSHostingView<AnyView> {
    var onContentSizeChange: (() -> Void)?
    private var isUpdateScheduled = false

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard self.onContentSizeChange != nil, !self.isUpdateScheduled else { return }
        self.isUpdateScheduled = true
        // Not during the layout pass that changed it.
        DispatchQueue.main.async { [weak self] in
            self?.isUpdateScheduled = false
            self?.onContentSizeChange?()
        }
    }
}

private final class FluidPopupAnchor: NSView {
    var onWindowChange: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.onWindowChange?()
    }
}

/// A plain window, not a panel: dictation treats a focused panel as one of the app's overlays.
private final class FluidPopupWindow: NSWindow {
    var onEscape: (() -> Void)?

    override func cancelOperation(_: Any?) {
        self.onEscape?()
    }

    override var canBecomeKey: Bool {
        true
    }

    /// Stops ⌘ shortcuts here, so they can't press a button on the page behind.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event)
            || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
            || event.modifierFlags.contains(.command)
    }
}

/// Dims the window behind the pop-up and takes its clicks. The top bar still moves the window.
private final class FluidPopupScrim: NSView {
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        self.wantsLayer = true
        self.setAccessibilityRole(.button)
        self.setAccessibilityLabel("Close")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func accessibilityPerformPress() -> Bool {
        self.onClick?()
        return true
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        let isDark = self.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        self.layer?.backgroundColor = NSColor.black.withAlphaComponent(isDark ? 0.55 : 0.25).cgColor
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if let window, event.locationInWindow.y > window.contentLayoutRect.maxY {
            window.performDrag(with: event)
        } else {
            self.onClick?()
        }
    }

    override func rightMouseDown(with _: NSEvent) {
        self.onClick?()
    }

    override func scrollWheel(with _: NSEvent) {}
}
