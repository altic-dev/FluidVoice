import AppKit
import ApplicationServices
import Combine
import SwiftUI

private enum MeetingPromptLayout {
    static let panelSize = NSSize(width: 460, height: 76)
    private static let topInset: CGFloat = 12

    static func frame(panelSize: NSSize, visibleFrame: NSRect) -> NSRect {
        NSRect(
            x: visibleFrame.midX - panelSize.width / 2,
            y: visibleFrame.maxY - panelSize.height - self.topInset,
            width: panelSize.width,
            height: panelSize.height
        )
    }
}

/// Floating "Meeting detected" prompt — a NEW controller, deliberately separate from
/// `MeetingRecordingPillController`. The pill's contract (state-driven order-out, fixed
/// size, recording a11y label) fights a prompt mode, so this reuses only the shared panel
/// factory, not the pill's controller.
@MainActor
final class MeetingDetectionPromptController: ObservableObject {
    static let shared = MeetingDetectionPromptController()

    enum SuppressionReason: String, Equatable {
        case dictationOverlay = "dictation-overlay"
        case fullscreenOtherApp = "fullscreen-other-app"
    }

    static var promptIcon: NSImage? {
        NSImage(named: "AppIcon") ?? NSApp.applicationIconImage
    }

    static let panelSize = MeetingPromptLayout.panelSize
    static let autoDismissSeconds: TimeInterval = 20
    static let suppressionRetryInterval: TimeInterval = 0.5

    enum ReminderPresentationDecision: Equatable {
        case present
        case retryAfter(TimeInterval)
        case timeout
    }

    enum IncomingPromptPolicy: Equatable {
        case ignore
        case timeoutIncoming
        case replaceExisting
    }

    enum PrimaryAction: Equatable {
        case startRecording
        case openSetup
    }

    enum PermissionSettingsDestination: Equatable {
        case screenRecording
        case microphone

        var systemSettingsURL: URL? {
            switch self {
            case .screenRecording:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            case .microphone:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            }
        }
    }

    static func primaryAction(for cta: MeetingAutoDetector.PromptCTA) -> PrimaryAction {
        cta == .setup ? .openSetup : .startRecording
    }

    static func permissionDestination(for error: Error) -> PermissionSettingsDestination? {
        if case MeetingCaptureError.screenCapturePermissionDenied = error {
            return .screenRecording
        }
        if case MeetingCaptureError.microphonePermissionDenied = error {
            return .microphone
        }
        if MeetingCaptureSourceCatalog.isScreenCapturePermissionError(error) {
            return .screenRecording
        }
        return nil
    }

    enum CheapSuppressionDecision: Equatable {
        case suppressed(SuppressionReason)
        case presentNow
        case queryFullscreen(pid_t)
    }

    @Published private(set) var request: MeetingAutoDetector.PromptRequest?
    @Published private(set) var appIcon: NSImage?
    @Published private(set) var appDisplayName: String = ""
    @Published private(set) var startErrorMessage: String?
    @Published private(set) var startErrorPermissionDestination: PermissionSettingsDestination?
    @Published private(set) var isStarting = false

    var onStart: ((UUID) async throws -> Void)?
    var onSetup: ((UUID) -> Void)?
    var onDismiss: ((UUID) -> Void)?
    var onTimeout: ((UUID) -> Void)?

    private var panel: MeetingFloatingCaptionsPanel?
    private var autoDismissTask: Task<Void, Never>?
    private var suppressionRetryTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    @Published private(set) var autoDismissLegStartedAt: Date?
    @Published private(set) var remainingAutoDismissSeconds: TimeInterval = 0
    @Published private(set) var isAutoDismissPaused = false
    private var pendingSuppressedRequest: MeetingAutoDetector.PromptRequest?
    private var hasLoggedCurrentSuppression = false

    private init() {}

