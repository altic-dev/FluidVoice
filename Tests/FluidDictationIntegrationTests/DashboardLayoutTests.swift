@testable import FluidVoice_Debug
import SwiftUI
import XCTest

@MainActor
final class DashboardLayoutTests: XCTestCase {
    func testSetupCardsAlwaysFillTheirRows() {
        for width in stride(from: 320, through: 2000, by: 1) {
            let layout = DashboardLayout(width: CGFloat(width))
            for count in 1...4 {
                XCTAssertEqual(count % layout.setupColumns(count: count), 0)
                if layout.setupColumns(count: count) > 1 {
                    XCTAssertGreaterThanOrEqual((layout.contentWidth - CGFloat(count - 1) * 10) / CGFloat(count), 280)
                }
            }
            if layout.hasActionColumn {
                XCTAssertGreaterThanOrEqual(layout.mainWidth, 640)
            }
        }
    }

    func testBreakpointsAndFullWidth() {
        XCTAssertFalse(DashboardLayout(width: 1007).hasActionColumn)
        XCTAssertTrue(DashboardLayout(width: 1008).hasActionColumn)
        XCTAssertEqual(DashboardLayout(width: 609).setupColumns(count: 2), 1)
        XCTAssertEqual(DashboardLayout(width: 610).setupColumns(count: 2), 2)
        XCTAssertEqual(DashboardLayout(width: 900).setupColumns(count: 3), 3)
        XCTAssertFalse(DashboardLayout(width: 659).hasHorizontalActions)
        XCTAssertTrue(DashboardLayout(width: 660).hasHorizontalActions)
        XCTAssertFalse(DashboardLayout(width: 1008).hasHorizontalActions)
        XCTAssertEqual(DashboardLayout(width: 2000).contentWidth, 2000 - 2 * FluidPageLayout.inset)
    }

    func testStatisticsDoNotSqueezeFourColumnsBesideActions() {
        XCTAssertEqual(DashboardLayout(width: 1008).statisticColumns(count: 4), 2)
        XCTAssertEqual(DashboardLayout(width: 1440).statisticColumns(count: 4), 4)
        XCTAssertEqual(DashboardLayout(width: 320).statisticColumns(count: 4), 1)
    }

    func testOnlyMissingSetupOptionsAreShown() {
        for model in [false, true] {
            for microphone in [false, true] {
                for typing in [false, true] {
                    for screen in [false, true] {
                        let missing = DashboardSetupStatus(
                            voiceModelReady: model,
                            microphoneReady: microphone,
                            typingAccessReady: typing,
                            screenCaptureReady: screen
                        ).missing
                        XCTAssertEqual(missing.contains(.voiceModel), !model)
                        XCTAssertEqual(missing.contains(.microphone), !microphone)
                        XCTAssertEqual(missing.contains(.typingAccess), !typing)
                        XCTAssertEqual(missing.contains(.screenCapture), !screen)
                        XCTAssertEqual(missing.isEmpty, model && microphone && typing && screen)
                    }
                }
            }
        }
    }

    func testOptionalScreenAccessDoesNotAddOtherMissingRequirements() {
        XCTAssertEqual(DashboardSetupStatus(
            voiceModelReady: true, microphoneReady: true, typingAccessReady: true, screenCaptureReady: false
        ).missing, [.screenCapture])
        XCTAssertEqual(DashboardSetupStatus(
            voiceModelReady: true, microphoneReady: false, typingAccessReady: false, screenCaptureReady: true
        ).missing, [.microphone, .typingAccess])
    }

    func testIntelligenceInvitationOnlyAppearsForUntriedUndismissedUsers() {
        for available in [false, true] {
            for dismissed in [false, true] {
                for used in [false, true] {
                    XCTAssertEqual(FluidIntelligenceInvitation.shouldShow(available: available, dismissed: dismissed, hasUsed: used), available && !dismissed && !used)
                }
            }
        }
    }

