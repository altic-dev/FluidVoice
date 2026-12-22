import AppKit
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
/// Leave button whose DOM id is `hangup-button`, a DOM id rather than a translated label; the
/// pre-join and post-call screens do not. A window whose web content is readable carries the DOM
/// id `app`, so "no Leave button" only counts once that content was actually seen. A web dialog
/// (the share picker, device settings) can hide the rest of its window, Leave button included, so
/// a read that meets one proves nothing either.
nonisolated struct MeetingNativeCallEvidence: Equatable {
    private static let supportedBundleIdentifiers: Set<String> = ["com.microsoft.teams2"]
    private static let webContentIdentifier = "app"
    private static let leaveButtonIdentifier = "hangup-button"
    /// While a screen is shared, Leave becomes a pop-up button (Leave / End meeting).
    private static let leaveButtonRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton"]

    private(set) var sawWebContent = false
    private(set) var sawLeaveButton = false
    private(set) var sawDialog = false

    static func supports(bundleIdentifier: String) -> Bool {
        self.supportedBundleIdentifiers.contains(bundleIdentifier)
    }

    mutating func observe(role: String, subrole: String? = nil, domIdentifier: String?) {
        if subrole == "AXApplicationDialog" { self.sawDialog = true }
        guard let domIdentifier else { return }
        if domIdentifier == Self.webContentIdentifier { self.sawWebContent = true }
        if domIdentifier == Self.leaveButtonIdentifier, Self.leaveButtonRoles.contains(role) { self.sawLeaveButton = true }
    }

    mutating func include(_ other: MeetingNativeCallEvidence) {
        self.sawWebContent = self.sawWebContent || other.sawWebContent
        self.sawLeaveButton = self.sawLeaveButton || other.sawLeaveButton
        self.sawDialog = self.sawDialog || other.sawDialog
    }

    /// `complete` is false when a read timed out, ran out of budget, or could not read part of
    /// the tree: absence then proves nothing.
    func state(complete: Bool) -> MeetingNativeCallState {
        if self.sawLeaveButton { return .inCall }
        if self.sawWebContent, complete, !self.sawDialog { return .noCallControls }
        return .unknown
    }
}

/// One attribute read from an accessibility tree.
nonisolated enum MeetingAXRead<Value> {
    case value(Value)
    /// The element has no such attribute, or no value for it.
    case absent
    /// The app did not answer within the messaging timeout.
    case timedOut
    /// The element no longer exists (a window closing, a view redrawn).
    case gone
    /// Any other error.
    case failed
}

/// The attribute reads a walk needs, so the walk can be tested on a fake tree.
nonisolated protocol MeetingNativeCallTree {
    associatedtype Element
    func role(of element: Element) -> MeetingAXRead<String>
    func subrole(of element: Element) -> MeetingAXRead<String>
    func domIdentifier(of element: Element) -> MeetingAXRead<String>
    func children(of element: Element) -> MeetingAXRead<[Element]>
}