    func present(_ request: MeetingAutoDetector.PromptRequest) {
        guard SettingsStore.shared.fluidMeetEnabled else { return }
        switch Self.incomingPromptPolicy(
            isStarting: self.isStarting,
            currentEpisodeID: self.request?.episodeID,
            pendingEpisodeID: self.pendingSuppressedRequest?.episodeID,
            incomingEpisodeID: request.episodeID
        ) {
        case .ignore:
            return
        case .timeoutIncoming:
            DebugLogger.shared.log(
                "prompt-suppressed reason=start-in-progress bundle=\(request.bundleIdentifier)",
                source: "MeetingAutoDetector"
            )
            self.onTimeout?(request.episodeID)
            return
        case .replaceExisting:
            break
        }
        self.timeoutReplacedEpisodes(incoming: request.episodeID)
        self.startErrorMessage = nil
        self.startErrorPermissionDestination = nil
        self.isStarting = false

        switch self.cheapSuppressionDecision(for: request) {
        case .suppressed, .queryFullscreen:
            self.beginSuppressedRetry(request)
        case .presentNow:
            self.showVisiblePrompt(request, remainingSeconds: Self.autoDismissSeconds)
        }
    }

    func invalidateEpisode(_ episodeID: UUID) {
        // Never cancel an accepted start that is already in flight awaiting capture setup.
        guard !self.isStarting else { return }
        guard Self.shouldSilentlyInvalidatePrompt(
            episodeID: episodeID,
            visibleEpisodeID: self.request?.episodeID,
            pendingEpisodeID: self.pendingSuppressedRequest?.episodeID
        ) else { return }
        if self.request?.episodeID == episodeID {
            self.hide()
            return
        }
        self.pendingSuppressedRequest = nil
        self.cancelSuppressionRetry()
        self.clearAutoDismiss()
    }

