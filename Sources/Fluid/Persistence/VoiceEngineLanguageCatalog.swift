import Foundation
#if canImport(Speech)
import Speech
#endif

struct VoiceEngineLanguage: Identifiable, Equatable {
    let id: String
    let displayName: String
    let aliases: [String]
    let isPopular: Bool

    var popularDisplayName: String {
        self.id == "zh" ? "Mandarin" : self.displayName
    }
}

struct VoiceEngineLanguageRoute: Identifiable, Equatable {
    enum LanguageBinding: Hashable, Identifiable {
        case automatic
        case appleSpeech(localeIdentifier: String)
        case cohere(SettingsStore.CohereLanguage)
        case cohereV2(SettingsStore.CohereV2Language)
        case nemotron(SettingsStore.NemotronLanguage)
        case whisper(languageCode: String?)
        case tinyASR(languageCode: String?)

        var title: String {
            switch self {
            case .automatic, .cohereV2(.auto), .nemotron(.auto), .whisper(nil), .tinyASR(nil): return "Detect automatically"
            case let .cohere(language): return language.displayName
            case let .cohereV2(language): return language.displayName
            case let .nemotron(language): return language.compactDisplayName
            case let .whisper(code?): return VoiceEngineLanguageCatalog.displayName(forLanguageID: code)
            case let .tinyASR(code?): return VoiceEngineLanguageCatalog.displayName(forLanguageID: code)
            case let .appleSpeech(identifier): return Locale.current.localizedString(forIdentifier: identifier) ?? identifier
            }
        }

        var id: String {
            switch self {
            case .automatic:
                return "auto"
            case let .appleSpeech(localeIdentifier):
                return "apple-\(localeIdentifier)"
            case let .cohere(language):
                return "cohere-\(language.rawValue)"
            case let .cohereV2(language):
                return "cohere-v2-\(language.rawValue)"
            case let .nemotron(language):
                return "nemotron-\(language.rawValue)"
            case let .whisper(languageCode):
                return "whisper-\(languageCode ?? "auto")"
            case let .tinyASR(languageCode):
                return "tinyasr-\(languageCode ?? "auto")"
            }
        }
    }

    let language: VoiceEngineLanguage
    let model: SettingsStore.SpeechModel
    let binding: LanguageBinding

    var id: String {
        "\(self.language.id)-\(self.model.rawValue)-\(self.binding.id)"
    }

    var badgeText: String? {
        switch self.model {
        case .parakeetTDT, .parakeetTDTv2, .fluidParakeetMini, .fluidParakeetPico, .fluidParakeetPro:
            return "Optimized for FluidVoice"
        default:
            return nil
        }
    }
}

struct AppleSpeechLocaleOption: Identifiable, Equatable {
    let id: String
    let displayName: String
}

