@testable import FluidVoice_Debug
import XCTest

@MainActor
final class TinyASRTests: XCTestCase {
    // MARK: - Pack catalog

    func testCatalogListsAllTelegramPacksWithTheFeaturedBundleFirst() {
        let packs = TinyASRSpeechModelCatalog.packs
        XCTAssertEqual(packs.count, 38)
        XCTAssertEqual(Set(packs.map(\.id)).count, 38, "Pack IDs must be unique")
        XCTAssertEqual(packs.first?.id, TinyASRSpeechModelCatalog.defaultPackID)
        XCTAssertEqual(packs.first?.languageCodes, ["en", "ru", "uk"])
        XCTAssertTrue(packs.allSatisfy { $0.expectedDownloadBytes > 0 })
        XCTAssertTrue(packs.allSatisfy { $0.archiveURL?.path.hasSuffix("/\($0.archiveFileName)") == true })
    }

    func testCatalogCoversSeventyFiveLanguages() {
        var languages = Set<String>()
        for pack in TinyASRSpeechModelCatalog.packs {
            languages.formUnion(pack.languageCodes)
        }
        XCTAssertGreaterThanOrEqual(languages.count, 70)
        XCTAssertTrue(languages.isSuperset(of: ["en", "ru", "uk"]))
    }

