import AppKit
import Foundation
import QuartzCore

/// Minimal stub so `CohereV2SpeechModelCatalog.swift` compiles standalone without pulling network code.
enum HuggingFaceModelDownloader {
    static func artifactIsComplete(at url: URL, isDirectory: Bool) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue == isDirectory
    }
}

@main
@MainActor
enum StopToPasteLatencyOptTests {
    static func main() async {
        self.testCATransactionCompletionChainingPreservesAllThreeHandlersInOrder()
        await self.testStreamPreviewFlushIfStreamedSkipsFastPathAndFlushesStreamedRemainder()
        self.testCohereFastModePreviewCadenceAndInternalPartialMargin()
        self.testStopToPasteSourceContracts()
        print("PASS: all 4 stop-to-paste latency optimization suites passed")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        guard condition else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    // MARK: - 1. CATransaction completion chaining

    private static func testCATransactionCompletionChainingPreservesAllThreeHandlersInOrder() {
        var order: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock {
            order.append("bottom_hide_cleanup")
        }
        CATransaction.appendCompletionBlock {
            order.append("notch_manager_cleanup")
        }
        CATransaction.appendCompletionBlock {
            order.append("menubar_deferred_flush")
        }
        let chained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if order.isEmpty {
            // Headless CLI runners without a WindowServer connection may not schedule
            // implicit CA render-server callbacks; verify the chained block directly.
            chained?()
        }

        self.expect(
            order == ["bottom_hide_cleanup", "notch_manager_cleanup", "menubar_deferred_flush"],
            "Expected all three chained CATransaction completion handlers in FIFO order, got \(order)"
        )

        // Enclosing-transaction chaining: nested begin/commit shares the enclosing chain
        // without displacing or duplicating any handler, and sequential transactions after
        // flush() start a clean chain without leaking prior handlers.
        var nestedOrder: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nestedOrder.append("outer_1") }
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nestedOrder.append("inner_1") }
        CATransaction.appendCompletionBlock { nestedOrder.append("inner_2") }
        CATransaction.commit()
        CATransaction.appendCompletionBlock { nestedOrder.append("outer_2") }
        let nestedChained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if nestedOrder.isEmpty {
            nestedChained?()
        }
        self.expect(
            nestedOrder == ["outer_1", "inner_1", "inner_2", "outer_2"],
            "Enclosing transaction chain must run all handlers once in FIFO order, got \(nestedOrder)"
        )