    func startTapped() {
        guard let request, !self.isStarting else { return }
        if let destination = self.startErrorPermissionDestination {
            let episodeID = request.episodeID
            if let url = destination.systemSettingsURL {
                NSWorkspace.shared.open(url)
            }
            self.hide()
            self.onSetup?(episodeID)
            return
        }
        guard Self.primaryAction(for: request.cta) == .startRecording else {
            let episodeID = request.episodeID
            self.hide()
            self.onSetup?(episodeID)
            return
        }
        self.isStarting = true
        self.startErrorMessage = nil
        self.startErrorPermissionDestination = nil
        self.pauseAutoDismiss()
        let episodeID = request.episodeID
        self.startTask?.cancel()
        self.startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let onStart = self.onStart else {
                    self.isStarting = false
                    return
                }
                try await onStart(episodeID)
                guard !Task.isCancelled, self.request?.episodeID == episodeID else { return }
                self.hide()
            } catch {
                guard !Task.isCancelled, self.request?.episodeID == episodeID else { return }
                DebugLogger.shared.log("prompt-start-failed error=\(error)", source: "MeetingAutoDetector")
                self.startErrorMessage = Self.startErrorMessage(from: error, appDisplayName: self.appDisplayName)
                self.startErrorPermissionDestination = Self.permissionDestination(for: error)
                self.isStarting = false
                if !self.isPointerInsidePanel() {
                    self.resumeAutoDismiss()
                }
            }
        }
    }

    func dismissTapped() {
        guard let request, !self.isStarting else { return }
        self.hide()
        self.onDismiss?(request.episodeID)
    }

    /// Turns meeting detection off entirely; FluidMeet settings › Automation turns it back on.
    func dontShowAgainTapped() {
        guard let request, !self.isStarting else { return }
        SettingsStore.shared.meetingAutoDetectEnabled = false
        DebugLogger.shared.log("prompt-dont-show-again", source: "MeetingAutoDetector")
        self.hide()
        // Consumes the episode without counting as a dismissal; the "fewer interruptions"
        // advisor must not suggest turning off what the user just turned off.
        self.onTimeout?(request.episodeID)
    }

    func pauseAutoDismiss() {
        guard self.request != nil, !self.isAutoDismissPaused, let startedAt = self.autoDismissLegStartedAt else { return }
        self.remainingAutoDismissSeconds = Self.remainingAutoDismissSeconds(
            self.remainingAutoDismissSeconds,
            after: Date().timeIntervalSince(startedAt)
        )
        self.autoDismissTask?.cancel()
        self.autoDismissTask = nil
        self.autoDismissLegStartedAt = nil
        self.isAutoDismissPaused = true
    }

    func resumeAutoDismiss() {
        guard let request = self.request, self.isAutoDismissPaused, !self.isStarting else { return }
        self.isAutoDismissPaused = false
        self.scheduleAutoDismiss(for: request.episodeID)
    }

    func cancelForFeatureDisable() {
        self.hide()
    }

    /// A manual source picker replaces a suggestion, but cannot cancel an accepted recording.
    func dismissForSourceSelection() {
        guard !self.isStarting else { return }
        let episodeID = self.request?.episodeID ?? self.pendingSuppressedRequest?.episodeID
        self.hide()
        if let episodeID { self.onTimeout?(episodeID) }
    }

    private func hide() {
        self.startTask?.cancel()
        self.startTask = nil
        self.isStarting = false
        self.startErrorMessage = nil
        self.startErrorPermissionDestination = nil
        self.cancelSuppressionRetry()
        self.pendingSuppressedRequest = nil
        self.hasLoggedCurrentSuppression = false
        self.clearAutoDismiss()
        self.panel?.orderOut(nil)
        self.request = nil
    }

    private func showVisiblePrompt(_ request: MeetingAutoDetector.PromptRequest, remainingSeconds: TimeInterval) {
        self.pendingSuppressedRequest = nil
        self.cancelSuppressionRetry()
        self.request = request
        let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: request.bundleIdentifier)
        self.appIcon = Self.promptIcon
        let appName = resolved.flatMap {
            FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
        } ?? "Meeting"
        self.appDisplayName = request.serviceName.map { "\($0) · in \(appName)" } ?? appName

        let panel = self.panelOrCreate()
        self.placeAtDefaultPosition(panel)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.orderFrontRegardless()
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        DebugLogger.shared.log("prompt-shown bundle=\(request.bundleIdentifier)", source: "MeetingAutoDetector")
        AccessibilityNotification.Announcement(
            "Record this meeting? \(self.appDisplayName). Nothing is recording yet."
        ).post()

        self.clearAutoDismiss()
        self.remainingAutoDismissSeconds = remainingSeconds
        self.isAutoDismissPaused = self.isPointerInsidePanel(panel)
        self.scheduleAutoDismiss(for: request.episodeID)
    }

    private func beginSuppressedRetry(_ request: MeetingAutoDetector.PromptRequest) {
        self.request = nil
        self.panel?.orderOut(nil)
        self.pendingSuppressedRequest = request
        self.hasLoggedCurrentSuppression = false
        self.autoDismissTask?.cancel()
        self.autoDismissTask = nil
        self.autoDismissLegStartedAt = nil
        self.isAutoDismissPaused = false
        self.remainingAutoDismissSeconds = Self.autoDismissSeconds
        self.scheduleSuppressionRetry()
    }

    private func timeoutReplacedEpisodes(incoming: UUID) {
        if let existing = Self.episodeToTimeoutOnReplacement(existing: self.request?.episodeID, incoming: incoming) {
            self.onTimeout?(existing)
            self.request = nil
        }
        if let pending = Self.episodeToTimeoutOnReplacement(existing: self.pendingSuppressedRequest?.episodeID, incoming: incoming) {
            self.onTimeout?(pending)
            self.pendingSuppressedRequest = nil
        }
        self.startTask?.cancel()
        self.startTask = nil
        self.cancelSuppressionRetry()
        self.clearAutoDismiss()
    }

    private func scheduleSuppressionRetry() {
        self.suppressionRetryTask?.cancel()
        self.suppressionRetryTask = nil
        guard let pending = self.pendingSuppressedRequest else { return }
        switch self.cheapSuppressionDecision(for: pending) {
        case let .suppressed(reason):
            self.finishSuppressionEvaluation(pending: pending, reason: reason)
        case .presentNow:
            self.finishSuppressionEvaluation(pending: pending, reason: nil)
        case let .queryFullscreen(pid):
            let episodeID = pending.episodeID
            self.suppressionRetryTask = Task { [weak self] in
                let isFullScreen = await Task.detached(priority: .userInitiated) {
                    MeetingDetectionPromptController.isProcessFullScreen(processIdentifier: pid)
                }.value
                guard !Task.isCancelled, let self else { return }
                guard self.pendingSuppressedRequest?.episodeID == episodeID else { return }
                self.applyFullscreenQueryResult(pending: pending, queriedPid: pid, isFullScreen: isFullScreen)
            }
        }
    }

    private func applyFullscreenQueryResult(
        pending: MeetingAutoDetector.PromptRequest,
        queriedPid: pid_t,
        isFullScreen: Bool
    ) {
        switch self.cheapSuppressionDecision(for: pending) {
        case let .suppressed(reason):
            self.finishSuppressionEvaluation(pending: pending, reason: reason)
        case .presentNow:
            self.finishSuppressionEvaluation(pending: pending, reason: nil)
        case let .queryFullscreen(currentPid):
            guard currentPid == queriedPid else {
                self.scheduleSuppressionRetry()
                return
            }
            let reason = Self.suppressionReason(
                frontmostBundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                isFrontmostFullScreen: isFullScreen,
                isDictationOverlayPresented: false,
                requestBundleIdentifier: pending.bundleIdentifier
            )
            self.finishSuppressionEvaluation(pending: pending, reason: reason)
        }
    }

    private func finishSuppressionEvaluation(
        pending: MeetingAutoDetector.PromptRequest,
        reason: SuppressionReason?
    ) {
        if let reason, !self.hasLoggedCurrentSuppression {
            self.hasLoggedCurrentSuppression = true
            DebugLogger.shared.log(
                "prompt-suppressed reason=\(reason.rawValue) bundle=\(pending.bundleIdentifier)",
                source: "MeetingAutoDetector"
            )
        }
        switch Self.reminderPresentationDecision(
            remainingBudget: self.remainingAutoDismissSeconds,
            isSuppressed: reason != nil
        ) {
        case .timeout:
            self.pendingSuppressedRequest = nil
            self.onTimeout?(pending.episodeID)
        case .present:
            self.showVisiblePrompt(pending, remainingSeconds: self.remainingAutoDismissSeconds)
        case let .retryAfter(delay):
            let delayNanoseconds = UInt64(delay * 1_000_000_000)
            let startedAt = Date()
            let episodeID = pending.episodeID
            self.suppressionRetryTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNanoseconds)
                guard !Task.isCancelled, let self else { return }
                guard self.pendingSuppressedRequest?.episodeID == episodeID else { return }
                self.remainingAutoDismissSeconds = Self.remainingAutoDismissSeconds(
                    self.remainingAutoDismissSeconds,
                    after: Date().timeIntervalSince(startedAt)
                )
                self.scheduleSuppressionRetry()
            }
        }
    }

    private func cancelSuppressionRetry() {
        self.suppressionRetryTask?.cancel()
        self.suppressionRetryTask = nil
    }

    private func cheapSuppressionDecision(for request: MeetingAutoDetector.PromptRequest) -> CheapSuppressionDecision {
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        return Self.cheapSuppressionDecision(
            frontmostBundleIdentifier: frontmostApplication?.bundleIdentifier,
            frontmostProcessIdentifier: frontmostApplication?.processIdentifier,
            isDictationOverlayPresented: NotchContentState.shared.isBottomOverlayPresented,
            requestBundleIdentifier: request.bundleIdentifier
        )
    }

    private func isPointerInsidePanel(_ panel: NSPanel? = nil) -> Bool {
        let target = panel ?? self.panel
        guard let target else { return false }
        return target.frame.contains(NSEvent.mouseLocation)
    }

    private func clearAutoDismiss() {
        self.autoDismissTask?.cancel()
        self.autoDismissTask = nil
        self.autoDismissLegStartedAt = nil
        self.remainingAutoDismissSeconds = 0
        self.isAutoDismissPaused = false
    }

    private func scheduleAutoDismiss(for episodeID: UUID) {
        guard !self.isAutoDismissPaused else { return }
        guard self.remainingAutoDismissSeconds > 0 else {
            self.onTimeout?(episodeID)
            self.hide()
            return
        }
        let delayNanoseconds = UInt64(self.remainingAutoDismissSeconds * 1_000_000_000)
        self.autoDismissLegStartedAt = Date()
        self.autoDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self, self.request?.episodeID == episodeID else { return }
            self.onTimeout?(episodeID)
            self.hide()
        }
    }

    static func remainingAutoDismissSeconds(_ remaining: TimeInterval, after elapsed: TimeInterval) -> TimeInterval {
        max(0, remaining - max(0, elapsed))
    }

    static func autoDismissProgress(remaining: TimeInterval, startedAt: Date?, now: Date) -> Double {
        let elapsed = startedAt.map { now.timeIntervalSince($0) } ?? 0
        let left = self.remainingAutoDismissSeconds(remaining, after: elapsed)
        return min(1, max(0, 1 - left / self.autoDismissSeconds))
    }

    static func reminderPresentationDecision(
        remainingBudget: TimeInterval,
        isSuppressed: Bool,
        retryInterval: TimeInterval = MeetingDetectionPromptController.suppressionRetryInterval
    ) -> ReminderPresentationDecision {
        if remainingBudget <= 0 { return .timeout }
        if !isSuppressed { return .present }
        return .retryAfter(min(retryInterval, remainingBudget))
    }

    static func episodeToTimeoutOnReplacement(existing: UUID?, incoming: UUID) -> UUID? {
        guard let existing, existing != incoming else { return nil }
        return existing
    }

    static func incomingPromptPolicy(
        isStarting: Bool,
        currentEpisodeID: UUID?,
        pendingEpisodeID: UUID?,
        incomingEpisodeID: UUID
    ) -> IncomingPromptPolicy {
        if incomingEpisodeID == currentEpisodeID || incomingEpisodeID == pendingEpisodeID {
            return .ignore
        }
        if isStarting {
            return .timeoutIncoming
        }
        return .replaceExisting
    }

    static func shouldSilentlyInvalidatePrompt(
        episodeID: UUID,
        visibleEpisodeID: UUID?,
        pendingEpisodeID: UUID?
    ) -> Bool {
        episodeID == visibleEpisodeID || episodeID == pendingEpisodeID
    }

    static func cheapSuppressionDecision(
        frontmostBundleIdentifier: String?,
        frontmostProcessIdentifier: pid_t?,
        isDictationOverlayPresented: Bool,
        requestBundleIdentifier: String
    ) -> CheapSuppressionDecision {
        if isDictationOverlayPresented { return .suppressed(.dictationOverlay) }
        if frontmostBundleIdentifier == requestBundleIdentifier { return .presentNow }
        guard let frontmostProcessIdentifier else { return .presentNow }
        return .queryFullscreen(frontmostProcessIdentifier)
    }

    static func startErrorMessage(from error: Error, appDisplayName: String) -> String {
        if case MeetingCaptureError.applicationUnavailable = error {
            return "\(appDisplayName) is no longer available to record."
        }
        if MeetingCaptureSourceCatalog.isScreenCapturePermissionError(error) {
            return "Screen Recording permission is required to record this meeting."
        }
        return (error as? LocalizedError)?.errorDescription ?? "Can't start recording right now."
    }

    static func suppressionReason(
        frontmostBundleIdentifier: String?,
        isFrontmostFullScreen: Bool,
        isDictationOverlayPresented: Bool,
        requestBundleIdentifier: String
    ) -> SuppressionReason? {
        if isDictationOverlayPresented { return .dictationOverlay }
        if isFrontmostFullScreen, frontmostBundleIdentifier != requestBundleIdentifier {
            return .fullscreenOtherApp
        }
        return nil
    }

    nonisolated static func isProcessFullScreen(processIdentifier: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(processIdentifier)
        _ = AXUIElementSetMessagingTimeout(appElement, 0.3)
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowValue) == .success,
              let window = windowValue
        else { return false }
        // swiftlint:disable:next force_cast
        let windowElement = window as! AXUIElement
        var fullScreenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(windowElement, "AXFullScreen" as CFString, &fullScreenValue) == .success else { return false }
        return (fullScreenValue as? Bool) ?? false
    }

    private func panelOrCreate() -> MeetingFloatingCaptionsPanel {
        if let panel { return panel }
        let content = AnyView(
            AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
                MeetingDetectionPromptContent(controller: self)
            }
        )
        let panel = MeetingFloatingPanelFactory.make(size: Self.panelSize, resizable: false, content: content)
        // Fixed-position banner: keep window dragging off so clicks on Record are never swallowed
        // as background drag gestures while another app holds focus.
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        self.placeAtDefaultPosition(panel)
        self.panel = panel
        return panel
    }

    private func placeAtDefaultPosition(_ panel: NSPanel) {
        let screen = OverlayScreenResolver.screenForCurrentPointer() ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        panel.setFrame(Self.defaultFrame(panelSize: Self.panelSize, visibleFrame: visible), display: false)
    }

    static func defaultFrame(panelSize: NSSize, visibleFrame: NSRect) -> NSRect {
        MeetingPromptLayout.frame(panelSize: panelSize, visibleFrame: visibleFrame)
    }
}

