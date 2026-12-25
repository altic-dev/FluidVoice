import AppKit
import Combine
import SwiftUI

/// Small always-on-top overlay shown automatically while a meeting is recording: live audio level and a
/// stop button, visible even when FluidVoice is buried under the meeting app.
@MainActor
final class MeetingRecordingPillController: ObservableObject {
    static let shared = MeetingRecordingPillController()

    @Published private(set) var presentation: MeetingOverlayPresentation = .pill
    @Published private(set) var isPillHovered = false

    // Shared only by cooperating types in this file.

    // swiftlint:disable:next strict_fileprivate
    fileprivate static let overlayPadding = MeetingOverlayPadding.uniform(24)

    private weak var coordinator: MeetingSessionCoordinator?
    private var panel: MeetingFloatingCaptionsPanel?
    private var reducer = MeetingOverlayPresentationReducer()
    private var visibleAnchor: MeetingOverlayVisibleAnchor?
    private var stateSubscription: AnyCancellable?
    private var screenParametersObserver: NSObjectProtocol?
    private var windowMoveObserver: NSObjectProtocol?
    private var pillDragStart: (anchor: MeetingOverlayVisibleAnchor, pointer: NSPoint)?

    private init() {}

    func activate(coordinator: MeetingSessionCoordinator) {
        guard SettingsStore.shared.fluidMeetEnabled else { return }
        guard self.stateSubscription == nil else { return }
        self.coordinator = coordinator
        self.stateSubscription = coordinator.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak coordinator] state in
                guard let self, let coordinator else { return }
                self.handleCoordinatorState(state, coordinator: coordinator)
            }
    }

    /// Stop observing recording state and release the meeting overlay while disabled.
    func deactivate() {
        self.stateSubscription?.cancel()
        self.stateSubscription = nil
        self.hideOverlay()
        for observer in [self.screenParametersObserver, self.windowMoveObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        self.screenParametersObserver = nil
        self.windowMoveObserver = nil
        self.panel = nil
        self.visibleAnchor = nil
        MeetingFloatingCaptionsController.shared.deactivate()
    }

    /// Collapses back to the smallest pill.
    func collapse() {
        guard self.reducer.presentation == .captions else { return }
        self.reducer.apply(.toggleRequested)
        self.setPresentation(self.reducer.presentation ?? .pill)
    }

    /// Grows the pill into the captions box; a no-op when already expanded or not recording.
    func expand() {
        guard self.reducer.presentation == .pill else { return }
        self.reducer.apply(.toggleRequested)
        self.setPresentation(self.reducer.presentation ?? .captions)
    }

    /// Hides the pill for this meeting without affecting the recording.
    func dismissPill() {
        self.reducer.apply(.pillDismissed)
        guard self.reducer.isPillDismissed else { return }
        self.orderOutPill()
        AccessibilityNotification.Announcement("Recording pill hidden. Recording continues.").post()
    }

    func setPillHovered(_ hovered: Bool) {
        guard self.isPillHovered != hovered else { return }
        self.isPillHovered = hovered
        (self.panel?.contentView as? MeetingFloatingHostingView)?.overlayAccessoryFrame = hovered
            ? MeetingOverlayGeometry.pillDismissFrame(padding: Self.overlayPadding)
            : nil
    }

    func beginPillDrag(at pointer: NSPoint) {
        guard let panel, panel.isVisible else { return }
        self.pillDragStart = (self.anchor(from: Self.visibleSurfaceFrame(from: panel.frame)), pointer)
    }

    func updatePillDrag(to pointer: NSPoint) {
        guard let panel, panel.isVisible, let start = self.pillDragStart else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? panel.screen ?? NSScreen.main
        guard let screenVisible = screen?.visibleFrame else { return }
        let layout = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayGeometry.draggedAnchor(
                from: start.anchor,
                pointerStart: start.pointer,
                pointer: pointer
            ),
            visibleSize: MeetingOverlayPresentation.pill.visibleSize,
            padding: Self.overlayPadding,
            screenVisible: screenVisible
        )
        panel.setFrameOrigin(layout.panelFrame.origin)
        self.visibleAnchor = self.anchor(from: layout.visibleSurfaceFrame)
    }

    func endPillDrag() {
        self.pillDragStart = nil
    }

    /// Visible surface of the current overlay, excluding transparent shadow padding.
    var currentOverlayFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return Self.visibleSurfaceFrame(from: panel.frame)
    }

    private func handleCoordinatorState(_ state: MeetingCoordinatorState, coordinator: MeetingSessionCoordinator) {
        guard SettingsStore.shared.fluidMeetEnabled else {
            self.hideOverlay()
            return
        }
        // State deliveries are queued; a stale recording event must not reopen the overlay.
        guard state == coordinator.state else { return }
        switch state {
        case let .recording(sessionID), let .recordingDegraded(sessionID):
            if self.reducer.sessionID != sessionID {
                self.reducer.apply(.preferenceChanged(SettingsStore.shared.meetingOverlayPreference))
                self.reducer.apply(.recordingStarted(sessionID: sessionID))
                self.presentation = self.reducer.presentation ?? .pill
                self.show(coordinator: coordinator, resetFrameToPresentation: true)
            } else {
                self.show(coordinator: coordinator, resetFrameToPresentation: false)
            }
        case .idle, .preparing, .stopping, .processing, .completed, .interrupted, .failed:
            self.hideOverlay()
        }
    }

    /// `.pill` is the small capsule; `.captions` is the separate scrollable, resizable window.
    /// Exactly one of them is on screen while recording.
    private func show(coordinator: MeetingSessionCoordinator, resetFrameToPresentation: Bool) {
        // Resolve the first frame before showing the cached panel. A drag belongs to this
        // meeting only; an old panel frame or saved position must not pick the next screen.
        if resetFrameToPresentation {
            self.visibleAnchor = self.defaultAnchor()
        }
        let panel = self.panelOrCreate(coordinator: coordinator)
        if resetFrameToPresentation {
            self.positionPill()
        }
        switch self.presentation {
        case .pill:
            MeetingFloatingCaptionsController.shared.hide()
            // Degraded/recovered state updates must not bring back a dismissed pill.
            if self.reducer.isPillDismissed {
                self.orderOutPill()
            } else {
                panel.orderFrontRegardless()
            }
        case .captions:
            self.orderOutPill()
            self.showCaptions(from: nil)
        }
    }

    private func hideOverlay() {
        self.reducer.apply(.recordingStopped)
        self.presentation = .pill
        self.orderOutPill()
        MeetingFloatingCaptionsController.shared.hide()
    }

    /// AppKit sends no mouse-exited event to a window ordered out under the pointer.
    private func orderOutPill() {
        self.pillDragStart = nil
        self.setPillHovered(false)
        self.panel?.orderOut(nil)
    }

    private func setPresentation(_ presentation: MeetingOverlayPresentation) {
        guard SettingsStore.shared.fluidMeetEnabled else { return }
        guard self.presentation != presentation, let panel else {
            self.presentation = presentation
            return
        }
        self.presentation = presentation
        switch presentation {
        case .captions:
            let source = self.currentOverlayFrame
            self.orderOutPill()
            self.showCaptions(from: source)
        case .pill:
            let captions = MeetingFloatingCaptionsController.shared
            if let anchor = captions.collapsedAnchor { self.visibleAnchor = anchor }
            guard let pillFrame = self.positionPill() else {
                captions.hide()
                panel.orderFrontRegardless()
                return
            }
            captions.collapse(into: pillFrame) { panel.orderFrontRegardless() }
        }
    }

    private func showCaptions(from sourceFrame: NSRect?) {
        guard let coordinator else { return }
        let anchor = self.resolvedAnchor(for: self.panel)
        MeetingFloatingCaptionsController.shared.show(
            coordinator: coordinator,
            anchor: anchor,
            screenVisible: self.screenVisibleFrame(for: anchor, panel: self.panel),
            from: sourceFrame
        )
    }

    /// Returns the pill's visible surface, or nil when no screen can hold it.
    @discardableResult
    private func positionPill() -> NSRect? {
        guard let panel else { return nil }
        let anchor = self.resolvedAnchor(for: panel)
        let screenVisible = self.screenVisibleFrame(for: anchor, panel: panel)
        guard screenVisible.width > 0, screenVisible.height > 0 else { return nil }
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: MeetingOverlayPresentation.pill.visibleSize,
            padding: Self.overlayPadding,
            screenVisible: screenVisible
        )
        self.visibleAnchor = self.anchor(from: layout.visibleSurfaceFrame)
        panel.setFrame(layout.panelFrame, display: true)
        return layout.visibleSurfaceFrame
    }

    private func panelOrCreate(coordinator: MeetingSessionCoordinator) -> MeetingFloatingCaptionsPanel {
        if let panel { return panel }

        if self.visibleAnchor == nil {
            self.visibleAnchor = self.defaultAnchor()
        }
        let anchor = self.resolvedAnchor(for: nil)
        let screenVisible = self.screenVisibleFrame(for: anchor, panel: nil)
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: MeetingOverlayPresentation.pill.visibleSize,
            padding: Self.overlayPadding,
            screenVisible: screenVisible.width > 0 ? screenVisible : CGRect(x: 0, y: 0, width: 1440, height: 900)
        )

        let content = AnyView(
            AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
                MeetingRecordingPillContent(coordinator: coordinator)
            }
        )
        let panel = MeetingFloatingPanelFactory.make(
            size: layout.panelFrame.size,
            resizable: false,
            content: content,
            overlayHitPadding: Self.overlayPadding
        )

        self.panel = panel
        self.positionPill()
        self.installWindowMoveObserverIfNeeded(for: panel)
        self.installScreenParametersObserverIfNeeded()
        return panel
    }

    private func defaultAnchor() -> MeetingOverlayVisibleAnchor {
        let screen = OverlayScreenResolver.screenForCurrentPointer() ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return MeetingOverlayGeometry.initialPillAnchor(
            screenFrame: screen?.frame ?? visible,
            screenVisible: visible,
            bottomOffset: CGFloat(SettingsStore.shared.overlayBottomOffset)
        )
    }

    private func resolvedAnchor(for panel: NSPanel?) -> MeetingOverlayVisibleAnchor {
        if let visibleAnchor { return visibleAnchor }
        if let panel {
            return self.anchor(from: Self.visibleSurfaceFrame(from: panel.frame))
        }
        return self.defaultAnchor()
    }

    private func screenVisibleFrame(for anchor: MeetingOverlayVisibleAnchor, panel: NSPanel?) -> CGRect {
        let point = NSPoint(x: anchor.centerX, y: anchor.bottomY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) || $0.visibleFrame.contains(point) }) {
            return screen.visibleFrame
        }
        return (OverlayScreenResolver.screenForCurrentPointer() ?? panel?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
    }

    private static func visibleSurfaceFrame(from panelFrame: CGRect) -> CGRect {
        let padding = Self.overlayPadding
        return CGRect(
            x: panelFrame.minX + padding.left,
            y: panelFrame.minY + padding.bottom,
            width: max(0, panelFrame.width - padding.left - padding.right),
            height: max(0, panelFrame.height - padding.top - padding.bottom)
        )
    }

    private func anchor(from visible: CGRect) -> MeetingOverlayVisibleAnchor {
        MeetingOverlayVisibleAnchor(centerX: visible.midX, bottomY: visible.minY)
    }

    private func installWindowMoveObserverIfNeeded(for panel: NSPanel) {
        guard self.windowMoveObserver == nil else { return }
        self.windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel else { return }
                self.visibleAnchor = self.anchor(from: Self.visibleSurfaceFrame(from: panel.frame))
            }
        }
    }

    private func installScreenParametersObserverIfNeeded() {
        guard self.screenParametersObserver == nil else { return }
        self.screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionForDisplayChange()
            }
        }
    }

    private func repositionForDisplayChange() {
        guard let panel, panel.isVisible else { return }
        self.positionPill()
    }
}