enum VoiceEngineLanguageCatalog {
    static func appleSpeechLocaleOptions(
        identifiers: [String],
        displayLocale: Locale = .current
    ) -> [AppleSpeechLocaleOption] {
        let uniqueIdentifiers = Set(identifiers.map { Self.normalizedLocaleIdentifier($0) })
        return uniqueIdentifiers
            .map { AppleSpeechLocaleOption(id: $0, displayName: displayLocale.localizedString(forIdentifier: $0) ?? $0) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func allLanguages(
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguage] {
        self.languageDefinitions.filter { language in
            !Self.routes(for: language, availableModels: availableModels).isEmpty
        }
    }

    static func popularLanguages(
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguage] {
        self.allLanguages(availableModels: availableModels).filter(\.isPopular)
    }

    static func searchableLanguages(
        query: String,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguage] {
        let languages = Self.allLanguages(availableModels: availableModels)
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty else { return languages }

        return languages.filter { language in
            language.displayName.lowercased().contains(normalizedQuery) ||
                language.id.lowercased().contains(normalizedQuery) ||
                language.aliases.contains { $0.lowercased().contains(normalizedQuery) }
        }
    }

    static func language(
        id: String,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> VoiceEngineLanguage? {
        self.allLanguages(availableModels: availableModels).first { $0.id == id }
    }

    /// Display name for a language ID without walking any routes; falls back to the system name.
    static func displayName(forLanguageID id: String) -> String {
        self.languageDefinitions.first { $0.id == id }?.displayName
            ?? Locale(identifier: "en").localizedString(forLanguageCode: id)
            ?? id
    }

    /// Every language a model can transcribe, derived from the same routes onboarding uses.
    static func languages(
        supportedBy model: SettingsStore.SpeechModel,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguage] {
        guard availableModels.contains(model) else { return [] }
        return self.languagesByModel[model] ?? []
    }

    private static let languagesByModel: [SettingsStore.SpeechModel: [VoiceEngineLanguage]] = {
        var result: [SettingsStore.SpeechModel: [VoiceEngineLanguage]] = [:]
        for language in Self.languageDefinitions {
            for route in Self.routeCandidates(for: language) {
                result[route.model, default: []].append(language)
            }
        }
        return result
    }()

    /// The dictation picker reads the same preference the selected provider will use.
    static func binding(for model: SettingsStore.SpeechModel, settings: SettingsStore) -> VoiceEngineLanguageRoute.LanguageBinding {
        if model.isWhisperModel { return .whisper(languageCode: settings.selectedWhisperLanguageCode) }
        switch model {
        case .appleSpeech, .appleSpeechAnalyzer: return .appleSpeech(localeIdentifier: settings.selectedAppleSpeechLocaleIdentifier)
        case .cohereTranscribeSixBit: return .cohere(settings.selectedCohereLanguage)
        case .cohereV2, .cohereV2Nano: return .cohereV2(settings.selectedCohereV2Language)
        case .nemotronOffline, .nemotronStreaming, .nemotronStreaming320: return .nemotron(settings.selectedNemotronLanguage)
        case .tinyASR: return .tinyASR(languageCode: settings.selectedTinyASRLanguageCode)
        default: return .automatic
        }
    }

    static func dictationChoices(for model: SettingsStore.SpeechModel) async -> [VoiceEngineLanguageRoute.LanguageBinding] {
        typealias Binding = VoiceEngineLanguageRoute.LanguageBinding
        if model.isWhisperModel {
            return [.whisper(languageCode: nil)] + self.whisperLanguages.sorted { $0.displayName < $1.displayName }.map { .whisper(languageCode: $0.id) }
        }
        switch model {
        case .cohereTranscribeSixBit: return SettingsStore.CohereLanguage.allCases.map(Binding.cohere)
        case .cohereV2, .cohereV2Nano: return SettingsStore.CohereV2Language.allCases.map(Binding.cohereV2)
        case .nemotronOffline, .nemotronStreaming, .nemotronStreaming320: return SettingsStore.NemotronLanguage.allCases.map(Binding.nemotron)
        case .tinyASR:
            // Every language any pack can transcribe. Picking one routes to the
            // recommended pack that contains it (see `apply`), so the model picker
            // never needs a pack chosen first.
            let codes = TinyASRSpeechModelCatalog.allLanguageCodes.sorted {
                Self.displayName(forLanguageID: $0).localizedStandardCompare(Self.displayName(forLanguageID: $1)) == .orderedAscending
            }
            return [.tinyASR(languageCode: nil)] + codes.map { Binding.tinyASR(languageCode: $0) }
        case .appleSpeech, .appleSpeechAnalyzer:
            let identifiers: [String]
            if model == .appleSpeechAnalyzer, #available(macOS 26, *) {
                identifiers = await AppleSpeechAnalyzerProvider.supportedLocaleIdentifiers()
            } else {
                identifiers = Array(await self.loadLegacyAppleLocaleIDs())
            }
            return self.appleSpeechLocaleOptions(identifiers: identifiers).map { .appleSpeech(localeIdentifier: $0.id) }
        default: return []
        }
    }

    /// The language the selected model's own setting fixes, or nil when the model detects it.
    static func boundLanguageID(settings: SettingsStore) -> String? {
        switch self.binding(for: settings.selectedSpeechModel, settings: settings) {
        case .automatic, .cohereV2(.auto), .nemotron(.auto), .tinyASR(nil): return nil
        case let .whisper(code): return code
        case let .tinyASR(code): return code
        case let .appleSpeech(identifier): return Locale(identifier: identifier).language.languageCode?.identifier
        case let .cohere(language): return language.rawValue
        case let .cohereV2(language): return language.rawValue
        case let .nemotron(language): return self.languageID(forNemotronLanguage: language)
        }
    }

    /// The language the model pickers start from: the selected model's own language setting when
    /// it has one, otherwise the language the user chose.
    static func preferredLanguageID(
        settings: SettingsStore,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> String {
        if let bound = self.boundLanguageID(settings: settings), self.language(id: bound, availableModels: availableModels) != nil {
            return bound
        }
        return settings.onboardingSelectedLanguageID
    }

    static var whisperLanguages: [VoiceEngineLanguage] {
        self.languageDefinitions.filter { self.whisperLanguageCode(for: $0.id) != nil }
    }

    static func whisperLanguage(forCode languageCode: String) -> VoiceEngineLanguage? {
        self.whisperLanguages.first { self.whisperLanguageCode(for: $0.id) == languageCode }
    }

    static func routes(
        for language: VoiceEngineLanguage,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguageRoute] {
        self.routeCandidates(for: language).filter { route in
            availableModels.contains(route.model)
        }
    }

    static func routes(
        forLanguageID languageID: String,
        availableModels: [SettingsStore.SpeechModel] = SettingsStore.SpeechModel.availableModels
    ) -> [VoiceEngineLanguageRoute] {
        guard let language = Self.language(id: languageID, availableModels: availableModels) else {
            return []
        }
        return Self.routes(for: language, availableModels: availableModels)
    }

    static func apply(_ route: VoiceEngineLanguageRoute, to settings: SettingsStore = .shared) {
        settings.onboardingSelectedLanguageID = route.language.id
        settings.selectedSpeechModel = route.model
        if route.model == .tinyASR,
           let pack = TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: route.language.id)
        {
            // Onboarding with a TinyASR route starts from the most focused pack
            // for the chosen language; other packs can be added later.
            settings.selectTinyASRPack(id: pack.id)
        }
        self.apply(route.binding, to: settings)
    }

    static func apply(_ binding: VoiceEngineLanguageRoute.LanguageBinding, to settings: SettingsStore) {
        switch binding {
        case .automatic:
            break
        case let .whisper(languageCode):
            settings.selectedWhisperLanguageCode = languageCode
        case let .appleSpeech(localeIdentifier):
            settings.selectedAppleSpeechLocaleIdentifier = localeIdentifier
        case let .cohere(language):
            settings.selectedCohereLanguage = language
        case let .cohereV2(language):
            settings.selectedCohereV2Language = language
        case let .nemotron(language):
            settings.selectedNemotronLanguage = language
        case let .tinyASR(languageCode):
            if let languageCode,
               !TinyASRSpeechModelCatalog.resolvedPacks(forIDs: settings.selectedTinyASRPackIDs)
               .contains(where: { $0.contains(languageCode: languageCode) }),
               let pack = TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: languageCode)
            {
                // Auto-route: add the pack that covers this language instead of
                // replacing the user's selected packs.
                var ids = settings.selectedTinyASRPackIDs
                if !ids.contains(pack.id) { ids.append(pack.id) }
                settings.setTinyASRPackIDs(ids)
            }
            settings.selectedTinyASRLanguageCode = languageCode
        }
    }

    private static func routeCandidates(for language: VoiceEngineLanguage) -> [VoiceEngineLanguageRoute] {
        var routes: [VoiceEngineLanguageRoute] = []

        if language.id == "en" {
            routes.append(Self.route(language, .parakeetTDTv2, .automatic))
            routes.append(Self.route(language, .parakeetRealtime, .automatic))
        }

        if Self.parakeetV3LanguageIDs.contains(language.id) {
            routes.append(Self.route(language, .parakeetTDT, .automatic))
            routes.append(Self.route(language, .fluidParakeetMini, .automatic))
            routes.append(Self.route(language, .fluidParakeetPico, .automatic))
            routes.append(Self.route(language, .fluidParakeetPro, .automatic))
        }

        if let cohereLanguage = Self.cohereLanguage(for: language.id) {
            routes.append(Self.route(language, .cohereTranscribeSixBit, .cohere(cohereLanguage)))
        }

        if let cohereV2Language = Self.cohereV2Language(for: language.id) {
            routes.append(Self.route(language, .cohereV2, .cohereV2(cohereV2Language)))
            routes.append(Self.route(language, .cohereV2Nano, .cohereV2(cohereV2Language)))
        }

        if let nemotronLanguage = Self.nemotronLanguage(for: language.id) {
            routes.append(Self.route(language, .nemotronStreaming, .nemotron(nemotronLanguage)))
            routes.append(Self.route(language, .nemotronOffline, .nemotron(nemotronLanguage)))
        }

        if TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: language.id) != nil {
            // One TinyASR route per language; `apply(.tinyASR(code))` selects the
            // most focused pack that contains it, so duplicate routes per pack would
            // only repeat the same choice.
            routes.append(Self.route(language, .tinyASR, .tinyASR(languageCode: language.id)))
        }

        if let whisperLanguageCode = Self.whisperLanguageCode(for: language.id) {
            for model in Self.whisperModelOrder {
                routes.append(Self.route(language, model, .whisper(languageCode: whisperLanguageCode)))
            }
        }

        if Self.qwenLanguageIDs.contains(language.id) {
            routes.append(Self.route(language, .qwen3Asr17B, .automatic))
        }

        if let appleSpeechAnalyzerLocale = Self.appleSpeechAnalyzerLocaleIdentifier(for: language.id) {
            routes.append(Self.route(language, .appleSpeechAnalyzer, .appleSpeech(localeIdentifier: appleSpeechAnalyzerLocale)))
        }

        if let appleSpeechLegacyLocale = Self.appleSpeechLegacyLocaleIdentifier(for: language.id) {
            routes.append(Self.route(language, .appleSpeech, .appleSpeech(localeIdentifier: appleSpeechLegacyLocale)))
        }

        return routes
    }

