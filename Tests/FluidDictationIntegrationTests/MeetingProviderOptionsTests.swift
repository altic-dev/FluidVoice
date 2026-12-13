import AppKit
import AVFoundation
@testable import FluidVoice_Debug
import Foundation
import SwiftUI
import XCTest

final class MeetingProviderOptionsTests: XCTestCase {
    func testMeetingDictionaryRewritingStaysOutsideASR() throws {
        let options = try MeetingProviderOptions.resolve(MeetingFinalProcessingConfiguration(
            customDictionaryRewritingEnabled: true,
            customDictionaryEntries: [.init(triggers: ["space fest"], replacement: "Spacefast")]
        ))
        XCTAssertFalse(options.customDictionaryRewritingEnabled, "final-turn rewriting must not alter ASR word timings")
        XCTAssertFalse(options.vocabularyBoostingEnabled)
        XCTAssertFalse(options.pronunciationMatchingEnabled)
    }

    func testDefaultMeetingConfigurationResolvesToPinnedProEnglishPolicy() throws {
        let options = try MeetingProviderOptions.resolve(MeetingFinalProcessingConfiguration())
        XCTAssertEqual(options.model, .fluidParakeetPro)
        XCTAssertFalse(options.vocabularyBoostingEnabled)
        XCTAssertFalse(options.pronunciationMatchingEnabled)
        XCTAssertFalse(options.customDictionaryRewritingEnabled)
        XCTAssertFalse(options.experimentalUnifiedFinalEnabled)
    }

    func testRetranscriptionLanguageAcceptsParakeetMeetingLanguagesOnly() {
        XCTAssertEqual(MeetingRetranscriptionLanguage.canonicalCode(" de "), "de")
        XCTAssertEqual(MeetingRetranscriptionLanguage.canonicalCode("en"), "en")
        XCTAssertEqual(MeetingRetranscriptionLanguage.canonicalCode("ru"), "ru")
        XCTAssertNil(MeetingRetranscriptionLanguage.canonicalCode("zh"))
        XCTAssertNil(MeetingRetranscriptionLanguage.canonicalCode(" "))
        XCTAssertEqual(MeetingRetranscriptionLanguage.displayName(for: "de"), "German")
        XCTAssertFalse(MeetingRetranscriptionLanguage.canRetranscribe(selection: "en", currentLanguageCode: "en"))
        XCTAssertTrue(MeetingRetranscriptionLanguage.canRetranscribe(selection: "en", currentLanguageCode: "en", allowsSameLanguage: true))
        XCTAssertFalse(MeetingRetranscriptionLanguage.canRetranscribe(selection: "invalid", currentLanguageCode: "en", allowsSameLanguage: true))
        XCTAssertTrue(MeetingRetranscriptionLanguage.canRetranscribe(selection: "nl", currentLanguageCode: "en"))
        XCTAssertEqual(
            MeetingFinalProcessingConfiguration(languageCode: "de").asrModel,
            "fluid-parakeet-pro"
        )
    }

    func testP1DefaultASRModelMatchesSpeechModelRawValue() {
        XCTAssertEqual(
            MeetingFinalProcessingConfiguration.defaultASRModel,
            SettingsStore.SpeechModel.fluidParakeetPro.rawValue
        )
    }

    func testPreferredMeetingModelRespectsLanguageAndSupportedModels() throws {
        let cases: [(SettingsStore.SpeechModel, String, SettingsStore.SpeechModel)] = [
            (.fluidParakeetPro, "en", .fluidParakeetPro),
            (.fluidParakeetPro, "de", .fluidParakeetPro),
            (.parakeetTDT, "en", .parakeetTDT),
            (.parakeetTDT, "nl", .parakeetTDT),
            (.parakeetTDTv2, "en", .fluidParakeetPro),
            (.parakeetTDTv2, "fr", .fluidParakeetPro),
            (.whisperTiny, "en", .fluidParakeetPro),
            (.whisperTiny, "de", .fluidParakeetPro),
            (.fluidParakeetMini, "en", .fluidParakeetPro),
        ]
        for (selected, language, expected) in cases {
            let configuration = MeetingFinalProcessingConfiguration(preferredASRModel: selected, languageCode: language)
            XCTAssertEqual(try MeetingProviderOptions.resolve(configuration).model, expected)
            XCTAssertEqual(configuration.languageCode, language)
        }
    }