/// The result of walking one or more windows.
nonisolated struct MeetingNativeCallWalk: Equatable {
    var evidence = MeetingNativeCallEvidence()
    /// False when part of the tree was skipped or could not be read.
    var complete = true
    var timedOut = false
    /// The window whose tree holds the Leave button.
    var callWindowIndex: Int?
    /// Windows that no longer existed when the walk reached them.
    var closedWindowIndices: Set<Int> = []

    static let maxDepth = 40
    /// A Teams chat window is ~700 elements once lists and leaf controls are skipped; a call window ~100.
    static let maxVisitedElements = 2500
    /// Leaf controls hold no call controls below them, and lists and tables hold chat and calendar content.
    static let skippedRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXStaticText", "AXHeading",
        "AXLink", "AXImage", "AXTextArea", "AXTextField", "AXScrollBar", "AXList", "AXTable", "AXOutline",
    ]

    /// Walks the windows depth first until the Leave button turns up. Reads only roles, the
    /// subrole of groups, and DOM ids.
    static func walk<Tree: MeetingNativeCallTree>(
        windows: [Tree.Element],
        in tree: Tree,
        isPastDeadline: () -> Bool
    ) -> MeetingNativeCallWalk {
        var walk = MeetingNativeCallWalk()
        var visited = 0
        var pending: [(element: Tree.Element, depth: Int, window: Int)] = windows.enumerated().reversed().map { ($0.element, 0, $0.offset) }
        while let (element, depth, window) = pending.popLast() {
            guard visited < self.maxVisitedElements, !isPastDeadline() else {
                walk.complete = false
                return walk
            }
            visited += 1
            let role: String
            switch tree.role(of: element) {
            case let .value(value): role = value
            case .absent: role = ""
            case .timedOut:
                walk.timedOut = true
                return walk
            case .gone where depth == 0:
                walk.closedWindowIndices.insert(window)
                continue
            case .gone, .failed:
                walk.complete = false
                continue
            }
            // Web dialogs are groups; reading the subrole of other elements would only cost time.
            var subrole: String?
            if role == "AXGroup" {
                switch tree.subrole(of: element) {
                case let .value(value): subrole = value
                case .absent: break
                case .timedOut:
                    walk.timedOut = true
                    return walk
                case .gone, .failed: walk.complete = false
                }
            }
            var domIdentifier: String?
            switch tree.domIdentifier(of: element) {
            case let .value(value): domIdentifier = value
            case .absent: break
            case .timedOut:
                walk.timedOut = true
                return walk
            case .gone, .failed: walk.complete = false
            }
            walk.evidence.observe(role: role, subrole: subrole, domIdentifier: domIdentifier)
            if walk.evidence.sawLeaveButton {
                walk.callWindowIndex = window
                return walk
            }
            guard !self.skippedRoles.contains(role) else { continue }
            switch tree.children(of: element) {
            case let .value(children):
                guard !children.isEmpty else { continue }
                guard depth < self.maxDepth else {
                    walk.complete = false
                    continue
                }
                pending.append(contentsOf: children.reversed().map { ($0, depth + 1, window) })
            case .absent: continue
            case .timedOut:
                walk.timedOut = true
                return walk
            case .gone, .failed: walk.complete = false
            }
        }
        return walk
    }
}

@MainActor
protocol NativeCallControlsReading: AnyObject {
    func callState(bundleIdentifier: String, processID: Int32) async -> MeetingNativeCallState
    /// The recording behind this process is no longer watched: forget it and undo what reading it changed.
    func watchEnded(processID: Int32)
}

/// Reads call controls through Accessibility, off the main thread, with a short messaging timeout
/// on every element and a circuit breaker that pauses reading after repeated timeouts. Only DOM
/// ids and roles are read: never labels, titles, chat text or participants.
///
/// The window that showed the Leave button is remembered and read first. The app's window list
/// only covers the current Space, so a call window in full screen or on another desktop would
/// otherwise look like a call without controls.
@MainActor
final class AXNativeCallControlsReader: NativeCallControlsReading {
    private nonisolated static let readBudget: Duration = .milliseconds(400)
    /// Teams can be slow to answer while it switches views or starts screen sharing. Unlike the
    /// browser tab reader, consecutive timeouts only pause reading for a minute, so a busy moment
    /// does not turn off the check for the rest of the call. Paused reads are unknown and end nothing.
    private nonisolated static let circuitBreakerThreshold = 3
    private nonisolated static let circuitBreakerPause: TimeInterval = 60

