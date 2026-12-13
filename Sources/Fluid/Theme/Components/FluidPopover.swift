import AppKit
import SwiftUI

extension View {
    /// The app's pop-up: a flat card in the sheet color with a hairline edge and no arrow, opening
    /// just below the view (above it for `arrowEdge: .top`) and inside its window, in place of the
    /// system's glass popover. It closes on a click anywhere else, Escape, switching apps, or when the
    /// window resizes, closes or scrolls the view away. Content keeps the presenting view's
    /// environment, can take typing, and can close the pop-up with `dismissFluidPopover`.
    /// A note shown on hover passes `takesFocus: false`, so the window keeps its focus while it is open.
    func fluidPopover(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .bottom,
        takesFocus: Bool = true,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        self.modifier(FluidPopoverModifier(
            isPresented: isPresented,
            placeAbove: arrowEdge == .top,
            takesFocus: takesFocus,
            popover: content
        ))
    }
}

extension EnvironmentValues {
    /// Closes the pop-up this view is shown in, at once. Does nothing outside a pop-up.
    @Entry var dismissFluidPopover: () -> Void = {}
}

private struct FluidPopoverModifier<Popover: View>: ViewModifier {
    @Environment(\.self) private var environment
    @Binding var isPresented: Bool
    let placeAbove: Bool
    let takesFocus: Bool
    let popover: () -> Popover

    func body(content: Content) -> some View {
        content.background(
            FluidPopoverAnchor(
                isPresented: self.$isPresented,
                placeAbove: self.placeAbove,
                takesFocus: self.takesFocus,
                content: AnyView(FluidPopoverSurface(content: self.popover)),
                environment: self.environment
            )
        )
    }
}

private struct FluidPopoverSurface<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FluidSettingsLayout.cornerRadius, style: .continuous)
        // The pop-up takes its content's own size; the content never follows the window, so the two
        // cannot keep resizing each other.
        self.content()
            .fixedSize()
            .background(self.theme.look.sheet, in: shape)
            .overlay(shape.strokeBorder(self.theme.look.edge, lineWidth: 1))
            .clipShape(shape)
    }
}

/// Sits behind the presenting view, so it shares its frame: the pop-up opens against it.
private struct FluidPopoverAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    let placeAbove: Bool
    let takesFocus: Bool
    let content: AnyView
    /// The presenting view's environment, which the pop-up's content keeps.
    let environment: EnvironmentValues

    func makeCoordinator() -> FluidPopoverController {
        FluidPopoverController()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_: NSView, context: Context) {
        let controller = context.coordinator
        let isPresented = self.$isPresented
        controller.placeAbove = self.placeAbove
        controller.takesFocus = self.takesFocus
        // Closing from inside (a click elsewhere, Escape) hands the state back on the next turn, so
        // the view update that is running now never writes state.
        controller.onClose = {
            DispatchQueue.main.async { isPresented.wrappedValue = false }
        }
        if self.isPresented {
            controller.show(self.content, environment: self.environment)
        } else {
            controller.close(notify: false)
            controller.isAwaitingDismiss = false
        }
    }

    static func dismantleNSView(_: NSView, coordinator: FluidPopoverController) {
        coordinator.close(notify: false)
    }
}

@MainActor
final class FluidPopoverController {
    weak var anchor: NSView?
    var placeAbove = false
    var takesFocus = true
    var onClose: (() -> Void)?
    /// Closed from inside while the presenter still says it is open; keeps a pending view update
    /// from opening it again before the state catches up.
    var isAwaitingDismiss = false

    private var panel: FluidPopoverPanel?
    private var host: FluidPopoverHostingView?
    private var eventMonitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var isPlacementPending = false

    private static let gap: CGFloat = 6
    /// Space kept between the pop-up and the edge of its window or screen.
    private static let edgeMargin: CGFloat = 8

    func show(_ content: AnyView, environment: EnvironmentValues) {
        guard !self.isAwaitingDismiss else { return }
        // The content takes the presenting view's whole environment, so the close action goes inside it;
        // set on top, the copied environment would replace it.
        var environment = environment
        environment.dismissFluidPopover = { [weak self] in self?.close() }
        let content = AnyView(content.environment(\.self, environment))
        if let host {
            host.rootView = content
            return
        }
        guard let anchor = self.anchor, let parent = anchor.window else { return }

        let host = FluidPopoverHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        host.onSizeChange = { [weak self] in self?.schedulePlacement() }
        let panel = FluidPopoverPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.appearance = parent.effectiveAppearance
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.close() }
        self.host = host
        self.panel = panel