    func testMeetingDefaultPrefersProThenInstalledV3() {
        let pro = SettingsStore.SpeechModel.fluidParakeetPro.rawValue
        let v3 = SettingsStore.SpeechModel.parakeetTDT.rawValue
        XCTAssertEqual(MeetingProviderOptions.defaultModel(installedModelIDs: [pro, v3]), .fluidParakeetPro)
        XCTAssertEqual(MeetingProviderOptions.defaultModel(installedModelIDs: [pro]), .fluidParakeetPro)
        XCTAssertEqual(MeetingProviderOptions.defaultModel(installedModelIDs: [v3]), .parakeetTDT)
        XCTAssertEqual(MeetingProviderOptions.defaultModel(installedModelIDs: []), .fluidParakeetPro)
        XCTAssertEqual(MeetingProviderOptions.defaultModel(installedModelIDs: ["parakeet-tdt-v2", "whisper-tiny"]), .fluidParakeetPro)
    }

    func testExplicitMeetingModelRemainsPinnedOverPreference() throws {
        let configuration = MeetingFinalProcessingConfiguration(
            asrModel: "parakeet-tdt",
            preferredASRModel: .fluidParakeetPro
        )
        XCTAssertEqual(try MeetingProviderOptions.resolve(configuration).model, .parakeetTDT)
    }

    func testProCanBeExplicitlyUsedForEveryV3MeetingLanguage() throws {
        for language in VoiceEngineLanguageCatalog.parakeetV3LanguageIDs {
            let configuration = MeetingFinalProcessingConfiguration(asrModel: "fluid-parakeet-pro", languageCode: language)
            XCTAssertEqual(try MeetingProviderOptions.resolve(configuration).model, .fluidParakeetPro)
        }
    }