        var nextTxnOrder: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nextTxnOrder.append("second_txn") }
        let nextChained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if nextTxnOrder.isEmpty {
            nextChained?()
        }
        self.expect(
            nextTxnOrder == ["second_txn"] && nestedOrder.count == 4,
            "Sequential transaction after flush() must not leak or re-run prior handlers, got \(nextTxnOrder)"
        )
        print("PASS: CATransaction.appendCompletionBlock chains all 3 overlay/menubar handlers and isolates sequential transactions")
    }

    // MARK: - 2. DictationAIStreamPreviewBuffer.flushIfStreamed()

    private static func testStreamPreviewFlushIfStreamedSkipsFastPathAndFlushesStreamedRemainder() async {
        // Fast local AI (<500 ms): nothing streamed -> flushIfStreamed() must publish nothing (no 1-frame flash).
        var fastEvents: [String] = []
        let fastBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 60) { text in
            fastEvents.append(text)
        }
        fastBuffer.append("Fast cleaned dictation.")
        self.expect(!fastBuffer.hasPublished, "Fast buffer must not have published before initialUpdateDelay")
        fastBuffer.flushIfStreamed()
        await Task.yield()
        self.expect(fastEvents.isEmpty, "flushIfStreamed() must not publish when fast AI finished before initialUpdateDelay")

        // Explicit flush() still works for callers that intentionally force final text.
        fastBuffer.flush()
        self.expect(fastEvents == ["Fast cleaned dictation."], "Explicit flush() must still publish buffered text")

        // Armed-task race: chunk crosses initialUpdateDelay and schedules a MainActor publish,
        // then flushIfStreamed() runs before that Task executes -> must disarm the scheduled
        // publish so no stale preview flashes after completion.
        var armedEvents: [String] = []
        let armedBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 0) { text in
            armedEvents.append(text)
        }
        armedBuffer.append("Late chunk")
        self.expect(!armedBuffer.hasPublished, "Scheduled Task has not run yet")
        armedBuffer.flushIfStreamed()
        await Task.yield()
        await Task.yield()
        self.expect(
            armedEvents.isEmpty,
            "flushIfStreamed() must disarm a pending scheduled publish when nothing was published yet, got \(armedEvents)"
        )

        // Slow AI (>500 ms): at least one chunk already streamed -> flushIfStreamed() flushes final remainder.
        var slowEvents: [String] = []
        let slowBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 0) { text in
            slowEvents.append(text)
        }
        slowBuffer.append("Hello ")
        await Task.yield()
        self.expect(slowBuffer.hasPublished, "Slow buffer should have published initial streamed chunk")
        self.expect(slowEvents == ["Hello "], "Expected initial streamed chunk")
        slowBuffer.append("world.")
        slowBuffer.flushIfStreamed()
        self.expect(slowEvents == ["Hello ", "Hello world."], "flushIfStreamed() must publish remaining text once streaming started")
        print("PASS: DictationAIStreamPreviewBuffer.flushIfStreamed() skips fast-path flash and flushes streamed remainder")
    }

    // MARK: - 3. Cohere Fast Mode preview cadence & internal partial margin

    private static func testCohereFastModePreviewCadenceAndInternalPartialMargin() {
        let standard = CohereV2SpeechModelCatalog.standard
        let nano = CohereV2SpeechModelCatalog.nano
        guard let standardMetal = standard.metal, let nanoMetal = nano.metal else {
            fatalError("Expected Metal Fast Mode descriptors for Cohere v2 standard and nano")
        }

        // Core ML retains conservative intervals.
        self.expect(standard.streamingPreviewIntervalSeconds == 1.0, "2B Core ML interval unchanged")
        self.expect(standard.minimumStreamingPreviewSeconds == 1.0, "2B Core ML min unchanged")
        self.expect(nano.streamingPreviewIntervalSeconds == 0.8, "Nano Core ML interval unchanged")
        self.expect(nano.minimumStreamingPreviewSeconds == 0.8, "Nano Core ML min unchanged")

        // Metal Fast Mode uses snappier ~0.45s interval and 0.55s minimum preview prefix.
        self.expect(standardMetal.streamingPreviewIntervalSeconds == 0.45, "2B Metal interval must be 0.45s")
        self.expect(standardMetal.minimumStreamingPreviewSeconds == 0.55, "2B Metal min preview must be 0.55s")
        self.expect(nanoMetal.streamingPreviewIntervalSeconds == 0.45, "Nano Metal interval must be 0.45s")
        self.expect(nanoMetal.minimumStreamingPreviewSeconds == 0.55, "Nano Metal min preview must be 0.55s")

        // Internal Cohere partialIntervalSeconds must stay strictly below outer streaming timer
        // so 1-sample timer jitter cannot skip a preview tick and cause a 2x stall.
        for descriptor in [standard, nano, standardMetal, nanoMetal] {
            self.expect(
                descriptor.streamPartialIntervalSeconds < descriptor.streamingPreviewIntervalSeconds,
                "\(descriptor.folderName) internal partial interval (\(descriptor.streamPartialIntervalSeconds)) must be < outer timer (\(descriptor.streamingPreviewIntervalSeconds))"
            )
            self.expect(descriptor.streamPartialIntervalSeconds >= 0.1, "Internal partial interval must stay >= 0.1s")
        }
        print("PASS: Cohere Metal Fast Mode preview cadence (0.45s/0.55s) and internal partial margin verified")
    }

    // MARK: - 4. Source contracts for stop-to-paste latency fixes

    private static func testStopToPasteSourceContracts() {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func read(_ relativePath: String) -> String {
            guard let text = try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8) else {
                fatalError("Could not read \(relativePath)")
            }
            return text
        }

        let contentView = read("Sources/Fluid/ContentView.swift")
        let notchManager = read("Sources/Fluid/Services/NotchOverlayManager.swift")
        let overlayPresentation = read("Sources/Fluid/Services/DictationOverlayPresentation.swift")
        let cohereProvider = read("Sources/Fluid/Services/CohereV2Provider.swift")
        let asrService = read("Sources/Fluid/Services/ASRService.swift")

        self.expect(
            contentView.contains("let current = returnToStartingField ? nil : TypingService.captureFocusedElementForStop(reusingWindowFrom: originalTarget)"),
            "captureDictationStopSnapshot must skip stop-boundary focus capture when returnDictationToStartingField is true"
        )
        self.expect(
            contentView.contains("if SettingsStore.shared.overlayClosingAnimationEnabled,\n           NotchOverlayManager.shared.isBottomOverlayVisible"),
            "beginReleaseTransition must be gated on overlayClosingAnimationEnabled"
        )
        self.expect(
            contentView.contains("DictationTextNormalizationService.immediateFormatterIfEligible"),
            "ContentView must use synchronous no-emoji fast path before hopping to actor"
        )
        self.expect(
            contentView.contains("DispatchQueue.main.async(execute: runCompletedDictationSideEffects)"),
            "ContentView must defer history/analytics side effects to the next run-loop turn after overlay hide + paste"
        )
        self.expect(
            notchManager.contains("self.notchAudioSubscription?.cancel()"),
            "NotchOverlayManager.freezeForStop must freeze Notch audio updates too"
        )
        self.expect(
            notchManager.contains("state == .visible && !isHideInProgress") &&
                notchManager.contains("Self.isOverlayVisible(state: self.state, isHideInProgress: self.isHideInProgress)"),
            "NotchOverlayManager.isOverlayVisible must treat an in-flight hide as not visible so failure cards present"
        )
        self.expect(
            contentView.contains("useOriginal && target?.pid != nil && target?.pid == originalPID"),
            "ContentView must only reuse recordingAppInfo.windowTitle when useOriginal is true"
        )
        self.expect(
            overlayPresentation.contains("input.resolve(recheckInstallation: recheck)") &&
                overlayPresentation.contains("self.requestedRecheckInstallation = self.requestedRecheckInstallation || recheck"),
            "DictationOverlayPresentationStore must pass recheckInstallation: force and preserve it if superseded"
        )
        self.expect(
            asrService.contains("bufferAdvanced") && asrService.contains("!self.isDictationMuted"),
            "ASRService must only use the short first-preview wake delay while audioBuffer is advancing and unmuted"
        )
        self.expect(
            cohereProvider.contains("IncrementalStreamingPreviewProvider") &&
                cohereProvider.contains("partialIntervalSeconds: self.activeDescriptor.streamPartialIntervalSeconds"),
            "CohereV2Provider must conform to IncrementalStreamingPreviewProvider and use activeDescriptor.streamPartialIntervalSeconds"
        )
        self.expect(
            asrService.contains("as? IncrementalStreamingPreviewProvider") &&
                asrService.contains("cohere.streamingPreviewIntervalSeconds"),
            "ASRService must use IncrementalStreamingPreviewProvider and CohereV2Provider's active preview cadence"
        )
        print("PASS: stop-to-paste latency source contracts verified")
    }
}
