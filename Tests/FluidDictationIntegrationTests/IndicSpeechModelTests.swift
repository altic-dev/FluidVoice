@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class IndicSpeechModelTests: XCTestCase {
    func testIndicMatchesMobileLanguagesAndLeavesEnglishAlone() async {
        let model = SettingsStore.SpeechModel.indic
        let expected = Set("as bn bhb bho brx hne doi gu bgc hi kn ks kok mai ml mni mr ne or pa sa sat sd ta te ur".split(separator: " ").map(String.init))
        let languages = VoiceEngineLanguageCatalog.languages(supportedBy: model, availableModels: [model])
        XCTAssertEqual(Set(languages.map(\.id)), expected)
        XCTAssertEqual(languages.count, expected.count)
        let choices = await VoiceEngineLanguageCatalog.dictationChoices(for: model)
        XCTAssertEqual(choices.count, expected.count)
        for language in IndicLanguage.allCases {
            let route = VoiceEngineLanguageCatalog.routes(forLanguageID: language.rawValue, availableModels: [model])
            XCTAssertEqual(route.map(\.binding), [.indic(language, .native)])
            XCTAssertTrue(choices.contains(.indic(language, .native)))
        }
        XCTAssertTrue(VoiceEngineLanguageCatalog.routes(forLanguageID: "en", availableModels: [model]).isEmpty)
        XCTAssertEqual(VoiceEngineLanguageCatalog.searchableLanguages(query: "தமிழ்", availableModels: [model]).map(\.id), ["ta"])
        XCTAssertEqual(model.provider, .bodhan)
        XCTAssertTrue(model.requiresAppleSilicon)
        XCTAssertTrue(model.requiresMacOS15)
        XCTAssertTrue(model.canRemoveDownloadedFiles)
        XCTAssertFalse(model.isWhisperModel)
        XCTAssertFalse(model.hasPerformanceRatings)
        XCTAssertTrue(model.cardDescription.contains("Bodhan AI / AI4Bharat"))
        XCTAssertEqual(model.expectedDownloadBytes, 628_500_480)
        XCTAssertEqual(IndicArchive.shared.archiveURL?.host, SpeechModelFeed.host)
        XCTAssertEqual(IndicArchive.shared.archiveSHA256?.count, 64)
    }

    func testIndicPreferencesStayScopedToTheModel() {
        let settings = SettingsStore.shared
        let saved = VoiceEngineLanguageCatalog.binding(for: .indic, settings: settings)
        defer { VoiceEngineLanguageCatalog.apply(saved, to: settings) }
        let prior = settings.selectedSpeechModel
        let cohere = settings.selectedCohereV2Language
        let global = settings.onboardingSelectedLanguageID
        for style in IndicScript.allCases {
            let choice = VoiceEngineLanguageRoute.LanguageBinding.indic(.tamil, style)
            VoiceEngineLanguageCatalog.apply(choice, to: settings)
            XCTAssertEqual(VoiceEngineLanguageCatalog.binding(for: .indic, settings: settings), choice)
            XCTAssertEqual(choice.title, "Tamil")
        }
        XCTAssertEqual(settings.selectedSpeechModel, prior)
        XCTAssertEqual(settings.selectedCohereV2Language, cohere)
        XCTAssertEqual(settings.onboardingSelectedLanguageID, global)
    }

    func testIncompleteModelAndExplicitRemovalLeaveOtherModelsAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = IndicArchive.shared.cacheDirectory(in: root)
        let other = root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("other".utf8).write(to: other)
        let provider = IndicProvider(modelsDirectory: root)
        XCTAssertFalse(provider.modelsExistOnDisk())
        XCTAssertFalse(provider.shouldClearCacheAfterCancellation)
        do {
            try await provider.prepare(progressHandler: nil)
            XCTFail("Partial installations must not be used")
        } catch PinnedSpeechArchiveDownloader.DownloadError.targetExists {}
        XCTAssertFalse(provider.isReady)
        try await provider.clearCache()
        try await provider.clearCache()
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: other), Data("other".utf8))
    }

    func testIndicDecoderFiltersOnlyRepeatedLoopsAndPlaceholderFragments() {
        XCTAssertEqual(IndicTranscriber.loopEnd([1, 2, 3, 1, 2, 3]), 6)
        XCTAssertEqual(IndicTranscriber.loopEnd(Array(repeating: 1, count: 12)), 1)
        XCTAssertTrue(IndicTranscriber.spellsPlaceholder("REDACTED"))
        XCTAssertTrue(IndicTranscriber.spellsPlaceholder("ENGLENGL"))
        XCTAssertFalse(IndicTranscriber.spellsPlaceholder("English"))
        XCTAssertFalse(IndicTranscriber.spellsPlaceholder("தமிழ்"))
    }
}
