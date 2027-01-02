import Foundation

/// The cleanup model picked in onboarding's Advanced view.
enum OnboardingCleanupChoice: Equatable {
    case off
    case existing
    case model(id: String)
}

/// Cleanup set up before onboarding was replayed, such as another AI provider.
struct OnboardingExistingCleanup: Equatable {
    let name: String
    let promptSelection: SettingsStore.DictationPromptSelection

    /// Nil when cleanup is off or uses one of the models onboarding already lists.
    @MainActor
    static func current(in settings: SettingsStore) -> OnboardingExistingCleanup? {
        let selection = settings.dictationPromptSelection
        guard selection != .privateAI, DictationAIPostProcessingGate.isOnboardingChoiceConfigured() else { return nil }
        let providerID = DictationProviderRoute.resolve(settings: settings, dictationSlot: .primary).providerID
        let name = settings.savedProviders.first { $0.id == providerID }?.name ?? ModelRepository.shared.displayName(for: providerID)
        return OnboardingExistingCleanup(name: name, promptSelection: selection)
    }
}

/// Where the picked model stands in onboarding's Advanced view.
enum OnboardingModelChoiceStatus: Equatable {
    case checking
    /// Nothing to set up, because cleanup is off.
    case notNeeded
    case needsDownload(bytes: Int64?)
    /// On this Mac but not in use yet. The label says why, such as "Downloaded" or "Built-in".
    case available(label: String)
    case cancelling
    case settingUp(OnboardingModelState)

    var isWorking: Bool {
        switch self {
        case .cancelling, .settingUp(.preparing): true
        case .checking, .notNeeded, .needsDownload, .available, .settingUp(.failed), .settingUp(.ready): false
        }
    }

    var text: String {
        switch self {
        case .checking: "Checking…"
        case .notNeeded: "No download"
        case let .needsDownload(bytes): bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Not downloaded"
        case let .available(label): label
        case .cancelling: "Cancelling…"
        case let .settingUp(.preparing(status, _)): status
        case let .settingUp(.failed(message)): message
        case .settingUp(.ready): "In use"
        }
    }
}

/// What Advanced's main button does for the picked models.
enum OnboardingModelChoiceAction: Equatable {
    case wait
    case download(count: Int, bytes: Int64?)
    case proceed

    /// `cleanup` is nil when this Mac or build can't clean up text.
    init(voice: OnboardingModelChoiceStatus, cleanup: OnboardingModelChoiceStatus?) {
        let statuses = [voice, cleanup ?? .notNeeded]
        // Dictation can't work without its model. Cleanup can be retried on the next step.
        if case .settingUp(.failed) = voice {
            self = .wait
            return
        }
        guard !statuses.contains(.checking), !statuses.contains(.cancelling) else {
            self = .wait
            return
        }
        let downloads = statuses.compactMap { status -> Int64?? in
            if case let .needsDownload(bytes) = status { bytes } else { nil }
        }
        guard !downloads.isEmpty else {
            self = .proceed
            return
        }
        let sizes = downloads.compactMap(\.self)
        self = .download(count: downloads.count, bytes: sizes.count == downloads.count ? sizes.reduce(0, +) : nil)
    }

    var title: String {
        switch self {
        case .wait, .proceed: return "Continue"
        case let .download(count, bytes):
            let title = count > 1 ? "Download both" : "Download"
            guard let bytes else { return title }
            return "\(title) (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
        }
    }
}
