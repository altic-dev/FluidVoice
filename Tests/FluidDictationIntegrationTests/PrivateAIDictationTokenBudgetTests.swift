@testable import FluidVoice_Debug
import XCTest

private actor PrivateAIEnhancementProbe {
    struct Call: Sendable, Equatable {
        let inputText: String
        let maxOutputTokens: Int
    }

    private var activeCallCount = 0
    private var calls: [Call] = []
    private var maximumActiveCallCount = 0

    func begin(inputText: String, maxOutputTokens: Int) {
        self.activeCallCount += 1
        self.maximumActiveCallCount = max(self.maximumActiveCallCount, self.activeCallCount)
        self.calls.append(Call(inputText: inputText, maxOutputTokens: maxOutputTokens))
    }

    func end() {
        self.activeCallCount -= 1
    }

    func snapshot() -> (calls: [Call], active: Int, maximumActive: Int) {
        (self.calls, self.activeCallCount, self.maximumActiveCallCount)
    }
}

private struct PrivateAITestFailure: Error {}

private struct PrivateAITestIntegrationProvider: PrivateAIIntegrationProviding {
    let probe: PrivateAIEnhancementProbe
    let delayNanoseconds: UInt64
    let shouldFail: Bool
    let onEnter: (@Sendable () -> Void)?
    let loopsOutput: Bool

    init(
        probe: PrivateAIEnhancementProbe,
        delayNanoseconds: UInt64,
        shouldFail: Bool,
        onEnter: (@Sendable () -> Void)? = nil,
        loopsOutput: Bool = false
    ) {
        self.probe = probe
        self.delayNanoseconds = delayNanoseconds
        self.shouldFail = shouldFail
        self.onEnter = onEnter
        self.loopsOutput = loopsOutput
    }

    var configuredModelID: String { "test-private-model" }
    var selectedModel: PrivateAIRegisteredModel { .unavailable }
    var configuredLocalModelPath: String? { nil }
    var modelDirectoryURL: URL { FileManager.default.temporaryDirectory }
    var isLocalRuntimeConfigured: Bool { true }

    func expectedLocalModelURL(for _: PrivateAIRegisteredModel) -> URL {
        self.modelDirectoryURL.appendingPathComponent("test-private-model")
    }

    func localModelPath(for _: PrivateAIRegisteredModel) -> String? { nil }
    func isModelInstalled(_: PrivateAIRegisteredModel) -> Bool { true }

    func prepareModel(
        _ model: PrivateAIRegisteredModel,
        progressHandler _: PrivateAIModelDownloadProgressHandler?
    ) async throws -> URL {
        self.expectedLocalModelURL(for: model)
    }

    func shouldHandleDictation(model _: String) -> Bool { true }

    func status(for _: PrivateAIIntegrationService.RuntimeConfiguration) async -> PrivateAIStatus {
        PrivateAIStatus(state: .ready, message: nil)
    }

    func loadedModelState() async -> PrivateAIIntegrationService.LoadedModelState? { nil }

    func loadModel(_: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
        PrivateAIStatus(state: .ready, message: nil)
    }

    func unloadCachedRuntime(reason _: String) async {}

    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime _: PrivateAIIntegrationService.RuntimeConfiguration,
        context _: PrivateAIIntegrationService.AppContext,
        maxOutputTokens: Int
    ) async throws -> PrivateAIIntegrationService.EnhancementResult {
        self.onEnter?()
        await self.probe.begin(inputText: inputText, maxOutputTokens: maxOutputTokens)
        do {
            if self.delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: self.delayNanoseconds)
            }
            if self.shouldFail { throw PrivateAITestFailure() }
            await self.probe.end()
            return PrivateAIIntegrationService.EnhancementResult(
                outputText: self.loopsOutput
                    ? "Cleaned start. " + String(repeating: "TL;DR, ", count: 167)
                    : "enhanced:\(inputText)",
                backendKind: "test",
                latencyMilliseconds: 1
            )
        } catch {
            await self.probe.end()
            throw error
        }
    }
}

