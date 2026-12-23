import ApplicationServices
@testable import FluidVoice_Debug
import XCTest

@MainActor
final class DictationContextCaptureTests: XCTestCase {
    func testContextDefaultsOffAndDoesNotStartCaptureWhileDisabled() {
        let key = "DictationScreenContextEnabled"
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        let settings = SettingsStore.shared
        XCTAssertFalse(settings.dictationScreenContextEnabled)
        settings.dictationScreenContextEnabled = true
        XCTAssertTrue(settings.dictationScreenContextEnabled)
        settings.dictationScreenContextEnabled = false
        XCTAssertNil(DictationContextCapture.start(target: self.target(), textBeforeCursor: "private", settings: settings))
    }

    func testDisabledContextReadsNeitherCursorNorScreen() async {
        let request = self.request(isEnabled: false)
        let context = await DictationContextReader.read(request) { _, _ in
            XCTFail("Screen context Off must prevent screenshots")
            return ["unexpected screen text"]
        }
        XCTAssertNil(context)
    }

    func testEnabledContextAutomaticallyUsesOCRWhenAppTextIsMissing() async {
        let request = DictationContextReader.Request(
            pid: 999_999,
            bundleID: "test.context",
            window: AXUIElementCreateApplication(999_999),
            element: nil,
            textBeforeCursor: "Known cursor text",
            isEnabled: true
        )
        let context = await DictationContextReader.read(request) { _, window in
            XCTAssertNotNil(window)
            return ["A name from the target window"]
        }
        XCTAssertEqual(context?.textBeforeCursor, "Known cursor text")
        XCTAssertEqual(context?.screenText, ["A name from the target window"])
    }

    func testMissingCapturedWindowNeverFallsBackToAnotherWindow() async {
        let context = await DictationContextReader.read(self.request(isEnabled: true)) { _, _ in
            XCTFail("A missing target window must not fall back to another window")
            return ["unexpected screen text"]
        }
        XCTAssertNil(context?.screenText)
    }

    func testPasswordManagerDropsCursorAndScreenContext() async {
        let context = await DictationContextReader.read(self.request(bundleID: "com.1password", isEnabled: true)) { _, _ in
            XCTFail("Private apps must not invoke OCR")
            return []
        }
        XCTAssertNil(context)
    }

    func testEditModeWindowReadUsesOCRPositionsWhenAppTextIsMissing() async {
        let request = DictationContextReader.Request(
            pid: 999_999,
            bundleID: "test.context",
            window: AXUIElementCreateApplication(999_999),
            element: nil,
            textBeforeCursor: nil,
            isEnabled: true
        )
        let line = EditModeWindowLine(text: "Friday at 7:30", x: 10, y: 20, width: 100, height: 14)
        let context = await DictationContextReader.readWindowLines(request) { _, _ in [line] }
        XCTAssertEqual(context?.windowLines, [line])
        XCTAssertNil(context?.screenText)
    }

    func testEditModeWindowReadSkipsPasswordManagersAndMissingWindows() async {
        let privateApp = await DictationContextReader.readWindowLines(self.request(bundleID: "com.1password", isEnabled: true)) { _, _ in
            XCTFail("Private apps must not invoke OCR")
            return []
        }
        XCTAssertNil(privateApp)
        let noWindow = await DictationContextReader.readWindowLines(self.request(isEnabled: true)) { _, _ in
            XCTFail("A missing target window must not fall back to another window")
            return []
        }
        XCTAssertNil(noWindow)
    }

    func testEditModeWindowLinesKeepNumbersAndRepeatsButNotOverlappingCopies() {
        var lines = EditModeWindowLines()
        let frame = CGRect(x: 10, y: 20, width: 200, height: 20)
        lines.add("$42.10", frame: frame)
        lines.add("$42.10", frame: frame.insetBy(dx: 2, dy: 2)) // A link and the text inside it.
        lines.add("$42.10", frame: frame.offsetBy(dx: 0, dy: 100)) // Another row of a table.
        lines.add("•", frame: frame.offsetBy(dx: 0, dy: 200))
        XCTAssertEqual(lines.lines.map(\.text), ["$42.10", "$42.10"])
        XCTAssertEqual(lines.lines.map(\.y), [20, 120])
    }