private struct MeetingPromptProgress: View {
    @Environment(\.theme) private var theme
    let value: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(self.theme.palette.separator.opacity(0.35))
                Capsule().fill(self.theme.palette.accent)
                    .frame(width: geometry.size.width * min(1, max(0, self.value)))
            }
        }
        .frame(height: 2)
    }
}

private struct MeetingDetectionPromptContent: View {
    @ObservedObject var controller: MeetingDetectionPromptController

    @ObservedObject private var settings = SettingsStore.shared
    @State private var match: (request: InviteRequest, invite: MeetingInviteSummary)?
    @State private var calendarRevision = 0

    private struct InviteRequest: Equatable {
        let episodeID: UUID
        let excluded: Set<String>
        let revision: Int
    }

    private var inviteRequest: InviteRequest? {
        guard self.settings.fluidMeetEnabled, self.settings.meetingCalendarEnabled,
              let request = self.controller.request, request.cta == .record, request.calendarCall != nil else { return nil }
        return InviteRequest(episodeID: request.episodeID, excluded: self.settings.meetingCalendarDisabledIDs, revision: self.calendarRevision)
    }

    private var invite: MeetingInviteSummary? {
        guard let match, match.request == self.inviteRequest else { return nil }
        return match.invite
    }

    private func loadInvite() async {
        guard let key = self.inviteRequest, let request = self.controller.request else {
            self.match = nil
            return
        }
        let now = Date()
        let invite = await Task.detached(priority: .utility) {
            let provider = EventKitMeetingCalendarProvider()
            let events = provider.events(from: now, to: now.addingTimeInterval(MeetingCalendarEventMatcher.earlyStart), excludingCalendarIDs: key.excluded, forPrompt: true)
            return request.matchingInvite(in: events, at: now)
        }.value
        guard !Task.isCancelled, self.inviteRequest == key else { return }
        self.match = invite.map { (key, $0) }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func dismissProgress(at now: Date) -> some View {
        let progress = MeetingDetectionPromptController.autoDismissProgress(
            remaining: self.controller.remainingAutoDismissSeconds,
            startedAt: self.controller.autoDismissLegStartedAt,
            now: now
        )
        return MeetingPromptProgress(value: progress)
            .animation(self.reduceMotion || self.controller.isAutoDismissPaused ? nil : .linear(duration: 1), value: progress)
            .accessibilityHidden(true)
    }

    var body: some View {
        MeetingDetectionPromptFace(
            appIcon: self.controller.appIcon,
            title: self.invite?.title ?? "Record this meeting?",
            appName: self.invite.map { "\($0.start.formatted(date: .omitted, time: .shortened)) · \(self.controller.appDisplayName)" } ?? self.controller.appDisplayName,
            cta: self.controller.request?.cta ?? .record,
            primaryTitleOverride: self.controller.startErrorPermissionDestination != nil ? "Open Settings" : nil,
            isStarting: self.controller.isStarting,
            error: self.controller.startErrorMessage,
            onDismiss: self.controller.dismissTapped,
            onStart: self.controller.startTapped,
            onOptOut: self.controller.dontShowAgainTapped
        ) {
            if self.controller.request != nil, self.controller.remainingAutoDismissSeconds > 0 {
                Group {
                    if self.controller.isAutoDismissPaused {
                        self.dismissProgress(at: Date())
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            self.dismissProgress(at: timeline.date)
                        }
                    }
                }
            }
        }
        .onHover { hovering in
            if hovering { self.controller.pauseAutoDismiss() } else { self.controller.resumeAutoDismiss() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([self.invite?.title ?? "Record this meeting?", self.invite?.start.formatted(date: .omitted, time: .shortened), self.controller.appDisplayName].compactMap { $0 }.joined(separator: ". "))
        .task(id: self.inviteRequest) { await self.loadInvite() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if self.inviteRequest != nil { self.calendarRevision &+= 1 }
        }
    }
}

/// The live panel and the calendar chooser use the same face at its native size.
private struct MeetingDetectionPromptFace<Progress: View>: View {
    @Environment(\.theme) private var theme
    let appIcon: NSImage?
    let title: String
    let appName: String
    let cta: MeetingAutoDetector.PromptCTA
    var primaryTitleOverride: String? = nil
    let isStarting: Bool
    let error: String?
    let onDismiss: () -> Void
    let onStart: () -> Void
    let onOptOut: () -> Void
    @ViewBuilder let progress: () -> Progress

    var body: some View {
        HStack(spacing: 10) {
            Button { self.onDismiss() } label: {
                Image(systemName: "xmark")
            }
            .fluidGlassAction(circular: true, quiet: true)
            .disabled(self.isStarting)
            .help("Dismiss")
            if let icon = self.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: "person.2.wave.2.fill")
                    .foregroundStyle(self.theme.palette.accent)
                    .frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(self.title)
                    .help(self.title)
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.theme.palette.primaryText)
                    .lineLimit(1)
                if let error = self.error {
                    Text(error).foregroundStyle(self.theme.palette.warning).help(error)
                } else {
                    Text(self.isStarting ? "Starting…" : self.appName)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
            }
            .font(self.theme.typography.caption)
            .lineLimit(1)
            Spacer(minLength: 0)
            FluidSplitAction(title: self.primaryTitleOverride ?? (self.cta == .setup ? "Set up" : "Record")) {
                self.onStart()
            } options: {
                Button("Don’t show again") { self.onOptOut() }
            }
            .disabled(self.isStarting)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(width: MeetingDetectionPromptController.panelSize.width, height: MeetingDetectionPromptController.panelSize.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(self.theme.palette.contentBackground.opacity(0.98)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(self.theme.palette.separator.opacity(0.55), lineWidth: 1))
        .overlay(alignment: .top) {
            self.progress()
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 6)
    }
}

struct MeetingDetectionPromptExample: View {
    private var startTime: String {
        let calendar = Calendar.current
        let time = calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 14)) ?? .now
        return time.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        MeetingDetectionPromptFace(
            appIcon: MeetingDetectionPromptController.promptIcon,
            title: "Design review",
            appName: "\(self.startTime) · Google Meet",
            cta: .record,
            isStarting: false,
            error: nil,
            onDismiss: {},
            onStart: {},
            onOptOut: {}
        ) {
            MeetingPromptProgress(value: 0.35)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example meeting prompt. Design review at \(self.startTime). Google Meet.")
        .accessibilityAddTraits(.isImage)
    }
}

/// A short, session-bound chance to keep recording after the call appears to end.
@MainActor
final class MeetingStillRecordingNudgeController: ObservableObject {
    static let shared = MeetingStillRecordingNudgeController()