@MainActor
final class PrivateAIDictationTokenBudgetTests: XCTestCase {
    func testPrivateAIDictationBudgetsForShortMultibyteWords() {
        let transcript = String(repeating: "Później będę mógł wrócić do domu. ", count: 20)
        let budget = SettingsStore.privateAIDictationTokenBudget(
            forInputText: transcript,
            contextTokenLimit: 4096
        )
        XCTAssertTrue(budget.hasSufficientHeadroom)
        XCTAssertGreaterThanOrEqual(budget.maxOutputTokens, 3 * transcript.split(separator: " ").count)

        let longBudget = SettingsStore.privateAIDictationTokenBudget(
            forInputText: String(repeating: transcript, count: 6),
            contextTokenLimit: 4096
        )
        XCTAssertFalse(longBudget.hasSufficientHeadroom)
    }

    func testPrivateAIDictationTokenBudgetFallsBackBeforeLongInputCanTruncate() {
        let shortTranscript = Array(repeating: "word", count: 600).joined(separator: " ")
        let longTranscript = Array(repeating: "word", count: 3385).joined(separator: " ")
        let tokenDenseIdentifier = String(repeating: "a", count: 6000)
        let unspacedCJKTranscript = String(repeating: "漢", count: 2500)

        XCTAssertTrue(SettingsStore.privateAIDictationTokenBudget(
            forInputText: shortTranscript,
            contextTokenLimit: 4096
        ).hasSufficientHeadroom)
        XCTAssertFalse(SettingsStore.privateAIDictationTokenBudget(
            forInputText: longTranscript,
            contextTokenLimit: 4096
        ).hasSufficientHeadroom)
        XCTAssertFalse(SettingsStore.privateAIDictationTokenBudget(
            forInputText: tokenDenseIdentifier,
            contextTokenLimit: 4096
        ).hasSufficientHeadroom)
        XCTAssertFalse(SettingsStore.privateAIDictationTokenBudget(
            forInputText: unspacedCJKTranscript,
            contextTokenLimit: 4096
        ).hasSufficientHeadroom)
    }

    func testPrivateAIDictationRejectsLongInputBeforeCallingProvider() async {
        await self.assertRejectedBeforeProvider(
            Array(repeating: "word", count: 3385).joined(separator: " "),
            failureMessage: "Expected long dictation to fall back before provider generation"
        )
    }

    func testPrivateAIDictationRejectsTokenDenseInputBeforeCallingProvider() async {
        await self.assertRejectedBeforeProvider(
            String(repeating: "a", count: 6000),
            failureMessage: "Expected token-dense dictation to fall back before provider generation"
        )
    }

