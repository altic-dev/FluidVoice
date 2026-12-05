import Foundation

/// Which languages a meeting may be recorded or saved in.
nonisolated enum MeetingLanguageSupport {
    /// Saved meetings stay readable whatever engines are installed: removing a custom model must
    /// never make a meeting recorded in its language fail validation.
    static let persistableLanguageIDs: Set<String> =
        VoiceEngineLanguageCatalog.allLanguageIDs.union(VoiceEngineLanguageCatalog.parakeetV3LanguageIDs)

    /// Languages a new meeting can be set to now: Parakeet's, plus those of installed custom
    /// models that return word timings. A language-agnostic capable model adds every language.
    static func selectableLanguageIDs(customModels: [CustomSpeechModel]) -> Set<String> {
        var ids = VoiceEngineLanguageCatalog.parakeetV3LanguageIDs
        for model in customModels where model.providesWordTimings {
            if model.languageCodes.isEmpty { return Self.persistableLanguageIDs }
            ids.formUnion(model.languageCodes.filter(Self.persistableLanguageIDs.contains))
        }
        return ids
    }

    /// Saved custom models whose file is on disk: only these can transcribe a new recording, so
    /// a missing or damaged model must not offer its language.
    @MainActor static var availableCustomModels: [CustomSpeechModel] {
        SettingsStore.shared.customSpeechModels.filter { CustomSpeechModelLibrary.fileStatus(for: $0) == .present }
    }

    /// `selectableLanguageIDs` as catalog entries sorted by display name, for pickers.
    static func selectableLanguages(customModels: [CustomSpeechModel]) -> [VoiceEngineLanguage] {
        VoiceEngineLanguageCatalog.languages(withIDs: self.selectableLanguageIDs(customModels: customModels))
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
}
