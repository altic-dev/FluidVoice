import Foundation

private enum TestFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case let .failed(message):
            return message
        }
    }
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw TestFailure.failed(message)
    }
}

private actor OverlapTracker {
    private var active = 0
    private(set) var maxObservedConcurrent = 0
    private(set) var events: [String] = []

    func enter(_ label: String) {
        self.active += 1
        if self.active > self.maxObservedConcurrent {
            self.maxObservedConcurrent = self.active
        }
        self.events.append("enter:\(label)")
    }

    func exit(_ label: String) {
        self.events.append("exit:\(label)")
        self.active -= 1
    }

    func record(_ label: String) {
        self.events.append(label)
    }
}

private enum SampleError: Error {
    case boom
}

@main
struct DictationGPUCoordinatorTests {
    static func main() async {
        do {
            try Self.testStopWakePolicy()
            try Self.testPartialDebouncePolicy()
            try Self.testLivePartialPrefillPolicy()
            try await Self.testSpeculativeSkipsWhileASRActive()
            try await Self.testASRWaitsForInFlightSpeculativeWithoutOverlap()
            try await Self.testStopFinalizationBlocksSpeculativeWork()
            try await Self.testPriorityOrderFinalASRBeforeFinalLLMBeforeStreaming()
            try await Self.testThrownErrorsReleaseLockAndStopToken()
            try await Self.testCancelledSpeculativeTaskDoesNotRunOrLeak()
            try await Self.testHighConcurrencyZeroOverlapStress()
            try Self.testProductionGPUCoordinatorWiring()
            print("PASS: all 11 DictationGPUCoordinator tests passed")
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testStopWakePolicy() throws {
        try expect(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Non-GPU ASR (e.g. Parakeet/Nano ANE) should wake FluidDecode on stop"
        )
        try expect(
            !DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: true
            ),
            "GPU ASR (Cohere Metal / 2B GPU) must skip FluidDecode stop wake to prevent GPU contention"
        )
        try expect(
            !DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: true,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Rewrite mode should never run dictation stop wake"
        )
        try expect(
            !DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: true,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Command mode should never run dictation stop wake"
        )
        try expect(
            !DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: false,
                asrUsesGPU: false
            ),
            "Remote/non-PrivateAI providers should never run FluidDecode stop wake"
        )
    }

    private static func testPartialDebouncePolicy() throws {
        try expect(
            DictationGPUCoordinationPolicy.livePartialPrefillDebounceMilliseconds(asrUsesGPU: true) == 0,
            "GPU ASR should launch partial prefill immediately in the post-partial quiet window"
        )
        try expect(
            DictationGPUCoordinationPolicy.livePartialPrefillDebounceMilliseconds(asrUsesGPU: false) == 120,
            "Non-GPU ASR should keep the 120 ms coalescing debounce"
        )
    }