    func testIntelligenceUsePersistsWithoutChangingProviderOrOnboarding() throws {
        let suite = "FluidIntelligenceInvitationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("external-provider", forKey: "SelectedProviderID")
        defaults.set(true, forKey: "OnboardingCompleted")
        FluidIntelligenceInvitation.recordSuccess(output: " \n", defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: FluidIntelligenceInvitation.usedKey))
        FluidIntelligenceInvitation.recordSuccess(output: "Unchanged but successful text", defaults: defaults)
        let reloaded = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(reloaded.bool(forKey: FluidIntelligenceInvitation.usedKey))
        FluidIntelligenceInvitation.recordSuccess(output: "", defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: FluidIntelligenceInvitation.usedKey))
        defaults.set(true, forKey: FluidIntelligenceInvitation.dismissedKey)
        XCTAssertTrue(reloaded.bool(forKey: FluidIntelligenceInvitation.dismissedKey))
        XCTAssertEqual(defaults.string(forKey: "SelectedProviderID"), "external-provider")
        XCTAssertTrue(defaults.bool(forKey: "OnboardingCompleted"))
    }

    func testPracticeRejectsResultsAfterCloseAndReopen() {
        let sandbox = DictationPromptTestCoordinator()
        sandbox.activate(draftPromptText: "", providerID: "fluid-1", model: "example", usesBuiltInPrompt: true)
        XCTAssertTrue(sandbox.usesBuiltInPrompt)
        let oldSession = sandbox.sessionID
        XCTAssertTrue(sandbox.acceptsResult(for: oldSession))
        sandbox.deactivate()
        XCTAssertFalse(sandbox.acceptsResult(for: oldSession))
        sandbox.activate(draftPromptText: "different", providerID: "other", model: "new")
        XCTAssertFalse(sandbox.usesBuiltInPrompt)
        XCTAssertFalse(sandbox.acceptsResult(for: oldSession))
        XCTAssertTrue(sandbox.acceptsResult(for: sandbox.sessionID))
        XCTAssertEqual(sandbox.draftProviderID, "other")
        XCTAssertEqual(sandbox.draftPromptText, "different")
    }

    func testExistingSuccessfulUseCountsEvenWhenNoWordsChanged() throws {
        let entry = TranscriptionHistoryEntry(
            timestamp: Date(),
            rawText: "Already correct.",
            processedText: "Already correct.",
            appName: "Notes",
            windowTitle: "",
            wasAIProcessed: true,
            processingModel: "fluid-1-mini"
        )
        let snapshot = try StatsSnapshot.build(entries: [entry], now: Date(), calendar: .current)
        XCTAssertTrue(snapshot.hasFluidIntelligenceUse)
        XCTAssertEqual(snapshot.fluidFixedWords, 0)
        let failed = TranscriptionHistoryEntry(
            timestamp: Date(),
            rawText: "Raw",
            processedText: "Raw",
            appName: "Notes",
            windowTitle: "",
            wasAIProcessed: false,
            processingModel: "fluid-1-mini"
        )
        XCTAssertFalse(try StatsSnapshot.build(entries: [failed], now: Date(), calendar: .current).hasFluidIntelligenceUse)
    }
}

