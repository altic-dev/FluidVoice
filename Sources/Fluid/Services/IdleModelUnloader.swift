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
        let minutes = SettingsStore.normalizedModelIdleUnloadMinutes(SettingsStore.shared.modelIdleUnloadMinutes)
        guard minutes > 0 else {
            self.cancel()
            return
        }
        let (seconds, overflow) = minutes.multipliedReportingOverflow(by: 60)
        guard !overflow else {
            self.cancel()
            return
        }
        self.schedule(after: .seconds(seconds))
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
            // The sleep can finish just before cancel() or a newer schedule runs on the main actor; drop that stale wake-up.
            guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    private func fire() async {
        let asr = AppServices.shared.asr
        let overlay = NotchContentState.shared
        guard asr.isAsrReady else {
            self.countdown?.cancel()
            self.countdown = nil
            return
        }
        if !asr.canUnloadForIdle || overlay.isProcessing || overlay.isCommandProcessing {
            DebugLogger.shared.debug("Idle unload deferred: session active", source: "IdleModelUnloader")
            if SettingsStore.shared.modelIdleUnloadMinutes > 0 {
                self.schedule(after: .seconds(60))
            } else {
                self.cancel()
            }
            return
        }
        DebugLogger.shared.info("Idle unload: releasing speech model", source: "IdleModelUnloader")
        self.countdown?.cancel()
        self.countdown = nil
        asr.unloadForIdle()
    }
}