    private static func route(
        _ language: VoiceEngineLanguage,
        _ model: SettingsStore.SpeechModel,
        _ binding: VoiceEngineLanguageRoute.LanguageBinding
    ) -> VoiceEngineLanguageRoute {
        VoiceEngineLanguageRoute(language: language, model: model, binding: binding)
    }

    private static func cohereLanguage(for languageID: String) -> SettingsStore.CohereLanguage? {
        self.cohereLanguageMap[languageID]
    }

    private static func cohereV2Language(for languageID: String) -> SettingsStore.CohereV2Language? {
        guard languageID != SettingsStore.CohereV2Language.auto.rawValue else { return nil }
        return SettingsStore.CohereV2Language(rawValue: languageID)
    }

    private static func nemotronLanguage(for languageID: String) -> SettingsStore.NemotronLanguage? {
        self.nemotronLanguageMap[languageID]
    }

    static func whisperLanguageCode(for languageID: String) -> String? {
        self.whisperLanguageCodeMap[languageID]
    }

    private static func appleSpeechAnalyzerLocaleIdentifier(for languageID: String) -> String? {
        self.appleSpeechAnalyzerLocaleMap[languageID]
    }

    private static func appleSpeechLegacyLocaleIdentifier(for languageID: String) -> String? {
        guard let preferredLocales = self.appleSpeechLegacyLocalePreferences[languageID] else {
            return nil
        }

        let supportedLocales = self.legacyAppleLocaleIDs
        return preferredLocales.first { supportedLocales.contains($0) }
    }

