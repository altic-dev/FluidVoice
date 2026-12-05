import Foundation

/// Applies a language to the selected speech model for one run and restores the previous value.
@MainActor
final class ProviderLanguagePin {
    private enum Desired {
        case none
        case apple(String)
        case cohere(SettingsStore.CohereLanguage)
        case nemotron(SettingsStore.NemotronLanguage)
        case whisper(String?)
    }

    private enum Restoration {
        case none
        case apple(String)
        case cohere(SettingsStore.CohereLanguage)
        case nemotron(SettingsStore.NemotronLanguage)
        case whisper(String?)
    }

    let languageCode: String
    private let settings: SettingsStore
    private let desired: Desired
    private let restoration: Restoration

    init?(languageCode: String, model: SettingsStore.SpeechModel, settings: SettingsStore) {
        guard let route = VoiceEngineLanguageCatalog.routes(
            forLanguageID: languageCode,
            availableModels: [model]
        ).first else { return nil }
        self.languageCode = route.language.id
        self.settings = settings
        switch route.binding {
        case .automatic:
            self.desired = .none
            self.restoration = .none
        case let .whisper(code):
            self.desired = .whisper(code)
            self.restoration = .whisper(settings.selectedWhisperLanguageCode)
        case let .appleSpeech(localeIdentifier):
            self.desired = .apple(localeIdentifier)
            self.restoration = .apple(settings.selectedAppleSpeechLocaleIdentifier)
        case let .cohere(language):
            self.desired = .cohere(language)
            self.restoration = .cohere(settings.selectedCohereLanguage)
        case let .nemotron(language):
            self.desired = .nemotron(language)
            self.restoration = .nemotron(settings.selectedNemotronLanguage)
        }
        self.apply()
    }

    func apply() {
        switch self.desired {
        case .none: break
        case let .apple(identifier): self.settings.selectedAppleSpeechLocaleIdentifier = identifier
        case let .cohere(language): self.settings.selectedCohereLanguage = language
        case let .nemotron(language): self.settings.selectedNemotronLanguage = language
        case let .whisper(code): self.settings.selectedWhisperLanguageCode = code
        }
    }

    func restore() {
        switch self.restoration {
        case .none:
            break
        case let .apple(identifier):
            self.settings.selectedAppleSpeechLocaleIdentifier = identifier
        case let .cohere(language):
            self.settings.selectedCohereLanguage = language
        case let .nemotron(language):
            self.settings.selectedNemotronLanguage = language
        case let .whisper(code):
            self.settings.selectedWhisperLanguageCode = code
        }
    }
}
