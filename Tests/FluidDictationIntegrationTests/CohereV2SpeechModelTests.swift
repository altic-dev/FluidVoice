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

    func testNanoFastModeHasItsOwnDownload() throws {
        let metal = try XCTUnwrap(CohereV2SpeechModelCatalog.nano.metal)
        XCTAssertEqual(metal.engine, .metal)
        XCTAssertEqual(metal.modelID, CohereV2SpeechModelCatalog.nano.modelID)
        XCTAssertEqual(metal.folderName, "cohere-asr-v2-nano-metal-q8")
        XCTAssertNotEqual(metal.folderName, CohereV2SpeechModelCatalog.nano.folderName)
        let url = try XCTUnwrap(metal.archiveURL)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, SpeechModelFeed.host)
        XCTAssertEqual(url.path, "/cohere/v2/\(metal.folderName).tar")
        XCTAssertEqual(metal.expectedDownloadBytes, 515_668_992)
        XCTAssertNotNil(metal.archiveSHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        XCTAssertNil(metal.metal, "a Fast mode folder has no Fast mode of its own")
    }

    func testStandardFastModeHasAPinnedDownloadAndKeepsTheBaseInstallSeparate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let standard = CohereV2SpeechModelCatalog.standard
        let metal = try XCTUnwrap(standard.metal)
        XCTAssertTrue(metal.hasPinnedArchive)
        XCTAssertEqual(metal.archiveURL?.absoluteString, "https://models.fluidvoice.com/cohere/v2/cohere-asr-v2-2b-metal-q4b16.tar")
        XCTAssertEqual(metal.archiveSHA256, "88de6eb5c6004f30535e8c1b4d3e5c5f58e3b90d15d8a68c55a05f2e628580a6")
        XCTAssertEqual(metal.expectedDownloadBytes, 1_385_134_080)
        XCTAssertEqual(metal.modelID, standard.modelID)
        XCTAssertLessThanOrEqual(metal.expectedDownloadBytes, CohereV2SpeechModelCatalog.maximumArchiveBytes)
        let probe = SpeechModelInstallationSnapshot.Probe(modelID: standard.modelID, kind: .cohereV2(standard))
        let dir = metal.cacheDirectory(in: root)
        try self.installCohereV2Fixture(size: "2b", at: dir, metal: true)
        var scan = try await SpeechModelInstallationSnapshot.scanResult([probe], modelsDirectory: root)
        XCTAssertEqual(scan.fastModeInstalledIDs, [standard.modelID])
        XCTAssertTrue(scan.installedIDs.isEmpty)
        XCTAssertTrue(scan.cohereCoreMLInstalledIDs.isEmpty)
        XCTAssertFalse(try XCTUnwrap(CohereV2SpeechModelCatalog.nano.metal).artifactsAreComplete(at: dir))
        XCTAssertTrue(standard.isInstalled(in: root, fastMode: true))
        XCTAssertFalse(standard.isInstalled(in: root, fastMode: false))
        let fast = SpeechModelInstallationSnapshot.Probe(modelID: standard.modelID, kind: .cohereV2(standard, fastMode: true))
        scan = try await SpeechModelInstallationSnapshot.scanResult([fast], modelsDirectory: root)
        XCTAssertEqual(scan.installedIDs, [standard.modelID])
        XCTAssertLessThanOrEqual(metal.expectedDownloadBytes, 1_400_000_000)

        try self.installCohereV2Fixture(size: "2b", at: standard.cacheDirectory(in: root))
        scan = try await SpeechModelInstallationSnapshot.scanResult([fast], modelsDirectory: root)
        XCTAssertEqual(scan.cohereCoreMLInstalledIDs, [standard.modelID])
        XCTAssertEqual(scan.fastModeInstalledIDs, [standard.modelID])
        try FileManager.default.removeItem(at: dir.appendingPathComponent("index.json"))
        scan = try await SpeechModelInstallationSnapshot.scanResult([probe], modelsDirectory: root)
        XCTAssertTrue(scan.fastModeInstalledIDs.isEmpty)
        XCTAssertEqual(scan.installedIDs, [standard.modelID])
    }

    func testFastModeFolderValidatesOnlyAsMetalAndCoreMLFolderOnlyAsCoreML() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CohereV2Metal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let nano = CohereV2SpeechModelCatalog.nano
        let metal = try XCTUnwrap(nano.metal)
        let metalDir = metal.cacheDirectory(in: root)
        let coreMLDir = nano.cacheDirectory(in: root)

        try self.installCohereV2Fixture(size: "nano", at: metalDir, metal: true)
        try self.installCohereV2Fixture(size: "nano", at: coreMLDir)
        XCTAssertTrue(metal.artifactsAreComplete(at: metalDir))
        XCTAssertFalse(nano.artifactsAreComplete(at: metalDir), "a Metal folder is not a Core ML install")
        XCTAssertTrue(nano.artifactsAreComplete(at: coreMLDir))
        XCTAssertFalse(metal.artifactsAreComplete(at: coreMLDir), "a Core ML folder is not a Fast mode install")

        try FileManager.default.removeItem(at: metalDir.appendingPathComponent("weights.bin"))
        XCTAssertFalse(metal.artifactsAreComplete(at: metalDir))
    }

    func testFastModeOfferRequiresAUsableModelAndRespectsLaunchChoices() throws {
        typealias Model = SettingsStore.SpeechModel
        let nano = Model.cohereV2Nano
        let standard = Model.cohereV2
        func offer(
            _ model: Model,
            saved: Bool? = nil,
            supported: Bool = true,
            local: Bool = false,
            core: Bool = true,
            selection: Model? = nil,
            launch: Bool = true
        ) -> CohereFastModeOffer? {
            .make(
                model: model,
                selection: selection ?? model,
                saved: saved,
                supported: supported,
                installed: .init(
                    installedIDs: core || local ? [model.id] : [],
                    fastModeInstalledIDs: local ? [model.id] : [],
                    cohereCoreMLInstalledIDs: core ? [model.id] : []
                ),
                onLaunch: launch
            )
        }
        let first = try XCTUnwrap(offer(nano))
        XCTAssertEqual(first.bytes, 515_668_992)
        XCTAssertEqual(first.benefit, "Cohere v2 Nano can transcribe up to 5× faster.")
        XCTAssertTrue(first.downloadSize.contains("MB"))
        XCTAssertEqual(first.action, "Download & Activate")
        XCTAssertNil(offer(nano, saved: false))
        XCTAssertNil(offer(nano, saved: true))
        XCTAssertNil(offer(nano, supported: false))
        XCTAssertNil(offer(nano, core: false))
        XCTAssertNil(offer(nano, selection: .parakeetTDT))
        XCTAssertNil(offer(.cohereTranscribeSixBit))
        let download = try XCTUnwrap(offer(standard))
        XCTAssertEqual(download, offer(standard, launch: false))
        XCTAssertEqual(download.bytes, 1_385_134_080)
        XCTAssertEqual(download.action, "Download & Activate")
        XCTAssertEqual(download.benefit, "Cohere v2 can transcribe up to 5× faster.")
        XCTAssertNil(offer(standard, saved: false))
        XCTAssertNil(offer(standard, supported: false))
        XCTAssertNil(offer(standard, core: false))
        let ready = try XCTUnwrap(offer(standard, local: true))
        XCTAssertNil(ready.bytes)
        XCTAssertEqual(ready.benefit, download.benefit)
        XCTAssertEqual(ready.action, "Activate")
        XCTAssertNotNil(offer(nano, saved: false, launch: false))
        XCTAssertNotEqual(first, offer(nano, selection: standard, launch: false))
        XCTAssertNotEqual(first, offer(nano, local: true))
    }

    #if arch(arm64)
    func testFastActivationCannotFallBackToCoreMLOrDownloadWithoutApproval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let nano = CohereV2SpeechModelCatalog.nano
        let core = nano.cacheDirectory(in: root)
        try self.installCohereV2Fixture(size: "nano", at: core)
        let provider = CohereV2Provider(model: .cohereV2Nano, modelsDirectory: root, fastModeSetup: .useInstalled)
        do {
            try await provider.prepare()
            XCTFail("Missing Fast files should stop activation")
        } catch {
            XCTAssertFalse(provider.isReady)
            XCTAssertTrue(nano.artifactsAreComplete(at: core))
            XCTAssertFalse(try FileManager.default.fileExists(atPath: XCTUnwrap(nano.metal).cacheDirectory(in: root).path))
        }
    }
    #endif

    func testAutomaticFastModeRequiresSupportAndUsableFiles() async throws {
        let nano = CohereV2SpeechModelCatalog.nano
        let standard = CohereV2SpeechModelCatalog.standard
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertFalse(nano.prefersFastMode(saved: true, supported: false, metalInstalled: true, coreMLInstalled: false))
        for model in [nano, standard] {
            let metal = try XCTUnwrap(model.metal)
            let folder = metal.cacheDirectory(in: root)
            let fresh = await model.prefersFastMode(in: root, saved: nil)
            XCTAssertTrue(fresh)
            try self.installCohereV2Fixture(size: model.variant.rawValue, at: folder, metal: true)
            let fastOnly = await model.prefersFastMode(in: root, saved: nil)
            let optedOut = await model.prefersFastMode(in: root, saved: false)
            XCTAssertTrue(fastOnly)
            XCTAssertFalse(optedOut)

            try self.installCohereV2Fixture(size: model.variant.rawValue, at: model.cacheDirectory(in: root))
            let both = await model.prefersFastMode(in: root, saved: nil)
            let enabled = await model.prefersFastMode(in: root, saved: true)
            XCTAssertFalse(both, "Keep an existing Core ML installation until the user opts in")
            XCTAssertTrue(enabled)

            try FileManager.default.removeItem(at: folder.appendingPathComponent("weights.bin"))
            let incomplete = await model.prefersFastMode(in: root, saved: nil)
            XCTAssertFalse(incomplete)
            try FileManager.default.removeItem(at: folder)
            let upgrade = await model.prefersFastMode(in: root, saved: nil)
            let optedIn = await model.prefersFastMode(in: root, saved: true)
            XCTAssertFalse(upgrade, "Do not silently download another copy")
            XCTAssertTrue(optedIn)
        }
    }

    func testFastModeDistinguishesUntouchedAndExplicitlyDisabled() {
        let settings = SettingsStore.shared
        let previous = settings.cohereV2FastModeModelIDs
        defer { settings.cohereV2FastModeModelIDs = previous }
        settings.cohereV2FastModeModelIDs = nil
        XCTAssertNil(settings.cohereV2FastModePreference(for: .cohereV2Nano))
        XCTAssertNil(settings.makeBackupPayload().cohereV2FastModeModelIDs)
        settings.setCohereV2FastMode(false, for: .cohereV2, defaultIDs: ["cohere-v2", "cohere-v2-nano"])
        XCTAssertEqual(settings.cohereV2FastModePreference(for: .cohereV2Nano), true)
        settings.setCohereV2FastMode(false, for: .cohereV2Nano, defaultIDs: ["cohere-v2"])
        XCTAssertEqual(settings.cohereV2FastModePreference(for: .cohereV2Nano), false)
        XCTAssertEqual(settings.makeBackupPayload().cohereV2FastModeModelIDs, [])
    }

    func testAutomaticFastModeRestoresAfterExplicitChanges() throws {
        let settings = SettingsStore.shared
        let previous = settings.cohereV2FastModeModelIDs
        defer { settings.cohereV2FastModeModelIDs = previous }

        settings.cohereV2FastModeModelIDs = nil
        let automatic = try JSONEncoder().encode(settings.makeBackupPayload())
        settings.cohereV2FastModeModelIDs = []
        let disabled = try JSONEncoder().encode(settings.makeBackupPayload())
        settings.setCohereV2FastMode(true, for: .cohereV2Nano, defaultIDs: [])

        try settings.restore(from: JSONDecoder().decode(SettingsBackupPayload.self, from: automatic))
        XCTAssertNil(settings.cohereV2FastModePreference(for: .cohereV2))
        XCTAssertNil(settings.cohereV2FastModePreference(for: .cohereV2Nano))

        try settings.restore(from: JSONDecoder().decode(SettingsBackupPayload.self, from: disabled))
        XCTAssertEqual(settings.cohereV2FastModeModelIDs, [])
    }

    func testFastModeIsPerModelAndRoundTripsThroughBackup() throws {
        let settings = SettingsStore.shared
        let previous = settings.cohereV2FastModeModelIDs
        defer { settings.cohereV2FastModeModelIDs = previous }

        settings.cohereV2FastModeModelIDs = []
        settings.setCohereV2FastMode(true, for: .cohereV2Nano, defaultIDs: [])
        XCTAssertTrue(settings.cohereV2FastModePreference(for: .cohereV2Nano) == true)
        XCTAssertFalse(settings.cohereV2FastModePreference(for: .cohereV2) == true)

        let encoded = try JSONEncoder().encode(settings.makeBackupPayload())
        settings.setCohereV2FastMode(false, for: .cohereV2Nano, defaultIDs: [])
        try settings.restore(from: JSONDecoder().decode(SettingsBackupPayload.self, from: encoded))
        XCTAssertTrue(settings.cohereV2FastModePreference(for: .cohereV2Nano) == true)

        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyJSON.removeValue(forKey: "cohereV2FastModeModelIDs")
        settings.setCohereV2FastMode(false, for: .cohereV2Nano, defaultIDs: [])
        try settings.restore(from: JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: legacyJSON)))
        XCTAssertFalse(settings.cohereV2FastModePreference(for: .cohereV2Nano) == true, "an older backup leaves Fast mode as it is")
    }

    private func installCohereV2Fixture(size: String, at directory: URL, metal: Bool = false) throws {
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
        var written = manifest
        if metal { written["engine"] = "metal" }
        try JSONSerialization.data(withJSONObject: written).write(to: directory.appendingPathComponent("cohere_v2.json"))
        for file in ["mel_filters.bin", "ctc_vocab.json", "tokenizer.json", "tokenizer_config.json"] {
            try Data("fixture".utf8).write(to: directory.appendingPathComponent(file))
        }
        if metal {
            for file in ["weights.bin", "index.json"] {
                try Data("fixture".utf8).write(to: directory.appendingPathComponent(file))
            }
            return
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

final class NanoAttentionTextTests: XCTestCase {
    func testShortAudioIsOnePiece() {
        XCTAssertEqual(NanoAttentionSegmenter.segments([Float](repeating: 0.1, count: 16_000)), [0..<16_000])
    }

    func testLongAudioIsCutAtThePauseAndTheCutDoesNotMoveAsAudioArrives() {
        var samples = [Float](repeating: 0.5, count: 70 * 16_000)
        samples.replaceSubrange(27 * 16_000..<28 * 16_000, with: repeatElement(0, count: 16_000))
        let ranges = NanoAttentionSegmenter.segments(samples)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        XCTAssertTrue((27 * 16_000..<28 * 16_000).contains(ranges[0].upperBound))
        XCTAssertTrue(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        XCTAssertTrue(ranges.allSatisfy { $0.count <= NanoAttentionSegmenter.windowSamples })
        XCTAssertEqual(NanoAttentionSegmenter.segments(Array(samples.prefix(45 * 16_000))).first, ranges.first)
    }

    func testPiecesJoinWithoutSpacesInJapaneseAndChinese() {
        XCTAssertEqual(NanoAttentionSegmenter.join(["one", "", "two"], language: "en"), "one two")
        XCTAssertEqual(NanoAttentionSegmenter.join(["一", "二"], language: "zh"), "一二")
    }

    func testAutoLanguageJoinsByWhatIsWritten() {
        XCTAssertEqual(NanoAttentionSegmenter.join(["今日は", "いい天気です。", "散歩します"], language: "auto"), "今日はいい天気です。散歩します")
        XCTAssertEqual(NanoAttentionSegmenter.join(["你好?", "再见"], language: "auto"), "你好?再见")
        XCTAssertEqual(NanoAttentionSegmenter.join(["The end.", "Next one"], language: "auto"), "The end. Next one")
        XCTAssertEqual(NanoAttentionSegmenter.join(["안녕하세요", "반갑습니다"], language: "auto"), "안녕하세요 반갑습니다")
    }

    func testSpeechBeforeAndAfterALongLoopSurvivesIt() {
        let speech = "Please send the invoice to the warehouse in Denver before Friday afternoon."
        let loop = String(repeating: "thank you ", count: 250)
        XCTAssertEqual(TranscriptLoopGuard.clean(speech + " " + loop), speech + " thank you")
        XCTAssertEqual(TranscriptLoopGuard.clean(loop + speech), "thank you " + speech)
        // A last copy cut off part way through a word is still the loop.
        XCTAssertEqual(TranscriptLoopGuard.clean(String(repeating: "And, uh, ", count: 250) + "and, u"), "")
        // Loops as the model writes them: a stray filler first, then punctuation between the copies.
        XCTAssertEqual(TranscriptLoopGuard.clean("And, uh, " + String(repeating: "and,, ,,, ", count: 40)), "")
    }

    func testDecoderLoopsAreRemovedAndSpeechIsKept() {
        XCTAssertEqual(TranscriptLoopGuard.clean(String(repeating: "And, uh, ", count: 250)), "")
        let speech = "Please send the invoice to the warehouse in Denver before Friday afternoon."
        XCTAssertEqual(TranscriptLoopGuard.clean(speech), speech)
        XCTAssertEqual(TranscriptLoopGuard.clean("No no no no no, that is wrong."), "No no no no no, that is wrong.")
        XCTAssertEqual(
            TranscriptLoopGuard.clean(speech + " " + String(repeating: "thank you ", count: 15)),
            speech + " thank you"
        )
    }
}

@MainActor
final class NanoAttentionFilesTests: XCTestCase {
    private let standard = CohereV2SpeechModelCatalog.standard

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func testDownloadedFilesAreFoundForEitherEngine() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(self.standard.hasDownloadedFiles(in: root))
        try self.makeFolder(XCTUnwrap(self.standard.metal).cacheDirectory(in: root))
        XCTAssertTrue(self.standard.hasDownloadedFiles(in: root))
    }

    func testRemovingTheModelDeletesAppDownloadsButNeverTheCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = UserDefaults.standard.string(forKey: NanoAttention.modelDirectoryKey)
        defer {
            UserDefaults.standard.set(previous, forKey: NanoAttention.modelDirectoryKey)
            try? FileManager.default.removeItem(at: root)
        }
        let coreML = self.standard.cacheDirectory(in: root)
        let fast = try XCTUnwrap(self.standard.metal).cacheDirectory(in: root)
        // A checkpoint that someone put inside one of the app's own model folders.
        let checkpoint = fast.appendingPathComponent("checkpoint")
        try self.makeFolder(coreML)
        try self.makeFolder(checkpoint)
        for name in ["model.safetensors", "config.json"] {
            try Data().write(to: checkpoint.appendingPathComponent(name))
        }
        UserDefaults.standard.set(checkpoint.path, forKey: NanoAttention.modelDirectoryKey)
        try XCTSkipUnless(NanoAttention.isEnabled, "built without the nanoattention library")

        try await CohereV2Provider(model: .cohereV2, modelsDirectory: root).clearCache()

        XCTAssertFalse(FileManager.default.fileExists(atPath: coreML.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: checkpoint.appendingPathComponent("model.safetensors").path))
    }
}