    private static func testLivePartialPrefillPolicy() throws {
        // Non-context models (Splash v2 / Quad v1) allow live partial prefill even when screen context is enabled.
        try expect(
            DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: false,
                dictationScreenContextEnabled: true,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            ),
            "Splash v2 / Quad v1 should allow live partial prefill"
        )
        // Context-reading models (Splash v1 / Ripple) allow live partial prefill when screen context & style are off.
        try expect(
            DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: true,
                dictationScreenContextEnabled: false,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            ),
            "Context-reading models should allow live partial prefill when screen context and style prefix are off"
        )
        // Context-reading models skip live partial prefill when screen context is enabled (sound-alike re-ranking).
        try expect(
            !DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: true,
                dictationScreenContextEnabled: true,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            ),
            "Context-reading models must skip live partial prefill when screen context is active"
        )
        // Stabilized prefix threshold: 5 words -> nil; 6 words (>=20 stable chars) -> 4 stable words.
        try expect(
            DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
                partialText: "hey alex can we sync",
                lastPrefilledText: ""
            ) == nil,
            "Under 6 words should not trigger partial prefill"
        )
        let first = DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
            partialText: "hey alex please check the latency numbers today",
            lastPrefilledText: ""
        )
        try expect(
            first == "hey alex please check the latency",
            "Expected 6 stabilized words (drop last 2), got \(String(describing: first))"
        )
        // Too little growth (< 20 chars) -> nil.
        try expect(
            DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
                partialText: "hey alex please check the latency numbers today right now",
                lastPrefilledText: first ?? ""
            ) == nil,
            "Growth under 20 chars should skip redundant partial prefill"
        )
        // Sufficient growth (>= 20 chars) -> emits updated stabilized prefix.
        let second = DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
            partialText: "hey alex please check the latency numbers today and compare with cohere metal",
            lastPrefilledText: first ?? ""
        )
        try expect(
            second == "hey alex please check the latency numbers today and compare with",
            "Expected grown stabilized prefix, got \(String(describing: second))"
        )
    }

    private static func testSpeculativeSkipsWhileASRActive() async throws {
        let coordinator = DictationGPUCoordinator()
        let asrEntered = AsyncStream<Void>.makeStream()
        let releaseASR = AsyncStream<Void>.makeStream()

        let asrTask = Task {
            await coordinator.withExclusiveASR(isFinal: false) {
                asrEntered.continuation.yield()
                for await _ in releaseASR.stream { break }
            }
        }

        for await _ in asrEntered.stream { break }
        try expect(await coordinator.currentOwner() == .asrStreaming, "Expected active owner .asrStreaming")

        let ranWhileBusy = await coordinator.runSpeculativeIfGPUIdle {
            assertionFailure("Speculative work must not execute while ASR owns the GPU")
        }
        try expect(!ranWhileBusy, "Speculative work should skip immediately while ASR is active")

        releaseASR.continuation.yield()
        releaseASR.continuation.finish()
        await asrTask.value

        let ranAfterIdle = await coordinator.runSpeculativeIfGPUIdle {}
        try expect(ranAfterIdle, "Speculative work should execute once ASR releases the GPU")
        try expect(await coordinator.currentOwner() == nil, "Expected idle coordinator after speculative run")
    }

    private static func testASRWaitsForInFlightSpeculativeWithoutOverlap() async throws {
        let coordinator = DictationGPUCoordinator()
        let tracker = OverlapTracker()
        let specEntered = AsyncStream<Void>.makeStream()
        let releaseSpec = AsyncStream<Void>.makeStream()

        let specTask = Task {
            await coordinator.runSpeculativeIfGPUIdle {
                await tracker.enter("spec")
                specEntered.continuation.yield()
                for await _ in releaseSpec.stream { break }
                await tracker.exit("spec")
            }
        }

        for await _ in specEntered.stream { break }

        let asrTask = Task {
            await coordinator.withExclusiveASR(isFinal: false) {
                await tracker.enter("asr")
                try? await Task.sleep(for: .milliseconds(5))
                await tracker.exit("asr")
            }
        }

        // Give ASR task a moment to enqueue behind in-flight speculative pass.
        try await Task.sleep(for: .milliseconds(10))
        let secondSpecRan = await coordinator.runSpeculativeIfGPUIdle {
            await tracker.record("unexpected-second-spec")
        }
        try expect(!secondSpecRan, "Speculative work must skip while ASR is waiting")

        releaseSpec.continuation.yield()
        releaseSpec.continuation.finish()
        _ = await specTask.value
        await asrTask.value

        try expect(await tracker.maxObservedConcurrent == 1, "ASR and speculative LLM must never overlap")
        let events = await tracker.events
        try expect(
            events == ["enter:spec", "exit:spec", "enter:asr", "exit:asr"],
            "Unexpected event sequence: \(events)"
        )
    }

    private static func testStopFinalizationBlocksSpeculativeWork() async throws {
        let coordinator = DictationGPUCoordinator()
        let token = await coordinator.beginStopFinalization()
        let ranDuringStop = await coordinator.runSpeculativeIfGPUIdle {}
        try expect(!ranDuringStop, "Speculative work must skip while stop finalization is active")

        await coordinator.endStopFinalization(token)
        let ranAfterStop = await coordinator.runSpeculativeIfGPUIdle {}
        try expect(ranAfterStop, "Speculative work should resume after stop finalization ends")
    }

    private static func testPriorityOrderFinalASRBeforeFinalLLMBeforeStreaming() async throws {
        let coordinator = DictationGPUCoordinator()
        let tracker = OverlapTracker()
        let specEntered = AsyncStream<Void>.makeStream()
        let releaseSpec = AsyncStream<Void>.makeStream()

        let specTask = Task {
            await coordinator.runSpeculativeIfGPUIdle {
                specEntered.continuation.yield()
                for await _ in releaseSpec.stream { break }
            }
        }
        for await _ in specEntered.stream { break }

        // Enqueue in reverse priority order: asrStreaming, llmFinal, asrFinal.
        let streamTask = Task {
            await coordinator.withExclusiveASR(isFinal: false) {
                await tracker.record("asrStreaming")
            }
        }
        try await Task.sleep(for: .milliseconds(5))
        let llmTask = Task {
            await coordinator.withExclusiveFinalLLM {
                await tracker.record("llmFinal")
            }
        }
        try await Task.sleep(for: .milliseconds(5))
        let finalASRTask = Task {
            await coordinator.withExclusiveASR(isFinal: true) {
                await tracker.record("asrFinal")
            }
        }
        try await Task.sleep(for: .milliseconds(5))

        releaseSpec.continuation.yield()
        releaseSpec.continuation.finish()
        _ = await specTask.value
        await finalASRTask.value
        await llmTask.value
        await streamTask.value

        let events = await tracker.events
        try expect(
            events == ["asrFinal", "llmFinal", "asrStreaming"],
            "Expected strict priority order [asrFinal, llmFinal, asrStreaming], got \(events)"
        )
    }

    private static func testThrownErrorsReleaseLockAndStopToken() async throws {
        let coordinator = DictationGPUCoordinator()

        do {
            try await coordinator.withExclusiveASR(isFinal: true) {
                throw SampleError.boom
            }
            throw TestFailure.failed("Expected SampleError.boom from withExclusiveASR")
        } catch SampleError.boom {}

        do {
            try await coordinator.withExclusiveFinalLLM {
                throw SampleError.boom
            }
            throw TestFailure.failed("Expected SampleError.boom from withExclusiveFinalLLM")
        } catch SampleError.boom {}

        try expect(await coordinator.currentOwner() == nil, "Owner must be nil after thrown errors")
        let ranAfterErrors = await coordinator.runSpeculativeIfGPUIdle {}
        try expect(ranAfterErrors, "Speculative work must succeed after thrown errors (no leaked stop token)")
    }

    private static func testCancelledSpeculativeTaskDoesNotRunOrLeak() async throws {
        let coordinator = DictationGPUCoordinator()
        let cancelledTask = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.runSpeculativeIfGPUIdle {
                assertionFailure("Cancelled speculative task should not run")
            }
        }
        let ran = await cancelledTask.value
        try expect(!ran, "Cancelled speculative task should return false")
        try expect(await coordinator.currentOwner() == nil, "Cancelled task must not leak GPU owner")
    }

    private static func testHighConcurrencyZeroOverlapStress() async throws {
        let coordinator = DictationGPUCoordinator()
        let tracker = OverlapTracker()

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<200 {
                group.addTask {
                    let kind = idx % 5
                    switch kind {
                    case 0:
                        await coordinator.withExclusiveASR(isFinal: false) {
                            await tracker.enter("s\(idx)")
                            try? await Task.sleep(for: .microseconds(150))
                            await tracker.exit("s\(idx)")
                        }
                    case 1:
                        await coordinator.withExclusiveASR(isFinal: true) {
                            await tracker.enter("f\(idx)")
                            try? await Task.sleep(for: .microseconds(150))
                            await tracker.exit("f\(idx)")
                        }
                    case 2:
                        await coordinator.withExclusiveFinalLLM {
                            await tracker.enter("l\(idx)")
                            try? await Task.sleep(for: .microseconds(150))
                            await tracker.exit("l\(idx)")
                        }
                    case 3:
                        let token = await coordinator.beginStopFinalization()
                        try? await Task.sleep(for: .microseconds(100))
                        await coordinator.endStopFinalization(token)
                    default:
                        _ = await coordinator.runSpeculativeIfGPUIdle {
                            await tracker.enter("p\(idx)")
                            try? await Task.sleep(for: .microseconds(150))
                            await tracker.exit("p\(idx)")
                        }
                    }
                }
            }
        }

        try expect(await tracker.maxObservedConcurrent == 1, "Observed concurrent GPU overlap under stress!")
        try expect(await coordinator.currentOwner() == nil, "Coordinator must be idle after stress test")
        let metrics = await coordinator.currentMetrics()
        try expect(metrics.asrStreamingRuns == 40, "Expected 40 streaming ASR runs, got \(metrics.asrStreamingRuns)")
        try expect(metrics.asrFinalRuns == 40, "Expected 40 final ASR runs, got \(metrics.asrFinalRuns)")
        try expect(metrics.llmFinalRuns == 40, "Expected 40 final LLM runs, got \(metrics.llmFinalRuns)")
        try expect(
            metrics.llmSpeculativeRuns + metrics.llmSpeculativeSkips == 40,
            "Expected 40 total speculative attempts, got \(metrics.llmSpeculativeRuns + metrics.llmSpeculativeSkips)"
        )
    }

    private static func testProductionGPUCoordinatorWiring() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let privateAISource = try String(
            contentsOf: root.appendingPathComponent("Sources/Fluid/Services/PrivateAIIntegrationService.swift"),
            encoding: .utf8
        )
        let contentSource = try String(
            contentsOf: root.appendingPathComponent("Sources/Fluid/ContentView.swift"),
            encoding: .utf8
        )
        let cohereSource = try String(
            contentsOf: root.appendingPathComponent("Sources/Fluid/Services/CohereV2Provider.swift"),
            encoding: .utf8
        )

        let speculativeCalls = privateAISource.components(separatedBy: "DictationGPUCoordinator.shared.runSpeculativeIfGPUIdle").count - 1
        let finalLLMCalls = privateAISource.components(separatedBy: "DictationGPUCoordinator.shared.withExclusiveFinalLLM").count - 1
        try expect(
            speculativeCalls >= 3,
            "PrivateAIIntegrationService must guard prewarmDictation, prepareDictationForStop, and prewarmDictationPartial with runSpeculativeIfGPUIdle (found \(speculativeCalls))"
        )
        try expect(
            finalLLMCalls >= 3,
            "PrivateAIIntegrationService must guard all dictation enhancement entry points with withExclusiveFinalLLM (found \(finalLLMCalls))"
        )
        try expect(
            cohereSource.contains("DictationGPUCoordinator.shared.withExclusiveASR(isFinal: false)")
                && cohereSource.contains("DictationGPUCoordinator.shared.withExclusiveASR(isFinal: true)"),
            "CohereV2Provider must guard streaming and final Metal ASR passes with withExclusiveASR"
        )
        try expect(
            contentSource.contains("DictationGPUCoordinator.shared.beginStopFinalization()")
                && contentSource.contains("await DictationGPUCoordinator.shared.endStopFinalization(gpuStopToken)")
                && contentSource.contains("DictationLivePartialPrefillPolicy.canPrefillLivePartial(")
                && contentSource.contains("DictationGPUCoordinationPolicy.livePartialPrefillDebounceMilliseconds("),
            "ContentView must wire stop-finalization release and live partial prefill policy into DictationGPUCoordinator"
        )
    }
}