    func testValidatedBudgetIsPassedToProviderWithoutRecomputation() async throws {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 0,
            shouldFail: false
        ))
        let inputText = "hello fluid voice"
        let runtime = self.runtimeConfiguration()

        let result = try await service.enhanceDictation(
            inputText,
            runtime: runtime,
            context: self.appContext()
        )
        let snapshot = await probe.snapshot()

        XCTAssertEqual(result.outputText, "enhanced:\(inputText)")
        XCTAssertEqual(snapshot.calls, [PrivateAIEnhancementProbe.Call(
            inputText: inputText,
            maxOutputTokens: SettingsStore.privateAIDictationTokenBudget(
                forInputText: inputText,
                contextTokenLimit: runtime.contextTokenLimit
            ).maxOutputTokens
        )])
    }

    func testValidatedBudgetIsPassedThroughStreamingOverload() async throws {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 0,
            shouldFail: false
        ))
        let inputText = "streamed fluid voice"
        let runtime = self.runtimeConfiguration()

        let result = try await service.enhanceDictation(
            inputText,
            runtime: runtime,
            context: self.appContext(),
            streamHandler: { _ in }
        )
        let snapshot = await probe.snapshot()

        XCTAssertEqual(result.outputText, "enhanced:\(inputText)")
        XCTAssertEqual(snapshot.calls, [PrivateAIEnhancementProbe.Call(
            inputText: inputText,
            maxOutputTokens: SettingsStore.privateAIDictationTokenBudget(
                forInputText: inputText,
                contextTokenLimit: runtime.contextTokenLimit
            ).maxOutputTokens
        )])
    }

    func testRepeatedPhraseOutputThrowsFromEveryEnhanceEntryPoint() async {
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: PrivateAIEnhancementProbe(),
            delayNanoseconds: 0,
            shouldFail: false,
            loopsOutput: true
        ))
        let inputText = "a normal dictation without any repeated phrase"

        do {
            _ = try await service.enhanceDictation(inputText, runtime: self.runtimeConfiguration(), context: self.appContext())
            XCTFail("Expected a looped output to throw so the raw transcript is typed")
        } catch AIProcessingError.degenerateAIOutput {
            // Expected: ContentView catches this and types the raw transcript.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await service.enhanceDictation(
                inputText,
                runtime: self.runtimeConfiguration(),
                context: self.appContext(),
                streamHandler: { _ in }
            )
            XCTFail("Expected a looped output to throw from the streaming overload")
        } catch AIProcessingError.degenerateAIOutput {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await service.enhanceDictationFromMainActor(
                inputText,
                runtime: self.runtimeConfiguration(),
                context: self.appContext(),
                streamHandler: nil
            )
            XCTFail("Expected a looped output to throw from the main-actor entry point")
        } catch AIProcessingError.degenerateAIOutput {
            // Expected: this is the path ContentView uses for dictation.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testConcurrentEnhancementsRemainIndependentAndSerializedOnGPU() async throws {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 5_000_000,
            shouldFail: false
        ))
        let runtime = self.runtimeConfiguration()
        let context = self.appContext()

        let outputs = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<20 {
                group.addTask {
                    try await service.enhanceDictation(
                        "request-\(index)",
                        runtime: runtime,
                        context: context
                    ).outputText
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        let snapshot = await probe.snapshot()

        XCTAssertEqual(Set(outputs), Set((0..<20).map { "enhanced:request-\($0)" }))
        XCTAssertEqual(snapshot.calls.count, 20)
        XCTAssertEqual(snapshot.active, 0)
        XCTAssertEqual(snapshot.maximumActive, 1)
    }

    func testEnhanceDictationWaitsForExclusiveASRSlotBeforeRunningProvider() async throws {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 10_000_000,
            shouldFail: false
        ))
        let runtime = self.runtimeConfiguration()
        let context = self.appContext()

        let asrEntered = AsyncStream<Void>.makeStream()
        let releaseASR = AsyncStream<Void>.makeStream()
        let asrTask = Task {
            await DictationGPUCoordinator.shared.withExclusiveASR(isFinal: true) {
                asrEntered.continuation.yield()
                for await _ in releaseASR.stream { break }
            }
        }
        for await _ in asrEntered.stream { break }

        let enhanceTask = Task {
            try await service.enhanceDictation("hello after asr", runtime: runtime, context: context).outputText
        }
        try await Task.sleep(for: .milliseconds(40))
        let whileASRHeld = await probe.snapshot()
        XCTAssertEqual(whileASRHeld.calls.count, 0, "Final LLM cleanup must wait while final ASR owns the GPU slot")

        releaseASR.continuation.yield()
        releaseASR.continuation.finish()
        await asrTask.value

        let output = try await enhanceTask.value
        XCTAssertEqual(output, "enhanced:hello after asr")
        let afterRelease = await probe.snapshot()
        XCTAssertEqual(afterRelease.calls.count, 1)
        XCTAssertEqual(afterRelease.active, 0)
    }

    func testCancellationPropagatesAndLeavesNoActiveProviderCall() async {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 5_000_000_000,
            shouldFail: false
        ))
        let task = Task {
            try await service.enhanceDictation(
                "cancel me",
                runtime: self.runtimeConfiguration(),
                context: self.appContext()
            )
        }
        await Task.yield()
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation to propagate")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = await probe.snapshot()
        XCTAssertEqual(snapshot.active, 0)
    }

    func testProviderFailurePropagatesWithoutChangingIt() async {
        let probe = PrivateAIEnhancementProbe()
        let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: probe,
            delayNanoseconds: 0,
            shouldFail: true
        ))

        do {
            _ = try await service.enhanceDictation(
                "fail me",
                runtime: self.runtimeConfiguration(),
                context: self.appContext()
            )
            XCTFail("Expected provider failure to propagate")
        } catch is PrivateAITestFailure {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let snapshot = await probe.snapshot()
        XCTAssertEqual(snapshot.active, 0)
        XCTAssertEqual(snapshot.calls.count, 1)
    }

    @MainActor
    func testEnhanceDictationFromMainActorAdmitsReleasesAndRespectsBusy() async throws {
        // 1. Success path admits and releases cleanly so an exclusive meeting can acquire right after.
        let successProbe = PrivateAIEnhancementProbe()
        let successService = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: successProbe,
            delayNanoseconds: 0,
            shouldFail: false
        ))
        let result = try await successService.enhanceDictationFromMainActor(
            "main actor fast path",
            runtime: self.runtimeConfiguration(),
            context: self.appContext(),
            streamHandler: nil
        )
        XCTAssertEqual(result.outputText, "enhanced:main actor fast path")
        try await MeetingModelResidencyCoordinator.shared.withExclusive(
            attemptID: UUID(),
            participants: [],
            work: {}
        )

        // 2. Failure path still releases the residency token cleanly.
        let failProbe = PrivateAIEnhancementProbe()
        let failService = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: failProbe,
            delayNanoseconds: 0,
            shouldFail: true
        ))
        do {
            _ = try await failService.enhanceDictationFromMainActor(
                "fail on main actor",
                runtime: self.runtimeConfiguration(),
                context: self.appContext(),
                streamHandler: nil
            )
            XCTFail("Expected provider failure")
        } catch is PrivateAITestFailure {
            // Expected.
        }
        try await MeetingModelResidencyCoordinator.shared.withExclusive(
            attemptID: UUID(),
            participants: [],
            work: {}
        )

        // 3. Exclusive meeting residency rejects enhanceDictationFromMainActor before touching provider.
        let busyProbe = PrivateAIEnhancementProbe()
        let busyService = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: busyProbe,
            delayNanoseconds: 0,
            shouldFail: false
        ))
        try await MeetingModelResidencyCoordinator.shared.withExclusive(
            attemptID: UUID(),
            participants: []
        ) {
            do {
                _ = try await busyService.enhanceDictationFromMainActor(
                    "blocked during meeting",
                    runtime: self.runtimeConfiguration(),
                    context: self.appContext(),
                    streamHandler: nil
                )
                XCTFail("Expected busy error while exclusive meeting is active")
            } catch let error as MeetingModelResidencyError {
                XCTAssertEqual(error.localizedDescription, MeetingModelResidencyError.busy.localizedDescription)
            }
        }
        let busySnapshot = await busyProbe.snapshot()
        XCTAssertEqual(busySnapshot.calls.count, 0)
    }

    @MainActor
    func testEnhanceDictationFromMainActorDoesNotWaitBehindQueuedMainActorWork() async throws {
        let runtime = self.runtimeConfiguration()
        let context = self.appContext()

        final class AtomicFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false

            func setTrue() {
                self.lock.lock()
                self.value = true
                self.lock.unlock()
            }

            var isSet: Bool {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.value
            }
        }

        // Deterministic ordering proof: block the main queue right behind us with an explicit
        // semaphore and prove `enhanceDictationFromMainActor` enters the provider off-main
        // while the main thread is still blocked (no MainActor bounce behind pending UI work).
        let mainBlockerEntered = DispatchSemaphore(value: 0)
        let releaseMainBlocker = DispatchSemaphore(value: 0)
        let providerEnteredWhileMainBlocked = AtomicFlag()
        let providerRanOffMainThread = AtomicFlag()
        let mainBlockerTimedOut = AtomicFlag()

        let orderingService = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
            probe: PrivateAIEnhancementProbe(),
            delayNanoseconds: 0,
            shouldFail: false,
            onEnter: {
                if !Thread.isMainThread {
                    providerRanOffMainThread.setTrue()
                }
                if mainBlockerEntered.wait(timeout: .now() + 5.0) == .success {
                    providerEnteredWhileMainBlocked.setTrue()
                }
                releaseMainBlocker.signal()
            }
        ))

        DispatchQueue.main.async {
            mainBlockerEntered.signal()
            if releaseMainBlocker.wait(timeout: .now() + 2.0) == .timedOut {
                mainBlockerTimedOut.setTrue()
            }
        }

        _ = try await orderingService.enhanceDictationFromMainActor(
            "ordering check",
            runtime: runtime,
            context: context,
            streamHandler: nil
        )
        XCTAssertTrue(
            providerRanOffMainThread.isSet,
            "enhanceDictationFromMainActor must run the provider off the main thread"
        )
        XCTAssertTrue(
            providerEnteredWhileMainBlocked.isSet && !mainBlockerTimedOut.isSet,
            "enhanceDictationFromMainActor must enter the provider while queued MainActor work is still blocked"
        )

        // Informational benchmark comparing the legacy nonisolated path vs the MainActor fast path.
        @MainActor
        func measureProviderEntryDelayMs(useMainActorFastPath: Bool) async throws -> Double {
            final class TimestampBox: @unchecked Sendable {
                private let lock = NSLock()
                private var value: TimeInterval?

                func recordOnce(_ timestamp: TimeInterval) {
                    self.lock.lock()
                    if self.value == nil { self.value = timestamp }
                    self.lock.unlock()
                }

                var recorded: TimeInterval? {
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    return self.value
                }
            }

            let entered = TimestampBox()
            let probe = PrivateAIEnhancementProbe()
            let service = PrivateAIIntegrationService(testingProvider: PrivateAITestIntegrationProvider(
                probe: probe,
                delayNanoseconds: 0,
                shouldFail: false,
                onEnter: {
                    entered.recordOnce(ProcessInfo.processInfo.systemUptime)
                }
            ))
            let startedAt = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                Thread.sleep(forTimeInterval: 0.025)
            }
            if useMainActorFastPath {
                _ = try await service.enhanceDictationFromMainActor(
                    "timing check",
                    runtime: runtime,
                    context: context,
                    streamHandler: nil
                )
            } else {
                _ = try await service.enhanceDictation(
                    "timing check",
                    runtime: runtime,
                    context: context,
                    streamHandler: nil
                )
            }
            let enteredAt = try XCTUnwrap(entered.recorded, "Provider entry timestamp must be recorded")
            return (enteredAt - startedAt) * 1000.0
        }

        let oldDelayMs = try await measureProviderEntryDelayMs(useMainActorFastPath: false)
        let newDelayMs = try await measureProviderEntryDelayMs(useMainActorFastPath: true)
        print(String(
            format: "BENCH MainActor-contended AI entry: old=%.2fms new=%.2fms saved=%.2fms",
            oldDelayMs,
            newDelayMs,
            oldDelayMs - newDelayMs
        ))
    }

    private func assertRejectedBeforeProvider(_ transcript: String, failureMessage: String) async {
        let runtime = self.runtimeConfiguration()
        let context = self.appContext()

        do {
            _ = try await PrivateAIIntegrationService.shared.enhanceDictation(
                transcript,
                runtime: runtime,
                context: context
            )
            XCTFail(failureMessage)
        } catch AIProcessingError.dictationExceedsAIContextWindow {
            // Expected: ContentView catches this and types the complete raw transcript.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func runtimeConfiguration() -> PrivateAIIntegrationService.RuntimeConfiguration {
        PrivateAIIntegrationService.RuntimeConfiguration(
            selectedProviderID: "private",
            providerKey: "private",
            baseURL: "",
            model: "fluid-1",
            apiKey: "",
            localModelPath: nil,
            usesStablePromptPrefixKVCache: true,
            usesFluid1Boost: true,
            contextTokenLimit: 4096
        )
    }

    private func appContext() -> PrivateAIIntegrationService.AppContext {
        PrivateAIIntegrationService.AppContext(
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "",
            appVersion: nil
        )
    }
}