    func testResolvedPackFallsBackToTheFeaturedBundle() {
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPack(forID: nil).id, "en-ru-uk")
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPack(forID: "not-a-pack").id, "en-ru-uk")
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPack(forID: "fr-de").id, "fr-de")
    }

    func testTotalDownloadBytesIncludeSharedAssets() {
        let pack = TinyASRSpeechModelCatalog.resolvedPack(forID: "en-ru-uk")
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.totalDownloadBytes(for: pack),
            pack.expectedDownloadBytes
                + TinyASRSpeechModelCatalog.vadExpectedDownloadBytes
                + TinyASRSpeechModelCatalog.paraExpectedDownloadBytes
        )
    }

    func testRecommendedPackPicksTheMostFocusedBundleContainingALanguage() {
        XCTAssertEqual(TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: "uk")?.id, "en-ru-uk")
        XCTAssertEqual(TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: "ru")?.id, "en-ru-uk")
        XCTAssertEqual(TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: "ja")?.id, "ja")
        XCTAssertEqual(TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: "en")?.id, "en-fa")
        XCTAssertNil(TinyASRSpeechModelCatalog.recommendedPack(containingLanguageCode: "tl"))
    }

    func testRecommendedPackForLanguageSetNeedsOnePackCoveringAll() {
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.recommendedPack(forLanguageIDs: ["en", "ru", "uk"])?.id,
            "en-ru-uk"
        )
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.recommendedPack(forLanguageIDs: ["en", "ru"])?.id,
            "en-ru-uk"
        )
        XCTAssertNil(TinyASRSpeechModelCatalog.recommendedPack(forLanguageIDs: ["uk", "de"]))
        XCTAssertNil(TinyASRSpeechModelCatalog.recommendedPack(forLanguageIDs: []))
    }

    // MARK: - Speech model metadata

    func testTinyASRIsAUniversalTelegramSpeechModel() {
        let model = SettingsStore.SpeechModel.tinyASR
        XCTAssertEqual(model.provider, .telegram)
        XCTAssertEqual(model.brandName, "Telegram")
        XCTAssertEqual(model.brandColorHex, "#229ED9")
        XCTAssertFalse(model.isWhisperModel)
        XCTAssertFalse(model.requiresAppleSilicon, "TinyASR ships a universal binary and runs on Intel too")
        XCTAssertTrue(SettingsStore.SpeechModel.availableModels.contains(model))
        XCTAssertEqual(model.expectedDownloadBytes, TinyASRSpeechModelCatalog.totalDownloadBytes(for: model.tinyASRPackDescriptor))
    }

    // MARK: - Language routes

    func testLanguageCatalogRoutesUkrainianAndRussianToTinyASR() {
        let ukrainian = VoiceEngineLanguageCatalog.routes(forLanguageID: "uk")
        XCTAssertTrue(ukrainian.contains { $0.model == .tinyASR && $0.binding == .tinyASR(languageCode: "uk") })

        let russian = VoiceEngineLanguageCatalog.routes(forLanguageID: "ru")
        XCTAssertTrue(russian.contains { $0.model == .tinyASR })

        let supported = VoiceEngineLanguageCatalog.languages(supportedBy: .tinyASR).map(\.id)
        XCTAssertTrue(supported.contains("uk"))
        XCTAssertTrue(supported.contains("ru"))
        XCTAssertTrue(supported.contains("en"))
    }

    func testTinyASRBindingTitlesAndIDs() {
        XCTAssertEqual(VoiceEngineLanguageRoute.LanguageBinding.tinyASR(languageCode: nil).title, "Detect automatically")
        XCTAssertEqual(VoiceEngineLanguageRoute.LanguageBinding.tinyASR(languageCode: nil).id, "tinyasr-auto")
        XCTAssertEqual(VoiceEngineLanguageRoute.LanguageBinding.tinyASR(languageCode: "uk").id, "tinyasr-uk")
        XCTAssertEqual(VoiceEngineLanguageRoute.LanguageBinding.tinyASR(languageCode: "uk").title, "Ukrainian")
    }

    // MARK: - Settings

    func testSelectingAPackClearsAPinnedLanguageThePackDoesNotContain() {
        let defaults = UserDefaults.standard
        let previousPack = defaults.string(forKey: "SelectedTinyASRPackID")
        let previousLanguage = defaults.string(forKey: "SelectedTinyASRLanguageCode")
        defer {
            if let previousPack {
                defaults.set(previousPack, forKey: "SelectedTinyASRPackID")
            } else {
                defaults.removeObject(forKey: "SelectedTinyASRPackID")
            }
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "SelectedTinyASRLanguageCode")
            } else {
                defaults.removeObject(forKey: "SelectedTinyASRLanguageCode")
            }
        }

        let settings = SettingsStore.shared
        settings.selectTinyASRPack(id: "en-ru-uk")
        settings.selectedTinyASRLanguageCode = "uk"
        XCTAssertEqual(settings.selectedTinyASRLanguageCode, "uk")

        settings.selectTinyASRPack(id: "fr-de")
        XCTAssertEqual(settings.selectedTinyASRPackID, "fr-de")
        XCTAssertNil(settings.selectedTinyASRLanguageCode, "Ukrainian is not in the fr-de pack")

        settings.selectedTinyASRLanguageCode = "fr"
        settings.selectTinyASRPack(id: "fr-de")
        XCTAssertEqual(settings.selectedTinyASRLanguageCode, "fr", "French survives switching to another pack containing it")

        settings.selectTinyASRPack(id: "en-es-it-pt")
        XCTAssertNil(settings.selectedTinyASRLanguageCode, "French is not in the en-es-it-pt pack")
    }

    func testApplyingATinyASRRouteSwitchesToAPackContainingTheLanguage() {
        let defaults = UserDefaults.standard
        let previousPack = defaults.string(forKey: "SelectedTinyASRPackID")
        let previousLanguage = defaults.string(forKey: "SelectedTinyASRLanguageCode")
        defer {
            if let previousPack {
                defaults.set(previousPack, forKey: "SelectedTinyASRPackID")
            } else {
                defaults.removeObject(forKey: "SelectedTinyASRPackID")
            }
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "SelectedTinyASRLanguageCode")
            } else {
                defaults.removeObject(forKey: "SelectedTinyASRLanguageCode")
            }
        }

        let settings = SettingsStore.shared
        settings.selectTinyASRPack(id: "fr-de")
        VoiceEngineLanguageCatalog.apply(.tinyASR(languageCode: "uk"), to: settings)
        XCTAssertEqual(settings.selectedTinyASRPackID, "en-ru-uk")
        XCTAssertEqual(settings.selectedTinyASRLanguageCode, "uk")
    }

    // MARK: - Provider pieces

    func testFilePieceJSONParsesWordsWithTimings() {
        let json = "[{\"text\":\"Hello,\",\"start\":0.04,\"end\":0.4},{\"text\":\"world.\",\"start\":0.4,\"end\":0.9}]"
        let words = TinyASRProvider.words(fromFilePieceJSON: json)
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(words.first?.text, "Hello,")
        XCTAssertEqual(words.first?.start ?? -1, 0.04, accuracy: 0.001)
        XCTAssertEqual(words.last?.end ?? -1, 0.9, accuracy: 0.001)
        XCTAssertEqual(TinyASRProvider.joinedText(words: words), "Hello, world.")
    }

    func testJoinedTextKeepsParagraphBreaksAttached() {
        let words = [
            ASRWordTiming(text: "One", start: 0, end: 0.5),
            ASRWordTiming(text: "\n\n", start: 0.5, end: 0.6),
            ASRWordTiming(text: "Two", start: 0.7, end: 1.0),
        ]
        XCTAssertEqual(TinyASRProvider.joinedText(words: words), "One\n\nTwo")
    }

    func testMalformedFilePieceJSONYieldsNoWords() {
        XCTAssertTrue(TinyASRProvider.words(fromFilePieceJSON: "not json").isEmpty)
        XCTAssertTrue(TinyASRProvider.words(fromFilePieceJSON: "[]").isEmpty)
    }

    func testProviderReportsAvailableWhenTheLibraryLoads() {
        let provider = TinyASRProvider(packOverride: TinyASRSpeechModelCatalog.pack(forID: "en-ru-uk"))
        XCTAssertTrue(provider.isAvailable)
        XCTAssertTrue(provider.supportsWordTimings)
        XCTAssertFalse(provider.isReady)
    }
}
