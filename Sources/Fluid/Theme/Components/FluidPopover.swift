import AppKit
import SwiftUI

extension View {
    /// The app's pop-up: a flat card in the sheet color with a hairline edge and no arrow, opening
    /// just below the view (above it for `arrowEdge: .top`), in place of the system's glass popover.
    /// It closes on a click anywhere else, Escape, switching apps, or when the window resizes, closes
    /// or scrolls the view away. Content keeps the presenting view's environment and can take typing.
    func fluidPopover(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .bottom,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        self.modifier(FluidPopoverModifier(isPresented: isPresented, placeAbove: arrowEdge == .top, popover: content))
    }
}

private struct FluidPopoverModifier<Popover: View>: ViewModifier {
    @Environment(\.self) private var environment
    @Binding var isPresented: Bool
    let placeAbove: Bool
    let popover: () -> Popover

    func body(content: Content) -> some View {
        content.background(
            FluidPopoverAnchor(
                isPresented: self.$isPresented,
                placeAbove: self.placeAbove,
                content: AnyView(FluidPopoverSurface(content: self.popover).environment(\.self, self.environment))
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
    let content: AnyView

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
        // Closing from inside (a click elsewhere, Escape) hands the state back on the next turn, so
        // the view update that is running now never writes state.
        controller.onClose = {
            DispatchQueue.main.async { isPresented.wrappedValue = false }
        }
        if self.isPresented {
            controller.show(self.content)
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
    private static let screenMargin: CGFloat = 8

    func show(_ content: AnyView) {
        guard !self.isAwaitingDismiss else { return }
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
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        self.startWatching(parent: parent, anchor: anchor)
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
        if wasKey { parent?.makeKey() }
        if notify {
            self.isAwaitingDismiss = true
            self.onClose?()
        }
    }

    /// Centered under the view (or over it), kept on screen, flipped when there is no room.
    private func place() {
        guard let panel = self.panel, let host = self.host, let anchor = self.anchor, let parent = anchor.window else { return }
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? anchorRect.insetBy(dx: -2000, dy: -2000)

        let x = min(max(anchorRect.midX - size.width / 2, screen.minX + Self.screenMargin), screen.maxX - size.width - Self.screenMargin)
        let below = anchorRect.minY - Self.gap - size.height
        let above = anchorRect.maxY + Self.gap
        let fitsBelow = below >= screen.minY + Self.screenMargin
        let fitsAbove = above + size.height <= screen.maxY - Self.screenMargin
        let y = self.placeAbove ? (fitsAbove || !fitsBelow ? above : below) : (fitsBelow || !fitsAbove ? below : above)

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
            guard let self, event.keyCode == 53, event.window === self.panel else { return event }
            self.close()
            return nil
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
