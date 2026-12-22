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

    func testMultiPackDownloadSizeIncludesLanguageIDModel() {
        let featured = TinyASRSpeechModelCatalog.resolvedPack(forID: "en-ru-uk")
        let japanese = TinyASRSpeechModelCatalog.resolvedPack(forID: "ja")
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.totalDownloadBytes(forPacks: [featured, japanese]),
            featured.expectedDownloadBytes
                + japanese.expectedDownloadBytes
                + TinyASRSpeechModelCatalog.vadExpectedDownloadBytes
                + TinyASRSpeechModelCatalog.paraExpectedDownloadBytes
                + TinyASRSpeechModelCatalog.tinylidExpectedDownloadBytes
        )
        let all = TinyASRSpeechModelCatalog.packs
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.totalDownloadBytes(forPacks: all),
            all.reduce(Int64(0)) { $0 + $1.expectedDownloadBytes }
                + TinyASRSpeechModelCatalog.vadExpectedDownloadBytes
                + TinyASRSpeechModelCatalog.paraExpectedDownloadBytes
                + TinyASRSpeechModelCatalog.tinylidExpectedDownloadBytes
        )
        XCTAssertTrue(TinyASRSpeechModelCatalog.needsLanguageID(forPacks: [featured, japanese]))
        XCTAssertFalse(TinyASRSpeechModelCatalog.needsLanguageID(forPacks: [featured]))
    }

    func testResolvedPacksDeduplicatesAndFallsBackToTheFeaturedPack() {
        XCTAssertEqual(
            TinyASRSpeechModelCatalog.resolvedPackIDs(forIDs: ["ja", "bogus", "ja", "fr-de"]),
            ["fr-de", "ja"],
            "Catalog order, deduplicated, invalid IDs dropped"
        )
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPackIDs(forIDs: []), ["en-ru-uk"])
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPackIDs(forIDs: ["bogus"]), ["en-ru-uk"])
        XCTAssertEqual(TinyASRSpeechModelCatalog.resolvedPackIDs(forIDs: TinyASRSpeechModelCatalog.allPackIDs).count, 38)
    }

    func testResolvedPacksAndLanguageCodesCoverTheCatalog() {
        let all = TinyASRSpeechModelCatalog.resolvedPacks(forIDs: TinyASRSpeechModelCatalog.allPackIDs)
        XCTAssertEqual(all.count, 38)
        XCTAssertEqual(Set(TinyASRSpeechModelCatalog.languageCodes(in: all)), Set(TinyASRSpeechModelCatalog.allLanguageCodes))
        XCTAssertEqual(TinyASRSpeechModelCatalog.languageCodes(in: all).count, TinyASRSpeechModelCatalog.allLanguageCodes.count)
        let two = TinyASRSpeechModelCatalog.resolvedPacks(forIDs: ["en-ru-uk", "ja"])
        XCTAssertEqual(two.map(\.id), ["en-ru-uk", "ja"])
        XCTAssertEqual(
            Set(TinyASRSpeechModelCatalog.languageCodes(in: two)),
            Set(["en", "ru", "uk", "ja"])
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
        XCTAssertEqual(model.expectedDownloadBytes, TinyASRSpeechModelCatalog.totalDownloadBytes(forPacks: model.tinyASRPackDescriptors))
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
        self.preserveTinyASRSettings {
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
    }

    func testTogglingAndSelectingAllPacksKeepsValidSelection() {
        self.preserveTinyASRSettings {
            let settings = SettingsStore.shared
            settings.selectTinyASRPack(id: "en-ru-uk")
            settings.toggleTinyASRPack(id: "ja")
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["en-ru-uk", "ja"])
            settings.toggleTinyASRPack(id: "fr-de")
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["en-ru-uk", "fr-de", "ja"])

            settings.selectedTinyASRLanguageCode = "uk"
            settings.toggleTinyASRPack(id: "en-ru-uk")
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["fr-de", "ja"])
            XCTAssertNil(settings.selectedTinyASRLanguageCode, "Removing the only pack with Ukrainian clears the pin")

            settings.selectAllTinyASRPacks()
            XCTAssertEqual(settings.selectedTinyASRPackIDs.count, 38)

            // Removing the last pack is ignored so the selection is never empty.
            settings.selectTinyASRPack(id: "ja")
            settings.toggleTinyASRPack(id: "ja")
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["ja"])
        }
    }

    func testApplyingATinyASRRouteAddsAPackContainingTheLanguage() {
        self.preserveTinyASRSettings {
            let settings = SettingsStore.shared
            settings.selectTinyASRPack(id: "fr-de")
            VoiceEngineLanguageCatalog.apply(.tinyASR(languageCode: "uk"), to: settings)
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["en-ru-uk", "fr-de"])
            XCTAssertEqual(settings.selectedTinyASRPackID, "en-ru-uk")
            XCTAssertEqual(settings.selectedTinyASRLanguageCode, "uk")
        }
    }

    func testTinyASRArtifactsRequireTinyLIDForMultiplePacks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("en-ru-uk"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("ja"), withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent("en-ru-uk/model.tzf"))
        try Data([1]).write(to: root.appendingPathComponent("ja/model.tzf"))
        try Data([1]).write(to: root.appendingPathComponent("silero_vad.onnx"))

        XCTAssertTrue(TinyASRProvider.artifactsExist(packIDs: ["en-ru-uk"], modelsRoot: root))
        XCTAssertFalse(TinyASRProvider.artifactsExist(packIDs: ["en-ru-uk", "ja"], modelsRoot: root))
        try Data([1]).write(to: root.appendingPathComponent("tinylid.bin"))
        XCTAssertTrue(TinyASRProvider.artifactsExist(packIDs: ["en-ru-uk", "ja"], modelsRoot: root))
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

    // MARK: - All languages and pack routing

    func testAllPackLanguagesAreInTheLanguageCatalog() {
        let packLanguages = Set(TinyASRSpeechModelCatalog.allLanguageCodes)
        XCTAssertEqual(packLanguages.count, TinyASRSpeechModelCatalog.allLanguageCodes.count, "Catalog codes are unique")
        XCTAssertGreaterThanOrEqual(packLanguages.count, 70)
        let catalogLanguages = Set(VoiceEngineLanguageCatalog.languages(supportedBy: .tinyASR).map(\.id))
        XCTAssertEqual(catalogLanguages, packLanguages)
        for code in ["ku", "ky", "or", "yue"] {
            XCTAssertTrue(catalogLanguages.contains(code), "\(code) should be offered in pickers")
        }
    }

    func testTinyASRRoutesAreDeduplicatedAcrossPacks() {
        let supported = VoiceEngineLanguageCatalog.languages(supportedBy: .tinyASR)
        XCTAssertEqual(supported.count, Set(supported.map(\.id)).count, "A language must appear once, not per pack")
        for code in ["en", "ru", "uk", "ja", "de", "zh", "yue", "ky"] {
            let routes = VoiceEngineLanguageCatalog.routes(forLanguageID: code).filter { $0.model == .tinyASR }
            XCTAssertEqual(routes.count, 1, "One TinyASR route for \(code)")
            XCTAssertEqual(routes.first?.binding, .tinyASR(languageCode: code))
        }
    }

    func testTinyASRDictationChoicesCoverEveryPackLanguageOnce() async {
        let choices = await VoiceEngineLanguageCatalog.dictationChoices(for: .tinyASR)
        XCTAssertEqual(choices.first, .tinyASR(languageCode: nil))
        let codes = choices.compactMap { choice -> String? in
            if case let .tinyASR(code?) = choice { return code }
            return nil
        }
        XCTAssertEqual(Set(codes), Set(TinyASRSpeechModelCatalog.allLanguageCodes))
        XCTAssertEqual(codes.count, Set(codes).count, "Every language appears once")
        XCTAssertGreaterThanOrEqual(codes.count, 70)
    }

    func testTinyASRLanguageChoiceAutoRoutesToTheContainingPack() {
        self.preserveTinyASRSettings {
            let settings = SettingsStore.shared
            settings.selectTinyASRPack(id: "fr-de")
            VoiceEngineLanguageCatalog.apply(.tinyASR(languageCode: "ja"), to: settings)
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["fr-de", "ja"], "Picking Japanese adds the ja pack instead of dropping the others")
            XCTAssertEqual(settings.selectedTinyASRLanguageCode, "ja")

            VoiceEngineLanguageCatalog.apply(.tinyASR(languageCode: "de"), to: settings)
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["fr-de", "ja"], "German is already covered by fr-de")
            XCTAssertEqual(settings.selectedTinyASRLanguageCode, "de")

            VoiceEngineLanguageCatalog.apply(.tinyASR(languageCode: nil), to: settings)
            XCTAssertEqual(settings.selectedTinyASRPackIDs, ["fr-de", "ja"], "Auto keeps all selected packs")
            XCTAssertNil(settings.selectedTinyASRLanguageCode)
        }
    }

    func testTinyASRRatingMatchesItsPlaceAtTheTopOfTheScale() {
        let model = SettingsStore.SpeechModel.tinyASR
        XCTAssertEqual(model.accuracyPercent, 1.0, accuracy: 0.001)
        XCTAssertEqual(model.speedPercent, 1.0, accuracy: 0.001)
        XCTAssertEqual(model.accuracyRating, 5)
        XCTAssertEqual(model.speedRating, 5)
    }

    // MARK: - Helpers

    /// Saves and restores every UserDefaults key the TinyASR settings tests touch.
    private func preserveTinyASRSettings(_ body: () -> Void) {
        let defaults = UserDefaults.standard
        let keys = ["SelectedTinyASRPackID", "SelectedTinyASRPackIDs", "SelectedTinyASRLanguageCode"]
        let savedSingles = keys.map { ($0, defaults.string(forKey: $0)) }
        let savedArrays = keys.map { ($0, defaults.stringArray(forKey: $0)) }
        defer {
            for (key, array) in savedArrays {
                defaults.removeObject(forKey: key)
                if let array { defaults.set(array, forKey: key) }
            }
            for (key, value) in savedSingles where defaults.string(forKey: key) == nil {
                if let value { defaults.set(value, forKey: key) }
            }
        }
        body()
    }
}
