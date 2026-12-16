import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

final class TypingService {
    /// Explicitly nonisolated: on macOS 15.4+ the synthesized main-actor deinit can abort until the OS runtime has the fix (swiftlang/swift#88036).
    nonisolated deinit {}

    nonisolated static let synthesizedEventUserData: Int64 = 0x46565353

    struct CapturedFocusTarget {
        let pid: pid_t
        let window: AXUIElement?
        let element: AXUIElement

        var isSecureTextField: Bool {
            let subrole = TypingService.stringAXAttribute(
                from: self.element,
                attribute: kAXSubroleAttribute as CFString
            ) ?? ""
            return subrole == (kAXSecureTextFieldSubrole as String)
                || subrole.localizedCaseInsensitiveContains("secure")
        }
    }

    enum DeliveryOutcome: Equatable {
        case rejected
        case insertionFailed
        case inserted
        case actionSuppressed
        case actionDispatched
        case insertedActionSuppressed
        case insertedAndActionDispatched

        /// Dispatch is not confirmation that another app inserted the text.
        var pipelineLogOutcome: String {
            switch self {
            case .inserted: "input_dispatched"
            case .insertedActionSuppressed: "input_dispatched_action_suppressed"
            case .insertedAndActionDispatched: "input_and_action_dispatched"
            default: String(describing: self)
            }
        }

        var didInsert: Bool {
            switch self {
            case .inserted, .insertedActionSuppressed, .insertedAndActionDispatched:
                return true
            case .rejected, .insertionFailed, .actionSuppressed, .actionDispatched:
                return false
            }
        }

        var didDispatchAction: Bool {
            self == .actionDispatched || self == .insertedAndActionDispatched
        }
    }

    nonisolated static func canDispatchPostInsertionAction(
        preferredTargetPID: pid_t?,
        requiredTargetPID: pid_t?,
        isSecureTextField: Bool,
        modifiersReleased: Bool,
        exactFocusIsActive: Bool
    ) -> Bool {
        guard let preferredTargetPID, preferredTargetPID > 0,
              requiredTargetPID == preferredTargetPID
        else {
            return false
        }
        return !isSecureTextField && modifiersReleased && exactFocusIsActive
    }

    nonisolated static func canInsertBeforePostInsertionAction(
        preferredTargetPID: pid_t?,
        requiredTargetPID: pid_t?,
        isSecureTextField: Bool,
        exactFocusIsActive: Bool
    ) -> Bool {
        guard let preferredTargetPID, preferredTargetPID > 0,
              requiredTargetPID == preferredTargetPID
        else {
            return false
        }
        return !isSecureTextField && exactFocusIsActive
    }

    /// Where the user was when recording started, for apps that expose no focused AX element.
    struct PasteReceiptAnchor: Equatable {
        let bundleIdentifier: String
        /// CGWindow number of the app's frontmost on-screen window at recording start.
        let windowNumber: Int
        /// `ProcessInfo.systemUptime` when the anchor was captured.
        let recordingStartedAt: TimeInterval
        var stopRequestedAt: TimeInterval?
    }

    /// How the send key decides the transcript landed where the user dictated.
    enum PostInsertionFocusPolicy: Equatable {
        /// The Accessibility element focused at recording start must still be focused.
        case exactElement
        /// Accessibility exposed no focused element (common in Electron apps). The same app
        /// and window must stay frontmost, the user must not have clicked or typed since
        /// recording started, secure input must be off, and the transcript must be read
        /// from the clipboard after Cmd+V before Return.
        case pasteReceipt(PasteReceiptAnchor)
    }