@MainActor
final class DashboardRecommendationTests: XCTestCase {
    func testModelSetupSurvivesDashboardResizeButCancelsWhenLeaving() async throws {
        let asr = ASRService()
        let controller = DashboardRecommendationsController(asr: asr)
        let preparing = expectation(description: "preparing")
        let completed = expectation(description: "cancelled on exit")
        var resume: CheckedContinuation<Void, Never>?
        controller.operation.start(
            id: "resize-test",
            prepare: {
                controller.operation.report("Downloading…", fraction: 0.4)
                await withCheckedContinuation { resume = $0; preparing.fulfill() }
            },
            isCurrent: { true },
            activate: { XCTFail("Leaving must not activate the model") },
            finished: { completed.fulfill() }
        )
        await fulfillment(of: [preparing], timeout: 2)
        let dashboard = DashboardView(
            asr: asr,
            meetingHistory: MeetingHistorySnapshot(load: { [] }),
            selectedSidebarItem: .constant(nil),
            requestedMeetingRoute: .constant(nil),
            accessibilityEnabled: true,
            openAccessibilitySettings: {},
            openFluidIntelligenceDemo: {},
            openShortcutSettings: {},
            recommendations: controller
        )
        let host = NSHostingView(rootView: AnyView(dashboard))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer {
            controller.operation.cancel()
            resume?.resume()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        for width in [1200, 800, 1200, 600] {
            window.setContentSize(NSSize(width: width, height: 700))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(controller.operation.activeID, "resize-test")
            XCTAssertEqual(controller.operation.fraction, 0.4)
            XCTAssertFalse(controller.operation.cancelling)
        }
        host.rootView = AnyView(EmptyView())
        host.layoutSubtreeIfNeeded()
        let deadline = ContinuousClock.now + .seconds(2)
        while !controller.operation.cancelling, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.operation.cancelling)
        resume?.resume()
        resume = nil
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertFalse(controller.operation.isBusy)
    }