    private static let popularLanguageIDs: Set<String> = [
        "en",
        "es",
        "fr",
        "de",
        "pt",
        "it",
        "ja",
        "ko",
        "zh",
        "hi",
        "ar",
    ]

    nonisolated static let parakeetV3LanguageIDs = Set(ParakeetSpeechModelCatalog.v3.supportedLanguageCodes)

    /// Qwen3-ASR's 30 recognition languages in this catalog's IDs (Qwen calls Filipino "fil"; Cantonese has no entry here).
    nonisolated static let qwenLanguageIDs: Set<String> = [
        "ar", "cs", "da", "de", "el", "en", "es", "fa", "fi", "fr",
        "hi", "hu", "id", "it", "ja", "ko", "mk", "ms", "nl", "pl",
        "pt", "ro", "ru", "sv", "th", "tl", "tr", "vi", "zh",
    ]

    private static let cohereLanguageMap: [String: SettingsStore.CohereLanguage] = [
        "ar": .arabic,
        "de": .german,
        "el": .greek,
        "en": .english,
        "es": .spanish,
        "fr": .french,
        "it": .italian,
        "ja": .japanese,
        "ko": .korean,
        "nl": .dutch,
        "pl": .polish,
        "pt": .portuguese,
        "vi": .vietnamese,
        "zh": .mandarinChinese,
    ]

