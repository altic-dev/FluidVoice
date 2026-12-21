@testable import FluidVoice_Debug
import Foundation
import XCTest

final class DictationGPUCoordinatorTests: XCTestCase {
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

    func testStopWakePolicy() {
        XCTAssertTrue(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Non-GPU ASR should wake FluidDecode on stop"
        )
        XCTAssertFalse(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: true
            ),
            "GPU ASR must skip FluidDecode stop wake to prevent GPU contention"
        )
        XCTAssertFalse(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: true,
                wasCommandMode: false,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Rewrite mode should never run dictation stop wake"
        )
        XCTAssertFalse(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: true,
                usesPrivateAI: true,
                asrUsesGPU: false
            ),
            "Command mode should never run dictation stop wake"
        )
        XCTAssertFalse(
            DictationGPUCoordinationPolicy.shouldWakePrivateAIOnStop(
                shouldUseAIOnStop: true,
                wasRewriteMode: false,
                wasCommandMode: false,
                usesPrivateAI: false,
                asrUsesGPU: false
            ),
            "Remote/non-PrivateAI providers should never run FluidDecode stop wake"
        )
    }

    func testPartialDebouncePolicy() {
        XCTAssertEqual(
            DictationGPUCoordinationPolicy.livePartialPrefillDebounceMilliseconds(asrUsesGPU: true),
            0
        )
        XCTAssertEqual(
            DictationGPUCoordinationPolicy.livePartialPrefillDebounceMilliseconds(asrUsesGPU: false),
            120
        )
    }

    func testLivePartialPrefillPolicy() {
        XCTAssertTrue(
            DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: false,
                dictationScreenContextEnabled: true,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            )
        )
        XCTAssertTrue(
            DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: true,
                dictationScreenContextEnabled: false,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            )
        )
        XCTAssertFalse(
            DictationLivePartialPrefillPolicy.canPrefillLivePartial(
                usesPrivateAI: true,
                readsDictationContext: true,
                dictationScreenContextEnabled: true,
                hasStylePrefix: false,
                prefixKVCacheEnabled: true,
                hasCustomPrompt: false,
                disallowsCleanupStyle: false
            )
        )
        XCTAssertNil(
            DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
                partialText: "hey alex can we sync",
                lastPrefilledText: ""
            )
        )
        let first = DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
            partialText: "hey alex please check the latency numbers today",
            lastPrefilledText: ""
        )
        XCTAssertEqual(first, "hey alex please check the latency")
        XCTAssertNil(
            DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
                partialText: "hey alex please check the latency numbers today right now",
                lastPrefilledText: first ?? ""
            )
        )
        let second = DictationLivePartialPrefillPolicy.stabilizedPrefixToPrefill(
            partialText: "hey alex please check the latency numbers today and compare with cohere metal",
            lastPrefilledText: first ?? ""
        )
        XCTAssertEqual(second, "hey alex please check the latency numbers today and compare with")
    }

    func testSpeculativeSkipsWhileASRActive() async {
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
        let activeOwner = await coordinator.currentOwner()
        XCTAssertEqual(activeOwner, .asrStreaming)

        let ranWhileBusy = await coordinator.runSpeculativeIfGPUIdle {
            XCTFail("Speculative work must not execute while ASR owns the GPU")
        }
        XCTAssertFalse(ranWhileBusy)

        releaseASR.continuation.yield()
        releaseASR.continuation.finish()
        await asrTask.value

        let ranAfterIdle = await coordinator.runSpeculativeIfGPUIdle {}
        XCTAssertTrue(ranAfterIdle)
        let finalOwner = await coordinator.currentOwner()
        XCTAssertNil(finalOwner)
    }

    func testASRWaitsForInFlightSpeculativeWithoutOverlap() async throws {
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

        try await Task.sleep(for: .milliseconds(10))
        let secondSpecRan = await coordinator.runSpeculativeIfGPUIdle {
            await tracker.record("unexpected-second-spec")
        }
        XCTAssertFalse(secondSpecRan)

        releaseSpec.continuation.yield()
        releaseSpec.continuation.finish()
        _ = await specTask.value
        await asrTask.value

        let maxConcurrent = await tracker.maxObservedConcurrent
        XCTAssertEqual(maxConcurrent, 1)
        let events = await tracker.events
        XCTAssertEqual(events, ["enter:spec", "exit:spec", "enter:asr", "exit:asr"])
    }

    func testStopFinalizationBlocksSpeculativeWork() async {
        let coordinator = DictationGPUCoordinator()
        let token = await coordinator.beginStopFinalization()
        let ranDuringStop = await coordinator.runSpeculativeIfGPUIdle {}
        XCTAssertFalse(ranDuringStop)

        await coordinator.endStopFinalization(token)
        let ranAfterStop = await coordinator.runSpeculativeIfGPUIdle {}
        XCTAssertTrue(ranAfterStop)
    }

    func testPriorityOrderFinalASRBeforeFinalLLMBeforeStreaming() async throws {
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
        XCTAssertEqual(events, ["asrFinal", "llmFinal", "asrStreaming"])
    }

    func testThrownErrorsReleaseLockAndStopToken() async throws {
        let coordinator = DictationGPUCoordinator()

        do {
            try await coordinator.withExclusiveASR(isFinal: true) {
                throw SampleError.boom
            }
            XCTFail("Expected SampleError.boom from withExclusiveASR")
        } catch SampleError.boom {}

        do {
            try await coordinator.withExclusiveFinalLLM {
                throw SampleError.boom
            }
            XCTFail("Expected SampleError.boom from withExclusiveFinalLLM")
        } catch SampleError.boom {}

        let owner = await coordinator.currentOwner()
        XCTAssertNil(owner)
        let ranAfterErrors = await coordinator.runSpeculativeIfGPUIdle {}
        XCTAssertTrue(ranAfterErrors)
    }

    func testCancelledSpeculativeTaskDoesNotRunOrLeak() async {
        let coordinator = DictationGPUCoordinator()
        let cancelledTask = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await coordinator.runSpeculativeIfGPUIdle {
                XCTFail("Cancelled speculative task should not run")
            }
        }
        let ran = await cancelledTask.value
        XCTAssertFalse(ran)
        let owner = await coordinator.currentOwner()
        XCTAssertNil(owner)
    }

    func testHighConcurrencyZeroOverlapStress() async {
        let coordinator = DictationGPUCoordinator()
        let tracker = OverlapTracker()

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<200 {
                group.addTask {
                    switch idx % 5 {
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

        let maxConcurrent = await tracker.maxObservedConcurrent
        XCTAssertEqual(maxConcurrent, 1)
        let owner = await coordinator.currentOwner()
        XCTAssertNil(owner)
        let metrics = await coordinator.currentMetrics()
        XCTAssertEqual(metrics.asrStreamingRuns, 40)
        XCTAssertEqual(metrics.asrFinalRuns, 40)
        XCTAssertEqual(metrics.llmFinalRuns, 40)
        XCTAssertEqual(metrics.llmSpeculativeRuns + metrics.llmSpeculativeSkips, 40)
    }
}
