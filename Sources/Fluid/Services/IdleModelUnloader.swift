import Foundation

/// Frees on-device speech and private AI models after a period without dictation
/// so FluidVoice stops pinning memory while idle. Recording never blocks on reload:
/// ASRService preloads in the background as soon as recording starts.
@MainActor
final class IdleModelUnloader {
    static let shared = IdleModelUnloader()

    private var countdown: Task<Void, Never>?

    private init() {}

    /// Restart the idle countdown after a dictation completes.
    func recordActivity() {
        let minutes = SettingsStore.shared.modelIdleUnloadMinutes
        guard minutes > 0 else {
            self.cancel()
            return
        }
        self.schedule(after: .seconds(minutes * 60))
    }

    /// Release models immediately (manual button in settings).
    func unloadNow() async {
        await self.fire()
    }

    /// Stop countdown while a recording session is active.
    func cancel() {
        self.countdown?.cancel()
        self.countdown = nil
    }

    private func schedule(after delay: Duration) {
        self.countdown?.cancel()
        self.countdown = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.fire()
        }
    }

    private func fire() async {
        let asr = AppServices.shared.asr
        let overlay = NotchContentState.shared
        if asr.isRunningOrStarting || overlay.isProcessing || overlay.isCommandProcessing {
            DebugLogger.shared.debug("Idle unload deferred: session active", source: "IdleModelUnloader")
            self.schedule(after: .seconds(60))
            return
        }
        DebugLogger.shared.info("Idle unload: releasing models", source: "IdleModelUnloader")
        self.countdown = nil
        await PrivateAIIntegrationService.shared.unloadCachedRuntime(reason: "idle")
        asr.unloadForIdle()
    }
}