struct MeetingRecordingPillContent: View {
    @ObservedObject var coordinator: MeetingSessionCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject private var pill = MeetingRecordingPillController.shared

    var body: some View {
        self.compactPill
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.top, MeetingRecordingPillController.overlayPadding.top)
            .padding(.leading, MeetingRecordingPillController.overlayPadding.left)
            .padding(.bottom, MeetingRecordingPillController.overlayPadding.bottom)
            .padding(.trailing, MeetingRecordingPillController.overlayPadding.right)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(self.coordinator.isPaused ? "Meeting recording paused" : "Meeting recording in progress")
            .accessibilityAction(named: self.coordinator.isPaused ? "Resume Meeting Recording" : "Pause Meeting Recording") {
                self.coordinator.setPaused(!self.coordinator.isPaused)
            }
            .accessibilityAction(named: "Stop Meeting Recording") {
                Task { _ = try? await self.coordinator.stopAndTranscribe() }
            }
    }

    private var compactSurface: some View {
        FluidOverlaySurface(
            cornerRadius: 18,
            border: .staticAngular(angle: .degrees(0), lineWidth: 1.2),
            shadow: .init(opacity: 0.32, radius: 10, y: 4)
        )
    }

    private var compactPill: some View {
        ZStack(alignment: .topLeading) {
            MeetingPillHoverSurface()
                .padding([.top, .leading], -MeetingOverlayGeometry.pillDismissOverhang)
                .accessibilityHidden(true)

            // Clicks and drags land here unless they hit one of the buttons above it.
            MeetingPillInteractionSurface()
                .accessibilityHidden(true)

            MeetingOverlayControlBar(coordinator: self.coordinator) {
                MeetingOverlayLevels(coordinator: self.coordinator)
                    .allowsHitTesting(false)
            }

            self.dismissButton
                .offset(x: -MeetingOverlayGeometry.pillDismissOverhang, y: -MeetingOverlayGeometry.pillDismissOverhang)
                .opacity(self.pill.isPillHovered ? 1 : 0)
                .allowsHitTesting(self.pill.isPillHovered)
        }
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.14), value: self.pill.isPillHovered)
        .frame(
            width: MeetingOverlayPresentation.pill.visibleSize.width,
            height: MeetingOverlayPresentation.pill.visibleSize.height
        )
        .background(self.compactSurface)
        .meetingOverlayDarkTheme()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Show live captions")
        .accessibilityAction { self.pill.expand() }
        .accessibilityAction(named: "Show Captions") {
            self.pill.expand()
        }
        .accessibilityAction(named: "Hide Recording Pill") {
            self.pill.dismissPill()
        }
    }

    private var dismissButton: some View {
        FluidCloseButton(title: "Hide pill. Recording continues.", size: .chipIcon) { self.pill.dismissPill() }
            .frame(width: MeetingOverlayGeometry.pillDismissDiameter, height: MeetingOverlayGeometry.pillDismissDiameter)
            .background(FluidOverlaySurface(
                cornerRadius: MeetingOverlayGeometry.pillDismissDiameter / 2,
                border: .staticAngular(angle: .degrees(0), lineWidth: 1),
                shadow: nil
            ))
            .contentShape(Circle())
            .accessibilityHidden(true)
    }
}

