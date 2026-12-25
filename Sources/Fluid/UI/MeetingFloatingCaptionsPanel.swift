import AppKit
import SwiftUI

/// Floating panels remain untitled so main-window navigation ignores them.
/// Caption panels do not take keyboard focus; source confirmation explicitly opts in
/// so Return and Escape work while the meeting app remains active.
final class MeetingFloatingCaptionsPanel: NSPanel {
    var allowsKeyboardFocus = false

    override var canBecomeKey: Bool {
        self.allowsKeyboardFocus
    }
}

/// Swallows first-mouse so clicks and drags work while FluidVoice is inactive — this panel's
/// normal state, since it exists precisely so captions stay visible while another app has focus.
final class MeetingFloatingHostingView: NSHostingView<AnyView> {
    var overlayHitPadding: MeetingOverlayPadding?
    /// A control outside the padded surface that should still take clicks.
    var overlayAccessoryFrame: NSRect?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let padding = self.overlayHitPadding {
            let visible = NSRect(
                x: self.bounds.minX + padding.left,
                y: self.bounds.minY + padding.bottom,
                width: self.bounds.width - padding.left - padding.right,
                height: self.bounds.height - padding.top - padding.bottom
            )
            guard visible.contains(point) || self.overlayAccessoryFrame?.contains(point) == true else { return nil }
        }
        return super.hitTest(point)
    }
}

enum MeetingFloatingPanelFactory {
    @MainActor
    static func make(
        size: NSSize,
        resizable: Bool,
        content: AnyView,
        overlayHitPadding: MeetingOverlayPadding? = nil,
        allowsKeyboardFocus: Bool = false
    ) -> MeetingFloatingCaptionsPanel {
        var styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        if resizable { styleMask.insert(.resizable) }
        let panel = MeetingFloatingCaptionsPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.allowsKeyboardFocus = allowsKeyboardFocus
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Default true would hide the panel the instant the user clicks into Zoom — these panels
        // exist precisely to stay visible while FluidVoice is not the active app.
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        // Must never appear in the user's own screen share.
        panel.sharingType = .none

        let hostingView = MeetingFloatingHostingView(rootView: content)
        hostingView.overlayHitPadding = overlayHitPadding
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        panel.contentView = hostingView
        return panel
    }
}

/// The live overlay (pill or captions) is shown only while audio is actually being captured.
enum MeetingOverlayVisibility {
    static func isVisible(for state: MeetingCoordinatorState) -> Bool {
        switch state {
        case .recording, .recordingDegraded:
            return true
        case .idle, .preparing, .stopping, .processing, .completed, .interrupted, .failed:
            return false
        }
    }
}

@MainActor
final class MeetingFloatingCaptionsController {
    static let shared = MeetingFloatingCaptionsController()

    private enum Phase { case settled, opening, closing }

    private static let defaultSize = NSSize(width: 400, height: 480)
    private static let minimumSize = NSSize(width: 320, height: 240)
    /// Only the size is restored; the window always opens from the pill.
    private static let savedFrameName = "MeetingFloatingCaptions"
    private static let morphDuration: TimeInterval = 0.38

    private var panel: MeetingFloatingCaptionsPanel?
    private var screenParametersObserver: NSObjectProtocol?
    private var expandedSize = MeetingFloatingCaptionsController.defaultSize
    private var opened: (anchor: MeetingOverlayVisibleAnchor, frame: NSRect)?
    private var morphGeneration = 0
    private var phase = Phase.settled

    private init() {}