final class PrivateAIResidencyEvidenceTests: XCTestCase {
    func testExplicitNonReadyStatusClearsOnlyMatchingRuntimeEvidence() {
        var state = PrivateAIConfirmedResidency()
        let original = state.generation
        state.confirm(generation: original)
        state.observe(isResident: false, generation: original)
        XCTAssertFalse(state.isResident, "A configured or failed helper is no longer confirmed loaded")
        state.reset()
        state.confirm(generation: state.generation)
        state.observe(isResident: false, generation: original)
        XCTAssertTrue(state.isResident, "Late status from a retired helper cannot clear its replacement")
        state.observe(isResident: false, generation: state.generation)
        XCTAssertFalse(state.isResident)
    }

    func testConfiguredClientIsNotResidentAndRetiredCompletionCannotRestoreIt() {
        var state = PrivateAIConfirmedResidency()
        XCTAssertFalse(state.isResident)
        let original = state.generation
        state.confirm(generation: original)
        XCTAssertTrue(state.isResident)
        state.reset()
        XCTAssertFalse(state.isResident)
        state.confirm(generation: original)
        XCTAssertFalse(state.isResident)
        state.confirm(generation: state.generation)
        XCTAssertTrue(state.isResident)
    }
}

#if PRIVATE_AI_PROVIDER && canImport(FluidIntelligence)
import FluidIntelligence