    /// Serial. Runs every read and every change to the web accessibility setting, in order.
    /// `callState` reads the watch generation and queues its read without suspending in between,
    /// so a read always runs before the cleanup of the watch it belonged to.
    private let queue: DispatchQueue
    private let readCallControls: @Sendable (Int32, AXElementBox?) -> NativeCallReadOutcome
    private let enhancedUserInterface: @Sendable (Int32) -> Bool?
    private let setEnhancedUserInterface: @Sendable (Bool, Int32) -> Void
    private let isVoiceOverEnabled: () -> Bool
    private var timeoutCounts: [String: Int] = [:]
    private var pausedUntil: [String: Date] = [:]
    private var lastLoggedOutcome: [Int32: String] = [:]
    private var callWindows: [Int32: AXElementBox] = [:]
    /// Processes whose web accessibility tree this reader turned on. Only a change this reader made is
    /// undone, and only on `queue`.
    private let ownedWebAccessibility = ProcessSet()
    /// Processes whose setting the last read found off, and not this reader's: only a second read
    /// in a row that finds it off takes it over. Any other read in between (setting on, no answer,
    /// web content, timed out or unreadable) starts the count again. Window managers turn it off for a moment while they
    /// move a window, and an assistive app that had it on must not lose it to that moment. On `queue`.
    private let webAccessibilityOffOnce = ProcessSet()
    /// Bumped when a watch ends, so a read still in flight cannot bring back what was cleaned up.
    private var watchGenerations: [Int32: Int] = [:]