    static let panelSize = MeetingPromptLayout.panelSize

    @Published private(set) var isPresented = false
    @Published private(set) var secondsRemaining = Int(MeetingEndCountdown.duration)
    var onStop: ((MeetingSessionID) -> Void)?
    /// The user closed the question without stopping.
    var onDismiss: ((MeetingSessionID) -> Void)?
    var shouldContinueCountdown: ((MeetingSessionID) -> Bool)?

    private var panel: MeetingFloatingCaptionsPanel?
    private var countdown = MeetingEndCountdown()
    private var countdownTask: Task<Void, Never>?
    private let now: () -> TimeInterval

    var presentationID: UUID? {
        self.countdown.ticket?.generation
    }

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func present(sessionID: MeetingSessionID) {
        guard SettingsStore.shared.fluidMeetEnabled, self.shouldContinueCountdown?(sessionID) == true else { return }
        guard self.countdown.ticket?.sessionID != sessionID || !self.isPresented else { return }
        self.hide()
        let ticket = self.countdown.begin(sessionID: sessionID, now: self.now())
        self.secondsRemaining = Int(MeetingEndCountdown.duration)
        self.isPresented = true
        let panel = self.panelOrCreate()
        if let screen = OverlayScreenResolver.screenForCurrentPointer() ?? NSScreen.main {
            panel.setFrame(MeetingPromptLayout.frame(panelSize: Self.panelSize, visibleFrame: screen.visibleFrame), display: false)
        }
        panel.orderFrontRegardless()
        self.countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.advanceCountdown(ticket) else { return }
            }
        }
        DebugLogger.shared.log("end-of-meeting-prompt-shown", source: "MeetingAutoDetector")
    }

    /// Uses the current coordinator snapshot, including rapid stop/start transitions.
    func synchronizeRecording(sessionID: MeetingSessionID?) {
        guard self.countdown.ticket?.sessionID != sessionID else { return }
        self.hide()
    }

    @discardableResult
    private func advanceCountdown(_ ticket: MeetingEndCountdown.Ticket, stopNow: Bool = false) -> Bool {
        let eligible = SettingsStore.shared.fluidMeetEnabled && self.shouldContinueCountdown?(ticket.sessionID) == true
        switch self.countdown.advance(ticket, now: self.now(), isEligible: eligible, stopNow: stopNow) {
        case let .waiting(seconds):
            if self.secondsRemaining != seconds { self.secondsRemaining = seconds }
            return true
        case let .stop(sessionID):
            self.hide()
            self.onStop?(sessionID)
        case .cancelled:
            self.hide()
        case .stale:
            break
        }
        return false
    }

    func stopNow(presentationID: UUID? = nil) {
        guard let ticket = self.countdown.ticket, ticket.generation == presentationID else { return }
        self.advanceCountdown(ticket, stopNow: true)
    }

    func hide() {
        self.countdownTask?.cancel()
        self.countdownTask = nil
        self.countdown.cancel()
        if self.isPresented {
            DebugLogger.shared.log("end-of-meeting-prompt-hidden", source: "MeetingAutoDetector")
        }
        self.isPresented = false
        self.panel?.orderOut(nil)
    }

    func dismiss(presentationID: UUID? = nil) {
        guard let ticket = self.countdown.ticket, ticket.generation == presentationID else { return }
        self.hide()
        self.onDismiss?(ticket.sessionID)
    }

    private func panelOrCreate() -> MeetingFloatingCaptionsPanel {
        if let panel { return panel }
        let content = AnyView(
            AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
                MeetingStillRecordingNudgeContent(controller: self)
            }
        )
        let panel = MeetingFloatingPanelFactory.make(size: Self.panelSize, resizable: false, content: content, allowsKeyboardFocus: true)
        self.panel = panel
        return panel
    }
}