    private static let nemotronLanguageMap: [String: SettingsStore.NemotronLanguage] = {
        let supportedLanguageIDs = Set(Self.languageDefinitions.map(\.id))
        var languageMap: [String: SettingsStore.NemotronLanguage] = [:]

        for nemotronLanguage in SettingsStore.NemotronLanguage.allCases where nemotronLanguage.rawValue != SettingsStore.NemotronLanguage.auto.rawValue {
            let languageID = Self.languageID(forNemotronLanguage: nemotronLanguage)
            guard supportedLanguageIDs.contains(languageID) else { continue }
            languageMap[languageID] = nemotronLanguage
        }

        return languageMap
    }()

    private static func languageID(forNemotronLanguage language: SettingsStore.NemotronLanguage) -> String {
        switch language.rawValue {
        case "nb-NO":
            return "no"
        default:
            return language.rawValue
                .split(separator: "-", maxSplits: 1)
                .first
                .map(String.init) ?? language.rawValue
        }
    }

    private static let whisperModelOrder: [SettingsStore.SpeechModel] = [
        .whisperSmall,
        .whisperLargeTurbo,
    ]

    private static let appleSpeechAnalyzerLocaleMap: [String: String] = [
        "de": "de-DE",
        "en": "en-US",
        "es": "es-US",
        "fr": "fr-FR",
        "it": "it-IT",
        "ja": "ja-JP",
        "ko": "ko-KR",
        "pt": "pt-BR",
        "zh": "zh-CN",
    ]

    private static let appleSpeechLegacyLocalePreferences: [String: [String]] = [
        "ar": ["ar-SA"],
        "ca": ["ca-ES"],
        "cs": ["cs-CZ"],
        "da": ["da-DK"],
        "de": ["de-DE", "de-AT", "de-CH"],
        "el": ["el-GR"],
        "en": ["en-US", "en-GB", "en-CA", "en-AU", "en-IN"],
        "es": ["es-US", "es-ES", "es-MX", "es-419"],
        "fi": ["fi-FI"],
        "fr": ["fr-FR", "fr-CA", "fr-BE", "fr-CH"],
        "he": ["he-IL"],
        "hi": ["hi-IN"],
        "hr": ["hr-HR"],
        "hu": ["hu-HU"],
        "id": ["id-ID"],
        "it": ["it-IT", "it-CH"],
        "ja": ["ja-JP"],
        "ko": ["ko-KR"],
        "ms": ["ms-MY"],
        "nl": ["nl-NL", "nl-BE"],
        "no": ["nb-NO"],
        "pl": ["pl-PL"],
        "pt": ["pt-BR", "pt-PT"],
        "ro": ["ro-RO"],
        "ru": ["ru-RU"],
        "sk": ["sk-SK"],
        "sv": ["sv-SE"],
        "th": ["th-TH"],
        "tr": ["tr-TR"],
        "uk": ["uk-UA"],
        "vi": ["vi-VN"],
        "zh": ["zh-CN", "zh-TW", "zh-HK"],
    ]