    /// `queue` must be serial: the order of reads and cleanups depends on it.
    init(
        queue: DispatchQueue = DispatchQueue(label: "com.fluidvoice.meeting.autodetect.native-call", qos: .utility),
        readCallControls: @escaping @Sendable (Int32, AXElementBox?) -> NativeCallReadOutcome = { processID, callWindow in
            AXNativeCallControlsReader.read(processID: processID, callWindow: callWindow)
        },
        enhancedUserInterface: @escaping @Sendable (Int32) -> Bool? = { processID in
            AXNativeCallControlsReader.enhancedUserInterface(processID: processID)
        },
        setEnhancedUserInterface: @escaping @Sendable (Bool, Int32) -> Void = { enabled, processID in
            AXNativeCallControlsReader.setEnhancedUserInterface(enabled, processID: processID)
        },
        isVoiceOverEnabled: @escaping () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    ) {
        self.queue = queue
        self.readCallControls = readCallControls
        self.enhancedUserInterface = enhancedUserInterface
        self.setEnhancedUserInterface = setEnhancedUserInterface
        self.isVoiceOverEnabled = isVoiceOverEnabled
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        }
    }

    func callState(bundleIdentifier: String, processID: Int32) async -> MeetingNativeCallState {
        guard MeetingNativeCallEvidence.supports(bundleIdentifier: bundleIdentifier),
              self.pausedUntil[bundleIdentifier].map({ Date() >= $0 }) ?? true
        else { return .unknown }

        let callWindow = self.callWindows[processID]
        let generation = self.watchGenerations[processID, default: 0]
        let (read, enhancedUserInterface, setEnhancedUserInterface) = (self.readCallControls, self.enhancedUserInterface, self.setEnhancedUserInterface)
        let (owned, offOnce) = (self.ownedWebAccessibility, self.webAccessibilityOffOnce)
        let (outcome, webAccessibility) = await withCheckedContinuation { (continuation: CheckedContinuation<(NativeCallReadOutcome, String?), Never>) in
            self.queue.async {
                let outcome = read(processID, callWindow)
                var webAccessibility: String?
                if case let .read(walk, _) = outcome, !walk.evidence.sawWebContent {
                    // Teams only builds its web accessibility tree once an assistive client asks for
                    // it. Another one may have asked already; then the setting is theirs to keep.
                    // Asked again on every read without web content, so a request that did not take,
                    // or a setting another app turned off, is put right. No answer changes nothing.
                    let setting = enhancedUserInterface(processID)
                    let offTwice = offOnce.remove(processID) && setting == false
                    switch setting {
                    case true?:
                        webAccessibility = owned.contains(processID) ? "requested" : "already-on"
                    case false? where owned.contains(processID) || offTwice:
                        setEnhancedUserInterface(true, processID)
                        owned.insert(processID)
                        webAccessibility = "requested"
                    case false?:
                        offOnce.insert(processID)
                        webAccessibility = "off"
                    case nil:
                        webAccessibility = "unanswered"
                    }
                } else {
                    _ = offOnce.remove(processID)
                }
                continuation.resume(returning: (outcome, webAccessibility))
            }
        }

        // The watch ended while this read was in flight: keep nothing from it. A setting it turned
        // on is turned off by that watch's cleanup, which the queue runs after this read.
        guard self.watchGenerations[processID, default: 0] == generation else { return .unknown }

        let state: MeetingNativeCallState
        let detail: String
        switch outcome {
        case let .read(walk, callWindow):
            self.timeoutCounts[bundleIdentifier] = 0
            self.callWindows[processID] = callWindow
            state = walk.evidence.state(complete: walk.complete)
            detail = "web-content=\(walk.evidence.sawWebContent) dialog=\(walk.evidence.sawDialog) "
                + "complete=\(walk.complete) call-window=\(callWindow != nil)"
                + (webAccessibility.map { " web-accessibility=\($0)" } ?? "")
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

    func watchEnded(processID: Int32) {
        self.watchGenerations[processID, default: 0] += 1
        self.callWindows[processID] = nil
        self.lastLoggedOutcome[processID] = nil
        // VoiceOver relies on the attribute once it is on, even when this reader turned it on.
        let keepOn = self.isVoiceOverEnabled()
        let (owned, offOnce, setEnhancedUserInterface) = (self.ownedWebAccessibility, self.webAccessibilityOffOnce, self.setEnhancedUserInterface)
        self.queue.async {
            _ = offOnce.remove(processID)
            guard owned.remove(processID), !keepOn else { return }
            setEnhancedUserInterface(false, processID)
            DebugLogger.shared.log("native-call-web-accessibility=released", source: "MeetingAutoDetector")
        }
    }

    /// FluidVoice is quitting: turn off what this reader turned on while the process can still do it.
    /// The queue first finishes a read in flight, so quitting waits for at most a second. A crash
    /// still leaves the setting on until Teams restarts.
    func releaseAll() {
        let keepOn = self.isVoiceOverEnabled()
        let (owned, offOnce, setEnhancedUserInterface) = (self.ownedWebAccessibility, self.webAccessibilityOffOnce, self.setEnhancedUserInterface)
        let released = DispatchSemaphore(value: 0)
        self.queue.async(qos: .userInitiated) {
            _ = offOnce.removeAll()
            for processID in owned.removeAll() where !keepOn {
                setEnhancedUserInterface(false, processID)
                DebugLogger.shared.log("native-call-web-accessibility=released reason=quit", source: "MeetingAutoDetector")
            }
            released.signal()
        }
        _ = released.wait(timeout: .now() + 1)
    }

    /// Process ids, used only on the reader's queue.
    private final nonisolated class ProcessSet: @unchecked Sendable {
        private var members: Set<Int32> = []

        func contains(_ processID: Int32) -> Bool {
            self.members.contains(processID)
        }

        func insert(_ processID: Int32) {
            self.members.insert(processID)
        }

        func remove(_ processID: Int32) -> Bool {
            self.members.remove(processID) != nil
        }

        func removeAll() -> Set<Int32> {
            defer { self.members.removeAll() }
            return self.members
        }
    }

    /// Off-main. While the remembered call window exists it has the last word: still showing the
    /// Leave button is a call, and anything short of its web content without one is unknown. Its
    /// web content without controls is an end only when no window on this Space holds them either
    /// (a compact call view). Once it has closed, or before it is known, the app's windows decide.
    nonisolated static func read(processID: Int32, callWindow: AXElementBox?) -> NativeCallReadOutcome {
        let tree = AXCallTree()
        let deadline = ContinuousClock.now.advanced(by: Self.readBudget)
        let isPastDeadline = { ContinuousClock.now >= deadline }
        var openCallWindow: (box: AXElementBox, walk: MeetingNativeCallWalk)?
        if let callWindow {
            let walk = MeetingNativeCallWalk.walk(windows: [callWindow.element], in: tree, isPastDeadline: isPastDeadline)
            if walk.timedOut { return .timedOut }
            if walk.callWindowIndex != nil { return .read(walk, callWindow: callWindow) }
            if walk.closedWindowIndices.isEmpty {
                guard walk.evidence.state(complete: walk.complete) == .noCallControls else {
                    return .read(walk, callWindow: callWindow)
                }
                openCallWindow = (callWindow, walk)
            }
        }

        let appElement = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(appElement, AXCallTree.messagingTimeoutSeconds)
        var windowsValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue)
        if status == .cannotComplete { return .timedOut }
        guard status == .success, let windows = windowsValue as? [AXUIElement] else {
            return .unreadable("windows status=\(status.rawValue)")
        }
        let walk = MeetingNativeCallWalk.walk(windows: windows, in: tree, isPastDeadline: isPastDeadline)
        if walk.timedOut { return .timedOut }
        if let index = walk.callWindowIndex { return .read(walk, callWindow: AXElementBox(windows[index])) }
        guard let openCallWindow else { return .read(walk, callWindow: nil) }
        var combined = openCallWindow.walk
        combined.evidence.include(walk.evidence)
        combined.complete = combined.complete && walk.complete
        return .read(combined, callWindow: openCallWindow.box)
    }

    /// Chromium-based apps build their web accessibility tree when an assistive client sets this
    /// attribute (Teams does not support `AXManualAccessibility`). Teams answers with an error but
    /// still builds the tree, so the result is not checked.
    nonisolated static func setEnhancedUserInterface(_ enabled: Bool, processID: Int32) {
        let appElement = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(appElement, AXCallTree.messagingTimeoutSeconds)
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, enabled ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Whether the attribute is on; nil when the app does not say.
    nonisolated static func enhancedUserInterface(processID: Int32) -> Bool? {
        let appElement = AXUIElementCreateApplication(processID)
        _ = AXUIElementSetMessagingTimeout(appElement, AXCallTree.messagingTimeoutSeconds)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }
}

nonisolated enum NativeCallReadOutcome {
    case read(MeetingNativeCallWalk, callWindow: AXElementBox?)
    case timedOut
    case unreadable(String)
}

/// Holds an accessibility element across the reader's queue hops. Elements are immutable references.
final nonisolated class AXElementBox: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) {
        self.element = element
    }
}

