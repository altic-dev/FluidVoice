import ApplicationServices
import Foundation

/// What a native meeting app's own windows say about the call behind our recording.
nonisolated enum MeetingNativeCallState: Equatable {
    /// Unreadable, unsupported, or not enough of the window could be read.
    case unknown
    case inCall
    /// The app's web content was read in full and no window has call controls.
    case noCallControls
}

/// New Teams draws its windows with an embedded browser. While connected, a call window has a
/// Leave button whose DOM id is `hangup-button` whatever the app's language; the pre-join and
/// post-call screens do not. A window whose web content is readable carries the DOM id `app`, so
/// "no Leave button" only counts once that content was actually seen. A modal web dialog (the
/// share picker, device settings) hides the rest of its window, Leave button included, so a read
/// that meets one proves nothing either.
nonisolated struct MeetingNativeCallEvidence {
    private static let supportedBundleIdentifiers: Set<String> = ["com.microsoft.teams2"]
    private static let webContentIdentifier = "app"
    private static let leaveButtonIdentifier = "hangup-button"
    /// While a screen is shared, Leave becomes a pop-up button (Leave / End meeting).
    private static let leaveButtonRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton"]

    private(set) var sawWebContent = false
    private(set) var sawLeaveButton = false
    private(set) var sawModalDialog = false

    static func supports(bundleIdentifier: String) -> Bool {
        self.supportedBundleIdentifiers.contains(bundleIdentifier)
    }

    mutating func observe(role: String, subrole: String? = nil, domIdentifier: String?) {
        if subrole == "AXApplicationDialog" { self.sawModalDialog = true }
        guard let domIdentifier else { return }
        if domIdentifier == Self.webContentIdentifier { self.sawWebContent = true }
        if domIdentifier == Self.leaveButtonIdentifier, Self.leaveButtonRoles.contains(role) { self.sawLeaveButton = true }
    }

    /// `complete` is false when a read timed out or ran out of budget: absence then proves nothing.
    func state(complete: Bool) -> MeetingNativeCallState {
        if self.sawLeaveButton { return .inCall }
        if self.sawWebContent, complete, !self.sawModalDialog { return .noCallControls }
        return .unknown
    }
}

@MainActor
protocol NativeCallControlsReading: AnyObject {
    func callState(bundleIdentifier: String, processID: Int32) async -> MeetingNativeCallState
}