private actor ResidencyDrainTestClient: FluidIntelligenceClient {
    let delay: Duration
    private(set) var shutdowns = 0
    private(set) var statusCalls = 0
    init(delay: Duration = .zero) { self.delay = delay }
    func capabilities() -> FluidIntelligenceCapabilities {
        FluidIntelligenceCapabilities(isAvailable: false, supportedTasks: [], backendKind: nil)
    }

    func status() -> FluidIntelligenceStatus {
        self.statusCalls += 1
        return FluidIntelligenceStatus(state: .ready, message: nil)
    }

    func warmUp() {}
    func run(_: FluidIntelligenceRequest) throws -> FluidIntelligenceResponse { throw CancellationError() }
    func shutdown() async {
        self.shutdowns += 1
        try? await Task.sleep(for: self.delay)
    }
}

final class PrivateAIRuntimeDrainTests: XCTestCase {
    func testConcurrentReplacementJoinsDrainAndReusesOneClient() async throws {
        let runtime = FluidPrivateAIRuntime()
        let old = ResidencyDrainTestClient(delay: .milliseconds(150))
        let replacement = ResidencyDrainTestClient()
        let unexpected = ResidencyDrainTestClient()
        let (_, originalGeneration) = try await runtime.testingResolveClient(runtime: self.configuration("old")) { old }
        await runtime.testingConfirmResidency(generation: originalGeneration)
        async let first = runtime.testingResolveClient(runtime: self.configuration("new")) { replacement }
        // Wait for actual drain entry, with a bounded failure exit.
        for _ in 0..<100 {
            if await old.shutdowns > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let shutdowns = await old.shutdowns
        XCTAssertEqual(shutdowns, 1)
        async let second = runtime.testingResolveClient(runtime: self.configuration("new")) { unexpected }
        let (one, two) = try await (first, second)
        XCTAssertEqual(one.1, two.1, "Both callers must receive the same owned client generation")
        let drainedSnapshot = await runtime.residencySnapshot()
        XCTAssertNil(drainedSnapshot, "Creating a replacement does not load it")
        let configuredState = await runtime.loadedModelState()
        XCTAssertEqual(configuredState?.state, .configured)
        await runtime.testingConfirmResidency(generation: originalGeneration)
        let staleSnapshot = await runtime.residencySnapshot()
        XCTAssertNil(staleSnapshot)
        await runtime.testingConfirmResidency(generation: one.1)
        let snapshot = await runtime.residencySnapshot()
        XCTAssertEqual(snapshot?.id, "new")
        let loadedState = await runtime.loadedModelState()
        XCTAssertEqual(loadedState?.state, .ready)
        XCTAssertEqual(loadedState?.modelID, "new")
        let calls = await replacement.statusCalls
        let otherCalls = await unexpected.statusCalls
        XCTAssertEqual(calls + otherCalls, 0, "Neither residency snapshots nor UI loaded-state reads may send status IPC")
        await runtime.unloadCachedRuntime(reason: "test")
        let unloadedState = await runtime.loadedModelState()
        XCTAssertNil(unloadedState)
        let replacementShutdowns = await replacement.shutdowns
        let unexpectedShutdowns = await unexpected.shutdowns
        XCTAssertEqual(replacementShutdowns + unexpectedShutdowns, 1, "Exactly one replacement may be installed and drained")
    }

    func testCancelledReplacementJoinsDrainWithoutCreatingNewRuntime() async throws {
        let runtime = FluidPrivateAIRuntime()
        let old = ResidencyDrainTestClient(delay: .milliseconds(100))
        _ = try await runtime.testingResolveClient(runtime: self.configuration("old")) { old }
        let cancelled = Task {
            try await runtime.testingResolveClient(runtime: self.configuration("new")) {
                XCTFail("Cancelled replacement must not create another client")
                return ResidencyDrainTestClient()
            }
        }
        for _ in 0..<100 {
            if await old.shutdowns > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Expected cancellation") } catch is CancellationError {} catch { XCTFail("Unexpected: \(error)") }
        let snapshot = await runtime.residencySnapshot()
        XCTAssertNil(snapshot)
        let shutdowns = await old.shutdowns
        XCTAssertEqual(shutdowns, 1)
    }

    private func configuration(_ id: String) -> PrivateAIIntegrationService.RuntimeConfiguration {
        .init(
            selectedProviderID: "test",
            providerKey: "test",
            baseURL: "",
            model: id,
            apiKey: "",
            localModelPath: nil,
            usesStablePromptPrefixKVCache: false,
            usesFluid1Boost: false,
            contextTokenLimit: 4096
        )
    }
}
#endif

final class PrivateAIRepetitionGuardTests: XCTestCase {
    func testRejectsLoopedPhraseInOutput() {
        let output = "Cleaned start. " + String(repeating: "TL;DR, ", count: 167)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "some long dictation here", output: output)) { error in
            guard case AIProcessingError.degenerateAIOutput = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testRejectsLoopedMultiWordPhrase() {
        let output = String(repeating: "and then we ", count: 12)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "x", output: output))
    }