/// The controls shared by the pill and the captions window. Pause and stop sit at opposite ends so a
/// missed pause cannot end the meeting.
struct MeetingOverlayControlBar<Center: View>: View {
    @ObservedObject var coordinator: MeetingSessionCoordinator
    @ViewBuilder let center: Center

    var body: some View {
        HStack(spacing: 2) {
            MeetingPauseButton(coordinator: self.coordinator)
                .disabled(!self.coordinator.isRecording)
            self.center
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button {
                Task { _ = try? await self.coordinator.stopAndTranscribe() }
            } label: {
                Image(systemName: "stop.fill")
            }
            .fluidAction(.destructive, size: .icon)
            .disabled(!self.coordinator.isRecording)
            .help("Stop recording and transcribe")
            .accessibilityLabel("Stop meeting recording and transcribe")
        }
        .padding(.horizontal, 2)
    }
}

struct MeetingOverlayLevels: View {
    @ObservedObject var coordinator: MeetingSessionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            MeetingRecordingLevelBars(
                level: self.coordinator.isPaused
                    ? 0
                    : MeetingOverlayAudioLevel.current(in: self.coordinator.trackHealth, at: .now),
                isPaused: self.coordinator.isPaused,
                animated: !self.reduceMotion
            )
        }
    }
}

private struct MeetingOverlayDarkTheme: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .appTheme(AppTheme.adaptive(accent: self.theme.palette.accent, colorScheme: .dark))
            .environment(\.colorScheme, .dark)
    }
}

