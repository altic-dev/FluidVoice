import Foundation

/// Pure policy helpers for coordinating GPU-backed ASR (such as Cohere v2 Metal or 2B GPU)
/// with local FluidDecode speculative work (prewarm, live partial prefill, stop clock wake).
enum DictationGPUCoordinationPolicy {
    /// Waking FluidDecode GPU clocks at recording stop only helps when ASR does not already run
    /// on the GPU (e.g., Parakeet or Cohere Nano on ANE). When ASR runs on the GPU, ASR itself
    /// wakes and saturates the GPU, so a concurrent FluidDecode wake pass only creates Metal
    /// command-queue contention.
    static func shouldWakePrivateAIOnStop(
        shouldUseAIOnStop: Bool,
        wasRewriteMode: Bool,
        wasCommandMode: Bool,
        usesPrivateAI: Bool,
        asrUsesGPU: Bool
    ) -> Bool {
        shouldUseAIOnStop && !wasRewriteMode && !wasCommandMode && usesPrivateAI && !asrUsesGPU
    }

    /// When ASR runs on the GPU, a freshly published partial marks the exact quiet window right
    /// after an ASR GPU pass finished, so live partial prefill should start immediately instead
    /// of sleeping into the next streaming timer tick. Non-GPU ASR keeps the 120 ms coalescing
    /// debounce.
    static func livePartialPrefillDebounceMilliseconds(asrUsesGPU: Bool) -> Int {
        asrUsesGPU ? 0 : 120
    }
}

/// Pure policy helpers for deciding when live partial LLM prefill is prefix-exact and ready to run.
enum DictationLivePartialPrefillPolicy {
    static let minimumWordCount = 6
    static let trailingUnstableWordCount = 2
    static let minimumCharacterDelta = 20

    /// Live partial prefill is prefix-exact whenever the final user message starts directly with
    /// the transcript (no `On screen:` re-ranking or `Before cursor:`/`Style:` prefix header).
    /// Context-trained models (`readsDictationContext == true`) still qualify whenever screen
    /// context is disabled and no style prefix is active.
    static func canPrefillLivePartial(
        usesPrivateAI: Bool,
        readsDictationContext: Bool,
        dictationScreenContextEnabled: Bool,
        hasStylePrefix: Bool,
        prefixKVCacheEnabled: Bool,
        hasCustomPrompt: Bool,
        disallowsCleanupStyle: Bool
    ) -> Bool {
        guard usesPrivateAI,
              prefixKVCacheEnabled,
              !hasCustomPrompt,
              !disallowsCleanupStyle
        else { return false }

        if readsDictationContext, dictationScreenContextEnabled || hasStylePrefix {
            return false
        }
        return true
    }

    /// Returns the stabilized transcript prefix to prefill, or `nil` if the partial is still too
    /// short or hasn't grown enough since the last prefilled prefix.
    static func stabilizedPrefixToPrefill(
        partialText: String,
        lastPrefilledText: String
    ) -> String? {
        let words = partialText.split(whereSeparator: \.isWhitespace)
        guard words.count >= self.minimumWordCount else { return nil }
        let stabilized = words.dropLast(self.trailingUnstableWordCount).joined(separator: " ")
        guard stabilized.count - lastPrefilledText.count >= self.minimumCharacterDelta else {
            return nil
        }
        return stabilized
    }
}