    func testAcceptsNormalCleanupAndShortRepeats() throws {
        try PrivateAIIntegrationService.rejectRepetitionLoop(input: "no no no it is fine", output: "No, no, no, it is fine.")
    }

    func testRejectsLoopOnAPhraseTheInputDoesNotRepeat() {
        let input = String(repeating: "ha ", count: 12) + "please send the update"
        let output = String(repeating: "TL;DR, ", count: 167)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: input, output: output))
    }

    func testAcceptsMultiWordRunThatTheInputAlsoHasInAnotherRotation() throws {
        let input = "so " + String(repeating: "and then we ", count: 11)
        let output = "So, " + String(repeating: "then we and ", count: 11)
        try PrivateAIIntegrationService.rejectRepetitionLoop(input: input, output: output)
    }

    func testRejectsNewLoopNextToALoopTheInputHas() {
        let input = String(repeating: "ha ", count: 12) + "please send the update"
        let output = input + ". " + String(repeating: "TL;DR, ", count: 11)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: input, output: output))
    }

    func testRejectsLoopSeparatedByStandalonePunctuation() {
        let output = String(repeating: "and then we go \u{2014} ", count: 12)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "x", output: output))
    }

    func testRejectsLoopWithoutSpacesBetweenRepeats() {
        let output = String(repeating: "TL;DR,", count: 167)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "a normal dictation", output: output))
    }

    func testAcceptsOutputThatKeepsAnOverlappingRunFromTheInput() throws {
        let spoken = "one two " + String(repeating: "one two one ", count: 10)
        try PrivateAIIntegrationService.rejectRepetitionLoop(input: spoken, output: spoken)
    }

    func testRejectsLoopOfALongPhrase() {
        let output = String(repeating: "Please reconsider internationalization requirements. ", count: 10)
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "x", output: output))
    }

    func testRejectsLoopOfAShortWord() {
        XCTAssertThrowsError(try PrivateAIIntegrationService.rejectRepetitionLoop(input: "x", output: String(repeating: "no ", count: 10)))
    }

    func testAcceptsNumberWithRepeatedDigits() throws {
        try PrivateAIIntegrationService.rejectRepetitionLoop(input: "one trillion dollars", output: "1,000,000,000,000 dollars")
    }

    func testAcceptsRunThatTheInputAlsoHas() throws {
        let spoken = String(repeating: "ha ", count: 12)
        try PrivateAIIntegrationService.rejectRepetitionLoop(input: spoken, output: spoken)
    }
}
