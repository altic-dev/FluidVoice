@testable import FluidVoice_Debug
import SwiftUI
import XCTest

@MainActor
final class ModelPickerTests: XCTestCase {
    private let gib: UInt64 = 1024 * 1024 * 1024

    // MARK: - Size contract

    func testPopupWindowSitsInsideItsParentAndLeavesNothingBehind() throws {
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView()
        parent.contentView?.addSubview(anchor)
        let frameView = try XCTUnwrap(parent.contentView?.superview)

        let controller = FluidPopupController()
        controller.anchor = anchor
        var dismissals = 0
        controller.onDismiss = { dismissals += 1 }
        controller.dismissesOnOutsideClick = false
        controller.show(AnyView(Color.black))
        let popup = try XCTUnwrap(controller.window)
        XCTAssertTrue(popup.parent === parent)
        XCTAssertTrue(popup.canBecomeKey)
        XCTAssertFalse(popup is NSPanel, "Dictation ignores the app while a panel has focus")
        XCTAssertTrue(parent.frame.contains(popup.frame))

        parent.setContentSize(FluidPopupLayout.minimumWindowContentSize)
        XCTAssertTrue(parent.frame.contains(popup.frame), "The pop-up follows a smaller window")

        XCTAssertEqual(parent.contentView?.isAccessibilityHidden(), true)

        let scrim = try XCTUnwrap(frameView.subviews.last)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 5, y: 5),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: parent.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        scrim.mouseDown(with: click)
        XCTAssertEqual(dismissals, 0)
        XCTAssertFalse(scrim.isAccessibilityElement(), "VoiceOver must not find a Close that does nothing")
        controller.dismissesOnOutsideClick = true
        XCTAssertTrue(scrim.isAccessibilityElement())
        scrim.mouseDown(with: click)
        XCTAssertEqual(dismissals, 1)

