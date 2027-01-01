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
    static let live = OnboardingModelSetup()

    enum VoiceModel: Equatable {
        case notStarted
        case preparing
        case ready
        case failed(String)
    }

    @Published private(set) var voiceModel: VoiceModel = .notStarted
    private var task: Task<Void, Never>?

    func start(prepareVoiceModel: @escaping () async throws -> Void, enableCleanup: @escaping () -> Void) {
        guard self.task == nil else { return }
        self.voiceModel = .preparing
        self.task = Task {
            defer { self.task = nil }
            do {
                try await prepareVoiceModel()
                try Task.checkCancellation()
                self.voiceModel = .ready
                enableCleanup()
            } catch is CancellationError {
                self.voiceModel = .notStarted
            } catch {
                self.voiceModel = Task.isCancelled ? .notStarted : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        self.task?.cancel()
    }
}