/// The live accessibility tree. Every element gets the short messaging timeout before it is read:
/// the timeout set on the application element does not carry over to its windows and children.
private nonisolated struct AXCallTree: MeetingNativeCallTree {
    static let messagingTimeoutSeconds: Float = 0.3

    func role(of element: AXUIElement) -> MeetingAXRead<String> {
        _ = AXUIElementSetMessagingTimeout(element, Self.messagingTimeoutSeconds)
        return self.string(element, kAXRoleAttribute)
    }

    func subrole(of element: AXUIElement) -> MeetingAXRead<String> {
        self.string(element, kAXSubroleAttribute)
    }

    func domIdentifier(of element: AXUIElement) -> MeetingAXRead<String> {
        self.string(element, "AXDOMIdentifier")
    }

    func children(of element: AXUIElement) -> MeetingAXRead<[AXUIElement]> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        return Self.result(status) { value as? [AXUIElement] }
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> MeetingAXRead<String> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return Self.result(status) { value as? String }
    }

    private static func result<Value>(_ status: AXError, value: () -> Value?) -> MeetingAXRead<Value> {
        switch status {
        case .success: value().map { .value($0) } ?? .absent
        case .noValue, .attributeUnsupported: .absent
        case .cannotComplete: .timedOut
        case .invalidUIElement: .gone
        default: .failed
        }
    }
}