    /// Opens over the pill's spot, growing out of `sourceFrame` when motion is allowed.
    func show(
        coordinator: MeetingSessionCoordinator,
        anchor: MeetingOverlayVisibleAnchor,
        screenVisible: NSRect,
        from sourceFrame: NSRect?
    ) {
        guard SettingsStore.shared.fluidMeetEnabled else { return }
        guard MeetingOverlayVisibility.isVisible(for: coordinator.state) else { return }
        let panel = self.panelOrCreate(coordinator: coordinator)
        // A state update while open must not undo the user's move or resize.
        let isReopening = self.phase == .closing
        guard !panel.isVisible || isReopening else {
            panel.orderFrontRegardless()
            return
        }

        let target = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: self.expandedSize,
            padding: 0,
            screenVisible: screenVisible
        ).visibleSurfaceFrame
        self.opened = (anchor, target)
        if let sourceFrame { self.setFrame(sourceFrame, of: panel, animated: false) }
        self.setFrame(target, of: panel, animated: sourceFrame != nil || isReopening)
        panel.orderFrontRegardless()
    }

    /// Open, and neither growing nor shrinking.
    var isSettled: Bool {
        self.visibleFrame != nil && self.phase == .settled
    }

    var visibleFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    /// Where the pill belongs if the captions close now; nil while they are not open.
    var collapsedAnchor: MeetingOverlayVisibleAnchor? {
        guard let visibleFrame, let opened else { return nil }
        // Mid-morph the frame is still travelling, so it says nothing about where the user wants it.
        guard self.phase == .settled else { return opened.anchor }
        return MeetingOverlayGeometry.collapsedAnchor(
            original: opened.anchor,
            openedFrame: opened.frame,
            currentFrame: visibleFrame
        )
    }

    /// Shrinks into the pill, then calls `completion`. Hiding or reopening first cancels it.
    func collapse(into pillFrame: NSRect, completion: @escaping @MainActor () -> Void) {
        guard let panel, panel.isVisible else {
            completion()
            return
        }
        self.rememberSizeIfChanged()
        self.setFrame(pillFrame, of: panel, animated: true) { [weak self] in
            self?.hide()
            completion()
        }
    }

    func hide() {
        self.rememberSizeIfChanged()
        self.morphGeneration += 1
        self.phase = .settled
        self.panel?.orderOut(nil)
    }

    func deactivate() {
        self.hide()
        if let observer = self.screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        self.screenParametersObserver = nil
        self.panel = nil
    }

    private func setFrame(
        _ frame: NSRect,
        of panel: NSPanel,
        animated: Bool,
        onClosed: (@MainActor () -> Void)? = nil
    ) {
        self.morphGeneration += 1
        let generation = self.morphGeneration
        let animates = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.phase = onClosed != nil ? .closing : animates ? .opening : .settled
        guard animates else {
            panel.setFrame(frame, display: true)
            onClosed?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.morphDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, generation == self.morphGeneration else { return }
                // Closing ends in `hide()`, which must not mistake the pill's size for a user resize.
                if let onClosed { onClosed() } else { self.phase = .settled }
            }
        }
    }

    private func panelOrCreate(coordinator: MeetingSessionCoordinator) -> MeetingFloatingCaptionsPanel {
        if let panel { return panel }

        let content = AnyView(
            AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
                MeetingFloatingCaptionsContent(coordinator: coordinator)
            }
        )
        let panel = MeetingFloatingPanelFactory.make(size: Self.defaultSize, resizable: true, content: content)
        // The content must follow the frame down to pill size instead of holding the window open.
        (panel.contentView as? MeetingFloatingHostingView)?.sizingOptions = []
        panel.minSize = Self.minimumSize
        if panel.setFrameUsingName(Self.savedFrameName) {
            self.expandedSize = NSSize(
                width: max(panel.frame.width, Self.minimumSize.width),
                height: max(panel.frame.height, Self.minimumSize.height)
            )
        }

        self.panel = panel
        self.installScreenParametersObserverIfNeeded()
        return panel
    }

    private func installScreenParametersObserverIfNeeded() {
        guard self.screenParametersObserver == nil else { return }
        self.screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionIfOffscreen()
            }
        }
    }

    /// Read on close rather than from resize notifications, which AppKit also posts for the morph.
    private func rememberSizeIfChanged() {
        guard let panel, self.isSettled, let opened, panel.frame.size != opened.frame.size
        else { return }
        self.expandedSize = panel.frame.size
        panel.saveFrame(usingName: Self.savedFrameName)
    }

    private func repositionIfOffscreen() {
        guard let panel, let visible = NSScreen.main?.visibleFrame,
              !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) })
        else { return }
        let frame = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayVisibleAnchor(centerX: panel.frame.midX, bottomY: panel.frame.minY),
            visibleSize: self.expandedSize,
            padding: 0,
            screenVisible: visible
        ).visibleSurfaceFrame
        self.setFrame(frame, of: panel, animated: false)
    }
}

/// The expanded live overlay: scrollable, resizable, with a persistent header that says who is
/// recording. The pill's own controls become its bottom bar, and closing shrinks it back to the pill.
struct MeetingFloatingCaptionsContent: View {
    @ObservedObject var coordinator: MeetingSessionCoordinator

    @Environment(\.theme) private var theme

    private static let cornerRadius = MeetingOverlayPresentation.pill.visibleSize.height / 2
    private static let fluidVoiceIcon: NSImage = NSImage(named: "AppIcon") ?? NSApplication.shared.applicationIconImage

    private var rows: [MeetingLiveBubbleComposer.Row] {
        MeetingLiveBubbleComposer.rows(for: self.coordinator.liveTranscript)
    }

    var body: some View {
        let rows = self.rows

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                self.header

                if rows.isEmpty {
                    Text(self.coordinator.isPaused ? "Paused" : "Listening…")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    MeetingLiveBubbleScrollList(rows: rows, hidesPartialFromAccessibility: false)
                    if self.coordinator.isPaused { self.pausedNotice }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
            // Gives up all its space while the window is as small as the pill.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()

            MeetingOverlayControlBar(coordinator: self.coordinator) {
                Button { MeetingRecordingPillController.shared.collapse() } label: {
                    MeetingOverlayLevels(coordinator: self.coordinator)
                        .frame(width: 88)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to the small pill")
                .accessibilityHidden(true)
            }
            .frame(height: MeetingOverlayPresentation.pill.visibleSize.height)
            .background(FluidOverlaySurfaceBase(cornerRadius: 0))
            .meetingOverlayDarkTheme()
        }
        .background(self.theme.palette.contentBackground.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .strokeBorder(self.theme.palette.separator.opacity(0.55), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("FluidMeet live captions")
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: Self.fluidVoiceIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .accessibilityHidden(true)
                Text("FluidMeet")
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.primaryText)
                if let startedAt = self.coordinator.activeSession?.startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(MeetingRecordingCanvas.durationText(context.date.timeIntervalSince(startedAt)))
                            .font(self.theme.typography.codeCaption)
                            .foregroundStyle(self.theme.palette.secondaryText)
                    }
                }
                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
            // Keep window dragging on the flexible header area, separate from its controls.
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()

            Button { MeetingRecordingPillController.shared.collapse() } label: {
                Image(systemName: "chevron.down")
            }
            .fluidAction(size: .icon, quiet: true)
            .help("Back to the small pill")
            .accessibilityLabel("Close captions")
        }
    }

    private var pausedNotice: some View {
        HStack(spacing: 10) {
            FluidHairline()
            Text("Paused. Nothing is transcribed.")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize()
            FluidHairline()
        }
    }
}