    func testIndiaTimeZoneOffersIndicWithoutGuessingLanguage() throws {
        let gib: UInt64 = 1_073_741_824
        func preview(
            _ zone: TimeZone, memory: UInt64 = 8 * 1_073_741_824,
            available: [SettingsStore.SpeechModel] = [.indic], active: SettingsStore.SpeechModel = .fluidParakeetPro,
            dismissed: String? = nil
        ) -> DashboardModelRecommendation? {
            DashboardModelRecommendationPolicy.indicPreview(
                timeZone: zone,
                memoryBytes: memory,
                available: available,
                selected: active,
                dismissedID: dismissed
            )
        }
        let india = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let card = try XCTUnwrap(preview(india))
        XCTAssertTrue(card.isIndicPreview)
        XCTAssertFalse(card.isCleanupPreview)
        XCTAssertNil(card.languageID)
        XCTAssertEqual(preview(try XCTUnwrap(TimeZone(identifier: "Asia/Calcutta"))), card)
        XCTAssertNil(preview(try XCTUnwrap(TimeZone(identifier: "Asia/Colombo"))))
        XCTAssertNil(preview(try XCTUnwrap(TimeZone(secondsFromGMT: 19800))))
        XCTAssertNil(preview(try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))))
        XCTAssertNil(preview(india, memory: 8 * gib - 1))
        XCTAssertNil(preview(india, available: []))
        XCTAssertNil(preview(india, active: .indic))
        XCTAssertNil(preview(india, dismissed: card.modelID))
        XCTAssertEqual(preview(india, dismissed: SettingsStore.SpeechModel.cohereV2.id), card)
    }

    func testSpeechRecommendationRespectsMemoryAvailabilityAndLanguage() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let available: [SettingsStore.SpeechModel] = [.fluidParakeetPro, .fluidParakeetMini]
        XCTAssertFalse(DashboardModelRecommendationPolicy.shouldSuggestSpeech(
            targetID: SettingsStore.SpeechModel.fluidParakeetMini.id, selectedID: SettingsStore.SpeechModel.fluidParakeetPro.id, dismissedID: nil
        ))
        XCTAssertEqual(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 16 * gib, language: "en", available: available), .fluidParakeetPro)
        XCTAssertEqual(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 8 * gib, language: "de", available: available), .fluidParakeetMini)
        XCTAssertNil(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 4 * gib, language: "en", available: available))
        XCTAssertEqual(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 32 * gib, language: "en", available: [.fluidParakeetMini]), .fluidParakeetMini)
        XCTAssertNil(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 32 * gib, language: "en", available: [.whisperSmall]))
        for language: String? in [nil, "auto", "ta", "zh", "unknown"] {
            XCTAssertNil(DashboardModelRecommendationPolicy.speechModel(memoryBytes: 32 * gib, language: language, available: available))
        }
    }

    func testFeaturedCohereRequiresCompatibleMacLanguageAndUsableFiles() {
        let memory = UInt64(SettingsStore.SpeechModel.cohereV2.requiredMemoryGB * 1_073_741_824)
        func eligible(_ ram: UInt64, _ language: String?, _ models: [SettingsStore.SpeechModel]) -> Bool {
            DashboardModelRecommendationPolicy.canFeatureCohere(memoryBytes: ram, language: language, available: models)
        }
        XCTAssertTrue(eligible(memory, "ja", [.cohereV2]))
        XCTAssertTrue(eligible(memory, nil, [.cohereV2]))
        XCTAssertFalse(eligible(memory - 1, "ja", [.cohereV2]))
        XCTAssertFalse(eligible(memory, "ta", [.cohereV2]))
        XCTAssertFalse(eligible(memory, "ja", [.cohereV2Nano]))
    }

    func testSpeechRecommendationUsesQwenOrWhisperOutsideProLanguagesAndNeverPico() {
        let gib: UInt64 = 1024 * 1024 * 1024
        let all: [SettingsStore.SpeechModel] = [.fluidParakeetPro, .fluidParakeetMini, .fluidParakeetPico, .qwen3Asr17B, .whisperLargeTurbo, .whisperLarge]
        func pick(_ language: String?, _ memory: UInt64, _ available: [SettingsStore.SpeechModel] = all) -> SettingsStore.SpeechModel? {
            DashboardModelRecommendationPolicy.speechModel(memoryBytes: memory, language: language, available: available)
        }
        for memory in [8 * gib, 64 * gib] {
            for language in ["zh", "ja", "ko", "th", "vi", "id", "ms", "hi", "ar", "fa", "mk"] {
                XCTAssertEqual(pick(language, memory), .qwen3Asr17B, language)
            }
            for language in ["tl", "tr", "ta", "he", "ur", "bn"] {
                XCTAssertEqual(pick(language, memory), .whisperLargeTurbo, language)
            }
        }
        for language in ["en", "de", "fr", "pl"] { // Qwen covers these too, but Pro's family wins.
            XCTAssertEqual(pick(language, 8 * gib), .fluidParakeetMini, language)
            XCTAssertEqual(pick(language, 16 * gib), .fluidParakeetPro, language)
        }
        for language in ["ja", "ta", "en"] {
            XCTAssertNil(pick(language, 8 * gib - 1), language)
        }
        XCTAssertEqual(pick("ja", 16 * gib, [.whisperLargeTurbo]), .whisperLargeTurbo)
        XCTAssertNil(pick("ja", 16 * gib, [.whisperSmall]))
        XCTAssertNil(pick("auto", 16 * gib))
        for language in VoiceEngineLanguageCatalog.allLanguages(availableModels: all) {
            for memory in [4 * gib, 8 * gib, 16 * gib, 64 * gib] {
                XCTAssertNotEqual(pick(language.id, memory), .fluidParakeetPico, language.id)
            }
        }
    }

    func testSpeechSuggestionNeverDowngradesToALighterSibling() {
        func suggest(_ target: SettingsStore.SpeechModel, from selected: SettingsStore.SpeechModel) -> Bool {
            DashboardModelRecommendationPolicy.shouldSuggestSpeech(targetID: target.id, selectedID: selected.id, dismissedID: nil)
        }
        XCTAssertFalse(suggest(.fluidParakeetMini, from: .fluidParakeetPro))
        XCTAssertFalse(suggest(.whisperLargeTurbo, from: .whisperLarge))
        XCTAssertFalse(suggest(.qwen3Asr17B, from: .qwen3Asr17B))
        XCTAssertTrue(suggest(.fluidParakeetPro, from: .fluidParakeetMini))
        XCTAssertTrue(suggest(.qwen3Asr17B, from: .whisperLargeTurbo))
        XCTAssertTrue(suggest(.whisperLargeTurbo, from: .whisperSmall))
    }

    func testWhisperActivationAppliesRecommendedLanguageAndRestoresItOnFailure() async throws {
        let settings = SettingsStore.shared
        let (model, language) = (settings.selectedSpeechModel, settings.selectedWhisperLanguageCode)
        defer {
            settings.selectedSpeechModel = model
            settings.selectedWhisperLanguageCode = language
        }
        settings.selectedSpeechModel = .appleSpeech
        settings.selectedWhisperLanguageCode = "en"
        do {
            try await DashboardRecommendationsController.activateSpeech(.whisperLargeTurbo, languageID: "tr", settings: settings, reset: {}) {
                XCTAssertEqual(settings.selectedWhisperLanguageCode, "tr")
                throw CancellationError()
            }
            XCTFail("Preparation should fail")
        } catch is CancellationError {}
        XCTAssertEqual(settings.selectedSpeechModel, .appleSpeech)
        XCTAssertEqual(settings.selectedWhisperLanguageCode, "en")
        try await DashboardRecommendationsController.activateSpeech(.whisperLargeTurbo, languageID: "tr", settings: settings, reset: {}, prepare: {})
        XCTAssertEqual(settings.selectedWhisperLanguageCode, "tr")
        XCTAssertEqual(settings.selectedSpeechModel, .whisperLargeTurbo)
    }

    func testCohereOfferPreservesDictationLanguageAndRollsBackOnFailure() async throws {
        let settings = SettingsStore.shared
        let (oldModel, oldCohere, oldWhisper) = (settings.selectedSpeechModel, settings.selectedCohereV2Language, settings.selectedWhisperLanguageCode)
        defer {
            settings.selectedSpeechModel = oldModel
            settings.selectedCohereV2Language = oldCohere
            settings.selectedWhisperLanguageCode = oldWhisper
        }
        settings.selectedSpeechModel = .whisperSmall
        settings.selectedWhisperLanguageCode = "ja"
        settings.selectedCohereV2Language = .french
        do {
            try await DashboardRecommendationsController.activateSpeech(.cohereV2, languageID: "ja", settings: settings, reset: {}) {
                XCTAssertEqual(settings.selectedCohereV2Language, .japanese)
                throw CancellationError()
            }
            XCTFail("Preparation should fail")
        } catch is CancellationError {}
        XCTAssertEqual(settings.selectedSpeechModel, .whisperSmall)
        XCTAssertEqual(settings.selectedCohereV2Language, .french)
        settings.selectedSpeechModel = .qwen3Asr17B
        try await DashboardRecommendationsController.activateSpeech(.cohereV2, languageID: nil, settings: settings, reset: {}, prepare: {})
        XCTAssertEqual(settings.selectedCohereV2Language, .auto)
        XCTAssertEqual(settings.selectedWhisperLanguageCode, "ja")
    }

    func testQwenUsersAreNotJudgedByAStaleWhisperLanguage() {
        let settings = SettingsStore.shared
        let (model, whisperLanguage) = (settings.selectedSpeechModel, settings.selectedWhisperLanguageCode)
        defer {
            settings.selectedSpeechModel = model
            settings.selectedWhisperLanguageCode = whisperLanguage
        }
        settings.selectedWhisperLanguageCode = "en"
        settings.selectedSpeechModel = .qwen3Asr17B
        XCTAssertNil(DashboardModelRecommendationPolicy.speechLanguage(settings: settings))
        settings.selectedSpeechModel = .whisperSmall
        XCTAssertEqual(DashboardModelRecommendationPolicy.speechLanguage(settings: settings), "en")
    }

    func testQwenAndWhisperSuggestionsSayTheLanguageAndWhenWordsAppear() {
        let qwen = DashboardRecommendationsController.speechDetail(for: .qwen3Asr17B, languageID: "ja")
        XCTAssertTrue(qwen.contains("Japanese"))
        XCTAssertTrue(qwen.contains("when you stop talking"))
        XCTAssertFalse(DashboardRecommendationsController.speechDetail(for: .fluidParakeetPro, languageID: "en").contains("stop talking"))
    }

    func testSplashPreviewOnlyAppearsForEligibleMacsAndNeverSelectsTheModel() {
        let id = PrivateAIModelRegistry.featuredCleanupID
        let previous = "fluid-1.1-splash"
        var model = PrivateAIRegisteredModel.unavailable
        model.artifact.identifier = id
        model.artifact.downloadURL = URL(string: "https://example.com/model")
        model.artifact.sha256 = String(repeating: "a", count: 64)
        model.isEnabled = true
        model.supportedLanguageIDs = ["en", "ja"]
        model.presentation = PrivateAIModelPresentation(summary: "Cleanup", useCase: "On device")
        model.recommendedMemoryGB = 8
        let minimum: UInt64 = 8 * 1_073_741_824
        func preview(memory: UInt64, language: String = "ja", selected: String = previous, dismissed: String? = nil) -> DashboardModelRecommendation? {
            DashboardModelRecommendationPolicy.cleanupPreview(
                model: model, memoryBytes: memory, language: language, selectedID: selected, dismissedID: dismissed
            )
        }
        let before = UserDefaults.standard.string(forKey: PrivateAIIntegrationService.selectedModelDefaultsKey)
        XCTAssertEqual(preview(memory: minimum, dismissed: previous)?.modelID, id)
        XCTAssertEqual(preview(memory: minimum)?.isCleanupPreview, true)
        XCTAssertNil(preview(memory: minimum - 1))
        XCTAssertNil(preview(memory: minimum, language: "sv"))
        XCTAssertNil(preview(memory: minimum, selected: id))
        XCTAssertNil(preview(memory: minimum, dismissed: id))
        model.isEnabled = false
        XCTAssertNil(preview(memory: minimum))
        model.isEnabled = true
        model.artifact.downloadURL = nil
        XCTAssertNil(preview(memory: minimum))
        XCTAssertEqual(UserDefaults.standard.string(forKey: PrivateAIIntegrationService.selectedModelDefaultsKey), before)
    }

    func testCleanupSuggestionRequiresEnabledAndVerifiedCurrentModel() {
        let current = ["fluid-1.1-ripple", "fluid-1.1-splash", PrivateAIModelRegistry.featuredCleanupID]
        for target in current {
            for selected in current + ["fluid-1-pico-96k-dflash", "unknown"] {
                for enabled in [false, true] {
                    for ready in [false, true] {
                        let expected = !enabled || !ready || !current.contains(selected)
                        XCTAssertEqual(DashboardModelRecommendationPolicy.shouldSuggestCleanup(
                            targetID: target,
                            selectedID: selected,
                            enabled: enabled,
                            ready: ready,
                            dismissedID: nil
                        ), expected)
                        XCTAssertFalse(DashboardModelRecommendationPolicy.shouldSuggestCleanup(
                            targetID: target,
                            selectedID: selected,
                            enabled: enabled,
                            ready: ready,
                            dismissedID: target
                        ))
                    }
                }
            }
        }
        XCTAssertTrue(DashboardModelRecommendationPolicy.shouldSuggestCleanup(
            targetID: "future-model", selectedID: current[0], enabled: true, ready: true, dismissedID: current[0]
        ))
    }

    func testCleanupActivationPreservesScreenContextAndOtherRoutes() {
        let settings = SettingsStore.shared
        let defaults = UserDefaults.standard
        let keys = [PrivateAIIntegrationService.selectedModelDefaultsKey, PrivateAIIntegrationService.localModelPathDefaultsKey]
        let savedDefaults = keys.map { defaults.object(forKey: $0) }
        let models = settings.selectedModelByProvider
        let verifiedModels = settings.verifiedPrivateAIModelFingerprints
        let verifiedProviders = settings.verifiedProviderFingerprints
        let primary = settings.dictationPromptSelection(for: .primary, privateAIAvailable: true)
        let secondary = settings.dictationPromptSelection(for: .secondary, privateAIAvailable: true)
        let context = settings.dictationScreenContextEnabled
        let edit = settings.selectedEditPromptID
        let bindings = settings.appPromptBindings
        let provider = settings.selectedProviderID
        defer {
            for (key, value) in zip(keys, savedDefaults) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            settings.selectedModelByProvider = models
            settings.verifiedPrivateAIModelFingerprints = verifiedModels
            settings.verifiedProviderFingerprints = verifiedProviders
            settings.setDictationPromptSelection(primary)
            settings.dictationScreenContextEnabled = context
        }
        for contextEnabled in [false, true] {
            settings.dictationScreenContextEnabled = contextEnabled
            DashboardCleanupActivation.commit(modelID: "test-recommended", settings: settings, defaults: defaults)
            XCTAssertEqual(settings.dictationPromptSelection(for: .primary, privateAIAvailable: true), .privateAI)
            XCTAssertEqual(defaults.string(forKey: keys[0]), "test-recommended")
            XCTAssertEqual(settings.dictationScreenContextEnabled, contextEnabled)
            XCTAssertEqual(settings.dictationPromptSelection(for: .secondary, privateAIAvailable: true), secondary)
            XCTAssertEqual(settings.selectedEditPromptID, edit)
            XCTAssertEqual(settings.appPromptBindings, bindings)
            XCTAssertEqual(settings.selectedProviderID, provider)
        }
    }

    func testDismissalPersistsWithoutChangingModelsAndNewModelCanAppear() throws {
        let suite = "DashboardRecommendations.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("old-speech", forKey: "SelectedSpeechModel")
        defaults.set("old-cleanup", forKey: "FluidIntelligenceSelectedModelID")
        let card = DashboardModelRecommendation(kind: .cleanup, modelID: "ripple", name: "Ripple", detail: "", downloadSize: "", installed: false)
        DashboardRecommendationDismissals(defaults: defaults).dismiss(card)
        let reloaded = try DashboardRecommendationDismissals(defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reloaded.dismissedID(for: .cleanup, targetID: "ripple"), "ripple")
        XCTAssertNil(reloaded.dismissedID(for: .speech, targetID: "ripple"))
        XCTAssertFalse(DashboardModelRecommendationPolicy.shouldShow(targetID: "ripple", selectedID: "old", dismissedID: reloaded.dismissedID(for: .cleanup, targetID: "ripple")))
        XCTAssertTrue(DashboardModelRecommendationPolicy.shouldShow(targetID: "next", selectedID: "old", dismissedID: reloaded.dismissedID(for: .cleanup, targetID: "ripple")))
        XCTAssertFalse(DashboardModelRecommendationPolicy.shouldShow(targetID: "next", selectedID: "next", dismissedID: nil))
        defaults.set("previous", forKey: "DashboardRecommendationDismissed.speech")
        for model in ["cohere-v2", "fluid-pro"] {
            reloaded.dismiss(.init(kind: .speech, modelID: model, name: model, detail: "", downloadSize: "", installed: true))
        }
        for model in ["previous", "cohere-v2", "fluid-pro"] {
            XCTAssertEqual(reloaded.dismissedID(for: .speech, targetID: model), model)
        }
        XCTAssertNil(reloaded.dismissedID(for: .speech, targetID: "future"))
        XCTAssertEqual(defaults.string(forKey: "SelectedSpeechModel"), "old-speech")
        XCTAssertEqual(defaults.string(forKey: "FluidIntelligenceSelectedModelID"), "old-cleanup")
    }

    func testActivationWaitsForPreparationAndRejectsRepeatedClicks() async {
        let operation = DashboardRecommendationOperation()
        let preparing = expectation(description: "preparing")
        let completed = expectation(description: "completed")
        var resume: CheckedContinuation<Void, Never>?
        var activations = 0
        operation.start(
            id: "one",
            prepare: {
                await withCheckedContinuation { resume = $0; preparing.fulfill() }
            },
            isCurrent: { true },
            activate: { activations += 1 },
            finished: { completed.fulfill() }
        )
        await fulfillment(of: [preparing], timeout: 2)
        XCTAssertEqual(activations, 0)
        operation.start(
            id: "two",
            prepare: { XCTFail("Duplicate click started work") },
            isCurrent: { true },
            activate: { XCTFail("Duplicate activation") },
            finished: {}
        )
        XCTAssertEqual(operation.activeID, "one")
        resume?.resume()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(activations, 1)
        XCTAssertFalse(operation.isBusy)
    }

    func testFailurePreservesSelectionAndAllowsRetry() async {
        let operation = DashboardRecommendationOperation()
        let completed = expectation(description: "failed")
        var selected = "original"
        operation.start(
            id: "next",
            prepare: { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Download interrupted"]) },
            isCurrent: { true },
            activate: { selected = "next" },
            finished: { completed.fulfill() }
        )
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(selected, "original")
        XCTAssertEqual(operation.error, "Download interrupted")
        XCTAssertEqual(operation.failedID, "next")
        XCTAssertFalse(operation.isBusy)
        let retried = expectation(description: "retried")
        operation.start(
            id: "next",
            prepare: {},
            isCurrent: { true },
            activate: { selected = "next" },
            finished: { retried.fulfill() }
        )
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertEqual(selected, "next")
        XCTAssertNil(operation.error)
    }

    func testCancelledAndStaleDownloadsNeverActivate() async {
        for cancel in [false, true] {
            let operation = DashboardRecommendationOperation()
            let preparing = expectation(description: "preparing")
            let completed = expectation(description: "completed")
            var resume: CheckedContinuation<Void, Never>?
            var current = true
            operation.start(
                id: "next",
                prepare: {
                    await withCheckedContinuation { resume = $0; preparing.fulfill() }
                },
                isCurrent: { current },
                activate: { XCTFail("Old intent must not select a model") },
                finished: { completed.fulfill() }
            )
            await fulfillment(of: [preparing], timeout: 2)
            if cancel { operation.cancel() } else { current = false }
            resume?.resume()
            await fulfillment(of: [completed], timeout: 2)
            XCTAssertFalse(operation.isBusy)
            XCTAssertNil(operation.error)
        }
    }
}