/// Serializes GPU-backed ASR passes against speculative FluidDecode Metal work so Cohere Metal
/// and FluidDecode never fight for the GPU command queue during live recording or at stop.
///
/// The actor only manages lease state (never running caller work on its executor), so
/// `runSpeculativeIfGPUIdle` and `beginStopFinalization` respond immediately even while a Metal
/// pass is executing on another executor.
///
/// Priority order:
/// 1. Final ASR (`isFinal: true`) and Final LLM cleanup (always admitted; never skipped).
/// 2. Streaming ASR (`isFinal: false`) (waits only for an active pass to drain cleanly).
/// 3. Speculative LLM (`prewarmDictation`, `prewarmDictationPartial`, `prepareDictationForStop`):
///    runs ONLY when the GPU is completely idle and no stop finalization or ASR pass is active
///    or queued; otherwise skips immediately so it never queues behind or delays ASR.
actor DictationGPUCoordinator {
    static let shared = DictationGPUCoordinator()

    enum Owner: Equatable, Sendable {
        case asrStreaming
        case asrFinal
        case llmSpeculative
        case llmFinal
    }

    struct Metrics: Equatable, Sendable {
        var asrStreamingRuns: Int = 0
        var asrFinalRuns: Int = 0
        var llmSpeculativeRuns: Int = 0
        var llmSpeculativeSkips: Int = 0
        var llmFinalRuns: Int = 0
    }

    private struct Waiter {
        let owner: Owner
        let continuation: CheckedContinuation<Void, Never>
    }

    private var activeOwner: Owner?
    private var pendingFinalASRWaiters: [Waiter] = []
    private var pendingStreamingASRWaiters: [Waiter] = []
    private var pendingFinalLLMWaiters: [Waiter] = []
    private var stopFinalizationTokens: Set<UUID> = []
    private var metrics = Metrics()

    /// Marks the start of stop-recording finalization (e.g., before CoreAudio teardown starts)
    /// so no late speculative LLM prefill can enter the GPU right before final GPU ASR runs.
    func beginStopFinalization() -> UUID {
        let token = UUID()
        self.stopFinalizationTokens.insert(token)
        return token
    }

    /// Releases a stop-finalization guard previously acquired with `beginStopFinalization()`.
    func endStopFinalization(_ token: UUID) {
        self.stopFinalizationTokens.remove(token)
    }

    /// Current GPU owner (primarily for diagnostics and tests).
    func currentOwner() -> Owner? {
        self.activeOwner
    }

    /// Snapshot of run/skip counters (primarily for diagnostics and tests).
    func currentMetrics() -> Metrics {
        self.metrics
    }

    /// Runs a GPU-backed ASR pass with exclusive GPU ownership on the caller's executor.
    /// Final ASR (`isFinal: true`) also blocks speculative LLM admission while waiting and running.
    nonisolated func withExclusiveASR<T>(
        isFinal: Bool,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let stopToken = await self.acquireASRSlot(isFinal: isFinal)
        do {
            let result = try await operation()
            await self.releaseASRSlot(stopToken: stopToken)
            return result
        } catch {
            await self.releaseASRSlot(stopToken: stopToken)
            throw error
        }
    }

    /// Runs final latency-critical LLM post-processing with exclusive GPU ownership on the caller's
    /// executor so no background speculative prewarm can overlap final cleanup.
    nonisolated func withExclusiveFinalLLM<T>(
        _ operation: () async throws -> T
    ) async rethrows -> T {
        await self.acquireFinalLLMSlot()
        do {
            let result = try await operation()
            await self.releaseSlot()
            return result
        } catch {
            await self.releaseSlot()
            throw error
        }
    }

    /// Runs speculative FluidDecode work (prewarm, live partial prefill, stop wake) ONLY if the
    /// GPU is completely idle and no ASR or stop-finalization work is active or queued.
    /// Returns `true` if the operation ran, or `false` if skipped immediately to avoid contention.
    @discardableResult
    nonisolated func runSpeculativeIfGPUIdle(
        _ operation: () async -> Void
    ) async -> Bool {
        guard await self.tryAcquireSpeculativeSlot() else {
            return false
        }
        await operation()
        await self.releaseSlot()
        return true
    }

    private func acquireASRSlot(isFinal: Bool) async -> UUID? {
        let stopToken = isFinal ? self.beginStopFinalization() : nil
        let targetOwner: Owner = isFinal ? .asrFinal : .asrStreaming
        await self.acquirePrioritySlot(for: targetOwner)
        if isFinal {
            self.metrics.asrFinalRuns += 1
        } else {
            self.metrics.asrStreamingRuns += 1
        }
        return stopToken
    }

    private func releaseASRSlot(stopToken: UUID?) {
        if let stopToken {
            self.stopFinalizationTokens.remove(stopToken)
        }
        self.releaseSlot()
    }

    private func acquireFinalLLMSlot() async {
        await self.acquirePrioritySlot(for: .llmFinal)
        self.metrics.llmFinalRuns += 1
    }

    private func tryAcquireSpeculativeSlot() -> Bool {
        guard !Task.isCancelled,
              self.activeOwner == nil,
              self.stopFinalizationTokens.isEmpty,
              self.pendingFinalASRWaiters.isEmpty,
              self.pendingStreamingASRWaiters.isEmpty,
              self.pendingFinalLLMWaiters.isEmpty
        else {
            self.metrics.llmSpeculativeSkips += 1
            return false
        }

        self.activeOwner = .llmSpeculative
        self.metrics.llmSpeculativeRuns += 1
        return true
    }

    private func acquirePrioritySlot(for owner: Owner) async {
        if self.activeOwner == nil {
            self.activeOwner = owner
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = Waiter(owner: owner, continuation: continuation)
            switch owner {
            case .asrFinal:
                self.pendingFinalASRWaiters.append(waiter)
            case .asrStreaming:
                self.pendingStreamingASRWaiters.append(waiter)
            case .llmFinal, .llmSpeculative:
                self.pendingFinalLLMWaiters.append(waiter)
            }
        }
    }

    private func releaseSlot() {
        if !self.pendingFinalASRWaiters.isEmpty {
            let next = self.pendingFinalASRWaiters.removeFirst()
            self.activeOwner = next.owner
            next.continuation.resume()
        } else if !self.pendingFinalLLMWaiters.isEmpty {
            let next = self.pendingFinalLLMWaiters.removeFirst()
            self.activeOwner = next.owner
            next.continuation.resume()
        } else if !self.pendingStreamingASRWaiters.isEmpty {
            let next = self.pendingStreamingASRWaiters.removeFirst()
            self.activeOwner = next.owner
            next.continuation.resume()
        } else {
            self.activeOwner = nil
        }
    }
}
