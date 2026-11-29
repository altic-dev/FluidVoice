import AppKit
@testable import FluidVoice_Debug
import Foundation
import XCTest

/// Restores the shared voice-engine selection after each test. `SettingsStore` has no injectable
/// defaults, so these tests follow the existing pattern of mutating `.shared` and putting it back.
@MainActor
class CustomSpeechModelSettingsTestCase: XCTestCase {
    private var savedModels: [CustomSpeechModel] = []
    private var savedCustomID: UUID?
    private var savedSpeechModel: SettingsStore.SpeechModel = .defaultModel

    override func setUp() async throws {
        let settings = SettingsStore.shared
        self.savedModels = settings.customSpeechModels
        self.savedCustomID = settings.selectedCustomSpeechModelID
        self.savedSpeechModel = settings.selectedSpeechModel
    }

    override func tearDown() async throws {
        let settings = SettingsStore.shared
        settings.customSpeechModels = self.savedModels
        settings.selectedCustomSpeechModelID = self.savedCustomID
        settings.selectedSpeechModel = self.savedSpeechModel
    }

    func makeModel(
        id: UUID = UUID(),
        name: String = "parakeet-tdt-0.6b-tr-Q8_0",
        languages: [String] = ["tr"],
        granularity: CustomSpeechModelTimestampGranularity = .token,
        byteCount: Int64 = 4
    ) -> CustomSpeechModel {
        CustomSpeechModel(
            id: id,
            displayName: name,
            fileName: "\(id.uuidString).gguf",
            sourceURL: nil,
            license: nil,
            architecture: "parakeet",
            languageCodes: languages,
            supportsLanguageDetection: false,
            timestampGranularity: granularity,
            byteCount: byteCount
        )
    }
}

@MainActor
final class CustomSpeechModelSettingsTests: CustomSpeechModelSettingsTestCase {
    func testCustomModelsRoundTripThroughDefaults() {
        let first = self.makeModel(name: "Turkish")
        let second = self.makeModel(name: "Whisper", languages: ["en", "de"], granularity: .segment)
        SettingsStore.shared.customSpeechModels = [first, second]
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [first, second])
    }

    func testSelectedSpeechModelFallsBackWhenCustomEntryMissing() {
        let settings = SettingsStore.shared
        settings.customSpeechModels = [self.makeModel()]
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = UUID()
        XCTAssertEqual(settings.selectedSpeechModel, SettingsStore.SpeechModel.defaultModel)
        XCTAssertNil(settings.selectedCustomSpeechModel)
    }

    func testSelectedCustomModelResolvesWhenEntryExists() {
        let settings = SettingsStore.shared
        let model = self.makeModel()
        settings.customSpeechModels = [model]
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = model.id
        XCTAssertEqual(settings.selectedSpeechModel, .customGGUF)
        XCTAssertEqual(settings.selectedCustomSpeechModel, model)
    }

    func testCustomGGUFNotListedAmongBuiltInModels() {
        XCTAssertFalse(SettingsStore.SpeechModel.availableModels.contains(.customGGUF))
    }

    func testRunLanguage() {
        XCTAssertEqual(self.makeModel(languages: ["tr"]).runLanguage(requested: nil), "tr")
        XCTAssertEqual(self.makeModel(languages: ["tr"]).runLanguage(requested: "en"), "en")
        XCTAssertNil(self.makeModel(languages: ["en", "de"]).runLanguage(requested: nil))
        XCTAssertNil(self.makeModel(languages: []).runLanguage(requested: nil))
    }

    func testSupportsLanguage() {
        XCTAssertTrue(self.makeModel(languages: ["tr"]).supportsLanguage("tr"))
        XCTAssertFalse(self.makeModel(languages: ["tr"]).supportsLanguage("en"))
        XCTAssertTrue(self.makeModel(languages: []).supportsLanguage("en"), "an empty list means language-agnostic")
    }

    func testProvidesWordTimingsOnlyForWordAndToken() {
        XCTAssertTrue(self.makeModel(granularity: .token).providesWordTimings)
        XCTAssertTrue(self.makeModel(granularity: .word).providesWordTimings)
        XCTAssertFalse(self.makeModel(granularity: .segment).providesWordTimings)
        XCTAssertFalse(self.makeModel(granularity: .none).providesWordTimings)
    }

    func testVoiceEngineIDDistinguishesCustomModels() {
        let settings = SettingsStore.shared
        let first = self.makeModel(name: "A")
        let second = self.makeModel(name: "B")
        settings.customSpeechModels = [first, second]
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = first.id
        let firstID = settings.selectedVoiceEngineID
        settings.selectedCustomSpeechModelID = second.id
        let secondID = settings.selectedVoiceEngineID
        XCTAssertEqual(firstID, "custom-gguf:\(first.id.uuidString)")
        XCTAssertEqual(secondID, "custom-gguf:\(second.id.uuidString)")
        XCTAssertNotEqual(firstID, secondID)

        settings.selectedSpeechModel = .parakeetTDT
        XCTAssertEqual(settings.selectedVoiceEngineID, SettingsStore.SpeechModel.parakeetTDT.id)
    }
}