/// Reads call controls through Accessibility, off the main thread, with a short messaging timeout
/// and a circuit breaker that pauses reading after repeated timeouts. Only DOM ids and roles are read: never labels,
/// titles, chat text or participants.
@MainActor
final class AXNativeCallControlsReader: NativeCallControlsReading {
    private nonisolated static let messagingTimeoutSeconds: Float = 0.3
    private nonisolated static let maxDepth = 40
    /// A Teams chat window is ~700 elements once lists and leaf controls are skipped; a call window ~100.
    private nonisolated static let maxVisitedElements = 2500
    private nonisolated static let readBudget: Duration = .milliseconds(400)
    /// Teams can be slow to answer while it switches views or starts screen sharing. Consecutive
    /// timeouts pause reading for a minute instead of for good, so one busy moment costs no recording.
    private static let circuitBreakerThreshold = 3
    private static let circuitBreakerPause: TimeInterval = 60
    /// Leaf controls hold no call controls below them, and lists and tables hold chat and calendar content.
    private nonisolated static let skippedRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXStaticText", "AXHeading",
        "AXLink", "AXImage", "AXTextArea", "AXTextField", "AXScrollBar", "AXList", "AXTable", "AXOutline",
    ]

    private let queue = DispatchQueue(label: "com.fluidvoice.meeting.autodetect.native-call", qos: .utility)
    private var timeoutCounts: [String: Int] = [:]
    private var pausedUntil: [String: Date] = [:]
    private var lastLoggedOutcome: [Int32: String] = [:]

    func callState(bundleIdentifier: String, processID: Int32) async -> MeetingNativeCallState {
        guard MeetingNativeCallEvidence.supports(bundleIdentifier: bundleIdentifier),
              self.pausedUntil[bundleIdentifier].map({ Date() >= $0 }) ?? true
        else { return .unknown }

        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<ReadOutcome, Never>) in
            self.queue.async {
                continuation.resume(returning: Self.read(processID: processID))
            }
        }

        let state: MeetingNativeCallState
        let detail: String
        switch outcome {
        case let .read(evidence, complete):
            self.timeoutCounts[bundleIdentifier] = 0
            state = evidence.state(complete: complete)
            detail = "web-content=\(evidence.sawWebContent) modal=\(evidence.sawModalDialog) complete=\(complete)"
            if !evidence.sawWebContent {
                // Teams only builds its web accessibility tree once an assistive client asks for it.
                self.queue.async { Self.requestWebAccessibility(processID: processID) }
            }
        case .timedOut:
            let count = (self.timeoutCounts[bundleIdentifier] ?? 0) + 1
            self.timeoutCounts[bundleIdentifier] = count
            if count >= Self.circuitBreakerThreshold {
                self.pausedUntil[bundleIdentifier] = Date().addingTimeInterval(Self.circuitBreakerPause)
                self.timeoutCounts[bundleIdentifier] = 0
            }
            state = .unknown
            detail = "timed-out count=\(count)"
        case let .unreadable(reason):
            state = .unknown
            detail = "unreadable \(reason) trusted=\(AXIsProcessTrusted())"
        }
        let line = "native-call-read state=\(state) \(detail) bundle=\(bundleIdentifier)"
        if self.lastLoggedOutcome[processID] != line {
            self.lastLoggedOutcome[processID] = line
            DebugLogger.shared.log(line, source: "MeetingAutoDetector")
        }
        return state
    }

    private enum ReadOutcome {
        case read(MeetingNativeCallEvidence, complete: Bool)
        case timedOut
        case unreadable(String)
    }

    /// Off-main: plain AX calls bounded by the messaging timeout, an element budget and a deadline.
    private nonisolated static func read(processID: Int32) -> ReadOutcome {
        let appElement = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeoutSeconds)
        var windowsValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue)
        if status == .cannotComplete { return .timedOut }
        guard status == .success, let windows = windowsValue as? [AXUIElement] else {
            return .unreadable("windows status=\(status.rawValue)")
        }

        let deadline = ContinuousClock.now.advanced(by: Self.readBudget)
        var evidence = MeetingNativeCallEvidence()
        var visited = 0
        var pending: [(AXUIElement, Int)] = windows.reversed().map { ($0, 0) }
        while let (element, depth) = pending.popLast() {
            guard visited < Self.maxVisitedElements, ContinuousClock.now < deadline else {
                return .read(evidence, complete: false)
            }
            visited += 1
            var roleValue: CFTypeRef?
            let roleStatus = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
            if roleStatus == .cannotComplete { return .timedOut }
            let role = roleValue as? String ?? ""
            // Web dialogs are groups; reading the subrole of other elements would only cost time.
            let subrole = role == "AXGroup" ? self.stringAttribute(element, attribute: kAXSubroleAttribute as String) : nil
            evidence.observe(role: role, subrole: subrole, domIdentifier: self.stringAttribute(element, attribute: "AXDOMIdentifier"))
            if evidence.sawLeaveButton { return .read(evidence, complete: true) }
            guard depth < Self.maxDepth, !Self.skippedRoles.contains(role) else { continue }
            var childrenValue: CFTypeRef?
            let childrenStatus = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenValue)
            if childrenStatus == .cannotComplete { return .timedOut }
            guard childrenStatus == .success, let children = childrenValue as? [AXUIElement] else { continue }
            pending.append(contentsOf: children.reversed().map { ($0, depth + 1) })
        }
        return .read(evidence, complete: true)
    }

    /// Chromium-based apps build their web accessibility tree when a client sets this attribute.
    /// Teams answers with an error but still builds the tree, so the result is not checked.
    private nonisolated static func requestWebAccessibility(processID: Int32) {
        let appElement = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeoutSeconds)
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private nonisolated static func stringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