    nonisolated static func loadLegacyAppleLocaleIDs() async -> Set<String> {
        await Task.detached(priority: .userInitiated) { Self.legacyAppleLocaleIDs }.value
    }

    private nonisolated static let legacyAppleLocaleIDs: Set<String> = {
        #if canImport(Speech)
        if #available(macOS 10.15, *) {
            return Set(SFSpeechRecognizer.supportedLocales().map { Self.normalizedLocaleIdentifier($0.identifier) })
        }
        #endif
        return []
    }()

    private nonisolated static func normalizedLocaleIdentifier(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-")
    }

    private static let whisperLanguageCodeMap: [String: String] = {
        var languageMap: [String: String] = [:]
        for language in Self.languageDefinitions {
            let whisperCode = language.id
            guard Self.whisperSupportedLanguageCodes.contains(whisperCode) else { continue }
            languageMap[language.id] = whisperCode
        }
        return languageMap
    }()

    private static let whisperSupportedLanguageCodes: Set<String> = [
        "af", "am", "ar", "as", "az", "ba", "be", "bg", "bn", "bo",
        "br", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es",
        "et", "eu", "fa", "fi", "fo", "fr", "gl", "gu", "ha", "haw",
        "he", "hi", "hr", "ht", "hu", "hy", "id", "is", "it", "ja",
        "jw", "ka", "kk", "km", "kn", "ko", "la", "lb", "ln", "lo",
        "lt", "lv", "mg", "mi", "mk", "ml", "mn", "mr", "ms", "mt",
        "my", "ne", "nl", "nn", "no", "oc", "pa", "pl", "ps", "pt",
        "ro", "ru", "sa", "sd", "si", "sk", "sl", "sn", "so", "sq",
        "sr", "su", "sv", "sw", "ta", "te", "tg", "th", "tk", "tl",
        "tr", "tt", "uk", "ur", "uz", "vi", "yi", "yo", "zh",
    ]

    private static let languageDefinitions: [VoiceEngineLanguage] = [
        Self.language("af", "Afrikaans"),
        Self.language("am", "Amharic"),
        Self.language("ar", "Arabic", aliases: ["Arab"]),
        Self.language("as", "Assamese"),
        Self.language("az", "Azerbaijani"),
        Self.language("ba", "Bashkir"),
        Self.language("be", "Belarusian"),
        Self.language("bg", "Bulgarian"),
        Self.language("bn", "Bengali", aliases: ["Bangla"]),
        Self.language("bo", "Tibetan"),
        Self.language("br", "Breton"),
        Self.language("bs", "Bosnian"),
        Self.language("ca", "Catalan"),
        Self.language("cs", "Czech"),
        Self.language("cy", "Welsh"),
        Self.language("da", "Danish"),
        Self.language("de", "German", aliases: ["Deutsch"]),
        Self.language("el", "Greek"),
        Self.language("en", "English"),
        Self.language("es", "Spanish", aliases: ["Castilian"]),
        Self.language("et", "Estonian"),
        Self.language("eu", "Basque"),
        Self.language("fa", "Persian", aliases: ["Farsi"]),
        Self.language("fi", "Finnish"),
        Self.language("fo", "Faroese"),
        Self.language("fr", "French"),
        Self.language("gl", "Galician"),
        Self.language("gu", "Gujarati"),
        Self.language("ha", "Hausa"),
        Self.language("haw", "Hawaiian"),
        Self.language("he", "Hebrew"),
        Self.language("hi", "Hindi"),
        Self.language("hr", "Croatian"),
        Self.language("ht", "Haitian Creole"),
        Self.language("hu", "Hungarian"),
        Self.language("hy", "Armenian"),
        Self.language("id", "Indonesian"),
        Self.language("is", "Icelandic"),
        Self.language("it", "Italian"),
        Self.language("ja", "Japanese"),
        Self.language("jw", "Javanese"),
        Self.language("ka", "Georgian"),
        Self.language("kk", "Kazakh"),
        Self.language("km", "Khmer"),
        Self.language("kn", "Kannada"),
        Self.language("ko", "Korean"),
        Self.language("ku", "Kurdish"),
        Self.language("ky", "Kyrgyz"),
        Self.language("la", "Latin"),
        Self.language("lb", "Luxembourgish"),
        Self.language("ln", "Lingala"),
        Self.language("lo", "Lao"),
        Self.language("lt", "Lithuanian"),
        Self.language("lv", "Latvian"),
        Self.language("mg", "Malagasy"),
        Self.language("mi", "Maori"),
        Self.language("mk", "Macedonian"),
        Self.language("ml", "Malayalam"),
        Self.language("mn", "Mongolian"),
        Self.language("mr", "Marathi"),
        Self.language("ms", "Malay"),
        Self.language("mt", "Maltese"),
        Self.language("my", "Myanmar", aliases: ["Burmese"]),
        Self.language("ne", "Nepali"),
        Self.language("nl", "Dutch"),
        Self.language("nn", "Norwegian Nynorsk"),
        Self.language("no", "Norwegian", aliases: ["Norwegian Bokmal"]),
        Self.language("oc", "Occitan"),
        Self.language("or", "Odia", aliases: ["Oriya"]),
        Self.language("pa", "Punjabi"),
        Self.language("pl", "Polish"),
        Self.language("ps", "Pashto"),
        Self.language("pt", "Portuguese"),
        Self.language("ro", "Romanian", aliases: ["Moldavian", "Moldovan"]),
        Self.language("ru", "Russian"),
        Self.language("sa", "Sanskrit"),
        Self.language("sd", "Sindhi"),
        Self.language("si", "Sinhala", aliases: ["Sinhalese"]),
        Self.language("sk", "Slovak"),
        Self.language("sl", "Slovenian"),
        Self.language("sn", "Shona"),
        Self.language("so", "Somali"),
        Self.language("sq", "Albanian"),
        Self.language("sr", "Serbian"),
        Self.language("su", "Sundanese"),
        Self.language("sv", "Swedish"),
        Self.language("sw", "Swahili"),
        Self.language("ta", "Tamil"),
        Self.language("te", "Telugu"),
        Self.language("tg", "Tajik"),
        Self.language("th", "Thai"),
        Self.language("tk", "Turkmen"),
        Self.language("tl", "Tagalog", aliases: ["Filipino"]),
        Self.language("tr", "Turkish"),
        Self.language("tt", "Tatar"),
        Self.language("uk", "Ukrainian"),
        Self.language("ur", "Urdu"),
        Self.language("uz", "Uzbek"),
        Self.language("vi", "Vietnamese"),
        Self.language("yi", "Yiddish"),
        Self.language("yo", "Yoruba"),
        Self.language("yue", "Cantonese"),
        Self.language("zh", "Mandarin Chinese", aliases: ["Chinese", "Mandarin"]),
    ]

    private static func language(
        _ id: String,
        _ displayName: String,
        aliases: [String] = []
    ) -> VoiceEngineLanguage {
        VoiceEngineLanguage(
            id: id,
            displayName: displayName,
            aliases: aliases,
            isPopular: self.popularLanguageIDs.contains(id)
        )
    }
}