        controller.close()
        XCTAssertNil(controller.window)
        XCTAssertEqual(parent.contentView?.isAccessibilityHidden(), false)
        XCTAssertEqual(parent.childWindows?.count ?? 0, 0)
        XCTAssertNil(scrim.superview)
    }

    func testPopupFollowsAHiddenParentThatMovesWhenShown() throws {
        let screen = try XCTUnwrap(NSScreen.main).frame
        let parent = NSWindow(contentRect: NSRect(x: 0, y: screen.maxY - 300, width: 1000, height: 640), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView()
        parent.contentView?.addSubview(anchor)
        let hiddenFrame = parent.frame

        let controller = FluidPopupController()
        controller.anchor = anchor
        controller.show(AnyView(Color.black))
        defer { controller.close() }

        XCTAssertNotEqual(parent.frame, hiddenFrame, "macOS should move the window onto the screen")
        XCTAssertTrue(try parent.frame.contains(XCTUnwrap(controller.window).frame))
    }

    func testPopupWaitsForItsPageAndClosesWhenThePageLeaves() async throws {
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView()
        let controller = FluidPopupController()
        controller.anchor = anchor
        var dismissals = 0
        controller.onDismiss = { dismissals += 1 }

        controller.show(AnyView(Color.black))
        XCTAssertNil(controller.window)

        parent.contentView?.addSubview(anchor)
        controller.anchorMoved()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(controller.window)
        XCTAssertEqual(dismissals, 0)

        anchor.removeFromSuperview()
        controller.anchorMoved()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(controller.window)
        XCTAssertEqual(dismissals, 1)
    }

    func testDetailsHaveRoomBesideTheListOrGoUnderIt() {
        XCTAssertGreaterThanOrEqual(ModelPickerLayout.sideBySideMinWidth - ModelPickerLayout.listWidth, 360)
    }

    func testPopupPresenceKeepsTheWindowRuleUntilEveryPopupCloses() {
        let presence = FluidPopupPresence()
        XCTAssertFalse(presence.isAnyOpen)
        presence.opened()
        presence.opened()
        presence.closed()
        XCTAssertTrue(presence.isAnyOpen, "One pop-up is still open")
        presence.closed()
        XCTAssertFalse(presence.isAnyOpen)
        presence.closed()
        XCTAssertEqual(presence.openCount, 0, "An extra close never goes below zero")
        presence.opened()
        XCTAssertTrue(presence.isAnyOpen, "A pop-up opened after an extra close still counts")
    }

    // MARK: - Sorting

    private func row(_ id: String, _ name: String, _ first: Int?, _ second: Int?) -> ModelPickerRow {
        ModelPickerRow(id: id, name: name, logo: .cleanup, firstValue: first, secondValue: second, isInUse: false, tag: nil)
    }

    func testSortingPutsTheBestFirstAndKeepsTiesAndUnratedRowsInPlace() {
        let rows = [self.row("a", "Beta", 85, 98), self.row("b", "alpha", nil, 90), self.row("c", "Gamma", 99, 98), self.row("d", "Delta", 85, nil)]
        XCTAssertEqual(ModelPickerSort.suggested.apply(rows).map(\.id), ["a", "b", "c", "d"], "The suggested order is left alone")
        XCTAssertEqual(ModelPickerSort.first.apply(rows).map(\.id), ["c", "a", "d", "b"], "Fastest first, ties keep their order, unrated last")
        XCTAssertEqual(ModelPickerSort.second.apply(rows).map(\.id), ["a", "c", "b", "d"], "Most accurate first, ties keep their order, unrated last")
        XCTAssertEqual(ModelPickerSort.name.apply(rows).map(\.id), ["b", "a", "d", "c"], "Names A to Z, ignoring case")
    }

    func testSortMenuOffersRecommendedThenTheColumnsThenName() {
        let speech = ModelPickerColumns(first: "Speed", second: "Accuracy")
        let cleanup = ModelPickerColumns(first: "Speed", second: "Quality", scale: 5)
        XCTAssertEqual(ModelPickerSort.menuOrder.map { $0.title(speech) }, ["Recommended", "Accuracy", "Speed", "Name"])
        XCTAssertEqual(ModelPickerSort.menuOrder.map { $0.title(cleanup) }, ["Recommended", "Quality", "Speed", "Name"])
    }

    // MARK: - Starting language

    func testPickerStartsFromTheModelsOwnLanguageSettingThenTheChosenLanguage() {
        let settings = SettingsStore.shared
        let saved = (settings.selectedSpeechModel, settings.selectedWhisperLanguageCode, settings.onboardingSelectedLanguageID)
        defer {
            settings.selectedSpeechModel = saved.0
            settings.selectedWhisperLanguageCode = saved.1
            settings.onboardingSelectedLanguageID = saved.2
        }
        settings.onboardingSelectedLanguageID = "fr"
        settings.selectedWhisperLanguageCode = "ta"
        settings.selectedSpeechModel = .whisperSmall
        XCTAssertEqual(VoiceEngineLanguageCatalog.preferredLanguageID(settings: settings), "ta")
        settings.selectedSpeechModel = .qwen3Asr17B
        XCTAssertEqual(VoiceEngineLanguageCatalog.preferredLanguageID(settings: settings), "fr", "Qwen detects the language, so the stale Whisper setting is ignored")
        settings.selectedSpeechModel = .fluidParakeetPro
        XCTAssertEqual(VoiceEngineLanguageCatalog.preferredLanguageID(settings: settings), "fr")
    }

    // MARK: - Speech list

    func testBuiltInAndUnmanagedSpeechModelsCannotBeRemoved() {
        XCTAssertFalse(SettingsStore.SpeechModel.appleSpeech.canRemoveDownloadedFiles)
        XCTAssertFalse(SettingsStore.SpeechModel.appleSpeechAnalyzer.canRemoveDownloadedFiles)
        XCTAssertFalse(SettingsStore.SpeechModel.qwen3Asr.canRemoveDownloadedFiles)
        XCTAssertTrue(SettingsStore.SpeechModel.whisperSmall.canRemoveDownloadedFiles)
        XCTAssertTrue(SettingsStore.SpeechModel.cohereTranscribeSixBit.canRemoveDownloadedFiles)
    }

    func testSpeechListPutsTheRecommendationFirstAndListsEachModelOnce() {
        let all = SettingsStore.SpeechModel.allCases
        let japanese = SpeechModelPickerContent(languageID: "ja", memoryBytes: 16 * self.gib, availableModels: all)
        XCTAssertEqual(japanese.recommended, .qwen3Asr17B)
        XCTAssertEqual(japanese.models.first, .qwen3Asr17B)
        XCTAssertTrue(japanese.models.contains(.fluidParakeetPro))
        XCTAssertEqual(japanese.models.count, Set(japanese.models).count)
        let english = SpeechModelPickerContent(languageID: "en", memoryBytes: 16 * self.gib, availableModels: all)
        XCTAssertEqual(english.models.first, .fluidParakeetPro)
        XCTAssertEqual(Set(english.models), Set(japanese.models))
        XCTAssertEqual(SpeechModelPickerContent(languageID: "en", memoryBytes: 8 * self.gib, availableModels: all).recommended, .fluidParakeetMini)
    }

    func testLanguageMenuOffersOnlyChoicesTheSelectedModelCanApply() async {
        let old = await VoiceEngineLanguageCatalog.dictationChoices(for: .cohereTranscribeSixBit)
        XCTAssertEqual(Set(old), Set(SettingsStore.CohereLanguage.allCases.map(VoiceEngineLanguageRoute.LanguageBinding.cohere)))
        let v2 = await VoiceEngineLanguageCatalog.dictationChoices(for: .cohereV2)
        XCTAssertEqual(v2.first, .cohereV2(.auto))
        XCTAssertTrue(v2.contains(.cohereV2(.japanese)))
        let whisper = await VoiceEngineLanguageCatalog.dictationChoices(for: .whisperSmall)
        XCTAssertTrue(whisper.contains(.whisper(languageCode: nil)))
        XCTAssertTrue(whisper.contains(.whisper(languageCode: "ta")))
        let nemotron = await VoiceEngineLanguageCatalog.dictationChoices(for: .nemotronStreaming)
        XCTAssertTrue(nemotron.contains(.nemotron(.auto)))
        let fixed = await VoiceEngineLanguageCatalog.dictationChoices(for: .parakeetTDTv2)
        XCTAssertTrue(fixed.isEmpty)
        XCTAssertEqual(VoiceEngineLanguageCatalog.languages(supportedBy: .parakeetTDTv2, availableModels: [.parakeetTDTv2]).map(\.id), ["en"])
    }

    func testNewModelBadgesIncludeBothCohereVariants() {
        XCTAssertEqual(SettingsStore.SpeechModel.allCases.filter(\.isNew), [.fluidParakeetPro, .cohereV2, .cohereV2Nano])
        XCTAssertEqual(SettingsStore.SpeechModel.fluidParakeetPro.badgeText, "New")
        XCTAssertNil(SettingsStore.SpeechModel.fluidParakeetMini.badgeText)
        XCTAssertEqual(SettingsStore.SpeechModel.parakeetTDTv2.badgeText, "FluidVoice Pick")
        XCTAssertEqual(SettingsStore.SpeechModel.nemotronStreaming.badgeText, "Beta")
    }

    func testSpeechListHasNoRecommendationUntilMemoryIsKnownOrBelowEightGigabytes() {
        let all = SettingsStore.SpeechModel.allCases
        XCTAssertNil(SpeechModelPickerContent(languageID: "en", memoryBytes: nil, availableModels: all).recommended)
        XCTAssertNil(SpeechModelPickerContent(languageID: "ja", memoryBytes: 4 * self.gib, availableModels: all).recommended)
        XCTAssertEqual(SpeechModelPickerContent(languageID: "unknown", memoryBytes: 16 * self.gib, availableModels: all).recommended, nil)
    }

    func testApplyingModelLanguagePreservesTheGlobalChoiceAndOtherProviders() {
        let settings = SettingsStore.shared
        let before = (settings.selectedCohereLanguage, settings.selectedWhisperLanguageCode)
        defer {
            settings.selectedCohereLanguage = before.0
            settings.selectedWhisperLanguageCode = before.1
        }
        let active = settings.selectedSpeechModel
        let preferred = settings.onboardingSelectedLanguageID
        let v2 = settings.selectedCohereV2Language
        VoiceEngineLanguageCatalog.apply(.cohere(.japanese), to: settings)
        XCTAssertEqual(VoiceEngineLanguageCatalog.binding(for: .cohereTranscribeSixBit, settings: settings), .cohere(.japanese))
        XCTAssertEqual(settings.selectedWhisperLanguageCode, before.1)
        VoiceEngineLanguageCatalog.apply(.whisper(languageCode: nil), to: settings)
        XCTAssertNil(settings.selectedWhisperLanguageCode)
        XCTAssertEqual(settings.selectedCohereLanguage, .japanese)
        XCTAssertEqual(settings.selectedCohereV2Language, v2)
        XCTAssertEqual(settings.selectedSpeechModel, active)
        XCTAssertEqual(settings.onboardingSelectedLanguageID, preferred)
    }

    func testProFallsBackToMiniWhenProIsNotAvailable() {
        XCTAssertEqual(
            DashboardModelRecommendationPolicy.speechModel(memoryBytes: 32 * self.gib, language: "en", available: [.fluidParakeetMini]),
            .fluidParakeetMini
        )
        XCTAssertEqual(DashboardModelRecommendationPolicy.minimumMemoryGB(for: .fluidParakeetPro), 16)
        XCTAssertNil(DashboardModelRecommendationPolicy.minimumMemoryGB(for: .fluidParakeetPico))
    }

    // MARK: - Cleanup list

    private func cleanupModel(_ id: String, _ languages: [String]) -> PrivateAIRegisteredModel {
        PrivateAIRegisteredModel(
            displayName: id,
            detail: "",
            isEnabled: true,
            parameterCount: "",
            recommendedMemoryGB: 8,
            artifact: PrivateAIModelArtifact(identifier: id, filename: id, downloadURL: nil, sha256: nil, byteCount: nil, version: nil),
            supportedLanguageIDs: languages
        )
    }

    private var cleanupModels: [PrivateAIRegisteredModel] {
        let five = ["en", "de", "es", "fr", "pt"]
        return [self.cleanupModel("pico", []), self.cleanupModel("splash", five), self.cleanupModel("ripple", five), self.cleanupModel("english", ["en"])]
    }

    func testNewAndExperimentalBadgesStayTogetherOnTheFeaturedModel() {
        var preview = self.cleanupModel(PrivateAIModelRegistry.featuredCleanupID, ["en"])
        preview.presentation = .init(summary: "", useCase: "", badge: "Experimental")
        XCTAssertEqual(preview.cleanupPickerBadges, ["New", "Experimental"])
        var other = self.cleanupModel("other", ["en"])
        other.presentation = preview.presentation
        XCTAssertEqual(other.cleanupPickerBadges, ["Experimental"])
        XCTAssertTrue(self.cleanupModel("fluid-1.1-splash", ["en"]).cleanupPickerBadges.isEmpty)
        XCTAssertTrue(self.cleanupModel("fluid-1.1-ripple", ["en"]).cleanupPickerBadges.isEmpty)
    }

    func testOnlySplash12CarriesTheNewLabelInTheCleanupCatalog() throws {
        guard PrivateAIProviderFeature.shared.isAvailable else { throw XCTSkip("Needs Fluid Intelligence") }
        let preview = try XCTUnwrap(PrivateAIModelRegistry.model(id: "fluid-1.2-splash"))
        XCTAssertEqual(preview.cleanupPickerBadges, ["New", "Experimental"])
        for (id, name) in [("fluid-1.1-ripple", "Ripple"), ("fluid-1.1-splash", "Splash")] {
            let model = try XCTUnwrap(PrivateAIModelRegistry.model(id: id), id)
            XCTAssertEqual(model.displayName, name)
            XCTAssertTrue(model.supportedLanguageIDs.contains("en"), id)
            XCTAssertTrue(model.cleanupPickerBadges.isEmpty, id)
        }
        for (id, name) in [("fluid-1-pico-96k-dflash", "Fluid 1 Pico"), ("fluid-1-mini-96k-dflash", "Fluid 1 Mini")] {
            let model = try XCTUnwrap(PrivateAIModelRegistry.model(id: id), id)
            XCTAssertEqual(model.displayName, name)
            XCTAssertNil(model.presentation?.badge, id)
        }
    }

    func testMissingLanguageListsDoNotWarnAboutEnglish() {
        for models in [[], [self.cleanupModel("unknown", [])]] {
            let picker = CleanupModelPickerContent(languageID: "en", languageName: "English", models: models, recommendedModelID: "unknown")
            XCTAssertFalse(picker.hasNoListedMatch)
            XCTAssertEqual(picker.listed, models)
            XCTAssertNil(picker.suggestedModelID)
        }
    }

    func testCleanupListOmitsTheNoteWhenAllModelsAreVisible() {
        let english = CleanupModelPickerContent(languageID: "en", languageName: "English", models: self.cleanupModels, recommendedModelID: "splash")
        XCTAssertNil(english.listNote)
    }

    func testCleanupListShowsSupportingAndUnlistedModelsAndHidesTheRest() {
        let german = CleanupModelPickerContent(languageID: "de", languageName: "German", models: self.cleanupModels, recommendedModelID: "splash")
        XCTAssertFalse(german.hasNoListedMatch)
        XCTAssertEqual(german.listed.map(\.id), ["splash", "pico", "ripple"])
        XCTAssertEqual(german.hidden.map(\.id), ["english"])
        XCTAssertEqual(german.listNote, "english doesn’t support German.")
        XCTAssertEqual(german.suggestedModelID, "splash")
        XCTAssertEqual(german.tag, .recommended)
        XCTAssertEqual(german.support(self.cleanupModels[0]), .notListed)
    }

    func testCleanupRecommendationIsDroppedWhenItDoesNotSupportTheLanguage() {
        let german = CleanupModelPickerContent(languageID: "de", languageName: "German", models: self.cleanupModels, recommendedModelID: "pico")
        XCTAssertNil(german.suggestedModelID)
        XCTAssertEqual(german.listed.map(\.id), ["pico", "splash", "ripple"])
    }

    func testUntrainedLanguageListsEveryModelAndSuggestsOneToTryFirst() {
        let japanese = CleanupModelPickerContent(languageID: "ja", languageName: "Japanese", models: self.cleanupModels, recommendedModelID: "splash")
        XCTAssertTrue(japanese.hasNoListedMatch)
        XCTAssertEqual(japanese.listed.count, self.cleanupModels.count)
        XCTAssertTrue(japanese.hidden.isEmpty)
        XCTAssertEqual(japanese.suggestedModelID, "splash")
        XCTAssertEqual(japanese.tag, .tryFirst)
        XCTAssertNil(CleanupModelPickerContent(languageID: "ja", languageName: "Japanese", models: self.cleanupModels, recommendedModelID: nil).suggestedModelID)
    }

    func testBestValuesHighlightEveryTie() {
        let rows = [
            ModelPickerRow(id: "a", name: "A", logo: .cleanup, firstValue: 85, secondValue: 98, isInUse: false, tag: nil),
            ModelPickerRow(id: "b", name: "B", logo: .cleanup, firstValue: 85, secondValue: nil, isInUse: false, tag: nil),
        ]
        let best = ModelPickerColumns.bestValues(rows)
        XCTAssertEqual(best.first, 85)
        XCTAssertEqual(best.second, 98)
    }
}