    func testEditModeWindowLinesSplitAnElementIntoRowsAndKeepTitlesAtTheTop() {
        var lines = EditModeWindowLines()
        lines.add("one\ntwo", frame: CGRect(x: 0, y: 100, width: 300, height: 40))
        XCTAssertEqual(lines.lines.map(\.y), [100, 120])
        XCTAssertEqual(lines.lines.map(\.height), [20, 20])

        var window = EditModeWindowLines()
        window.add("Inbox - Mail", frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        XCTAssertEqual(window.lines.map(\.y), [0])
        XCTAssertEqual(window.lines.map(\.height), [40])
    }

    func testEditModeWindowLinesStopAtTheirCaps() {
        var lines = EditModeWindowLines()
        for row in 0..<(EditModeWindowLines.maxLines + 10) {
            lines.add("row \(row)", frame: CGRect(x: 0, y: row * 20, width: 100, height: 20))
        }
        XCTAssertEqual(lines.lines.count, EditModeWindowLines.maxLines)

        var long = EditModeWindowLines()
        let text = String(repeating: "word ", count: EditModeWindowLines.maxLineCharacters)
        for row in 0..<100 {
            long.add("\(row) \(text)", frame: CGRect(x: 0, y: row * 20, width: 100, height: 20))
        }
        XCTAssertTrue(long.isFull)
        XCTAssertEqual(long.lines.first?.text.count, EditModeWindowLines.maxLineCharacters)
        XCTAssertLessThan(long.lines.count, 100)
    }

    func testEditModeReadsTheScreenUntilTurnedOff() {
        let key = "EditModeReadsScreen"
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        XCTAssertTrue(SettingsStore.shared.editModeReadsScreen)
        SettingsStore.shared.editModeReadsScreen = false
        XCTAssertFalse(SettingsStore.shared.editModeReadsScreen)
    }

    func testCursorContextIsBounded() async {
        let request = DictationContextReader.Request(
            pid: 999_999,
            bundleID: "test.context",
            window: nil,
            element: nil,
            textBeforeCursor: String(repeating: "a", count: 2100) + "end",
            isEnabled: true
        )
        let context = await DictationContextReader.read(request)
        XCTAssertEqual(context?.textBeforeCursor?.count, 2000)
        XCTAssertTrue(context?.textBeforeCursor?.hasSuffix("end") == true)
    }

    func testOCRSelectsOnlyTheMatchingAppWindow() {
        let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
        let windows = [
            self.windowInfo(id: 1, pid: 999, frame: frame),
            self.windowInfo(id: 2, frame: frame.offsetBy(dx: 200, dy: 0)),
            self.windowInfo(id: 3, frame: frame, layer: 1),
            self.windowInfo(id: 4, frame: frame),
        ]
        XCTAssertEqual(DictationContextReader.windowID(pid: 101, frame: frame, windows: windows), 4)
    }

    func testOCRSkipsIdenticalWindowsRegardlessOfStackingOrder() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let first = self.windowInfo(id: 1, frame: frame)
        let second = self.windowInfo(id: 2, frame: frame)
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: [first, second]))
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: [second, first]))
    }

    func testOCRSkipsWindowsThatAreAmbiguousWithinBoundsTolerance() {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let windows = [self.windowInfo(id: 1, frame: frame), self.windowInfo(id: 2, frame: frame.offsetBy(dx: 1, dy: 1))]
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: windows))
    }

    func testOCRDoesNotUseAnotherWindowAfterTargetDisappears() {
        let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
        let remaining = [self.windowInfo(id: 2, frame: frame.offsetBy(dx: 200, dy: 0))]
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: remaining))
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: nil, windows: remaining))
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: .zero, windows: remaining))
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: []))
    }

    func testOCRSkipsIncompleteWindowMetadata() {
        let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
        var missingID = self.windowInfo(id: 1, frame: frame)
        missingID.removeValue(forKey: kCGWindowNumber as String)
        var missingBounds = self.windowInfo(id: 2, frame: frame)
        missingBounds.removeValue(forKey: kCGWindowBounds as String)
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: [missingID]))
        XCTAssertNil(DictationContextReader.windowID(pid: 101, frame: frame, windows: [missingBounds]))
    }

    func testShortScrolledFieldIncludesOnlyVisibleWords() {
        let value = "hidden above\nVisible name\nhidden below"
        let range = (value as NSString).range(of: "Visible name")
        XCTAssertEqual(DictationContextReader.textEntryValue(value, visibleRange: CFRange(location: range.location, length: range.length)), "Visible name")
    }

    func testLongScrolledFieldIncludesOnlyVisibleWords() {
        let value = String(repeating: "hidden ", count: 1000) + "Visible name"
        let range = (value as NSString).range(of: "Visible name")
        XCTAssertEqual(DictationContextReader.textEntryValue(value, visibleRange: CFRange(location: range.location, length: range.length)), "Visible name")
    }

    func testVisibleRangeUsesUTF16Offsets() {
        let value = "👋 hidden\nZoë 🐈\nhidden"
        let range = (value as NSString).range(of: "Zoë 🐈")
        XCTAssertEqual(DictationContextReader.textEntryValue(value, visibleRange: CFRange(location: range.location, length: range.length)), "Zoë 🐈")
    }

    func testEmptyOrInvalidVisibleRangeNeverExposesTheFullValue() {
        for range in [
            CFRange(location: 0, length: 0), CFRange(location: -1, length: 1),
            CFRange(location: 0, length: -1), CFRange(location: 99, length: 1),
            CFRange(location: 5, length: Int.max), CFRange(location: Int.max, length: 1),
        ] {
            XCTAssertEqual(DictationContextReader.textEntryValue("hidden text", visibleRange: range), "")
        }
    }

    func testMissingVisibleRangeKeepsOnlyTheBoundedFallback() {
        XCTAssertEqual(DictationContextReader.textEntryValue("Short field", visibleRange: nil), "Short field")
        XCTAssertEqual(DictationContextReader.textEntryValue(String(repeating: "x", count: 4001), visibleRange: nil), "")
    }

    func testReadyContextReturnsAndCancelsItsTimeout() async throws {
        let expected = DictationTypingContext(textBeforeCursor: "ready", screenText: ["visible"])
        let task = Task<DictationTypingContext?, Never> { expected }
        _ = await task.value
        let capture = DictationContextCapture(target: self.target(), task: task)
        let result = await capture.result(timeout: .milliseconds(100))
        XCTAssertEqual(result, expected)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(task.isCancelled, "A finished read must not retain an active timeout")
    }

    func testCancellationBeforeWaitingDropsReadyContext() async {
        let task = Task<DictationTypingContext?, Never> { .init(textBeforeCursor: "stale", screenText: nil) }
        _ = await task.value
        let capture = DictationContextCapture(target: self.target(), task: task)
        capture.cancel()
        let result = await capture.result(timeout: .seconds(1))
        XCTAssertNil(result)
        XCTAssertTrue(task.isCancelled)
    }

    func testTimeoutDropsLateResultAndCancelsReader() async {
        let task = self.delayedRead()
        let capture = DictationContextCapture(target: self.target(), task: task)
        let result = await capture.result(timeout: .milliseconds(10))
        XCTAssertNil(result)
        XCTAssertTrue(task.isCancelled)
        _ = await task.value
    }

    func testCancellingWaiterCancelsReaderWithoutWaitingForTimeout() async {
        let task = self.delayedRead()
        let capture = DictationContextCapture(target: self.target(), task: task)
        let waiter = Task { await capture.result(timeout: .seconds(10)) }
        await Task.yield()
        waiter.cancel()
        let result = await waiter.value
        XCTAssertNil(result)
        XCTAssertTrue(task.isCancelled)
    }

    func testTargetMatchRequiresSameFieldAndWindow() {
        let field = AXUIElementCreateApplication(101)
        let window = AXUIElementCreateApplication(102)
        let original = self.target(window: window, element: field)
        let capture = DictationContextCapture(target: original, task: Task { nil })
        XCTAssertTrue(capture.matches(original))
        XCTAssertTrue(capture.matches(self.target(window: window, element: field)))
        XCTAssertFalse(capture.matches(self.target(window: window, element: AXUIElementCreateApplication(103))))
        XCTAssertFalse(capture.matches(self.target(window: AXUIElementCreateApplication(104), element: field)))
        XCTAssertFalse(capture.matches(self.target(pid: 2, window: window, element: field)))
        XCTAssertFalse(capture.matches(self.target()))
    }

    func testNewCaptureDoesNotReceiveCancelledResult() async {
        let stale = DictationContextCapture(target: self.target(), task: self.delayedRead())
        stale.cancel()
        let expected = DictationTypingContext(textBeforeCursor: "new recording", screenText: nil)
        let current = DictationContextCapture(target: self.target(), task: Task { expected })
        let result = await current.result(timeout: .seconds(1))
        let cancelledResult = await stale.result(timeout: .seconds(1))
        XCTAssertEqual(result, expected)
        XCTAssertNil(cancelledResult)
    }

    func testPermissionRefreshNeverPrompts() async {
        var requests = 0
        let permission = DictationScreenPermissionController(check: { false }, request: {
            requests += 1
            return false
        })
        await permission.refresh()
        XCTAssertTrue(permission.hasChecked)
        XCTAssertFalse(permission.isAllowed)
        XCTAssertEqual(requests, 0)
    }

    func testChangingContextToggleNeverRequestsPermission() async {
        let key = "DictationScreenContextEnabled"
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: key)
        defer {
            if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        let prompted = self.expectation(description: "The feature toggle must never prompt")
        prompted.isInverted = true
        let permission = DictationScreenPermissionController(check: { false }, request: {
            prompted.fulfill()
            return true
        })
        let settings = SettingsStore.shared
        let view = DictationScreenContextSettings(settings: settings, isBusy: false, permission: permission)
        view.enabledBinding.wrappedValue = true
        XCTAssertTrue(settings.dictationScreenContextEnabled)
        await self.fulfillment(of: [prompted], timeout: 0.2)
        XCTAssertFalse(permission.hasChecked)
        XCTAssertFalse(permission.isAllowed)
        view.enabledBinding.wrappedValue = false
        XCTAssertFalse(settings.dictationScreenContextEnabled)
    }

    func testExplicitPermissionActionRequestsMissingAccess() async {
        var requests = 0
        let permission = DictationScreenPermissionController(check: { false }, request: {
            requests += 1
            return true
        })
        await permission.requestIfNeeded { true }
        XCTAssertTrue(permission.isAllowed)
        XCTAssertFalse(permission.isRequesting)
        XCTAssertFalse(permission.requiresSettings)
        XCTAssertEqual(requests, 1)
    }

    func testDeniedPermissionReturnsToAnIdleState() async {
        let permission = DictationScreenPermissionController(check: { false }, request: { false })
        await permission.requestIfNeeded { true }
        XCTAssertTrue(permission.hasChecked)
        XCTAssertFalse(permission.isAllowed)
        XCTAssertFalse(permission.isRequesting)
        XCTAssertTrue(permission.requiresSettings)
    }

    func testGrantedPermissionDoesNotPromptAgain() async {
        let permission = DictationScreenPermissionController(check: { true }, request: {
            XCTFail("An existing grant must not prompt again")
            return false
        })
        await permission.requestIfNeeded { true }
        XCTAssertTrue(permission.isAllowed)
        XCTAssertFalse(permission.requiresSettings)
    }

    func testRequestEligibilityIsRecheckedBeforePrompt() async {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var enabled = true
        let permission = DictationScreenPermissionController(check: {
            started.signal()
            _ = resume.wait(timeout: .now() + 2)
            return false
        }, request: {
            XCTFail("An ineligible action must not show a pending permission request")
            return true
        })
        let request = Task { await permission.requestIfNeeded { enabled } }
        let didStart = await Task.detached { Self.waitForSignal(started) }.value
        XCTAssertTrue(didStart)
        enabled = false
        resume.signal()
        await request.value
        XCTAssertFalse(permission.isAllowed)
        XCTAssertFalse(permission.isRequesting)
    }

    func testReturningFromSystemSettingsUpdatesGrantedStatusWithoutPrompting() async {
        let state = ScreenPermissionCheck()
        var requests = 0
        let permission = DictationScreenPermissionController(check: { state.isAllowed }, request: {
            requests += 1
            return false
        })
        await permission.requestIfNeeded { true }
        XCTAssertTrue(permission.requiresSettings)
        state.isAllowed = true
        await permission.refresh()
        XCTAssertTrue(permission.isAllowed)
        XCTAssertFalse(permission.requiresSettings)
        XCTAssertEqual(requests, 1)
    }

    func testRevokedPermissionRemovesGrantedStatusWithoutPrompting() async {
        let state = ScreenPermissionCheck()
        state.isAllowed = true
        let permission = DictationScreenPermissionController(check: { state.isAllowed }, request: {
            XCTFail("Revoked permission must not trigger an automatic request")
            return true
        })
        await permission.refresh()
        XCTAssertTrue(permission.isAllowed)
        state.isAllowed = false
        await permission.refresh()
        XCTAssertFalse(permission.isAllowed)
        XCTAssertTrue(permission.requiresSettings)
    }

    func testLeavingSettingsCancelsPromptAndAllowsFreshPermissionCheck() async {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let state = ScreenPermissionCheck()
        let permission = DictationScreenPermissionController(check: {
            if state.isAllowed { return true }
            started.signal()
            _ = resume.wait(timeout: .now() + 2)
            return false
        }, request: {
            XCTFail("A cancelled action must not open the permission prompt")
            return true
        })
        let request = Task { await permission.requestIfNeeded { true } }
        let didStart = await Task.detached { Self.waitForSignal(started) }.value
        XCTAssertTrue(didStart)
        request.cancel()
        resume.signal()
        await request.value
        XCTAssertFalse(permission.isRequesting)
        XCTAssertFalse(permission.isAllowed)
        state.isAllowed = true
        await permission.refresh()
        XCTAssertTrue(permission.isAllowed)
    }

    func testRepeatedPermissionActionsProduceOnlyOneRequest() async {
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        var requests = 0
        let permission = DictationScreenPermissionController(check: {
            started.signal()
            _ = resume.wait(timeout: .now() + 2)
            return false
        }, request: {
            requests += 1
            return true
        })
        let first = Task { await permission.requestIfNeeded { true } }
        let didStart = await Task.detached { Self.waitForSignal(started) }.value
        XCTAssertTrue(didStart)
        await permission.requestIfNeeded { true }
        resume.signal()
        await first.value
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(permission.isAllowed)
        XCTAssertFalse(permission.isRequesting)
    }

    func testSearchFindsOCRInExperimentalSettings() {
        let result = SettingsSearchIndex.results(for: "OCR", availability: self.searchAvailability(privateAIAvailable: true)).first
        XCTAssertEqual(result?.target, .dictationScreenContext)
        XCTAssertEqual(result?.section, .experimental)
    }

    func testPublicBuildSearchOmitsFluidIntelligenceContext() {
        let availability = self.searchAvailability(privateAIAvailable: false)
        for query in ["OCR", "screen words", "Fluid Intelligence"] {
            XCTAssertFalse(SettingsSearchIndex.results(for: query, availability: availability).contains { $0.target == .dictationScreenContext })
        }
        XCTAssertTrue(availability.includes(.experimental))
    }

    private func searchAvailability(privateAIAvailable: Bool) -> SettingsSearchAvailability {
        .init(
            microphoneAuthorized: true,
            accessibilityEnabled: true,
            savesTranscriptionHistory: true,
            savesAudioWithTranscriptionHistory: true,
            overlayAtBottom: false,
            privateAIAvailable: privateAIAvailable,
            isSnowfallSeason: false
        )
    }

    private nonisolated static func waitForSignal(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 2) == .success
    }

    func testEditWindowContextIsDroppedWhenDisabled() async {
        let settings = SettingsStore.shared
        let old = settings.editModeReadsScreen
        defer { settings.editModeReadsScreen = old }
        settings.editModeReadsScreen = true
        let expected = DictationTypingContext(textBeforeCursor: nil, screenText: ["captured window"])
        let capture = DictationContextCapture(target: self.target(), task: Task { expected })
        let service = RewriteModeService(captureWindow: { _ in capture })
        service.selectedContextText = "explicit selection"
        service.startReadingWindow(target: self.target())
        settings.editModeReadsScreen = false
        let result = await service.windowContextForRewrite()
        XCTAssertNil(result)
        XCTAssertEqual(service.selectedContextText, "explicit selection")
    }

    func testEditWindowContextIsNotReusedAfterOffThenOn() async {
        let settings = SettingsStore.shared
        let old = settings.editModeReadsScreen
        defer { settings.editModeReadsScreen = old }
        settings.editModeReadsScreen = true
        let capture = DictationContextCapture(target: self.target(), task: Task {
            DictationTypingContext(textBeforeCursor: nil, screenText: ["stale window"])
        })
        let service = RewriteModeService(captureWindow: { _ in capture })
        service.startReadingWindow(target: self.target())
        settings.editModeReadsScreen = false
        settings.editModeReadsScreen = true
        let result = await service.windowContextForRewrite()
        XCTAssertNil(result)
    }

    func testDisablingEditScreenContextCancelsItsTaskWithoutChangingDictation() async {
        let settings = SettingsStore.shared
        let old = settings.editModeReadsScreen
        let dictation = settings.dictationScreenContextEnabled
        defer { settings.editModeReadsScreen = old }
        settings.editModeReadsScreen = true
        let task = self.delayedRead()
        let capture = DictationContextCapture(target: self.target(), task: task)
        let service = RewriteModeService(captureWindow: { _ in capture })
        service.startReadingWindow(target: self.target())
        settings.editModeReadsScreen = false
        service.cancelOutdatedWindowCapture()
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(settings.dictationScreenContextEnabled, dictation)
        let context = await service.windowContextForRewrite()
        XCTAssertNil(context)
    }

    func testEditWindowCaptureDoesNotStartWhileDisabledAndCanRestartFresh() async {
        let settings = SettingsStore.shared
        let old = settings.editModeReadsScreen
        defer { settings.editModeReadsScreen = old }
        settings.editModeReadsScreen = false
        let expected = DictationTypingContext(textBeforeCursor: nil, screenText: ["fresh window"])
        var starts = 0
        let service = RewriteModeService(captureWindow: { target in
            starts += 1
            return DictationContextCapture(target: target, task: Task { expected })
        })
        service.startReadingWindow(target: self.target())
        XCTAssertEqual(starts, 0)
        settings.editModeReadsScreen = true
        service.startReadingWindow(target: self.target())
        // A delayed preference observer must not cancel this new capture.
        service.cancelOutdatedWindowCapture()
        let context = await service.windowContextForRewrite()
        XCTAssertEqual(context, expected)
        XCTAssertEqual(starts, 1)
    }

    private func target(pid: pid_t = 1, window: AXUIElement? = nil, element: AXUIElement? = nil) -> TypingService.RecordingTargetContext {
        .init(id: UUID(), pid: pid, bundleIdentifier: "test.context", window: window, element: element)
    }

    private func windowInfo(id: CGWindowID, pid: pid_t = 101, frame: CGRect, layer: Int = 0) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
        ]
    }

    private func delayedRead() -> Task<DictationTypingContext?, Never> {
        Task {
            try? await Task.sleep(for: .seconds(10))
            return .init(textBeforeCursor: "late result", screenText: nil)
        }
    }

    private func request(bundleID: String = "test.context", isEnabled: Bool) -> DictationContextReader.Request {
        .init(
            pid: 999_999,
            bundleID: bundleID,
            window: nil,
            element: nil,
            textBeforeCursor: "Known cursor text",
            isEnabled: isEnabled
        )
    }
}

private final nonisolated class ScreenPermissionCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = false

    var isAllowed: Bool {
        get { self.lock.withLock { self.allowed } }
        set { self.lock.withLock { self.allowed = newValue } }
    }
}