/// Backs the "Turn off automatic detection?" affordance after 3 explicit dismissals in 14 days.
/// Session-scoped: the settings sheet reads and clears it; it does not persist across launches.
@MainActor
final class MeetingAutoDetectDismissalAdvisor: ObservableObject {
    static let shared = MeetingAutoDetectDismissalAdvisor()

    @Published var shouldSuggest = false

    private init() {}
}

private struct MeetingStillRecordingNudgeContent: View {
    @ObservedObject var controller: MeetingStillRecordingNudgeController

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let presentationID = self.controller.presentationID
        HStack(spacing: 10) {
            Button { self.controller.dismiss(presentationID: presentationID) } label: { Image(systemName: "xmark") }
                .fluidGlassAction(circular: true, quiet: true)
                .help("Keep recording")
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(self.theme.palette.warning)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Meeting ended")
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.theme.palette.primaryText)
                Text("Stopping in \(self.controller.secondsRemaining)s")
                    .font(self.theme.typography.caption)
                    .fluidMonospacedDigit()
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            FluidGlassControlGroup {
                HStack(spacing: 4) {
                    Button("Stop now") { self.controller.stopNow(presentationID: presentationID) }
                        .fluidGlassAction(quiet: true)
                        .help("Stop recording and transcribe this meeting")
                        .accessibilityIdentifier("meeting-end-stop-now")
                    Button("Keep recording") { self.controller.dismiss(presentationID: presentationID) }
                        .buttonStyle(FluidOutlinedButtonStyle(height: 34))
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("meeting-end-keep-recording")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(width: MeetingStillRecordingNudgeController.panelSize.width, height: MeetingStillRecordingNudgeController.panelSize.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(self.theme.palette.contentBackground.opacity(self.reduceTransparency ? 1 : 0.98)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(self.theme.palette.separator.opacity(0.55), lineWidth: 1))
        .overlay(alignment: .top) {
            MeetingPromptProgress(value: 1 - Double(self.controller.secondsRemaining) / MeetingEndCountdown.duration)
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Meeting ended. Stopping and transcribing in \(self.controller.secondsRemaining) seconds.")
    }
}