@MainActor
final class PageToolbarTeardownTests: XCTestCase {
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testDismantleDefersRemovalAndDiscardsPendingSync() async {
        let store = FluidPageToolbarStore()
        let anchor = FluidPageToolbarAnchorView()
        anchor.store = store
        anchor.page = .stats
        anchor.actions = AnyView(EmptyView())
        anchor.scheduleSync()
        await self.drainMainQueue()
        XCTAssertNotNil(store.actions[.stats])

        var publications = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        anchor.scheduleSync()
        anchor.detach()
        XCTAssertEqual(publications, 0, "Do not reenter SwiftUI while destroying a hosting view")
        await self.drainMainQueue()
        XCTAssertEqual(publications, 1)
        XCTAssertNil(store.actions[.stats])
    }

    func testOldAnchorCannotRemoveReplacementActions() async {
        let store = FluidPageToolbarStore()
        let old = FluidPageToolbarAnchorView()
        let replacement = FluidPageToolbarAnchorView()
        for anchor in [old, replacement] {
            anchor.store = store
            anchor.page = .stats
            anchor.actions = AnyView(EmptyView())
            anchor.scheduleSync()
            if anchor === old { await self.drainMainQueue() }
        }
        old.detach()
        await self.drainMainQueue()
        XCTAssertNotNil(store.actions[.stats])
        replacement.detach()
        await self.drainMainQueue()
        XCTAssertNil(store.actions[.stats])
    }
}