    /// Apps where Return could run the transcript as a command. Terminals are also blocked by
    /// `isSpokenSendBlockedApp`; editors with integrated terminals are blocked here because the
    /// fallback cannot see which pane has focus.
    private nonisolated static let pasteReceiptExcludedBundlePrefixes = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "io.alacritty", "co.zeit.hyper", "org.tabby", "com.github.wez.wezterm",
        "com.microsoft.vscode", "com.vscodium", "com.todesktop.", "com.exafunction.windsurf",
        "dev.zed.", "com.jetbrains.", "com.google.android.studio", "com.sublimetext.",
        "com.panic.nova", "com.apple.dt.xcode",
    ]

    nonisolated static func isPasteReceiptSendExcludedApp(_ bundleIdentifier: String) -> Bool {
        let id = bundleIdentifier.lowercased()
        return id.contains("term") || self.pasteReceiptExcludedBundlePrefixes.contains { id.hasPrefix($0) }
    }

    /// Returns the app to require for a paste-receipt send, or nil when that fallback does not apply.
    /// Applies only when no focus target was captured, so apps with working Accessibility keep the
    /// exact-element check.
    nonisolated static func pasteReceiptSendBundleIdentifier(
        focusTargetCaptured: Bool,
        sendsExistingDraft: Bool,
        recordingBundleIdentifier: String?,
        frontmostBundleIdentifier: String?,
        ownBundleIdentifier: String?
    ) -> String? {
        guard !focusTargetCaptured, !sendsExistingDraft,
              let recordingBundleIdentifier, !recordingBundleIdentifier.isEmpty,
              recordingBundleIdentifier == frontmostBundleIdentifier,
              recordingBundleIdentifier != ownBundleIdentifier,
              !self.isPasteReceiptSendExcludedApp(recordingBundleIdentifier)
        else { return nil }
        return recordingBundleIdentifier
    }

    /// True when the user pressed no key and clicked no button since recording started, other
    /// than the stop shortcut (keyboard or mouse). `keyDownTimes` and `mouseDownTimes` hold every
    /// physical event seen since recording started (FluidVoice's own synthesized events are
    /// excluded where they are recorded). Times are `systemUptime` seconds.
    nonisolated static func userInputAllowsPasteReceiptSend(
        keyDownTimes: [TimeInterval],
        mouseDownTimes: [TimeInterval],
        stopRequestedAt: TimeInterval?
    ) -> Bool {
        let events = keyDownTimes + mouseDownTimes
        guard let stopRequestedAt else { return events.isEmpty }
        let stopShortcut = (stopRequestedAt - 0.15)...(stopRequestedAt + 0.1)
        return events.allSatisfy { stopShortcut.contains($0) }
    }

    static func capturePasteReceiptAnchor(bundleIdentifier: String) -> PasteReceiptAnchor? {
        guard !bundleIdentifier.isEmpty,
              let windowNumber = self.frontWindowNumber(bundleIdentifier: bundleIdentifier)
        else { return nil }
        PasteReceiptInputMonitor.shared.start()
        return PasteReceiptAnchor(
            bundleIdentifier: bundleIdentifier,
            windowNumber: windowNumber,
            recordingStartedAt: ProcessInfo.processInfo.systemUptime
        )
    }

    private static func frontWindowNumber(bundleIdentifier: String) -> Int? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).map(\.processIdentifier))
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        // Front-to-back order: the first normal-layer window of the app is its front window.
        let window = windows.first {
            ($0[kCGWindowLayer as String] as? Int) == 0
                && ($0[kCGWindowOwnerPID as String] as? pid_t).map(pids.contains) == true
        }
        return window?[kCGWindowNumber as String] as? Int
    }

    /// Nil when the destination is unchanged; otherwise the reason to suppress the send.
    private static func pasteReceiptDestinationChange(_ anchor: PasteReceiptAnchor) -> String? {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == anchor.bundleIdentifier else { return "app_changed" }
        guard self.frontWindowNumber(bundleIdentifier: anchor.bundleIdentifier) == anchor.windowNumber else { return "window_changed" }
        guard !IsSecureEventInputEnabled() else { return "secure_input" }
        let monitor = PasteReceiptInputMonitor.shared
        guard monitor.isRunning else { return "input_monitor_unavailable" }
        guard self.userInputAllowsPasteReceiptSend(
            keyDownTimes: monitor.keyDownTimes,
            mouseDownTimes: monitor.mouseDownTimes,
            stopRequestedAt: anchor.stopRequestedAt
        ) else { return "user_input" }
        return nil
    }

    /// Logging toggle (off by default). Enable by setting env FLUID_TYPING_LOGS=1
    /// or UserDefaults bool for key "enableTypingLogs".
    private nonisolated static var isLoggingEnabled: Bool {
        guard DebugLogger.diagnosticsEnabled else { return false }
        if let env = ProcessInfo.processInfo.environment["FLUID_TYPING_LOGS"], env == "1" { return true }
        return UserDefaults.standard.bool(forKey: "enableTypingLogs")
    }

    private nonisolated func log(_ message: @autoclosure () -> String) {
        guard TypingService.isLoggingEnabled else { return }
        Self.emitDebugLog(message())
    }

    struct RecordingTargetContext: @unchecked Sendable {
        let id: UUID
        let pid: pid_t
        let bundleIdentifier: String?
        let window: AXUIElement?
        let element: AXUIElement?
    }

    struct StopWindowAndContext: @unchecked Sendable {
        let window: AXUIElement?
        let windowTitle: String?
        let precedingText: String?
    }

    enum FocusPreparationResult: String {
        case alreadyFocused = "already_focused"
        case restoredExactTarget = "restored_exact_target"
        case activatedForRecovery = "activated_for_recovery"
        case failed

        var isReady: Bool {
            self != .failed
        }
    }

    private struct FocusedTextSnapshot {
        let pid: pid_t
        let bundleIdentifier: String?
        let value: String?
        let selectedRange: CFRange?
        let appScriptValue: String?
        let appScriptSelectedRange: CFRange?
    }

    private static let ghosttyBundleIdentifier = "com.mitchellh.ghostty"
    private static let directInsertionQueue = DispatchQueue(
        label: "com.FluidApp.Fluid.direct-text-insertion",
        qos: .userInitiated
    )
    static let recoveryActivationOptions: NSApplication.ActivationOptions = [.activateIgnoringOtherApps]

    private var textInsertionMode: SettingsStore.TextInsertionMode {
        SettingsStore.shared.textInsertionMode
    }

    // MARK: - Layout-aware key code lookup

    private static let pasteKeyCache = PasteKeyCodeCache {
        let key = PasteKeyCodeResolver.current()
        DebugLogger.shared.benchmark("TYPING_BENCH", message: "paste_key_cache_refresh keyCode=\(key)", source: "TypingBenchmark")
        return key
    }

    /// Called during application launch, before any paste requests can arrive.
    static func startKeyboardLayoutTracking() {
        self.pasteKeyCache.start()
    }

    /// The virtual key code for "v" in the current keyboard layout (used for Cmd+V paste).
    /// Refreshed by the input-source notification, never by a background paste request.
    static var pasteVirtualKeyCode: CGKeyCode {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let key = self.pasteKeyCache.snapshot()
        DebugLogger.shared.benchmark(
            "TYPING_BENCH",
            message: "paste_key_lookup queueMs=0 lookupMs=\((ProcessInfo.processInfo.systemUptime - startedAt) * 1000) returnMs=0 cached=true keyCode=\(key)",
            source: "TypingBenchmark"
        )
        return key
    }

    // MARK: - Focus helpers (shared)

    /// Best-effort: returns the PID owning the currently focused accessibility element.
    /// This is more reliable than NSWorkspace.frontmostApplication for floating overlays/launchers.
    static func captureSystemFocusTarget() -> CapturedFocusTarget? {
        guard AXIsProcessTrusted() else { return nil }

        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else { return nil }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid > 0 else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        let window = Self.copyAXElementAttribute(from: appElement, attribute: kAXFocusedWindowAttribute as CFString)
            ?? Self.copyAXElementAttribute(from: appElement, attribute: kAXMainWindowAttribute as CFString)
        Self.logFocusState("[TypingService] Captured focus snapshot")
        return CapturedFocusTarget(pid: pid, window: window, element: element)
    }

    /// Captures the immutable destination window and element before any FluidVoice UI interaction.
    static func captureRecordingTargetContext() -> RecordingTargetContext? {
        guard AXIsProcessTrusted() else {
            return self.fallbackRecordingTargetContext()
        }

        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else { return self.fallbackRecordingTargetContext() }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid > 0 else { return self.fallbackRecordingTargetContext() }
        let appElement = AXUIElementCreateApplication(pid)
        let window = Self.copyAXElementAttribute(from: appElement, attribute: kAXFocusedWindowAttribute as CFString)
            ?? Self.copyAXElementAttribute(from: appElement, attribute: kAXMainWindowAttribute as CFString)
        Self.logFocusState("[TypingService] Captured focus snapshot")
        return RecordingTargetContext(
            id: UUID(),
            pid: pid,
            bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
            window: window,
            element: element
        )
    }

    /// Read-only focus observation. It must never replace the recording target snapshot.
    static func currentFocusedPID() -> pid_t? {
        guard AXIsProcessTrusted() else {
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }

        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else {
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid > 0 ? pid : NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    static func captureSystemFocusedPID() -> pid_t? {
        self.captureSystemFocusTarget()?.pid
    }

    static func isExactFocusTargetActive(_ target: CapturedFocusTarget) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else {
            return false
        }

        let currentElement = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        return CFEqual(currentElement, target.element)
    }

    @discardableResult
    static func restoreFocusTarget(_ target: CapturedFocusTarget) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(target.pid)

        if let window = target.window {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(appElement, kAXMainWindowAttribute as CFString, window)
            _ = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window)
            usleep(40_000)
        }

        for _ in 0..<3 {
            let result = AXUIElementSetAttributeValue(
                target.element,
                kAXFocusedAttribute as CFString,
                kCFBooleanTrue
            )
            if result == .success, self.isExactFocusTargetActive(target) {
                return true
            }
            usleep(50_000)
        }
        return self.isExactFocusTargetActive(target)
    }

    private static func fallbackRecordingTargetContext() -> RecordingTargetContext? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return RecordingTargetContext(
            id: UUID(),
            pid: app.processIdentifier,
            bundleIdentifier: app.bundleIdentifier,
            window: nil,
            element: nil
        )
    }

    /// Best-effort: returns the text immediately before the caret in the currently focused
    /// text field. Used by Continuous Dictation Mode to decide capitalization when chaining
    /// transcribed segments. Returns "" when the focused field/context is unavailable.
    static func textBeforeCursorInFocusedField() -> String {
        TypingService().captureTextBeforeCursorInFocusedField()
    }

    /// Reuses the recording-start window when the stop-boundary element is the exact
    /// same Accessibility element in the same process, avoiding a redundant window lookup.
    nonisolated static func reuseMatchingWindow(
        pid: pid_t,
        element: AXUIElement,
        from original: RecordingTargetContext?
    ) -> AXUIElement? {
        guard let original,
              original.pid == pid,
              let originalElement = original.element,
              CFEqual(originalElement, element)
        else { return nil }
        return original.window
    }

    /// Captures the immutable stop-boundary focused element and PID with a single
    /// Accessibility IPC read so later focus changes cannot hijack delivery, while
    /// leaving window resolution, window title, and preceding-text reads off-main.
    static func captureFocusedElementForStop(
        reusingWindowFrom originalTarget: RecordingTargetContext? = nil
    ) -> RecordingTargetContext? {
        guard AXIsProcessTrusted() else {
            return self.fallbackRecordingTargetContext()
        }

        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, 0.25)
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else { return self.fallbackRecordingTargetContext() }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid > 0 else { return self.fallbackRecordingTargetContext() }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let bundleID = (frontmost?.processIdentifier == pid ? frontmost?.bundleIdentifier : nil)
            ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let reusedWindow = Self.reuseMatchingWindow(pid: pid, element: element, from: originalTarget)
        return RecordingTargetContext(
            id: UUID(),
            pid: pid,
            bundleIdentifier: bundleID,
            window: reusedWindow,
            element: element
        )
    }

    /// Resolves the enclosing window for a pinned stop-boundary element without ever
    /// adopting a window from a focus change that happened after recording stopped.
    nonisolated static func resolveStopWindow(
        elementWindow: () -> AXUIElement?,
        isElementStillFocused: () -> Bool,
        appWindowFallback: () -> AXUIElement?
    ) -> AXUIElement? {
        if let owningWindow = elementWindow() {
            return owningWindow
        }
        guard isElementStillFocused() else {
            return nil
        }
        return appWindowFallback()
    }

    /// Resolves the pinned stop-boundary element's owning window, window title, and
    /// (optionally) text before the cursor off the main actor so `asr.stop()` never waits on them.
    nonisolated static func fetchStopWindowAndContextOffMain(
        target: RecordingTargetContext,
        capturePrecedingText: Bool
    ) -> StopWindowAndContext {
        let targetPID = target.pid
        let windowTitle = self.frontmostWindowTitleOffMain(ownerPID: targetPID)
        let trusted = AXIsProcessTrusted()

        let resolvedWindow: AXUIElement?
        if target.window != nil || !trusted {
            resolvedWindow = target.window
        } else if let pinnedElement = target.element {
            AXUIElementSetMessagingTimeout(pinnedElement, 0.25)
            resolvedWindow = self.resolveStopWindow(
                elementWindow: {
                    Self.copyAXElementAttribute(from: pinnedElement, attribute: kAXWindowAttribute as CFString)
                },
                isElementStillFocused: {
                    Self.isExactFocusedElement(pinnedElement)
                },
                appWindowFallback: {
                    let appElement = AXUIElementCreateApplication(targetPID)
                    AXUIElementSetMessagingTimeout(appElement, 0.25)
                    return Self.copyAXElementAttribute(from: appElement, attribute: kAXFocusedWindowAttribute as CFString)
                        ?? Self.copyAXElementAttribute(from: appElement, attribute: kAXMainWindowAttribute as CFString)
                }
            )
        } else {
            resolvedWindow = nil
        }

        guard capturePrecedingText, trusted else {
            return StopWindowAndContext(
                window: resolvedWindow,
                windowTitle: windowTitle,
                precedingText: nil
            )
        }

        let precedingText: String?
        if let pinnedElement = target.element {
            precedingText = self.readPrecedingTextOffMain(
                element: pinnedElement,
                focusedPID: targetPID,
                bundleIdentifier: target.bundleIdentifier
            )
        } else {
            precedingText = self.fetchStopContextOffMain(
                targetPID: targetPID,
                capturePrecedingText: true
            ).precedingText
        }
        return StopWindowAndContext(
            window: resolvedWindow,
            windowTitle: windowTitle,
            precedingText: precedingText
        )
    }

    private nonisolated static func isExactFocusedElement(_ expectedElement: AXUIElement) -> Bool {
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, 0.25)
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else { return false }
        let currentElement = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        return CFEqual(currentElement, expectedElement)
    }

    private nonisolated static func frontmostWindowTitleOffMain(ownerPID: pid_t) -> String? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in windowInfo {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownerPID else { continue }
            if let name = info[kCGWindowName as String] as? String, !name.isEmpty {
                return name
            }
        }
        return nil
    }

    private nonisolated static func readPrecedingTextOffMain(
        element: AXUIElement,
        focusedPID: pid_t,
        bundleIdentifier: String?
    ) -> String {
        AXUIElementSetMessagingTimeout(element, 0.25)
        let attributes: [CFString] = [
            kAXSubroleAttribute as CFString,
            kAXNumberOfCharactersAttribute as CFString,
            kAXSelectedTextRangeAttribute as CFString,
        ]
        var valuesRef: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element,
            attributes as CFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &valuesRef
        )
        let subrole: String?
        let charCount: Int?
        let selectedRange: CFRange?
        if status == .success,
           let rawValues = valuesRef as? [Any],
           let decoded = PasteVerifier.decodeBatchedMetadata(from: rawValues, includesRole: false)
        {
            subrole = decoded.subrole
            charCount = decoded.characterCount
            selectedRange = decoded.caret
        } else {
            var subroleRef: CFTypeRef?
            subrole = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success
                ? (subroleRef as? String)
                : nil
            var countRef: CFTypeRef?
            charCount = AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success
                ? (countRef as? NSNumber)?.intValue
                : nil
            var rangeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
               let rangeRef
            {
                selectedRange = PasteVerifier.extractCFRange(from: rangeRef)
            } else {
                selectedRange = nil
            }
        }
        if subrole == (kAXSecureTextFieldSubrole as String) {
            return ""
        }
        if let charCount, charCount > 60_000 {
            return ""
        }
        if let selectedRange {
            var valueRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
               let value = valueRef as? String
            {
                return Self.prefix(in: value, before: selectedRange.location)
            }
        }
        let resolvedBundleID = bundleIdentifier ?? NSRunningApplication(processIdentifier: focusedPID)?.bundleIdentifier
        if let scriptSnapshot = Self.captureAppScriptTextSnapshot(forBundleIdentifier: resolvedBundleID),
           let scriptValue = scriptSnapshot.value,
           let scriptRange = scriptSnapshot.selectedRange
        {
            return Self.prefix(in: scriptValue, before: scriptRange.location)
        }
        return ""
    }

    /// Best-effort: resolves frontmost window title and (optionally) text before the cursor off the main actor.
    nonisolated static func fetchStopContextOffMain(
        targetPID: pid_t,
        capturePrecedingText: Bool
    ) -> (windowTitle: String?, precedingText: String?) {
        let windowTitle = self.frontmostWindowTitleOffMain(ownerPID: targetPID)
        guard capturePrecedingText, AXIsProcessTrusted() else {
            return (windowTitle, nil)
        }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, 0.25)
        var focusedElementRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementRef) == .success,
              let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else {
            return (windowTitle, "")
        }
        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var focusedPID: pid_t = 0
        AXUIElementGetPid(element, &focusedPID)
        guard focusedPID == targetPID else {
            return (windowTitle, nil)
        }
        let preceding = self.readPrecedingTextOffMain(
            element: element,
            focusedPID: focusedPID,
            bundleIdentifier: nil
        )
        return (windowTitle, preceding)
    }

    static func prepareTargetForDelivery(_ context: RecordingTargetContext, isOutputValid: @escaping @MainActor () -> Bool = { true }) async -> FocusPreparationResult {
        guard isOutputValid() else { return .failed }
        if self.isTargetAlreadyFocused(context) {
            return .alreadyFocused
        }

        if await self.restoreExactTarget(context, isOutputValid: isOutputValid) {
            return .restoredExactTarget
        }

        guard isOutputValid(), context.window != nil, context.element != nil,
              self.activateAppForRecovery(pid: context.pid)
        else {
            return .failed
        }

        try? await Task.sleep(nanoseconds: 25_000_000)
        return await self.restoreExactTarget(context, isOutputValid: isOutputValid) ? .activatedForRecovery : .failed
    }

    /// Single-query check for whether `context` is already focused, avoiding two back-to-back
    /// `kAXFocusedUIElementAttribute` IPC round-trips on the paste critical path.
    private static func isTargetAlreadyFocused(_ context: RecordingTargetContext) -> Bool {
        guard AXIsProcessTrusted() else {
            return context.element == nil && context.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        let systemWideElement = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWideElement, 0.05)
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef,
              CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID()
        else {
            return context.element == nil && context.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        }

        let currentElement = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var currentPID: pid_t = 0
        AXUIElementGetPid(currentElement, &currentPID)
        guard currentPID == context.pid else { return false }
        guard let expectedElement = context.element else { return true }
        if CFEqual(currentElement, expectedElement) { return true }

        AXUIElementSetMessagingTimeout(currentElement, 0.05)
        var currentRoleRef: CFTypeRef?
        let roleResult = AXUIElementCopyAttributeValue(
            currentElement,
            kAXRoleAttribute as CFString,
            &currentRoleRef
        )
        guard roleResult == .success, let currentRole = currentRoleRef as? String else { return false }
        return ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea", "AXGroup"].contains(currentRole)
    }

    private static func restoreExactTarget(_ context: RecordingTargetContext, isOutputValid: @escaping @MainActor () -> Bool) async -> Bool {
        guard isOutputValid(), AXIsProcessTrusted(), context.window != nil, context.element != nil else { return false }

        self.logFocusState("[TypingService] Before restoreExactTarget")
        let appElement = AXUIElementCreateApplication(context.pid)

        if let window = context.window {
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(appElement, kAXMainWindowAttribute as CFString, window)
            _ = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window)
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        guard isOutputValid(), let element = context.element else { return false }

        for attempt in 0..<3 {
            guard isOutputValid() else { return false }
            let result = AXUIElementSetAttributeValue(
                element,
                kAXFocusedAttribute as CFString,
                kCFBooleanTrue
            )
            if result == .success, Self.isCurrentlyFocusedElement(element, expectedPID: context.pid) {
                Self.logFocusState("[TypingService] After restoreExactTarget success")
                return true
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }

        let isFocused = Self.isCurrentlyFocusedElement(element, expectedPID: context.pid)
        Self.logFocusState("[TypingService] After restoreExactTarget final result=\(isFocused)")
        return isFocused
    }

    static func isCapturedFocusStillActive(_ context: RecordingTargetContext) -> Bool {
        guard AXIsProcessTrusted(),
              let element = context.element
        else {
            return false
        }

        return Self.isCurrentlyFocusedElement(element, expectedPID: context.pid)
    }

    private func isGhosttyApplication(pid: pid_t) -> Bool {
        guard pid > 0,
              let app = NSRunningApplication(processIdentifier: pid)
        else {
            return false
        }

        return app.bundleIdentifier == Self.ghosttyBundleIdentifier
    }

    private func ghosttyTargetPID(preferredTargetPID: pid_t?) -> pid_t? {
        if let preferredTargetPID, preferredTargetPID > 0 {
            return self.isGhosttyApplication(pid: preferredTargetPID) ? preferredTargetPID : nil
        }

        if let focusedPID = self.getSystemFocusedElementAndPID()?.pid,
           self.isGhosttyApplication(pid: focusedPID)
        {
            return focusedPID
        }

        if let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           self.isGhosttyApplication(pid: frontmostPID)
        {
            return frontmostPID
        }

        return nil
    }

    /// Recovery-only activation. Normal dictation must preserve the destination's focus.
    @discardableResult
    static func activateAppForRecovery(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }

        // Never try to re-activate ourselves; callers want focus to go back to the external app.
        if let selfBundleID = Bundle.main.bundleIdentifier,
           let targetBundleID = app.bundleIdentifier,
           selfBundleID == targetBundleID
        {
            return false
        }

        return app.activate(options: Self.recoveryActivationOptions)
    }

    // MARK: - Public API

    @MainActor
    func typeTextInstantly(_ text: String) async -> TextDeliveryResult {
        await self.typeTextInstantly(text, preferredTargetPID: nil, textReadyAt: nil)
    }

    /// Types/inserts text, optionally preferring a specific target PID for CGEvent posting.
    /// This helps when our overlay temporarily has focus; we can still target the original app.
    @MainActor
    func typeTextInstantly(_ text: String, preferredTargetPID: pid_t?) async -> TextDeliveryResult {
        await self.typeTextInstantly(text, preferredTargetPID: preferredTargetPID, textReadyAt: nil)
    }

    /// Types/inserts text, optionally preferring a specific target PID for CGEvent posting.
    /// This helps when our overlay temporarily has focus; we can still target the original app.
    @MainActor
    func typeTextInstantly(
        _ text: String,
        preferredTargetPID: pid_t?,
        textReadyAt: TimeInterval?,
        toggleStopRequestedAt: TimeInterval? = nil,
        preserveTranscriptOnClipboard: Bool = false,
        isOutputValid: @escaping @MainActor () -> Bool = { true }
    ) async -> TextDeliveryResult {
        await self.typeOutputPlanInstantly(
            .plain(text),
            preferredTargetPID: preferredTargetPID,
            textReadyAt: textReadyAt,
            toggleStopRequestedAt: toggleStopRequestedAt,
            preserveTranscriptOnClipboard: preserveTranscriptOnClipboard,
            isOutputValid: isOutputValid
        )
    }

    @MainActor
    func typeOutputPlanInstantly(
        _ plan: DictationLiteralOutputPlan,
        preferredTargetPID: pid_t?,
        textReadyAt: TimeInterval?,
        toggleStopRequestedAt: TimeInterval? = nil,
        tracksDictionaryCorrections: Bool = false,
        preserveTranscriptOnClipboard: Bool = false,
        verifiesLanding: Bool = true,
        forcesClipboard: Bool = false,
        onClipboardGenerationPosted: ((UInt64) -> Void)? = nil,
        onBeforeDispatch: (@MainActor () -> Void)? = nil,
        isOutputValid: @escaping @MainActor () -> Bool = { true }
    ) async -> TextDeliveryResult {
        guard isOutputValid() else { return .cancelled }
        let verificationID = PasteRecoverySequence.shared.nextID()
        let requestedAt = ProcessInfo.processInfo.systemUptime
        var closeTrace = OverlayCloseTrace("typing.delivery")
        defer { closeTrace.finish() }
        let text = plan.plainText
        let mode = self.textInsertionMode
        let textReadyAge = textReadyAt.map { Self.elapsedMs(from: $0, to: requestedAt) }
        self.bench(
            "request chars=\(text.count) mode=\(mode.rawValue) autocompleteSteps=\(plan.steps.count) preferredPID=\(preferredTargetPID.map { String($0) } ?? "nil") textReadyAgeMs=\(textReadyAge.map { String($0) } ?? "nil")"
        )
        self.bench("clipboard_policy keepTranscript=\(preserveTranscriptOnClipboard)")
        self.log("[TypingService] ENTRY: typeTextInstantly called with text length: \(text.count)")
        self.log("[TypingService] Text preview: \"\(String(text.prefix(100)))\"")

        guard !text.isEmpty else {
            self.bench("request_return reason=empty_text")
            self.log("[TypingService] ERROR: Empty text provided, aborting")
            let result = TextDeliveryResult.recoverableFailure(.emptyText)
            self.recordInsertionLatency(
                path: .notAttempted,
                result: result,
                requestedAt: requestedAt,
                textReadyAt: textReadyAt,
                toggleStopRequestedAt: toggleStopRequestedAt
            )
            return result
        }

        // Check accessibility permissions first
        guard AXIsProcessTrusted() else {
            await PasteDeliveryCoordinator.shared.copyBackup(text, enabled: preserveTranscriptOnClipboard, isOutputValid: isOutputValid)
            guard isOutputValid() else { return .cancelled }
            self.bench("request_return reason=accessibility_not_trusted")
            self.log("[TypingService] ERROR: Accessibility permissions required for text injection")
            self.log("[TypingService] Current accessibility status: \(AXIsProcessTrusted())")
            let result = TextDeliveryResult.recoverableFailure(.accessibilityNotTrusted)
            self.recordInsertionLatency(
                path: .notAttempted,
                result: result,
                requestedAt: requestedAt,
                textReadyAt: textReadyAt,
                toggleStopRequestedAt: toggleStopRequestedAt
            )
            return result
        }

        // Refuse only when the focused element certainly cannot take text.
        let frontmost = NSWorkspace.shared.frontmostApplication
        let focusDiagnostic = "frontmostApp=\(frontmost?.bundleIdentifier ?? "unknown") " +
            "frontmostPID=\(frontmost?.processIdentifier ?? 0) intendedPID=\(preferredTargetPID ?? 0)"
        let targetInfo = DeliveryTargetAssessment.assessFocusedElementWithTarget()
        let targetAssessment = targetInfo.assessment
        DebugLogger.shared.info("FOCUS_ASSESS \(targetAssessment.logDescription) \(focusDiagnostic)", source: "TypingService")
        if targetAssessment.isCertainlyNotEditable {
            await PasteDeliveryCoordinator.shared.copyBackup(text, enabled: preserveTranscriptOnClipboard, isOutputValid: isOutputValid)
            guard isOutputValid() else { return .cancelled }
            self.bench("request_return reason=no_editable_target")
            let result = TextDeliveryResult.recoverableFailure(.noEditableTarget)
            self.recordInsertionLatency(
                path: .notAttempted,
                result: result,
                requestedAt: requestedAt,
                textReadyAt: textReadyAt,
                toggleStopRequestedAt: toggleStopRequestedAt
            )
            return result
        }

        let usesClipboard = forcesClipboard || mode == .reliablePaste ||
            self.ghosttyTargetPID(preferredTargetPID: preferredTargetPID) != nil
        let shouldCaptureVerificationBaseline = verifiesLanding && SettingsStore.shared.showPasteCheckAlerts
        let baselineStrategy = PasteVerifier.deliveryCaptureStrategy(
            focusedElementPresent: targetInfo.element != nil,
            role: targetInfo.role,
            pid: targetInfo.pid,
            frontmostPID: frontmost?.processIdentifier
        )
        let shouldLaunchBaselineCapture = shouldCaptureVerificationBaseline && baselineStrategy != .skipNonTextFocusedElement
        // The read-back baseline costs an AX value read; only the clipboard
        // paths verify, so the direct path skips it.
        let evidence = PasteRecoveryEvidence { recovery in
            guard verifiesLanding else { return }
            guard isOutputValid(), SettingsStore.shared.showPasteCheckAlerts else {
                let reason = isOutputValid() ? "alerts_disabled" : "cancelled_output"
                DebugLogger.shared.info("PASTE_RECOVERY suppressed id=\(verificationID) reason=\(reason)", source: "TypingService")
                return
            }
            DebugLogger.shared.info("PASTE_RECOVERY available id=\(verificationID) unverified=\(recovery == .unverified)", source: "TypingService")
            NotificationCenter.default.post(name: .fluidPasteRecoveryAvailable, object: nil, userInfo: [
                "transcript": text, "verificationID": verificationID,
                "unverified": recovery == .unverified,
            ])
        }
        let baselineCaptureTask: Task<PasteVerifier.Snapshot?, Never>? = usesClipboard && shouldLaunchBaselineCapture
            ? Task {
                await PasteVerifier.captureForDelivery(
                    focusedElement: targetInfo.element,
                    role: targetInfo.role,
                    pid: targetInfo.pid,
                    frontmostPID: frontmost?.processIdentifier
                )
            }
            : nil
        defer { baselineCaptureTask?.cancel() }
        var verificationBefore: PasteVerifier.Snapshot?
        guard isOutputValid() else {
            return .cancelled
        }
        onBeforeDispatch?()
        let result: TextDeliveryResult
        let deliveryPath: AnalyticsInsertionPath
        var dispatchedAt: TimeInterval?
        if usesClipboard {
            deliveryPath = .clipboard
            result = await PasteDeliveryCoordinator.shared.deliver(
                text,
                preserveTranscriptOnClipboard: preserveTranscriptOnClipboard,
                isOutputValid: isOutputValid,
                beforeCommandPost: baselineCaptureTask.map { task in
                    {
                        verificationBefore = await task.value
                    }
                },
                onCommandPosted: { dispatchedAt = $0 },
                onReadTimeout: { evidence.clipboardTimedOut() },
                onGenerationPosted: onClipboardGenerationPosted
            )
        } else if await self.insertTextDirectlyOffMain(text, preferredTargetPID: preferredTargetPID, isOutputValid: isOutputValid) {
            deliveryPath = .direct
            await PasteDeliveryCoordinator.shared.copyBackup(text, enabled: preserveTranscriptOnClipboard, isOutputValid: isOutputValid)
            result = .commandPosted
        } else {
            deliveryPath = .clipboardFallback
            let fallbackBaselineTask = shouldLaunchBaselineCapture
                ? Task {
                    await PasteVerifier.captureForDelivery(
                        focusedElement: targetInfo.element,
                        role: targetInfo.role,
                        pid: targetInfo.pid,
                        frontmostPID: frontmost?.processIdentifier
                    )
                }
                : nil
            defer { fallbackBaselineTask?.cancel() }
            self.log("[TypingService] Direct insertion failed; using non-blocking clipboard fallback")
            result = await PasteDeliveryCoordinator.shared.deliver(
                text,
                preserveTranscriptOnClipboard: preserveTranscriptOnClipboard,
                isOutputValid: isOutputValid,
                beforeCommandPost: fallbackBaselineTask.map { task in
                    {
                        verificationBefore = await task.value
                    }
                },
                onCommandPosted: { dispatchedAt = $0 },
                onReadTimeout: { evidence.clipboardTimedOut() },
                onGenerationPosted: onClipboardGenerationPosted
            )
        }

        guard result != .cancelled, isOutputValid() else { return .cancelled }
        let completedAt = dispatchedAt ?? ProcessInfo.processInfo.systemUptime
        self.bench(
            "complete result=\(String(describing: result)) totalMs=\(Self.elapsedMs(from: requestedAt, to: completedAt)) textReadyToCompleteMs=\(textReadyAt.map { String(Self.elapsedMs(from: $0, to: completedAt)) } ?? "nil")"
        )
        self.recordInsertionLatency(
            path: deliveryPath,
            result: result,
            requestedAt: requestedAt,
            textReadyAt: textReadyAt,
            toggleStopRequestedAt: toggleStopRequestedAt,
            completedAt: completedAt
        )
        if shouldCaptureVerificationBaseline, result == .commandPosted, deliveryPath != .direct, let verificationBefore {
            self.verifyPasteLanded(text, before: verificationBefore, postedAt: completedAt, evidence: evidence)
        } else if shouldCaptureVerificationBaseline, result == .commandPosted, deliveryPath != .direct {
            DebugLogger.shared.info("PASTE_VERIFY unknown reason=baseline_unavailable \(focusDiagnostic)", source: "TypingService")
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(PasteVerifier.totalDecisionDelay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                evidence.verified(.unknown(reason: "baseline_unavailable"))
            }
        }
        // The caller starts correction tracking after completing delivery UI.
        return result
    }

    func typeOutputPlanInstantly(
        _ plan: DictationLiteralOutputPlan,
        preferredTargetPID: pid_t?,
        textReadyAt: TimeInterval?,
        toggleStopRequestedAt: TimeInterval? = nil,
        tracksDictionaryCorrections: Bool = false,
        postInsertionKey: SettingsStore.SpokenSendKey? = nil,
        beforePostInsertionAction: (@MainActor () async -> Void)? = nil,
        requiredFocusTarget: CapturedFocusTarget? = nil,
        focusPolicy: PostInsertionFocusPolicy = .exactElement,
        preserveTranscriptOnClipboard: Bool = false,
        isOutputValid: @escaping @MainActor () -> Bool = { true },
        completion: (@MainActor (DeliveryOutcome) -> Void)? = nil
    ) {
        Task { @MainActor in
            guard isOutputValid() else { completion?(.rejected); return }
            let hasTextToInsert = !plan.plainText.isEmpty
            guard hasTextToInsert || postInsertionKey != nil else {
                completion?(.rejected)
                return
            }

            // The fallback only decides whether Return is sent; when it does not apply, the text
            // is still inserted exactly as it was before this fallback existed.
            var sendSuppressedBeforeInsertion = false
            if postInsertionKey != nil, case let .pasteReceipt(anchor) = focusPolicy {
                guard hasTextToInsert else {
                    PasteReceiptInputMonitor.shared.stop()
                    completion?(.actionSuppressed)
                    return
                }
                if let change = Self.pasteReceiptDestinationChange(anchor) {
                    PasteReceiptInputMonitor.shared.stop()
                    DebugLogger.shared.info("SPOKEN_SEND paste_receipt suppressed reason=\(change) app=\(anchor.bundleIdentifier)", source: "TypingService")
                    sendSuppressedBeforeInsertion = true
                }
            } else if postInsertionKey != nil {
                guard let preferredTargetPID, let requiredFocusTarget,
                      Self.canInsertBeforePostInsertionAction(
                          preferredTargetPID: preferredTargetPID,
                          requiredTargetPID: requiredFocusTarget.pid,
                          isSecureTextField: requiredFocusTarget.isSecureTextField,
                          exactFocusIsActive: Self.isExactFocusTargetActive(requiredFocusTarget)
                      )
                else {
                    await PasteDeliveryCoordinator.shared.copyBackup(plan.plainText, enabled: preserveTranscriptOnClipboard, isOutputValid: isOutputValid)
                    completion?(.actionSuppressed)
                    return
                }
            }

            // The paste-receipt send needs a clipboard delivery whose own read it can wait for.
            var usesPasteReceipt = false
            if postInsertionKey != nil, case .pasteReceipt = focusPolicy { usesPasteReceipt = !sendSuppressedBeforeInsertion }
            var postedClipboardGeneration: UInt64?
            var outcome: DeliveryOutcome = .actionSuppressed
            if hasTextToInsert {
                let result = await self.typeOutputPlanInstantly(
                    plan,
                    preferredTargetPID: preferredTargetPID,
                    textReadyAt: textReadyAt,
                    toggleStopRequestedAt: toggleStopRequestedAt,
                    tracksDictionaryCorrections: tracksDictionaryCorrections,
                    preserveTranscriptOnClipboard: preserveTranscriptOnClipboard,
                    // A send key empties the field right after the paste, so the read-back would report a false miss.
                    verifiesLanding: postInsertionKey == nil,
                    forcesClipboard: usesPasteReceipt,
                    onClipboardGenerationPosted: { postedClipboardGeneration = $0 },
                    isOutputValid: isOutputValid
                )
                guard result.wasDispatched else {
                    completion?(result == .cancelled ? .rejected : .insertionFailed)
                    return
                }
                outcome = .inserted
            }

            guard isOutputValid() else { completion?(hasTextToInsert ? .insertedActionSuppressed : .actionSuppressed); return }
            guard let postInsertionKey else {
                completion?(outcome)
                if tracksDictionaryCorrections, outcome.didInsert {
                    AutomaticDictionaryCorrectionTracker.shared.beginObservingInsertion(
                        plan.plainText,
                        targetPID: preferredTargetPID
                    )
                    self.bench("dictionary_tracking_scheduled afterDeliveryCallback=true")
                }
                return
            }
            if sendSuppressedBeforeInsertion {
                completion?(.insertedActionSuppressed)
                return
            }
            if case let .pasteReceipt(anchor) = focusPolicy {
                let dispatched = await self.dispatchPostInsertionActionAfterPasteReceipt(
                    postInsertionKey,
                    anchor: anchor,
                    clipboardGeneration: postedClipboardGeneration,
                    beforePostInsertionAction: beforePostInsertionAction,
                    isOutputValid: isOutputValid
                )
                PasteReceiptInputMonitor.shared.stop()
                completion?(dispatched ? .insertedAndActionDispatched : .insertedActionSuppressed)
                return
            }
            guard let preferredTargetPID, let requiredFocusTarget else {
                completion?(hasTextToInsert ? .insertedActionSuppressed : .actionSuppressed)
                return
            }

            guard await Self.preparePostInsertionAction(wait: beforePostInsertionAction, isOutputValid: isOutputValid) else {
                completion?(hasTextToInsert ? .insertedActionSuppressed : .actionSuppressed)
                return
            }

            let modifiersReleased = await self.waitForPhysicalModifiersToRelease(timeout: 2)
            guard isOutputValid(), Self.canDispatchPostInsertionAction(
                preferredTargetPID: preferredTargetPID,
                requiredTargetPID: requiredFocusTarget.pid,
                isSecureTextField: requiredFocusTarget.isSecureTextField,
                modifiersReleased: modifiersReleased,
                exactFocusIsActive: Self.isExactFocusTargetActive(requiredFocusTarget)
            ) else {
                completion?(hasTextToInsert ? .insertedActionSuppressed : .actionSuppressed)
                return
            }

            try? await Task.sleep(nanoseconds: 50_000_000)
            guard isOutputValid(), Self.isExactFocusTargetActive(requiredFocusTarget),
                  await self.postReturnKey(postInsertionKey, targetPID: preferredTargetPID)
            else {
                completion?(hasTextToInsert ? .insertedActionSuppressed : .actionSuppressed)
                return
            }
            completion?(hasTextToInsert ? .insertedAndActionDispatched : .actionDispatched)
        }
    }

    /// Sends the key once the target has read the pasted transcript and is still frontmost.
    private func dispatchPostInsertionActionAfterPasteReceipt(
        _ key: SettingsStore.SpokenSendKey,
        anchor: PasteReceiptAnchor,
        clipboardGeneration: UInt64?,
        beforePostInsertionAction: (@MainActor () async -> Void)?,
        isOutputValid: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let bundleIdentifier = anchor.bundleIdentifier
        func suppress(_ reason: String) -> Bool {
            DebugLogger.shared.info("SPOKEN_SEND paste_receipt suppressed reason=\(reason) app=\(bundleIdentifier)", source: "TypingService")
            return false
        }
        guard let clipboardGeneration else { return suppress("no_clipboard_delivery") }
        guard await PasteDeliveryCoordinator.shared.waitForReadReceipt(
            generation: clipboardGeneration,
            timeout: Self.pasteReceiptSendTimeout
        ) else { return suppress("no_read_receipt") }
        guard await Self.preparePostInsertionAction(wait: beforePostInsertionAction, isOutputValid: isOutputValid) else {
            return suppress("cancelled")
        }
        guard await self.waitForPhysicalModifiersToRelease(timeout: 2) else { return suppress("modifiers_held") }
        guard isOutputValid() else { return suppress("cancelled") }
        if let change = Self.pasteReceiptDestinationChange(anchor) { return suppress(change) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard isOutputValid() else { return suppress("cancelled") }
        if let change = Self.pasteReceiptDestinationChange(anchor) { return suppress(change) }
        guard self.postReturnKeyToSession(key) else { return suppress("event_failed") }
        DebugLogger.shared.info("SPOKEN_SEND paste_receipt dispatched app=\(bundleIdentifier)", source: "TypingService")
        return true
    }

    private nonisolated static let pasteReceiptSendTimeout: TimeInterval = 1.0

    /// Posts like the paste command: to the frontmost app through the session tap,
    /// because the target PID can be unknown when Accessibility exposes no focus.
    private func postReturnKeyToSession(_ key: SettingsStore.SpokenSendKey) -> Bool {
        let returnKeyCode = CGKeyCode(kVK_Return)
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: returnKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: returnKeyCode, keyDown: false)
        else { return false }
        keyDown.flags = key.eventFlags
        keyUp.flags = key.eventFlags
        keyDown.setIntegerValueField(.eventSourceUserData, value: Self.synthesizedEventUserData)
        keyUp.setIntegerValueField(.eventSourceUserData, value: Self.synthesizedEventUserData)
        keyDown.post(tap: .cgSessionEventTap)
        keyUp.post(tap: .cgSessionEventTap)
        return true
    }

    /// Called after insertion, before rechecking focus and dispatching the send key.
    static func preparePostInsertionAction(
        wait: (@MainActor () async -> Void)?,
        isOutputValid: @MainActor () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled, isOutputValid() else { return false }
        await wait?()
        return !Task.isCancelled && isOutputValid()
    }

    private func bench(_ message: @autoclosure () -> String) {
        DebugLogger.shared.benchmark("TYPING_BENCH", message: message(), source: "TypingBenchmark")
    }

    private func recordInsertionLatency(
        path: AnalyticsInsertionPath,
        result: TextDeliveryResult,
        requestedAt: TimeInterval,
        textReadyAt: TimeInterval?,
        toggleStopRequestedAt: TimeInterval?,
        completedAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        DebugLogger.shared.info(
            "TEXT_DELIVERY path=\(path.rawValue) result=\(String(describing: result)) elapsedMs=\(max(0, Self.elapsedMs(from: requestedAt, to: completedAt)))",
            source: "TypingService"
        )
        guard let outcome = Self.analyticsOutcome(for: result) else { return }
        let isClipboardDispatch = outcome == .dispatched &&
            (path == .clipboard || path == .clipboardFallback)
        AnalyticsService.shared.recordInsertionLatency(
            path: path,
            outcome: outcome,
            requestMilliseconds: max(0, Self.elapsedMs(from: requestedAt, to: completedAt)),
            readyMilliseconds: textReadyAt.map {
                max(0, Self.elapsedMs(from: $0, to: completedAt))
            },
            toggleStopMilliseconds: isClipboardDispatch ? toggleStopRequestedAt.map {
                max(0, Self.elapsedMs(from: $0, to: completedAt))
            } : nil
        )
    }

    /// Bounded off-main read-back always records diagnostics. The preference-controlled card
    /// remains separate, so turning alerts off cannot hide evidence of a miss.
    private func verifyPasteLanded(_ text: String, before: PasteVerifier.Snapshot, postedAt: TimeInterval, evidence: PasteRecoveryEvidence) {
        let pipelineID = DebugLogger.pipelineID
        Task.detached(priority: .utility) {
            await DebugLogger.$pipelineID.withValue(pipelineID) {
                let startedAt = postedAt
                var verdict = await PasteVerifier.verify(before: before, pastedText: text)
                if case .notLanded = verdict, PasteVerifier.userActedAfterPaste(
                    secondsSinceLastInput: PasteVerifier.secondsSinceLastUserInput(),
                    secondsSincePaste: ProcessInfo.processInfo.systemUptime - startedAt
                ) {
                    verdict = .unknown(reason: "user_input_after_paste")
                }
                let app = NSRunningApplication(processIdentifier: before.pid)?.bundleIdentifier ?? "pid\(before.pid)"
                DebugLogger.shared.info(
                    "PASTE_VERIFY \(verdict.logDescription) app=\(app) before[\(before.summary)] " +
                        "elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000).rounded()))",
                    source: "TypingService"
                )
                if case .unknown = verdict {
                    let remaining = PasteVerifier.totalDecisionDelay - (ProcessInfo.processInfo.systemUptime - startedAt)
                    if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                    guard !Task.isCancelled else { return }
                }
                let completedVerdict = verdict
                await MainActor.run { evidence.verified(completedVerdict) }
            }
        }
    }

    private static func analyticsOutcome(for result: TextDeliveryResult) -> AnalyticsInsertionOutcome? {
        switch result {
        case .cancelled:
            nil
        case .commandPosted:
            .dispatched
        case let .recoverableFailure(failure):
            switch failure {
            case .emptyText: .emptyText
            case .accessibilityNotTrusted: .accessibilityNotTrusted
            case .clipboardSnapshotFailed: .clipboardSnapshotFailed
            case .clipboardWriteFailed: .clipboardWriteFailed
            case .pasteCommandFailed: .pasteCommandFailed
            case .targetUnavailable: .targetUnavailable
            case .targetRestoreFailed: .targetRestoreFailed
            case .noEditableTarget: .noEditableTarget
            case .pasteNotLanded: .pasteNotLanded
            }
        }
    }

    private static func elapsedMs(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }

    private static func elapsedMs(from start: TimeInterval, to end: TimeInterval) -> Int {
        Int(((end - start) * 1000).rounded())
    }

    // MARK: - Internal insertion pipeline

    private func insertTextDirectlyOffMain(_ text: String, preferredTargetPID: pid_t?, isOutputValid: @escaping @MainActor () -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            Self.directInsertionQueue.async {
                let valid = DispatchQueue.main.sync { MainActor.assumeIsolated { isOutputValid() } }
                guard valid else { continuation.resume(returning: false); return }
                continuation.resume(
                    returning: self.insertTextDirectly(text, preferredTargetPID: preferredTargetPID, isOutputValid: {
                        DispatchQueue.main.sync { MainActor.assumeIsolated { isOutputValid() } }
                    })
                )
            }
        }
    }

    nonisolated static func attemptDirectInsertion(isOutputValid: () -> Bool, insert: () -> Bool) -> Bool {
        guard isOutputValid() else { return false }
        return insert()
    }

    private nonisolated func insertTextDirectly(_ text: String, preferredTargetPID: pid_t?, isOutputValid: () -> Bool) -> Bool {
        self.log("[TypingService] insertTextInstantly called with \(text.count) characters")
        self.log("[TypingService] Attempting to type text: \"\(text.prefix(50))\(text.count > 50 ? "..." : "")\"")

        if let preferredTargetPID, preferredTargetPID > 0 {
            self.log("[TypingService] Experimental Direct Typing mode: trying preferred PID unicode insertion first")
            if Self.attemptDirectInsertion(isOutputValid: isOutputValid, insert: { self.insertTextBulkInstant(text, targetPID: preferredTargetPID, isOutputValid: isOutputValid) }) {
                self.log("[TypingService] SUCCESS: Preferred PID CGEvent insertion completed")
                return true
            }
            self.log("[TypingService] Preferred PID CGEvent insertion failed, continuing fallback pipeline")
        }

        guard isOutputValid() else { return false }

        // Get frontmost app info
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            self.log("[TypingService] Target app: \(frontApp.localizedName ?? "Unknown") (\(frontApp.bundleIdentifier ?? "Unknown"))")
        } else {
            self.log("[TypingService] WARNING: Could not get frontmost application")
        }

        // Determine the actual focused element + owning PID (more reliable than "frontmost app" for floating launchers)
        let focusInfo = self.getSystemFocusedElementAndPID()
        if let focusedPID = focusInfo?.pid {
            self.log("[TypingService] Focused AX element PID: \(focusedPID)")
        } else {
            self.log("[TypingService] WARNING: Could not determine focused AX element PID")
        }
        Self.logFocusState("[TypingService] Before insertion pipeline")

        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            self.log("[TypingService] Frontmost PID: \(frontPID)")
        }

        // Check if we have permission to create events
        self.log("[TypingService] Accessibility trusted: \(AXIsProcessTrusted())")

        // Primary: Try CGEvent unicode insertion, targeting the focused PID when available
        // This is the most reliable method for Terminals, Electron apps (Discord, VSCode), etc.
        if let focusedPID = focusInfo?.pid {
            self.log("[TypingService] Trying CGEvent insertion targeting focused PID \(focusedPID)")
            if Self.attemptDirectInsertion(isOutputValid: isOutputValid, insert: { self.insertTextBulkInstant(text, targetPID: focusedPID, isOutputValid: isOutputValid) }) {
                self.log("[TypingService] SUCCESS: CGEvent focused-PID insertion completed")
                return true
            }
        }

        // Secondary: Try Accessibility insertion into the actual focused element
        self.log("[TypingService] Trying Accessibility focused-element insertion")
        if Self.attemptDirectInsertion(isOutputValid: isOutputValid, insert: { self.insertTextViaAccessibility(text, isOutputValid: isOutputValid) }) {
            self.log("[TypingService] SUCCESS: Accessibility insertion completed")
            return true
        }

        // HID Fallback if PID targeting failed
        if focusInfo?.pid == nil {
            self.log("[TypingService] No focused PID available, trying HID CGEvent insertion")
            if Self.attemptDirectInsertion(isOutputValid: isOutputValid, insert: { self.insertTextBulkHIDInstant(text, isOutputValid: isOutputValid) }) {
                self.log("[TypingService] SUCCESS: CGEvent HID insertion completed")
                return true
            }
        }

        return false
    }

    private static let physicalModifierKeys: [(name: String, code: CGKeyCode)] = [
        ("cmd", CGKeyCode(kVK_Command)), ("rcmd", CGKeyCode(kVK_RightCommand)),
        ("shift", CGKeyCode(kVK_Shift)), ("rshift", CGKeyCode(kVK_RightShift)),
        ("opt", CGKeyCode(kVK_Option)), ("ropt", CGKeyCode(kVK_RightOption)),
        ("ctrl", CGKeyCode(kVK_Control)), ("rctrl", CGKeyCode(kVK_RightControl)),
        ("fn", CGKeyCode(kVK_Function)),
    ]

    private static func heldPhysicalModifiers() -> [String] {
        self.physicalModifierKeys
            .filter { CGEventSource.keyState(.hidSystemState, key: $0.code) }
            .map(\.name)
    }

    /// Reads the modifier keys themselves. The session flag state is not
    /// reliable here: the synthesized Cmd+V paste can leave Command reported
    /// as held until the next real event, which used to time this wait out.
    private func waitForPhysicalModifiersToRelease(timeout: TimeInterval) async -> Bool {
        let startedAt = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - startedAt < timeout {
            if Self.heldPhysicalModifiers().isEmpty {
                return true
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        DebugLogger.shared.warning(
            "Post-insertion send suppressed: modifiers still held after \(Int(timeout * 1000))ms held=\(Self.heldPhysicalModifiers()) sessionFlags=\(CGEventSource.flagsState(.combinedSessionState).rawValue)",
            source: "TypingService"
        )
        return false
    }

    private func postReturnKey(_ key: SettingsStore.SpokenSendKey, targetPID: pid_t) async -> Bool {
        let returnKeyCode = CGKeyCode(kVK_Return)
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: returnKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: returnKeyCode, keyDown: false)
        else {
            return false
        }

        keyDown.flags = key.eventFlags
        keyUp.flags = key.eventFlags
        keyDown.setIntegerValueField(.eventSourceUserData, value: Self.synthesizedEventUserData)
        keyUp.setIntegerValueField(.eventSourceUserData, value: Self.synthesizedEventUserData)
        keyDown.postToPid(targetPID)
        try? await Task.sleep(nanoseconds: 10_000_000)
        keyUp.postToPid(targetPID)
        return true
    }

    private nonisolated static let cgEventUnicodeChunkSize = 200

    private nonisolated static func copyAXElementAttribute(from element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard result == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private nonisolated static func stringAXAttribute(from element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard result == .success else { return nil }
        return value as? String
    }

    private nonisolated static func currentFocusDebugDescription() -> String {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef else {
            return "focusedElement=unavailable result=\(result.rawValue)"
        }
        guard CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID() else {
            return "focusedElement=unexpectedType"
        }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let role = Self.stringAXAttribute(from: element, attribute: kAXRoleAttribute as CFString) ?? "unknown"
        let subrole = Self.stringAXAttribute(from: element, attribute: kAXSubroleAttribute as CFString) ?? "none"
        let title = Self.stringAXAttribute(from: element, attribute: kAXTitleAttribute as CFString) ?? "none"
        let description = Self.stringAXAttribute(from: element, attribute: kAXDescriptionAttribute as CFString) ?? "none"
        return "focusedPID=\(pid) role=\(role) subrole=\(subrole) title=\(title) description=\(description)"
    }

    private nonisolated static func logFocusState(_ prefix: String) {
        guard self.isLoggingEnabled else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let description = self.currentFocusDebugDescription()
        let finishedAt = ProcessInfo.processInfo.systemUptime
        let elapsedMs = Int(((finishedAt - startedAt) * 1000).rounded())
        self.emitDebugLog(
            "\(prefix) | \(description)",
            focusTiming: "TYPING_BENCH t=\(finishedAt) focus_debug_query elapsedMs=\(elapsedMs)"
        )
    }

    private nonisolated static func emitDebugLog(_ message: String, focusTiming: String? = nil) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                DebugLogger.shared.debug(message, source: "TypingService")
                if let focusTiming {
                    DebugLogger.shared.info(focusTiming, source: "TypingBenchmark")
                }
            }
        } else {
            DispatchQueue.main.async {
                DebugLogger.shared.debug(message, source: "TypingService")
                if let focusTiming {
                    DebugLogger.shared.info(focusTiming, source: "TypingBenchmark")
                }
            }
        }
    }

    private nonisolated static func isCurrentlyFocusedElement(_ expectedElement: AXUIElement, expectedPID: pid_t) -> Bool {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWideElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedElementRef
        )
        guard result == .success, let focusedElementRef else { return false }
        guard CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID() else { return false }

        let currentElement = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        if CFEqual(currentElement, expectedElement) { return true }

        var currentPID: pid_t = 0
        AXUIElementGetPid(currentElement, &currentPID)
        guard currentPID == expectedPID else { return false }

        var currentRoleRef: CFTypeRef?
        let roleResult = AXUIElementCopyAttributeValue(
            currentElement,
            kAXRoleAttribute as CFString,
            &currentRoleRef
        )
        guard roleResult == .success, let currentRole = currentRoleRef as? String else { return false }
        return ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXWebArea", "AXGroup"].contains(currentRole)
    }

    private nonisolated func insertTextBulkInstant(_ text: String, targetPID: pid_t, isOutputValid: () -> Bool) -> Bool {
        self.log("[TypingService] Starting chunked bulk CGEvent insertion (NO CLIPBOARD) to PID \(targetPID)")

        guard targetPID > 0 else {
            self.log("[TypingService] ERROR: Invalid target PID \(targetPID)")
            return false
        }

        let utf16Array = Array(text.utf16)
        self.log("[TypingService] Converting \(text.count) characters to CGEvents (UTF16 count \(utf16Array.count))")

        return self.postUnicodeChunks(utf16Array, destinationDescription: "PID \(targetPID)", isOutputValid: isOutputValid) { event in
            event.postToPid(targetPID)
        }
    }

    private nonisolated func insertTextBulkHIDInstant(_ text: String, isOutputValid: () -> Bool) -> Bool {
        self.log("[TypingService] Starting chunked bulk CGEvent insertion via HID (NO PID)")

        let utf16Array = Array(text.utf16)

        return self.postUnicodeChunks(utf16Array, destinationDescription: "HID tap", isOutputValid: isOutputValid) { event in
            event.post(tap: .cghidEventTap)
        }
    }

    private nonisolated func postUnicodeChunks(
        _ utf16Array: [UInt16],
        destinationDescription: String,
        isOutputValid: () -> Bool,
        post: (CGEvent) -> Void
    ) -> Bool {
        guard utf16Array.isEmpty == false else { return true }

        let chunkCount: Int = utf16Array.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return 0 }

            var chunkStart = 0
            var chunkCount = 0
            while chunkStart < buffer.count {
                let chunkEnd = Self.unicodeChunkEnd(in: utf16Array, start: chunkStart)
                let chunkLength = chunkEnd - chunkStart

                guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
                else {
                    self.log("[TypingService] ERROR: Failed to create unicode chunk CGEvents")
                    return -1
                }

                let chunkPointer = baseAddress.advanced(by: chunkStart)
                keyDown.keyboardSetUnicodeString(stringLength: chunkLength, unicodeString: chunkPointer)
                keyUp.keyboardSetUnicodeString(stringLength: chunkLength, unicodeString: chunkPointer)

                guard isOutputValid() else { return -1 }
                post(keyDown)
                post(keyUp)

                chunkStart = chunkEnd
                chunkCount += 1
            }
            return chunkCount
        }

        guard chunkCount >= 0 else { return false }

        self.log("[TypingService] Posted \(chunkCount) unicode CGEvent chunk(s) to \(destinationDescription) with chunkSize=\(Self.cgEventUnicodeChunkSize) interChunkDelayMs=0")
        return true
    }

    private nonisolated static func unicodeChunkEnd(in utf16Array: [UInt16], start: Int) -> Int {
        var end = min(start + Self.cgEventUnicodeChunkSize, utf16Array.count)
        if end < utf16Array.count,
           end > start,
           Self.isHighSurrogate(utf16Array[end - 1]),
           Self.isLowSurrogate(utf16Array[end])
        {
            end -= 1
        }
        return max(end, start + 1)
    }

    private nonisolated static func isHighSurrogate(_ value: UInt16) -> Bool {
        (0xd800...0xdbff).contains(value)
    }

    private nonisolated static func isLowSurrogate(_ value: UInt16) -> Bool {
        (0xdc00...0xdfff).contains(value)
    }

    private nonisolated func insertTextViaAccessibility(_ text: String, isOutputValid: () -> Bool) -> Bool {
        self.log("[TypingService] Starting Accessibility API insertion")

        // Try multiple strategies to find text input element

        // Strategy 1: Get focused element directly (system-wide)
        self.log("[TypingService] Strategy 1: Getting focused UI element...")
        if let textElement = getFocusedTextElement() {
            self.log("[TypingService] Found focused text element")
            if self.tryAllTextInsertionMethods(textElement, text, isOutputValid: isOutputValid) {
                return true
            }
        }

        guard isOutputValid() else { return false }

        // Strategy 2: Traverse frontmost app UI hierarchy to find text elements
        self.log("[TypingService] Strategy 2: Traversing app UI hierarchy...")
        if let textElement = findTextElementInFrontmostApp() {
            self.log("[TypingService] Found text element in app hierarchy")
            if self.tryAllTextInsertionMethods(textElement, text, isOutputValid: isOutputValid) {
                return true
            }
        }

        guard isOutputValid() else { return false }

        // Strategy 3: Find element with keyboard focus
        self.log("[TypingService] Strategy 3: Looking for keyboard focus...")
        if let textElement = findKeyboardFocusedElement() {
            self.log("[TypingService] Found keyboard focused element")
            if self.tryAllTextInsertionMethods(textElement, text, isOutputValid: isOutputValid) {
                return true
            }
        }

        self.log("[TypingService] All Accessibility API strategies failed")
        return false
    }

    private nonisolated func getFocusedTextElement() -> AXUIElement? {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElement: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)

        if result == .success, let focusedElement {
            guard CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else { return nil }
            let axElement = unsafeBitCast(focusedElement, to: AXUIElement.self)
            if let role = getElementAttribute(axElement, kAXRoleAttribute as CFString) {
                self.log("[TypingService] Found focused element with role: \(role)")
                return axElement
            }
        } else {
            self.log("[TypingService] Could not get focused UI element - result: \(result.rawValue)")
        }

        return nil
    }

    private nonisolated func findTextElementInFrontmostApp() -> AXUIElement? {
        guard let frontmostApp = NSWorkspace.shared.frontmostApplication else {
            self.log("[TypingService] Could not get frontmost app")
            return nil
        }

        let appElement = AXUIElementCreateApplication(frontmostApp.processIdentifier)
        return self.findTextElementRecursively(appElement, depth: 0, maxDepth: 8)
    }

    private nonisolated func findTextElementRecursively(_ element: AXUIElement, depth: Int, maxDepth: Int) -> AXUIElement? {
        if depth > maxDepth { return nil }

        // Check if this element is a text input element
        if let role = getElementAttribute(element, kAXRoleAttribute as CFString) {
            let textRoles = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXStaticText"]
            if textRoles.contains(role) {
                self.log("[TypingService] Found text element at depth \(depth) with role: \(role)")
                return element
            }
        }

        // Get children and search recursively
        var children: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)

        if result == .success, let childrenArray = children as? [AXUIElement] {
            for child in childrenArray.prefix(10) { // Limit to first 10 children per level
                if let found = findTextElementRecursively(child, depth: depth + 1, maxDepth: maxDepth) {
                    return found
                }
            }
        }

        return nil
    }

    private nonisolated func findKeyboardFocusedElement() -> AXUIElement? {
        guard let frontmostApp = NSWorkspace.shared.frontmostApplication else { return nil }

        let appElement = AXUIElementCreateApplication(frontmostApp.processIdentifier)
        var focusedElement: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement)

        if result == .success, let focusedElement {
            guard CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else { return nil }
            let axElement = unsafeBitCast(focusedElement, to: AXUIElement.self)
            if let role = getElementAttribute(axElement, kAXRoleAttribute as CFString) {
                self.log("[TypingService] Found app-level focused element with role: \(role)")
                return axElement
            }
        }

        return nil
    }

    private nonisolated func tryAllTextInsertionMethods(_ element: AXUIElement, _ text: String, isOutputValid: () -> Bool) -> Bool {
        // Get element info for debugging
        if let role = getElementAttribute(element, kAXRoleAttribute as CFString) {
            self.log("[TypingService] Trying insertion on element with role: \(role)")

            if let title = getElementAttribute(element, kAXTitleAttribute as CFString) {
                self.log("[TypingService] Element title: \(title)")
            }
        }

        self.log("[TypingService] Trying approach 0: Insert at cursor via kAXSelectedTextRangeAttribute + kAXValueAttribute")
        if self.insertTextAtCursorUsingSelectedRange(element, text, isOutputValid: isOutputValid) {
            return true
        }

        // Try multiple approaches for text insertion
        self.log("[TypingService] Trying approach 1: Direct kAXValueAttribute")
        if self.setTextViaValue(element, text, isOutputValid: isOutputValid) {
            return true
        }

        self.log("[TypingService] Trying approach 2: kAXSelectedTextAttribute (replace selection)")
        if self.setTextViaSelection(element, text, isOutputValid: isOutputValid) {
            return true
        }

        self.log("[TypingService] Trying approach 3: Insert text at insertion point")
        if self.insertTextAtInsertionPoint(element, text, isOutputValid: isOutputValid) {
            return true
        }

        return false
    }

    private nonisolated func getElementAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        if result == .success, let stringValue = value as? String {
            return stringValue
        }
        return nil
    }

    private nonisolated func getSystemFocusedElementAndPID() -> (element: AXUIElement, pid: pid_t)? {
        let systemWideElement = AXUIElementCreateSystemWide()
        var focusedElementRef: CFTypeRef?

        let result = AXUIElementCopyAttributeValue(systemWideElement, kAXFocusedUIElementAttribute as CFString, &focusedElementRef)
        guard result == .success, let focusedElementRef else { return nil }
        guard CFGetTypeID(focusedElementRef) == AXUIElementGetTypeID() else { return nil }

        let element = unsafeBitCast(focusedElementRef, to: AXUIElement.self)
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid > 0 else { return nil }
        return (element: element, pid: pid)
    }

    private nonisolated func getElementStringValue(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        guard result == .success, let str = value as? String else { return nil }
        return str
    }

    private nonisolated func getSelectedTextRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value)
        guard result == .success, let axValue = value else { return nil }
        guard CFGetTypeID(axValue) == AXValueGetTypeID() else { return nil }

        var range = CFRange()
        let ok = AXValueGetValue(unsafeBitCast(axValue, to: AXValue.self), .cfRange, &range)
        return ok ? range : nil
    }

    private func captureFocusedTextSnapshot() -> FocusedTextSnapshot? {
        guard let focusInfo = self.getSystemFocusedElementAndPID() else { return nil }
        let value = self.getElementStringValue(focusInfo.element)
        let selectedRange = self.getSelectedTextRange(focusInfo.element)
        let bundleIdentifier = NSRunningApplication(processIdentifier: focusInfo.pid)?.bundleIdentifier
        // Only query app scripting if Accessibility did not already provide both value and selection.
        let appScriptSnapshot = (value == nil || selectedRange == nil)
            ? Self.captureAppScriptTextSnapshot(forBundleIdentifier: bundleIdentifier)
            : nil
        return FocusedTextSnapshot(
            pid: focusInfo.pid,
            bundleIdentifier: bundleIdentifier,
            value: value,
            selectedRange: selectedRange,
            appScriptValue: appScriptSnapshot?.value,
            appScriptSelectedRange: appScriptSnapshot?.selectedRange
        )
    }

    private func captureTextBeforeCursorInFocusedField() -> String {
        guard let snapshot = self.captureFocusedTextSnapshot() else { return "" }

        if let scriptValue = snapshot.appScriptValue,
           let scriptRange = snapshot.appScriptSelectedRange
        {
            return Self.prefix(in: scriptValue, before: scriptRange.location)
        }

        if let value = snapshot.value,
           let selectedRange = snapshot.selectedRange
        {
            return Self.prefix(in: value, before: selectedRange.location)
        }

        return ""
    }

    private static func prefix(in text: String, before location: Int) -> String {
        let nsText = text as NSString
        let safeLocation = max(0, min(location, nsText.length))
        guard safeLocation > 0 else { return "" }
        return nsText.substring(with: NSRange(location: 0, length: safeLocation))
    }

    private struct AppScriptTextSnapshot {
        let value: String?
        let selectedRange: CFRange?
    }

    private nonisolated static func captureAppScriptTextSnapshot(forBundleIdentifier bundleIdentifier: String?) -> AppScriptTextSnapshot? {
        switch bundleIdentifier {
        case "com.apple.dt.Xcode":
            return self.captureXcodeScriptSnapshot()
        default:
            return nil
        }
    }

    private nonisolated static func captureXcodeScriptSnapshot() -> AppScriptTextSnapshot? {
        guard let value = runAppleScript("""
        tell application "Xcode"
            if (count of source documents) is 0 then return ""
            return text of source document 1
        end tell
        """) else {
            return nil
        }

        let selectedRange = Self.runAppleScript("""
        tell application "Xcode"
            if (count of source documents) is 0 then return ""
            return selected character range of source document 1
        end tell
        """).flatMap(Self.parseAppleScriptRange)

        return AppScriptTextSnapshot(value: value, selectedRange: selectedRange)
    }

    private nonisolated static func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            if Self.isLoggingEnabled {
                Self.emitDebugLog("[TypingService] AppleScript verification failed: \(error)")
            }
            return nil
        }
        return result.stringValue
    }

    private nonisolated static func parseAppleScriptRange(_ rawValue: String) -> CFRange? {
        let components = rawValue
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard components.count == 2 else { return nil }
        let start = max(0, components[0] - 1)
        let end = max(start, components[1] - 1)
        return CFRange(location: start, length: end - start)
    }

    private nonisolated func insertTextAtCursorUsingSelectedRange(_ element: AXUIElement, _ text: String, isOutputValid: () -> Bool) -> Bool {
        guard let currentValue = self.getElementStringValue(element) else {
            self.log("[TypingService] Cursor insert failed: could not read kAXValueAttribute")
            return false
        }
        guard var range = self.getSelectedTextRange(element) else {
            self.log("[TypingService] Cursor insert failed: could not read kAXSelectedTextRangeAttribute")
            return false
        }

        // CFRange is in UTF16 units. Use NSString to apply NSRange safely.
        let currentNSString = currentValue as NSString
        let maxLen = currentNSString.length

        let safeLoc = max(0, min(range.location, maxLen))
        let safeLen = max(0, min(range.length, maxLen - safeLoc))
        range = CFRange(location: safeLoc, length: safeLen)

        let mutable = NSMutableString(string: currentValue)
        mutable.replaceCharacters(in: NSRange(location: range.location, length: range.length), with: text)
        let newValue = mutable as String

        guard isOutputValid() else { return false }
        let setResult = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, newValue as CFString)
        guard setResult == .success else {
            self.log("[TypingService] Cursor insert failed: setting kAXValueAttribute error \(setResult.rawValue)")
            return false
        }

        // Move caret to just after inserted text (best-effort)
        let insertedLen = (text as NSString).length
        var newRange = CFRange(location: range.location + insertedLen, length: 0)
        if isOutputValid(), let axRange = AXValueCreate(.cfRange, &newRange) {
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange)
        }

        self.log("[TypingService] SUCCESS: Inserted text using selected range + value")
        return true
    }

    /// Why is it working now? And why is it not working now?
    private nonisolated func setTextViaValue(_ element: AXUIElement, _ text: String, isOutputValid: () -> Bool) -> Bool {
        let cfText = text as CFString
        guard isOutputValid() else { return false }
        let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, cfText)

        if result == .success {
            self.log("[TypingService] SUCCESS: Set text via kAXValueAttribute")
            return true
        } else {
            self.log("[TypingService] FAILED: kAXValueAttribute - error: \(result.rawValue)")
            return false
        }
    }

    private nonisolated func setTextViaSelection(_ element: AXUIElement, _ text: String, isOutputValid: () -> Bool) -> Bool {
        // Replace the current selection in one write; never erase it first.
        let cfText = text as CFString
        guard isOutputValid() else { return false }
        let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, cfText)

        if result == .success {
            self.log("[TypingService] SUCCESS: Set text via kAXSelectedTextAttribute")
            return true
        } else {
            self.log("[TypingService] FAILED: kAXSelectedTextAttribute - error: \(result.rawValue)")
            return false
        }
    }

    private nonisolated func insertTextAtInsertionPoint(_ element: AXUIElement, _ text: String, isOutputValid: () -> Bool) -> Bool {
        // Try to get the insertion point
        var insertionPoint: CFTypeRef?
        let getResult = AXUIElementCopyAttributeValue(element, kAXInsertionPointLineNumberAttribute as CFString, &insertionPoint)
        self.log("[TypingService] Get insertion point result: \(getResult.rawValue)")

        // Try to insert text using parameterized attribute
        let cfText = text as CFString
        guard isOutputValid() else { return false }
        let result = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, cfText)

        if result == .success {
            self.log("[TypingService] SUCCESS: Inserted text at insertion point")
            return true
        } else {
            self.log("[TypingService] FAILED: Insertion point method - error: \(result.rawValue)")
            return false
        }
    }
}

/// Records every physical key press and click in other apps while a Spoken Send paste-receipt
/// fallback is pending, so any focus change inside the target app can be detected. Only event
/// times are kept, never keys. FluidVoice's own synthesized events are skipped by their marker.
@MainActor
final class PasteReceiptInputMonitor {
    static let shared = PasteReceiptInputMonitor()

    private var monitor: Any?
    private(set) var keyDownTimes: [TimeInterval] = []
    private(set) var mouseDownTimes: [TimeInterval] = []

    var isRunning: Bool { self.monitor != nil }

    func start() {
        self.stop()
        self.keyDownTimes = []
        self.mouseDownTimes = []
        self.monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == TypingService.synthesizedEventUserData { return }
            let isKey = event.type == .keyDown
            let time = event.timestamp
            MainActor.assumeIsolated {
                guard let self else { return }
                if isKey {
                    if self.keyDownTimes.count < 64 { self.keyDownTimes.append(time) }
                } else if self.mouseDownTimes.count < 64 {
                    self.mouseDownTimes.append(time)
                }
            }
        }
    }

    func stop() {
        if let monitor = self.monitor { NSEvent.removeMonitor(monitor) }
        self.monitor = nil
    }
}
