import Combine
import Foundation

/// How someone chose to set up models during onboarding.
enum OnboardingSetupChoice: String {
    /// FluidVoice picks the transcription and cleanup models and sets them up in the background.
    case recommended
    /// They pick both models themselves, or only transcription.
    case custom
}

enum OnboardingStep: Int, CaseIterable {
    case landing = 0
    case permissions = 1
    case language = 2
    case voiceModel = 3
    case playground = 4
}

/// Downloads and loads the voice model, then turns on cleanup. Outlives the onboarding window,
/// so someone can finish onboarding while it works.
@MainActor
final class OnboardingModelSetup: ObservableObject {
    static let live = OnboardingModelSetup(setPending: { SettingsStore.shared.isOnboardingVoiceModelPending = $0 })

    enum VoiceModel: Equatable {
        case notStarted
        case preparing
        case ready
        case failed(String)
    }

    @Published private(set) var voiceModel: VoiceModel = .notStarted
    private var task: Task<Void, Never>?
    private let setPending: (Bool) -> Void

    init(setPending: @escaping (Bool) -> Void) {
        self.setPending = setPending
    }

    func start(prepareVoiceModel: @escaping () async throws -> Void, enableCleanup: @escaping () -> Void) {
        guard self.task == nil else { return }
        self.voiceModel = .preparing
        self.setPending(true)
        self.task = Task {
            defer { self.task = nil }
            do {
                try await prepareVoiceModel()
                try Task.checkCancellation()
                self.voiceModel = .ready
                self.setPending(false)
                enableCleanup()
            } catch is CancellationError {
                self.voiceModel = .notStarted
            } catch {
                self.voiceModel = Task.isCancelled ? .notStarted : .failed(error.localizedDescription)
            }
        }
    }

    /// Quitting also cancels the task, but only this stops setup from continuing at the next launch.
    func cancel() {
        self.setPending(false)
        self.task?.cancel()
    }
}

extension OnboardingModelSetup {
    func setUpSelectedModel() {
        let asr = AppServices.shared.asr
        self.start(
            prepareVoiceModel: { try await asr.ensureAsrReady(source: .onboarding) },
            enableCleanup: {
                if SettingsStore.shared.isOnboardingCleanupPending { OnboardingAISetupController.live.enableRecommendedForDictation() }
            }
        )
    }

    /// Continues whatever was still being set up when FluidVoice quit.
    func resume() {
        let settings = SettingsStore.shared
        let resumesVoiceModel = settings.isOnboardingVoiceModelPending
        if resumesVoiceModel { self.setUpSelectedModel() }
        // Recommended turns cleanup on once the voice model is ready.
        if settings.isOnboardingCleanupPending, !resumesVoiceModel || settings.onboardingSetupChoice == .custom {
            OnboardingAISetupController.live.enableRecommendedForDictation()
        }
    }
}
