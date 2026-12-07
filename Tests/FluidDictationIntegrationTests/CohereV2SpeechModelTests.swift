@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class CohereV2SpeechModelTests: XCTestCase {
    func testPublicArchivesMatchTheirVariantAndFitTheDownloader() throws {
        for model in CohereV2SpeechModelCatalog.descriptors {
            let url = try XCTUnwrap(model.archiveURL)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, SpeechModelFeed.host)
            XCTAssertEqual(url.path, "/cohere/v2/\(model.folderName).tar")
            XCTAssertEqual(model.expectedDownloadBytes, model.variant == .standard ? 1_530_961_920 : 402_995_200)
            XCTAssertLessThanOrEqual(model.expectedDownloadBytes, CohereV2SpeechModelCatalog.maximumArchiveBytes)
            XCTAssertNotNil(model.archiveSHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        }
        XCTAssertNotEqual(CohereV2SpeechModelCatalog.standard.archiveSHA256, CohereV2SpeechModelCatalog.nano.archiveSHA256)
    }

    func testCohereV2DescriptorsAndSettingsMetadataStaySeparateFromCohereV1() throws {
        let v2 = SettingsStore.SpeechModel.cohereV2
        let nano = SettingsStore.SpeechModel.cohereV2Nano
        let v1 = SettingsStore.SpeechModel.cohereTranscribeSixBit

        XCTAssertEqual(v2.rawValue, "cohere-v2")
        XCTAssertEqual(nano.rawValue, "cohere-v2-nano")
        XCTAssertEqual(v2.displayName, "Cohere v2")
        XCTAssertEqual(nano.displayName, "Cohere v2 Nano")
        XCTAssertEqual(v2.humanReadableName, "Cohere v2")
        XCTAssertEqual(nano.humanReadableName, "Cohere v2 Nano")
        XCTAssertEqual(v2.provider, .cohere)
        XCTAssertEqual(nano.provider, .cohere)
        XCTAssertEqual(v2.brandName, "Cohere")
        XCTAssertEqual(nano.brandName, "Cohere")
        XCTAssertTrue(v2.requiresAppleSilicon)
        XCTAssertTrue(nano.requiresAppleSilicon)
        XCTAssertTrue(v2.requiresMacOS15)
        XCTAssertTrue(nano.requiresMacOS15)
        XCTAssertFalse(v2.isWhisperModel)
        XCTAssertFalse(nano.isWhisperModel)
        XCTAssertTrue(v2.supportsStreaming)
        XCTAssertTrue(nano.supportsStreaming)
        XCTAssertFalse(v2.requiresExternalArtifacts)
        XCTAssertFalse(nano.requiresExternalArtifacts)
        XCTAssertTrue(v1.requiresExternalArtifacts)
        XCTAssertFalse(v1.isCohereV2Model)
        XCTAssertTrue(v2.isCohereV2Model)
        XCTAssertTrue(nano.isCohereV2Model)
        XCTAssertEqual(try JSONDecoder().decode(SettingsStore.SpeechModel.self, from: JSONEncoder().encode(v2)), v2)
        XCTAssertEqual(try JSONDecoder().decode(SettingsStore.SpeechModel.self, from: JSONEncoder().encode(nano)), nano)
    }

    func testCohereV2LanguageDefaultsToAutoAndDoesNotMutateCohereV1Language() throws {
        let settings = SettingsStore.shared
        let previousModel = settings.selectedSpeechModel
        let previousV1 = settings.selectedCohereLanguage
        let previousV2 = settings.selectedCohereV2Language
        defer {
            settings.selectedSpeechModel = previousModel
            settings.selectedCohereLanguage = previousV1
            settings.selectedCohereV2Language = previousV2
        }

        UserDefaults.standard.removeObject(forKey: "SelectedCohereV2Language")
        XCTAssertEqual(settings.selectedCohereV2Language, .auto)

        settings.selectedCohereLanguage = .french
        settings.selectedCohereV2Language = .japanese
        XCTAssertEqual(settings.selectedCohereLanguage, .french)
        XCTAssertEqual(settings.selectedCohereV2Language, .japanese)

        settings.selectedSpeechModel = .cohereV2
        XCTAssertEqual(VoiceEngineLanguageCatalog.boundLanguageID(settings: settings), "ja")
        settings.selectedCohereV2Language = .auto
        XCTAssertNil(VoiceEngineLanguageCatalog.boundLanguageID(settings: settings))
        XCTAssertEqual(settings.selectedCohereLanguage, .french)
    }

    func testCohereV2BackupPayloadRoundTripsAndLegacyBackupPreservesSelection() throws {
        let settings = SettingsStore.shared
        let previousV2 = settings.selectedCohereV2Language
        let previousV1 = settings.selectedCohereLanguage
        defer {
            settings.selectedCohereV2Language = previousV2
            settings.selectedCohereLanguage = previousV1
        }

        settings.selectedCohereLanguage = .german
        settings.selectedCohereV2Language = .spanish
        let encoded = try JSONEncoder().encode(settings.makeBackupPayload())

        settings.selectedCohereV2Language = .auto
        let decoded = try JSONDecoder().decode(SettingsBackupPayload.self, from: encoded)
        settings.restore(from: decoded)
        XCTAssertEqual(settings.selectedCohereV2Language, .spanish)
        XCTAssertEqual(settings.selectedCohereLanguage, .german)

        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyJSON.removeValue(forKey: "selectedCohereV2Language")
        let legacyPayload = try JSONDecoder().decode(
            SettingsBackupPayload.self,
            from: JSONSerialization.data(withJSONObject: legacyJSON)
        )
        settings.selectedCohereV2Language = .korean
        settings.restore(from: legacyPayload)
        XCTAssertEqual(settings.selectedCohereV2Language, .korean)
    }

    func testCohereV2ArtifactValidationChecksManifestSizeAndRequiredFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CohereV2Fixture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let standard = CohereV2SpeechModelCatalog.standard
        let nano = CohereV2SpeechModelCatalog.nano
        let standardDir = standard.cacheDirectory(in: root)
        let nanoDir = nano.cacheDirectory(in: root)

        try self.installCohereV2Fixture(size: "2b", at: standardDir)
        XCTAssertTrue(standard.artifactsAreComplete(at: standardDir))
        XCTAssertFalse(nano.artifactsAreComplete(at: standardDir), "2B folder must never validate as Nano")
        XCTAssertFalse(nano.artifactsAreComplete(at: nanoDir))

        try FileManager.default.removeItem(at: standardDir.appendingPathComponent("CohereEncoder.mlmodelc/weights/weight.bin"))
        XCTAssertFalse(standard.artifactsAreComplete(at: standardDir))
    }

    func testInstallationSnapshotDetectsCohereV2WithoutTouchingOtherModels() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CohereV2Snapshot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let standard = CohereV2SpeechModelCatalog.standard
        let nano = CohereV2SpeechModelCatalog.nano
        try self.installCohereV2Fixture(size: "2b", at: standard.cacheDirectory(in: root))

        let probes: [SpeechModelInstallationSnapshot.Probe] = [
            .init(modelID: standard.modelID, kind: .cohereV2(standard)),
            .init(modelID: nano.modelID, kind: .cohereV2(nano)),
        ]
        let installed = try await SpeechModelInstallationSnapshot.scan(probes, cachesDirectory: root, modelsDirectory: root)
        XCTAssertEqual(installed, [standard.modelID])
    }

    func testCohereV2LanguageCatalogRoutesCoverAllFourteenLanguagesWithoutAffectingExistingOrder() {
        let models: [SettingsStore.SpeechModel] = [.cohereV2, .cohereV2Nano]
        XCTAssertEqual(
            Set(VoiceEngineLanguageCatalog.allLanguages(availableModels: models).map(\.id)),
            Set(CohereV2SpeechModelCatalog.supportedLanguageCodes)
        )
        let routes = VoiceEngineLanguageCatalog.routes(forLanguageID: "ja", availableModels: [.cohereTranscribeSixBit, .cohereV2, .cohereV2Nano, .whisperLargeTurbo])
        XCTAssertEqual(routes.map(\.model), [.cohereTranscribeSixBit, .cohereV2, .cohereV2Nano, .whisperLargeTurbo])
    }

    private func installCohereV2Fixture(size: String, at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "size": size,
            "files": [
                "encoder": ["file": "CohereEncoder.mlmodelc"],
                "timing_heads": ["file": "CohereTimingHeads.mlmodelc"],
                "cross_kv": ["file": "CohereCrossKV.mlmodelc"],
                "decoder_step": ["file": "CohereDecoderStep.mlmodelc"],
            ],
            "mel": ["filters": "mel_filters.bin"],
            "timing": ["ctc_vocab": "ctc_vocab.json"],
            "tokenizer": "tokenizer.json",
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: directory.appendingPathComponent("cohere_v2.json"))
        for file in ["mel_filters.bin", "ctc_vocab.json", "tokenizer.json", "tokenizer_config.json"] {
            try Data("fixture".utf8).write(to: directory.appendingPathComponent(file))
        }
        for model in ["CohereEncoder.mlmodelc", "CohereTimingHeads.mlmodelc", "CohereCrossKV.mlmodelc", "CohereDecoderStep.mlmodelc"] {
            let folder = directory.appendingPathComponent(model, isDirectory: true)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("weights", isDirectory: true), withIntermediateDirectories: true)
            for part in ["coremldata.bin", "metadata.json", "weights/weight.bin"] {
                try Data([1]).write(to: folder.appendingPathComponent(part))
            }
        }
    }
}