extension View {
    /// The pill and its bar are black in every appearance, so their controls must be too.
    func meetingOverlayDarkTheme() -> some View {
        self.modifier(MeetingOverlayDarkTheme())
    }
}

struct MeetingPauseButton: View {
    @ObservedObject var coordinator: MeetingSessionCoordinator

    var body: some View {
        let isPaused = self.coordinator.isPaused
        let title = isPaused ? "Resume recording" : "Pause recording"
        Button {
            self.coordinator.setPaused(!isPaused)
        } label: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
        }
        .fluidAction(size: .icon)
        .help(isPaused ? title : "Pause recording. Nothing is transcribed until you resume.")
        .accessibilityLabel(title)
    }
}

/// Tracks hover over the pill and its overhanging dismiss button as one area, so moving between them
/// does not hide the button.
private struct MeetingPillHoverSurface: NSViewRepresentable {
    func makeNSView(context _: Context) -> MeetingPillHoverView {
        MeetingPillHoverView()
    }

    func updateNSView(_: MeetingPillHoverView, context _: Context) {}
}

private final class MeetingPillHoverView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        // mouseMoved recovers hover when the pill reappears under a stationary pointer.
        self.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func mouseEntered(with _: NSEvent) {
        MeetingRecordingPillController.shared.setPillHovered(true)
    }

    override func mouseMoved(with _: NSEvent) {
        MeetingRecordingPillController.shared.setPillHovered(true)
    }

    override func mouseExited(with _: NSEvent) {
        MeetingRecordingPillController.shared.setPillHovered(false)
    }
}