        self.place()
        parent.addChildWindow(panel, ordered: .above)
        if self.takesFocus { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
        panel.invalidateShadow()
        self.startWatching(parent: parent, anchor: anchor)
        guard self.takesFocus else { return }
        // Keyboard focus lands on the first control. A search field keeps it so typing works at
        // once; a button gives it up, so a menu does not open with a focus ring on its first row.
        DispatchQueue.main.async { [weak panel] in
            guard let panel, !(panel.firstResponder is NSText), !(panel.firstResponder is NSTextField) else { return }
            panel.makeFirstResponder(nil)
        }
    }

    /// Content that changes size (a filtered list) moves the pop-up once per turn, never from
    /// inside a layout pass.
    private func schedulePlacement() {
        guard !self.isPlacementPending else { return }
        self.isPlacementPending = true
        DispatchQueue.main.async { [weak self] in
            self?.isPlacementPending = false
            self?.place()
        }
    }

    func close(notify: Bool = true) {
        guard let panel = self.panel else { return }
        self.eventMonitors.forEach(NSEvent.removeMonitor)
        self.eventMonitors = []
        self.observers.forEach(NotificationCenter.default.removeObserver)
        self.observers = []
        let parent = panel.parent
        let wasKey = panel.isKeyWindow
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        self.host = nil
        // The click or key that closed it may still be running inside this panel; freeing the window under
        // its own event can crash, so keep it alive until that event has finished.
        DispatchQueue.main.async { withExtendedLifetime(panel) {} }
        // Hand focus back only to a window that is still on screen: the pop-up also closes while its window
        // closes or minimizes, or when the app goes to the background.
        if wasKey, let parent, parent.isVisible, !parent.isMiniaturized, NSApp.isActive { parent.makeKey() }
        if notify {
            self.isAwaitingDismiss = true
            self.onClose?()
        }
    }

    /// Centered on the view, under it (over it when asked), flipped when that side has no room. It stays
    /// inside the view's window; only a pop-up too big for the window may reach past it, kept on screen.
    private func place() {
        guard let panel = self.panel, let host = self.host, let anchor = self.anchor, let parent = anchor.window else { return }
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? anchorRect.insetBy(dx: -2000, dy: -2000)
        let window = parent.frame.intersection(screen)
        let margin = Self.edgeMargin

        let across = size.width + 2 * margin <= window.width ? window : screen
        let x = min(max(anchorRect.midX - size.width / 2, across.minX + margin), across.maxX - size.width - margin)
        let below = anchorRect.minY - Self.gap - size.height
        let above = anchorRect.maxY + Self.gap
        let sides = self.placeAbove ? [above, below] : [below, above]
        let fits = { (y: CGFloat, area: NSRect) in y >= area.minY + margin && y + size.height <= area.maxY - margin }
        let y = sides.first { fits($0, window) } ?? sides.first { fits($0, screen) } ?? sides[0]

        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func startWatching(parent: NSWindow, anchor: NSView) {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            self?.handleClick(event)
            return event
        }) {
            self.eventMonitors.append(local)
        }
        if let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            // A text field in the pop-up would turn Escape into completion; the pop-up closes instead.
            guard let self, event.keyCode == 53 else { return event }
            if event.window === self.panel {
                self.close()
                return nil
            }
            // A note that never took focus closes too, and the window still gets its Escape.
            if !self.takesFocus { self.close() }
            return event
        }) {
            self.eventMonitors.append(escape)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor in self?.close() }
        }) {
            self.eventMonitors.append(global)
        }

        let center = NotificationCenter.default
        let closeOn: (Notification.Name, AnyObject?) -> Void = { name, object in
            self.observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.close() }
            })
        }
        closeOn(NSApplication.didResignActiveNotification, nil)
        closeOn(NSWindow.willCloseNotification, parent)
        closeOn(NSWindow.didMiniaturizeNotification, parent)
        closeOn(NSWindow.didResizeNotification, parent)
        if let clip = anchor.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            closeOn(NSView.boundsDidChangeNotification, clip)
        }
    }

    private func handleClick(_ event: NSEvent) {
        guard let panel = self.panel else { return }
        if let window = event.window, window === panel || window.parent === panel || window.sheetParent === panel {
            return
        }
        // A click on the view that opened it is left to that view, which toggles it closed.
        if let anchor = self.anchor, event.window === anchor.window,
           anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
        {
            return
        }
        self.close()
    }
}

private final class FluidPopoverHostingView: NSHostingView<AnyView> {
    var onSizeChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        self.onSizeChange?()
    }
}

private final class FluidPopoverPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func cancelOperation(_: Any?) {
        self.onCancel?()
    }
}