    @MainActor
    func testProMeetingProviderPinsChoiceWithoutChangingDictationOrEnhancements() throws {
        let selected = SettingsStore.shared.selectedSpeechModel
        let configuration = MeetingFinalProcessingConfiguration(preferredASRModel: .fluidParakeetPro)
        let provider = try FluidAudioProvider(meetingConfiguration: configuration)
        #if arch(arm64)
        XCTAssertEqual(provider.modelOverride, .fluidParakeetPro)
        #endif
        XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, selected)
        XCTAssertFalse(provider.isWordBoostingActive)
        XCTAssertEqual(provider.boostedVocabularyTermsCount, 0)
        XCTAssertFalse(try MeetingProviderOptions.resolve(configuration).pronunciationMatchingEnabled)
        XCTAssertFalse(try MeetingProviderOptions.resolve(configuration).customDictionaryRewritingEnabled)
        XCTAssertNotEqual(configuration.identityFingerprint, MeetingFinalProcessingConfiguration(asrModel: "parakeet-tdt").identityFingerprint)
    }

    func testResolveRejectsUnsupportedModelsWithoutRelabeling() {
        let unsupportedModels = [
            "parakeet-tdt-v3",
            "parakeet-tdt-v99",
            "whisper-tiny",
            "fluid-parakeet-mini",
            "fluid-parakeet-pico",
            "",
        ]
        for asrModel in unsupportedModels {
            let configuration = MeetingFinalProcessingConfiguration(asrModel: asrModel)
            XCTAssertThrowsError(try MeetingProviderOptions.resolve(configuration)) { error in
                XCTAssertEqual(
                    error as? MeetingProviderOptionsError,
                    .unsupportedASRModel(asrModel)
                )
            }
        }
    }

    func testV2CannotBeRequestedForAnyMeetingLanguage() {
        for language in VoiceEngineLanguageCatalog.parakeetV3LanguageIDs {
            let configuration = MeetingFinalProcessingConfiguration(asrModel: "parakeet-tdt-v2", languageCode: language)
            XCTAssertThrowsError(try MeetingProviderOptions.resolve(configuration)) { error in
                XCTAssertEqual(error as? MeetingProviderOptionsError, .unsupportedASRModel("parakeet-tdt-v2"))
            }
        }
    }

    func testSupportedLanguagesResolveToPinnedModelsWithoutEnhancements() throws {
        for language in VoiceEngineLanguageCatalog.parakeetV3LanguageIDs {
            let configuration = MeetingFinalProcessingConfiguration(languageCode: language)
            let options = try MeetingProviderOptions.resolve(configuration)
            XCTAssertEqual(options.model, .fluidParakeetPro)
            XCTAssertFalse(options.vocabularyBoostingEnabled)
            XCTAssertFalse(options.pronunciationMatchingEnabled)
            XCTAssertFalse(options.customDictionaryRewritingEnabled)
            XCTAssertFalse(options.experimentalUnifiedFinalEnabled)
            let capture = MeetingCaptureConfiguration(
                mode: .inRoom,
                title: "Multilingual meeting",
                languageCode: language,
                microphone: .init(captureDeviceID: "fixture", displayName: "Fixture")
            )
            try capture.validate()
            let session = MeetingSession(configuration: capture, timebase: .init(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil))
            try session.validateForPersistence()
            let restored = try JSONDecoder().decode(MeetingSession.self, from: JSONEncoder().encode(session))
            XCTAssertEqual(restored.languageCode, language)
        }
        XCTAssertThrowsError(try MeetingProviderOptions.resolve(MeetingFinalProcessingConfiguration(languageCode: "zh")))
    }

    func testV3PinsProviderAndChangesResumeFingerprint() throws {
        let configuration = MeetingFinalProcessingConfiguration(preferredASRModel: .parakeetTDT, languageCode: "de")
        let provider = try FluidAudioProvider(meetingConfiguration: configuration)
        #if arch(arm64)
        XCTAssertEqual(provider.modelOverride, .parakeetTDT)
        #endif
        XCTAssertNotEqual(configuration.identityFingerprint, MeetingFinalProcessingConfiguration().identityFingerprint)
    }

    func testLegacyDefaultsDecodeWithoutLanguageAndNewDefaultsPersistIt() throws {
        let encoder = JSONEncoder()
        let original = MeetingRecordingDefaults.unconfigured
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(original)) as? [String: Any])
        json.removeValue(forKey: "languageCode")
        let legacy = try JSONDecoder().decode(MeetingRecordingDefaults.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.languageCode)
        XCTAssertEqual(legacy.mode, original.mode)
        var configured = original
        configured.languageCode = "de"
        XCTAssertEqual(try JSONDecoder().decode(MeetingRecordingDefaults.self, from: encoder.encode(configured)).languageCode, "de")
    }

    func testResolveRejectsEveryEnhancementFlag() {
        let cases: [(MeetingFinalProcessingConfiguration, String)] = [
            (MeetingFinalProcessingConfiguration(vocabularyBoostingEnabled: true), "vocabularyBoosting"),
            (MeetingFinalProcessingConfiguration(pronunciationMatchingEnabled: true), "pronunciationMatching"),
            (MeetingFinalProcessingConfiguration(experimentalUnifiedFinalEnabled: true), "experimentalUnifiedFinal"),
        ]
        for (configuration, feature) in cases {
            XCTAssertThrowsError(try MeetingProviderOptions.resolve(configuration)) { error in
                XCTAssertEqual(
                    error as? MeetingProviderOptionsError,
                    .unsupportedFeature(feature)
                )
            }
        }
    }

    func testMeetingConstructorPinsModelOverrideImmutably() throws {
        let provider = try FluidAudioProvider(meetingConfiguration: MeetingFinalProcessingConfiguration())
        // The Intel stub stores no modelOverride; the pinning assertion is arm64-only.
        #if arch(arm64)
        XCTAssertEqual(provider.modelOverride, .fluidParakeetPro)
        #endif
        XCTAssertFalse(provider.isWordBoostingActive)
        XCTAssertEqual(provider.boostedVocabularyTermsCount, 0)
    }

    func testMeetingConstructorRejectsUnsupportedConfiguration() {
        let configuration = MeetingFinalProcessingConfiguration(asrModel: "parakeet-tdt-v3")
        XCTAssertThrowsError(try FluidAudioProvider(meetingConfiguration: configuration)) { error in
            XCTAssertEqual(
                error as? MeetingProviderOptionsError,
                .unsupportedASRModel("parakeet-tdt-v3")
            )
        }
    }

    @MainActor
    func testOptInMeetingLanguageSettingsSnapshot() throws {
        guard let directory = ProcessInfo.processInfo.environment["FLUIDVOICE_MEETING_SETTINGS_SNAPSHOT"] else {
            throw XCTSkip("Set FLUIDVOICE_MEETING_SETTINGS_SNAPSHOT for a settings visual check")
        }
        var draft = MeetingTranscriptionSetupDraft()
        draft.languageCode = "de"
        let view = MeetingRecordingSettings(
            draft: .constant(draft),
            retentionPolicy: .constant(SettingsStore.shared.meetingAudioRetentionPolicy),
            applications: [],
            microphones: [],
            readiness: .checking,
            isFirstSetup: false,
            onRefreshSources: {},
            onOpenMicrophoneSettings: {},
            onOpenScreenRecordingSettings: {},
            onOpenVoiceEngine: {},
            onCancel: {},
            onSave: { true }
        )
        for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let host = NSHostingView(rootView: view.appTheme(.adaptive(accent: FluidBrandColors.blue, colorScheme: scheme)).environment(\.colorScheme, scheme))
            host.frame = NSRect(x: 0, y: 0, width: 820, height: 720)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("meeting-language-\(name).png"))
        }
    }

    #if arch(arm64)
    @MainActor
    func testOptInGermanV3AudioProducesOriginalLanguageAndWordTimings() async throws {
        guard let path = ProcessInfo.processInfo.environment["FLUIDVOICE_MEETING_GERMAN_FIXTURE"] else {
            throw XCTSkip("Set FLUIDVOICE_MEETING_GERMAN_FIXTURE to a 16 kHz mono German WAV for model verification")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let selected = SettingsStore.shared.selectedSpeechModel
        let provider = try FluidAudioProvider(meetingConfiguration: .init(preferredASRModel: .parakeetTDT, languageCode: "de"))
        try await provider.prepare(progressHandler: nil)
        let output = try await provider.transcribeWithWordTimings(samples)
        print("Meeting v3 German smoke: \(output.result.text); words=\(output.words.count)")
        XCTAssertTrue(output.result.text.lowercased().contains("morgen"))
        XCTAssertTrue(output.result.text.lowercased().contains("freitag"))
        XCTAssertFalse(output.words.isEmpty)
        XCTAssertTrue(output.words.allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.end <= Double(samples.count) / 16_000 + 0.1 })
        XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, selected)
    }
    #endif

    #if arch(arm64)
    func testLegacyConstructorsKeepDynamicModelResolution() {
        XCTAssertNil(FluidAudioProvider().modelOverride)
        XCTAssertNil(FluidAudioProvider(configureWordBoosting: false).modelOverride)
        XCTAssertEqual(
            FluidAudioProvider(modelOverride: .parakeetTDT, configureWordBoosting: false).modelOverride,
            .parakeetTDT
        )
    }
    #endif
}
