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

    func testIndicStartsLivePreviewsAfterOneSecondWithoutChangingOtherModels() {
        let model = SettingsStore.SpeechModel.indic
        XCTAssertTrue(model.supportsStreaming)
        XCTAssertEqual(model.minimumStreamingPreviewSeconds, 1)
        XCTAssertEqual(model.streamingPreviewIntervalSeconds, 1)
        XCTAssertFalse(SettingsStore.SpeechModel.qwen3Asr.supportsStreaming)
        XCTAssertFalse(SettingsStore.SpeechModel.whisperMedium.supportsStreaming)
    }

    func testPreviewReplacesProvisionalWordsAndOnlyCommitsCompleteWindows() throws {
        var preview = IndicTranscriber.Preview(language: .tamil, script: .romanized)
        let first = try preview.update(windows: [0..<100]) { _, draft in
            XCTAssertTrue(draft.isEmpty)
            return .init(text: "temporary", tokens: [1])
        }
        XCTAssertEqual(first, "temporary")
        XCTAssertEqual(preview.committedSamples, 0)
        XCTAssertEqual(preview.offset(for: 101, language: .tamil, script: .romanized), 0)
        let second = try preview.update(windows: [0..<90, 90..<120]) { range, draft in
            if range.lowerBound == 0 {
                XCTAssertEqual(draft, [1])
                return .init(text: "corrected", tokens: [2])
            }
            XCTAssertTrue(draft.isEmpty)
            return .init(text: "draft", tokens: [3])
        }
        XCTAssertEqual(second, "corrected draft")
        XCTAssertEqual(preview.offset(for: 130, language: .tamil, script: .romanized), 90)
        let third = try preview.update(windows: [0..<40]) { _, draft in
            XCTAssertEqual(draft, [3])
            return .init(text: "new ending", tokens: [4])
        }
        XCTAssertEqual(third, "corrected new ending")
        XCTAssertEqual(preview.sampleCount, 130)
        XCTAssertEqual(preview.committedSamples, 90)
    }

    func testPreviewRejectsStaleAudioAndDifferentLanguageOrScript() throws {
        var preview = IndicTranscriber.Preview(language: .hindi, script: .mixed)
        let text = try preview.update(windows: [0..<50, 50..<100, 100..<123]) { range, _ in
            .init(text: range.lowerBound == 50 ? "speech" : "", tokens: [])
        }
        XCTAssertEqual(text, "speech")
        XCTAssertEqual(preview.offset(for: 124, language: .hindi, script: .mixed), 100)
        XCTAssertNil(preview.offset(for: 123, language: .hindi, script: .mixed))
        XCTAssertNil(preview.offset(for: 12, language: .hindi, script: .mixed))
        XCTAssertNil(preview.offset(for: 124, language: .tamil, script: .mixed))
        XCTAssertNil(preview.offset(for: 124, language: .hindi, script: .native))
        let next = IndicTranscriber.Preview(language: .hindi, script: .mixed)
        XCTAssertEqual(next.offset(for: 124, language: .hindi, script: .mixed), 0)
    }

    func testStoppedPreviewCannotOverwriteTheNextRecording() async {
        let state = IndicPreviewState()
        let first = state.reset()
        let stopped = IndicTranscriber.Preview(language: .tamil, script: .romanized)
        XCTAssertTrue(state.commit(stopped, revision: first))
        let inFlight = state.snapshot
        state.reset()
        XCTAssertNil(state.snapshot.preview)
        let fresh = state.reset()
        let next = IndicTranscriber.Preview(language: .hindi, script: .native)
        XCTAssertTrue(state.commit(next, revision: fresh))
        let late = await Task.detached { state.commit(stopped, revision: inFlight.revision) }.value
        XCTAssertFalse(late)
        XCTAssertFalse(state.commit(stopped, revision: fresh))
        XCTAssertEqual(state.snapshot.preview?.language, .hindi)
    }

    func testCancelledPreviewSkipsDecoder() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            var preview = IndicTranscriber.Preview(language: .hindi, script: .mixed)
            return try preview.update(windows: [0..<20]) { _, _ in
                XCTFail("Cancelled preview reached the decoder")
                return .init(text: "", tokens: [])
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