private struct MeetingPillInteractionSurface: NSViewRepresentable {
    func makeNSView(context _: Context) -> MeetingPillInteractionView {
        MeetingPillInteractionView()
    }

    func updateNSView(_: MeetingPillInteractionView, context _: Context) {}
}

/// Separates click from drag, which a SwiftUI tap gesture plus window dragging cannot do reliably
/// in a panel that never becomes key. A click opens captions; a drag moves the pill.
private final class MeetingPillInteractionView: NSView {
    private static let dragThreshold: CGFloat = 3

    private var pointerDownLocation: NSPoint?
    private var isDragging = false

    private var controller: MeetingRecordingPillController {
        .shared
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with _: NSEvent) {
        self.pointerDownLocation = NSEvent.mouseLocation
        self.isDragging = false
    }

    /// Screen coordinates stay stable while the window moves beneath the pointer.
    override func mouseDragged(with _: NSEvent) {
        guard let start = self.pointerDownLocation else { return }
        let pointer = NSEvent.mouseLocation
        if !self.isDragging {
            guard hypot(pointer.x - start.x, pointer.y - start.y) >= Self.dragThreshold else { return }
            self.isDragging = true
            self.controller.beginPillDrag(at: start)
        }
        self.controller.updatePillDrag(to: pointer)
    }

    override func mouseUp(with _: NSEvent) {
        defer {
            self.pointerDownLocation = nil
            self.isDragging = false
        }
        guard self.pointerDownLocation != nil else { return }
        if self.isDragging {
            self.controller.endPillDrag()
        } else {
            self.controller.expand()
        }
    }
}

/// Center-weighted bars scaled by the current meeting audio level.
private struct MeetingRecordingLevelBars: View {
    let level: Float
    let isPaused: Bool
    let animated: Bool

    @Environment(\.theme) private var theme

    private static let weights: [CGFloat] = [0.35, 0.55, 0.8, 0.6, 1.0, 0.7, 0.9, 0.5, 0.35]

    var body: some View {
        FluidOverlayLevelBars(
            heights: Self.weights.map { max(3, CGFloat(self.level) * 18 * $0) },
            width: 2.5,
            spacing: 2.5,
            cornerRadius: 1.25,
            color: self.isPaused ? self.theme.palette.tertiaryText : self.theme.palette.accent,
            glowColor: self.theme.palette.accent,
            glowRadius: 0
        )
        .frame(maxHeight: .infinity, alignment: .center)
        .animation(self.animated ? .easeOut(duration: 0.12) : nil, value: self.level)
        .accessibilityHidden(true)
    }
}
