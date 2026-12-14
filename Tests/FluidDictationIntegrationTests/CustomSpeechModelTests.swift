import AppKit
import AVFoundation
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

    /// Places a `byteCount`-sized file for `model` in the default library directory, removed on
    /// teardown, for code that only offers custom models whose file is present.
    func placeFileInDefaultDirectory(for model: CustomSpeechModel) throws {
        let url = CustomSpeechModelLibrary.fileURL(for: model)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: Int(model.byteCount)).write(to: url)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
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
        settings.selectedSpeechModel = .whisperBase
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = UUID()
        XCTAssertEqual(settings.selectedSpeechModel, .whisperBase, "falls back to the previous built-in engine")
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

@MainActor
final class CustomSpeechModelLibraryTests: CustomSpeechModelSettingsTestCase {
    private var root: URL!
    private var libraryDirectory: URL { self.root.appendingPathComponent("library", isDirectory: true) }
    private let turkish = CustomSpeechModelInspection(
        architecture: "parakeet",
        languageCodes: ["tr"],
        supportsLanguageDetection: false,
        timestampGranularity: .token
    )

    override func setUp() async throws {
        try await super.setUp()
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomSpeechModelLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        SettingsStore.shared.customSpeechModels = []
        SettingsStore.shared.selectedCustomSpeechModelID = nil
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: self.root)
        try await super.tearDown()
    }

    private func library(inspect: @escaping (URL) throws -> CustomSpeechModelInspection) -> CustomSpeechModelLibrary {
        CustomSpeechModelLibrary(directory: self.libraryDirectory, settings: .shared, inspect: inspect)
    }

    private func writeSource(name: String = "parakeet-tdt-0.6b-tr-Q8_0.gguf", bytes: [UInt8] = Array("GGUFpayload".utf8)) throws -> URL {
        let url = self.root.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    func testImportCopiesFileAndStoresInspectedCapabilities() async throws {
        let source = try self.writeSource()
        let model = try await self.library { _ in self.turkish }.importFile(at: source)
        XCTAssertEqual(model.languageCodes, ["tr"])
        XCTAssertEqual(model.timestampGranularity, .token)
        XCTAssertEqual(model.architecture, "parakeet")
        XCTAssertEqual(model.byteCount, 11)
        XCTAssertEqual(model.fileName, "\(model.id.uuidString).gguf")
        let stored = CustomSpeechModelLibrary.fileURL(for: model, in: self.libraryDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "a local import copies, never moves")
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [model])
    }

    func testCancelledImportSavesNothing() async throws {
        let source = try self.writeSource()
        let library = self.library { _ in self.turkish }
        let task = Task { try await library.importFile(at: source) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled import must not return a model")
        } catch is CancellationError {}
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: self.libraryDirectory.path)
        XCTAssertEqual(leftovers, [])
    }

    func testImportRejectsNonGGUFFile() async throws {
        let source = try self.writeSource(name: "page.gguf", bytes: Array("<html>".utf8))
        do {
            _ = try await self.library { _ in self.turkish }.importFile(at: source)
            XCTFail("expected notGGUF")
        } catch let error as CustomSpeechModelError {
            XCTAssertEqual(error, .notGGUF)
        }
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: self.libraryDirectory.path)) ?? []
        XCTAssertEqual(leftovers, [])
    }

    func testImportCleansUpWhenInspectionFails() async throws {
        let source = try self.writeSource()
        struct Broken: Error {}
        do {
            _ = try await self.library { _ in throw Broken() }.importFile(at: source)
            XCTFail("expected inspection failure")
        } catch is Broken {}
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: self.libraryDirectory.path)) ?? []
        XCTAssertEqual(leftovers, [])
    }

    func testRemoveDeletesFileAndClearsSelection() async throws {
        let library = self.library { _ in self.turkish }
        let model = try await library.importFile(at: self.writeSource())
        SettingsStore.shared.selectedSpeechModel = .customGGUF
        SettingsStore.shared.selectedCustomSpeechModelID = model.id
        try library.remove(model.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: CustomSpeechModelLibrary.fileURL(for: model, in: self.libraryDirectory).path))
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
        XCTAssertNil(SettingsStore.shared.selectedCustomSpeechModelID)
        XCTAssertNotEqual(SettingsStore.shared.selectedSpeechModel, .customGGUF)
    }

    func testRemoveToleratesAlreadyMissingFile() async throws {
        let library = self.library { _ in self.turkish }
        let model = try await library.importFile(at: self.writeSource())
        try FileManager.default.removeItem(at: CustomSpeechModelLibrary.fileURL(for: model, in: self.libraryDirectory))
        XCTAssertNoThrow(try library.remove(model.id))
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
    }

    func testDefaultNameIsFileNameWithoutExtension() async throws {
        let model = try await self.library { _ in self.turkish }.importFile(at: self.writeSource())
        XCTAssertEqual(model.displayName, "parakeet-tdt-0.6b-tr-Q8_0")
    }

    func testDefaultDirectoryIsApplicationSupport() {
        XCTAssertTrue(
            CustomSpeechModelLibrary.defaultDirectory.path.hasSuffix("Application Support/FluidVoice/CustomSpeechModels"),
            CustomSpeechModelLibrary.defaultDirectory.path
        )
    }

    func testFileStatusReportsMissingAndDamaged() async throws {
        let model = try await self.library { _ in self.turkish }.importFile(at: self.writeSource())
        let stored = CustomSpeechModelLibrary.fileURL(for: model, in: self.libraryDirectory)
        XCTAssertEqual(CustomSpeechModelLibrary.fileStatus(for: model, in: self.libraryDirectory), .present)
        try Data("GGUF".utf8).write(to: stored)
        XCTAssertEqual(CustomSpeechModelLibrary.fileStatus(for: model, in: self.libraryDirectory), .damaged)
        try FileManager.default.removeItem(at: stored)
        XCTAssertEqual(CustomSpeechModelLibrary.fileStatus(for: model, in: self.libraryDirectory), .missing)
    }

    func testRestoreFileKeepsIDAndSelection() async throws {
        let library = self.library { _ in self.turkish }
        let model = try await library.importFile(at: self.writeSource())
        SettingsStore.shared.selectedSpeechModel = .customGGUF
        SettingsStore.shared.selectedCustomSpeechModelID = model.id
        try FileManager.default.removeItem(at: CustomSpeechModelLibrary.fileURL(for: model, in: self.libraryDirectory))

        let restored = try await library.restoreFile(for: model.id, from: self.writeSource(name: "again.gguf"))
        XCTAssertEqual(restored.id, model.id)
        XCTAssertEqual(restored.displayName, model.displayName, "restoring keeps the user-visible name")
        XCTAssertEqual(SettingsStore.shared.selectedCustomSpeechModelID, model.id)
        XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, .customGGUF)
        XCTAssertEqual(SettingsStore.shared.customSpeechModels.map(\.id), [model.id])
        XCTAssertEqual(CustomSpeechModelLibrary.fileStatus(for: restored, in: self.libraryDirectory), .present)
    }

    func testMissingAndDamagedErrorsNameTheModelAndTheFix() {
        XCTAssertEqual(
            CustomSpeechModelError.fileMissing(name: "Turkish").errorDescription,
            "“Turkish” model file is missing. Re-download it or remove it in Models → Speech model."
        )
        XCTAssertEqual(
            CustomSpeechModelError.fileDamaged(name: "Turkish").errorDescription,
            "“Turkish” model file is damaged. Re-download it or remove it in Models → Speech model."
        )
    }
}

@MainActor
final class CustomGGUFProviderTests: CustomSpeechModelSettingsTestCase {
    func testWordTimingsConvertMillisecondsAndDropEmptyText() {
        let out = CustomGGUFProvider.wordTimings([(" Merhaba", 80, 480), ("", 500, 600), ("arkadaşlar,", 720, 1760)])
        XCTAssertEqual(out.map(\.text), ["Merhaba", "arkadaşlar,"])
        XCTAssertEqual(out[0].start, 0.08, accuracy: 1e-9)
        XCTAssertEqual(out[0].end, 0.48, accuracy: 1e-9)
        XCTAssertEqual(out[1].end, 1.76, accuracy: 1e-9)
    }

    func testPrepareFailsClearlyWhenFileMissing() async {
        let model = self.makeModel(name: "Turkish")
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("absent-\(UUID().uuidString).gguf")
        let provider = CustomGGUFProvider(model: model, fileURL: missing)
        do {
            try await provider.prepare(progressHandler: nil)
            XCTFail("expected fileMissing")
        } catch let error as CustomSpeechModelError {
            XCTAssertEqual(error, .fileMissing(name: "Turkish"))
            XCTAssertTrue(error.localizedDescription.contains("Models → Speech model"))
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertFalse(provider.modelsExistOnDisk())
    }

    func testPrepareFailsClearlyWhenFileDamaged() async throws {
        let model = self.makeModel(name: "Turkish", byteCount: 999)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("short-\(UUID().uuidString).gguf")
        try Data("GGUF".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let provider = CustomGGUFProvider(model: model, fileURL: url)
        do {
            try await provider.prepare(progressHandler: nil)
            XCTFail("expected fileDamaged")
        } catch let error as CustomSpeechModelError {
            XCTAssertEqual(error, .fileDamaged(name: "Turkish"))
        }
    }

    func testProviderIgnoresSettingsChanges() {
        let first = self.makeModel(name: "A")
        let second = self.makeModel(name: "B")
        SettingsStore.shared.customSpeechModels = [first, second]
        SettingsStore.shared.selectedSpeechModel = .customGGUF
        SettingsStore.shared.selectedCustomSpeechModelID = first.id
        let provider = CustomGGUFProvider(model: first, fileURL: URL(fileURLWithPath: "/dev/null"))
        SettingsStore.shared.selectedCustomSpeechModelID = second.id
        XCTAssertEqual(provider.model.id, first.id)
        XCTAssertEqual(provider.name, "A")
    }

    func testSupportsWordTimingsFollowsModel() {
        XCTAssertTrue(CustomGGUFProvider(model: self.makeModel(granularity: .token), fileURL: URL(fileURLWithPath: "/dev/null")).supportsWordTimings)
        XCTAssertFalse(CustomGGUFProvider(model: self.makeModel(granularity: .segment), fileURL: URL(fileURLWithPath: "/dev/null")).supportsWordTimings)
    }

    /// Opt-in: TEST_RUNNER_FLUID_CUSTOM_GGUF_TEST_MODEL=<.gguf> TEST_RUNNER_FLUID_CUSTOM_GGUF_TEST_AUDIO=<wav>
    /// Audio: `say -v Yelda --data-format=LEF32@16000 -o tr.wav "Merhaba arkadaşlar, bugünkü toplantımızda üçüncü çeyrek bütçesini konuşacağız."`
    func testRealTurkishModelReturnsWordTimings() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelPath = environment["FLUID_CUSTOM_GGUF_TEST_MODEL"],
              let audioPath = environment["FLUID_CUSTOM_GGUF_TEST_AUDIO"]
        else { throw XCTSkip("set FLUID_CUSTOM_GGUF_TEST_MODEL and FLUID_CUSTOM_GGUF_TEST_AUDIO to run") }
        let modelURL = URL(fileURLWithPath: modelPath)
        let inspection = try CustomSpeechModelInspector.inspect(modelURL)
        XCTAssertEqual(inspection.languageCodes, ["tr"])
        XCTAssertEqual(inspection.timestampGranularity, .token)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: modelPath)[.size] as? NSNumber).int64Value
        let model = CustomSpeechModel(
            id: UUID(),
            displayName: "Turkish",
            fileName: modelURL.lastPathComponent,
            sourceURL: nil,
            license: nil,
            architecture: inspection.architecture,
            languageCodes: inspection.languageCodes,
            supportsLanguageDetection: inspection.supportsLanguageDetection,
            timestampGranularity: inspection.timestampGranularity,
            byteCount: size
        )
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: audioPath))
        let format = file.processingFormat
        guard format.sampleRate == 16_000, format.channelCount == 1 else { throw XCTSkip("audio must be 16 kHz mono") }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try Array(UnsafeBufferPointer(start: XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))

        let provider = CustomGGUFProvider(model: model, fileURL: modelURL)
        try await provider.prepare(progressHandler: nil)
        let (result, words) = try await provider.transcribeWithWordTimings(samples)
        XCTAssertTrue(result.text.contains("toplantımızda"), result.text)
        XCTAssertGreaterThanOrEqual(words.count, 8)
        XCTAssertEqual(words.first?.text, "Merhaba")
        XCTAssertEqual(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start }, true)
        try await provider.clearCache()
    }
}

@MainActor
final class CustomSpeechModelASRServiceTests: CustomSpeechModelSettingsTestCase {
    private func select(_ model: CustomSpeechModel) {
        SettingsStore.shared.selectedSpeechModel = .customGGUF
        SettingsStore.shared.selectedCustomSpeechModelID = model.id
    }

    func testCustomSelectionRoutesToCustomProvider() throws {
        let model = self.makeModel(name: "A")
        SettingsStore.shared.customSpeechModels = [model]
        self.select(model)
        let provider = try XCTUnwrap(ASRService().fileTranscriptionProvider as? CustomGGUFProvider)
        XCTAssertEqual(provider.model.id, model.id)
    }

    func testSwitchingCustomModelsReloadsProvider() throws {
        let first = self.makeModel(name: "A")
        let second = self.makeModel(name: "B")
        SettingsStore.shared.customSpeechModels = [first, second]
        let asr = ASRService()
        self.select(first)
        XCTAssertEqual((asr.fileTranscriptionProvider as? CustomGGUFProvider)?.model.id, first.id)
        self.select(second)
        asr.resetTranscriptionProvider()
        let provider = try XCTUnwrap(asr.fileTranscriptionProvider as? CustomGGUFProvider)
        XCTAssertEqual(provider.model.id, second.id)
    }

    func testCachedCustomProviderNotReusedForOtherEntry() throws {
        let first = self.makeModel(name: "A")
        let second = self.makeModel(name: "B")
        SettingsStore.shared.customSpeechModels = [first, second]
        let asr = ASRService()
        self.select(first)
        let cached = try XCTUnwrap(asr.fileTranscriptionProvider as? CustomGGUFProvider)
        XCTAssertTrue(asr.fileTranscriptionProvider as AnyObject === cached, "same entry reuses the loaded provider")
        SettingsStore.shared.selectedCustomSpeechModelID = second.id
        let provider = try XCTUnwrap(asr.fileTranscriptionProvider as? CustomGGUFProvider)
        XCTAssertEqual(provider.model.id, second.id)
    }

    func testProviderKeyDiffersPerCustomModel() {
        let first = self.makeModel(name: "Same")
        let second = self.makeModel(name: "Same")
        let url = URL(fileURLWithPath: "/dev/null")
        let firstKey = ASRService.providerKey(
            voiceEngineID: SettingsStore.customVoiceEngineID(first.id),
            provider: CustomGGUFProvider(model: first, fileURL: url)
        )
        let secondKey = ASRService.providerKey(
            voiceEngineID: SettingsStore.customVoiceEngineID(second.id),
            provider: CustomGGUFProvider(model: second, fileURL: url)
        )
        XCTAssertNotEqual(firstKey, secondKey, "two custom models with the same name must not share an ensure-ready key")
    }
}

final class HuggingFaceGGUFReferenceTests: XCTestCase {
    private func parse(_ input: String) -> HuggingFaceGGUFReference? {
        HuggingFaceGGUFReference.parse(input)
    }

    func testParsesRepositoryForms() {
        let expected = HuggingFaceGGUFReference.repository(repo: "velifurkan/parakeet-tdt-0.6b-tr-gguf", revision: "main")
        XCTAssertEqual(self.parse("velifurkan/parakeet-tdt-0.6b-tr-gguf"), expected)
        XCTAssertEqual(self.parse("  velifurkan/parakeet-tdt-0.6b-tr-gguf\n"), expected)
        XCTAssertEqual(self.parse("https://huggingface.co/velifurkan/parakeet-tdt-0.6b-tr-gguf"), expected)
        XCTAssertEqual(self.parse("https://huggingface.co/velifurkan/parakeet-tdt-0.6b-tr-gguf/"), expected)
        XCTAssertEqual(self.parse("https://huggingface.co/velifurkan/parakeet-tdt-0.6b-tr-gguf/tree/main"), expected)
    }

    func testTreeLinkKeepsItsRevision() {
        XCTAssertEqual(self.parse("https://huggingface.co/a/b/tree/v2"), .repository(repo: "a/b", revision: "v2"))
    }

    func testParsesFileForms() {
        let expected = HuggingFaceGGUFReference.file(
            repo: "velifurkan/parakeet-tdt-0.6b-tr-gguf",
            revision: "main",
            path: "parakeet-tdt-0.6b-tr-Q8_0.gguf"
        )
        XCTAssertEqual(self.parse("https://huggingface.co/velifurkan/parakeet-tdt-0.6b-tr-gguf/resolve/main/parakeet-tdt-0.6b-tr-Q8_0.gguf?download=true"), expected)
        XCTAssertEqual(self.parse("https://huggingface.co/velifurkan/parakeet-tdt-0.6b-tr-gguf/blob/main/parakeet-tdt-0.6b-tr-Q8_0.gguf"), expected)
        XCTAssertEqual(
            self.parse("https://huggingface.co/a/b/resolve/v1/sub/dir/m.gguf"),
            .file(repo: "a/b", revision: "v1", path: "sub/dir/m.gguf")
        )
    }

    func testFileDownloadURL() {
        let reference = HuggingFaceGGUFReference.file(repo: "a/b", revision: "main", path: "sub/m.gguf")
        XCTAssertEqual(reference.fileDownloadURL?.absoluteString, "https://huggingface.co/a/b/resolve/main/sub/m.gguf")
        XCTAssertNil(HuggingFaceGGUFReference.repository(repo: "a/b", revision: "main").fileDownloadURL)
    }

    func testRejectsUntrustedInputs() {
        for bad in [
            "http://huggingface.co/a/b",
            "https://evil.example/a/b",
            "https://huggingface.co.evil.example/a/b",
            "https://user@huggingface.co/a/b",
            "https://huggingface.co:8443/a/b",
            "https://huggingface.co/a/b/resolve/main/../x.gguf",
            "https://huggingface.co/a/b/resolve/main/./x.gguf",
            "https://huggingface.co/a/b/resolve/main/model.bin",
            "https://huggingface.co/a/b/resolve/main/",
            "../b",
            "a/..",
            "a",
            "a/b/c",
            "a b/c",
            "",
        ] {
            XCTAssertNil(self.parse(bad), bad)
        }
    }

    func testListingKeepsOnlyGGUFAndLicense() throws {
        let json = """
        {"siblings":[{"rfilename":".gitattributes","size":1586},{"rfilename":"README.md","size":1422},
        {"rfilename":"parakeet-tdt-0.6b-tr-Q8_0.gguf","size":729577248},{"rfilename":"f16/model-F16.gguf"}],
        "cardData":{"license":"cc-by-4.0"}}
        """
        let listing = try CustomSpeechModelDownloader.decodeListing(Data(json.utf8))
        XCTAssertEqual(listing.files, [
            HuggingFaceGGUFFile(path: "parakeet-tdt-0.6b-tr-Q8_0.gguf", byteCount: 729_577_248),
            HuggingFaceGGUFFile(path: "f16/model-F16.gguf", byteCount: nil),
        ])
        XCTAssertEqual(listing.license, "cc-by-4.0")
    }

    func testListingWithoutLicense() throws {
        let listing = try CustomSpeechModelDownloader.decodeListing(Data(#"{"siblings":[]}"#.utf8))
        XCTAssertEqual(listing.files, [])
        XCTAssertNil(listing.license)
    }
}

@MainActor
private final class StubGGUFDownloader: CustomSpeechModelDownloading {
    var listing = HuggingFaceGGUFListing(files: [], license: nil)
    var downloaded: [(repo: String, revision: String, path: String)] = []
    var result: CustomSpeechModel?

    var listedRevisions: [String] = []

    func listGGUFFiles(repo: String, revision: String) async throws -> HuggingFaceGGUFListing {
        self.listedRevisions.append(revision)
        return self.listing
    }

    func download(
        repo: String, revision: String, path: String, license: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CustomSpeechModel {
        self.downloaded.append((repo, revision, path))
        progress(1)
        return try XCTUnwrap(self.result)
    }

    var fetchedFile: URL?

    func fetchFile(
        repo: String, revision: String, path: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (temporaryURL: URL, sourceURL: URL) {
        self.downloaded.append((repo, revision, path))
        return (try XCTUnwrap(self.fetchedFile), try XCTUnwrap(HuggingFaceGGUFReference.file(repo: repo, revision: revision, path: path).fileDownloadURL))
    }
}

@MainActor
final class CustomSpeechModelsControllerTests: CustomSpeechModelSettingsTestCase {
    private var root: URL!
    private var activations = 0
    private var loadRequests: [Bool] = []
    private let stub = StubGGUFDownloader()

    override func setUp() async throws {
        try await super.setUp()
        self.root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomSpeechModelsControllerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        SettingsStore.shared.customSpeechModels = []
        SettingsStore.shared.selectedCustomSpeechModelID = nil
        SettingsStore.shared.selectedSpeechModel = .parakeetTDT
        self.activations = 0
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: self.root)
        try await super.tearDown()
    }

    private var directory: URL { self.root.appendingPathComponent("library", isDirectory: true) }

    private func makeController() -> CustomSpeechModelsController {
        let library = CustomSpeechModelLibrary(directory: self.directory) { _ in
            CustomSpeechModelInspection(architecture: "parakeet", languageCodes: ["tr"], supportsLanguageDetection: false, timestampGranularity: .token)
        }
        return CustomSpeechModelsController(
            library: library,
            downloader: self.stub,
            directory: self.directory,
            activateSelectedEngine: { [unowned self] load in
                self.activations += 1
                self.loadRequests.append(load)
            }
        )
    }

    private func importModel(_ controller: CustomSpeechModelsController, name: String = "turkish.gguf") async throws -> CustomSpeechModel {
        let url = self.root.appendingPathComponent(name)
        try Data("GGUFpayload".utf8).write(to: url)
        await controller.addLocalFile(url)
        return try XCTUnwrap(SettingsStore.shared.customSpeechModels.last)
    }

    func testUseSelectsCustomEngine() async throws {
        let controller = self.makeController()
        let model = try await self.importModel(controller)
        controller.use(model.id)
        XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, .customGGUF)
        XCTAssertEqual(SettingsStore.shared.selectedCustomSpeechModelID, model.id)
        XCTAssertEqual(self.activations, 1, "selecting must reset and load the engine like built-in activation")
        XCTAssertTrue(controller.isActive(model))
    }

    func testUseSwitchesBetweenCustomModels() async throws {
        let controller = self.makeController()
        let first = try await self.importModel(controller, name: "a.gguf")
        let second = try await self.importModel(controller, name: "b.gguf")
        controller.use(first.id)
        controller.use(second.id)
        XCTAssertEqual(SettingsStore.shared.selectedVoiceEngineID, SettingsStore.customVoiceEngineID(second.id))
        XCTAssertEqual(self.activations, 2)
        XCTAssertFalse(controller.isActive(first))
    }

    func testRemoveSelectedFallsBackToDefault() async throws {
        let controller = self.makeController()
        let model = try await self.importModel(controller)
        controller.use(model.id)
        controller.remove(model.id)
        XCTAssertEqual(SettingsStore.shared.customSpeechModels, [])
        XCTAssertNotEqual(SettingsStore.shared.selectedSpeechModel, .customGGUF)
        XCTAssertEqual(self.activations, 2, "removing the active model must drop its loaded provider")
    }

    func testRemoveActiveRestoresPreviousBuiltInAndLoadsOnlyIfInstalled() async throws {
        SettingsStore.shared.selectedSpeechModel = .whisperMedium
        let controller = self.makeController()
        let model = try await self.importModel(controller)
        controller.use(model.id)
        controller.remove(model.id)
        XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, .whisperMedium)
        XCTAssertEqual(
            self.loadRequests.last,
            SettingsStore.SpeechModel.whisperMedium.isInstalled,
            "an uninstalled fallback is selected but never downloaded automatically"
        )
    }

    func testRemoveInactiveDoesNotResetEngine() async throws {
        let controller = self.makeController()
        let model = try await self.importModel(controller)
        controller.remove(model.id)
        XCTAssertEqual(self.activations, 0)
    }

    func testRepositoryWithSeveralFilesAsksToChoose() async {
        let files = [HuggingFaceGGUFFile(path: "m-Q8_0.gguf", byteCount: 1), HuggingFaceGGUFFile(path: "m-F16.gguf", byteCount: 2)]
        self.stub.listing = HuggingFaceGGUFListing(files: files, license: "cc-by-nc-4.0")
        let controller = self.makeController()
        await controller.resolveHuggingFaceInput("owner/repo")
        XCTAssertEqual(controller.operation, .choosingFile(repo: "owner/repo", revision: "main", files: files, license: "cc-by-nc-4.0"))
        XCTAssertTrue(self.stub.downloaded.isEmpty)
    }

    func testRepositoryWithOneFileDownloadsIt() async {
        self.stub.listing = HuggingFaceGGUFListing(files: [HuggingFaceGGUFFile(path: "m.gguf", byteCount: 1)], license: nil)
        self.stub.result = self.makeModel()
        let controller = self.makeController()
        await controller.resolveHuggingFaceInput("owner/repo")
        XCTAssertEqual(self.stub.downloaded.map(\.path), ["m.gguf"])
        XCTAssertEqual(controller.operation, .idle)
    }

    func testTreeLinkListsAndDownloadsItsRevision() async {
        let files = [HuggingFaceGGUFFile(path: "m-Q8_0.gguf", byteCount: 1), HuggingFaceGGUFFile(path: "m-F16.gguf", byteCount: 2)]
        self.stub.listing = HuggingFaceGGUFListing(files: files, license: nil)
        self.stub.result = self.makeModel()
        let controller = self.makeController()
        await controller.resolveHuggingFaceInput("https://huggingface.co/owner/repo/tree/v2")
        await controller.download(path: "m-F16.gguf")
        XCTAssertEqual(self.stub.listedRevisions, ["v2"])
        XCTAssertEqual(self.stub.downloaded.map(\.revision), ["v2"])
    }

    func testActionsDoNothingWhileEngineIsBusy() async throws {
        let controller = self.makeController()
        let active = try await self.importModel(controller, name: "a.gguf")
        let other = try await self.importModel(controller, name: "b.gguf")
        controller.use(active.id)
        controller.isActionBlocked = { true }
        controller.use(other.id)
        controller.remove(active.id)
        XCTAssertEqual(SettingsStore.shared.selectedCustomSpeechModelID, active.id, "dictation must finish on the engine it started with")
        XCTAssertEqual(SettingsStore.shared.customSpeechModels.count, 2)
        XCTAssertEqual(controller.fileStatus(active), .present, "weights in use are never deleted")
        XCTAssertEqual(self.activations, 1)
    }

    func testCancelWhileChoosingReturnsToIdle() async {
        self.stub.listing = HuggingFaceGGUFListing(
            files: [HuggingFaceGGUFFile(path: "a.gguf", byteCount: 1), HuggingFaceGGUFFile(path: "b.gguf", byteCount: 1)],
            license: nil
        )
        let controller = self.makeController()
        await controller.resolveHuggingFaceInput("owner/repo")
        controller.cancel()
        XCTAssertEqual(controller.operation, .idle)
    }

    func testInvalidInputSurfacesMessage() async {
        let controller = self.makeController()
        await controller.resolveHuggingFaceInput("https://evil.example/a/b")
        XCTAssertEqual(controller.operation, .failed(CustomSpeechModelError.invalidReference.errorDescription ?? ""))
    }

    func testImportErrorSurfacesMessage() async throws {
        let url = self.root.appendingPathComponent("page.gguf")
        try Data("<html>".utf8).write(to: url)
        let controller = self.makeController()
        await controller.addLocalFile(url)
        XCTAssertEqual(controller.operation, .failed(CustomSpeechModelError.notGGUF.errorDescription ?? ""))
    }

    func testMissingFileRowOffersRecovery() async throws {
        let controller = self.makeController()
        let model = try await self.importModel(controller)
        controller.use(model.id)
        try FileManager.default.removeItem(at: CustomSpeechModelLibrary.fileURL(for: model, in: self.directory))
        XCTAssertEqual(controller.fileStatus(model), .missing)

        let replacement = self.root.appendingPathComponent("again.gguf")
        try Data("GGUFpayload".utf8).write(to: replacement)
        await controller.restoreFromFile(model.id, url: replacement)
        let restored = try XCTUnwrap(SettingsStore.shared.customSpeechModels.first)
        XCTAssertEqual(controller.fileStatus(restored), .present)
        XCTAssertEqual(SettingsStore.shared.selectedCustomSpeechModelID, model.id)
        XCTAssertEqual(self.activations, 2, "restoring the active model reloads it")
    }
}

@MainActor
final class CustomSpeechModelMeetingTests: CustomSpeechModelSettingsTestCase {
    func testCapableCustomEngineWinsForItsLanguage() throws {
        let turkish = self.makeModel(languages: ["tr"], granularity: .token)
        let configuration = MeetingFinalProcessingConfiguration(
            preferredASRModel: .fluidParakeetPro, customSpeechModel: turkish, languageCode: "tr"
        )
        XCTAssertEqual(configuration.asrModel, "custom-gguf:\(turkish.id.uuidString)")
        XCTAssertEqual(configuration.customSpeechModel, turkish)
        let options = try MeetingProviderOptions.resolve(configuration)
        XCTAssertEqual(options.model, .customGGUF)
        XCTAssertEqual(options.customModel?.id, turkish.id)
    }

    func testCustomWithoutWordTimingsFallsBackToParakeet() throws {
        let german = self.makeModel(languages: ["de"], granularity: .segment)
        let configuration = MeetingFinalProcessingConfiguration(
            preferredASRModel: .fluidParakeetPro, customSpeechModel: german, languageCode: "de"
        )
        XCTAssertNil(configuration.customSpeechModel)
        let options = try MeetingProviderOptions.resolve(configuration)
        XCTAssertEqual(options.model, .fluidParakeetPro)
        XCTAssertNil(options.customModel)
    }

    func testCustomForAnotherLanguageFallsBackToParakeet() throws {
        let turkish = self.makeModel(languages: ["tr"], granularity: .token)
        let configuration = MeetingFinalProcessingConfiguration(customSpeechModel: turkish, languageCode: "de")
        XCTAssertEqual(try MeetingProviderOptions.resolve(configuration).model, .fluidParakeetPro)
    }

    func testCustomEnglishModelUsedForEnglishWhenSelected() throws {
        let english = self.makeModel(languages: ["en"], granularity: .token)
        let configuration = MeetingFinalProcessingConfiguration(customSpeechModel: english, languageCode: "en")
        XCTAssertEqual(try MeetingProviderOptions.resolve(configuration).model, .customGGUF)
    }

    func testUnsupportedLanguageHasNoEngine() {
        XCTAssertFalse(MeetingProviderOptions.canTranscribe(languageCode: "tr", customModel: nil))
        XCTAssertFalse(MeetingProviderOptions.canTranscribe(
            languageCode: "tr", customModel: self.makeModel(languages: ["tr"], granularity: .segment)
        ))
        XCTAssertTrue(MeetingProviderOptions.canTranscribe(
            languageCode: "tr", customModel: self.makeModel(languages: ["tr"], granularity: .token)
        ))
        XCTAssertTrue(MeetingProviderOptions.canTranscribe(languageCode: "de", customModel: nil))
        XCTAssertThrowsError(try MeetingProviderOptions.resolve(MeetingFinalProcessingConfiguration(languageCode: "tr")))
    }

    func testResolveRejectsCustomThatLostCapability() {
        let segmentOnly = self.makeModel(languages: ["tr"], granularity: .segment)
        let configuration = MeetingFinalProcessingConfiguration(
            asrModel: "custom-gguf:\(segmentOnly.id.uuidString)", customSpeechModel: segmentOnly, languageCode: "tr"
        )
        XCTAssertThrowsError(try MeetingProviderOptions.resolve(configuration))
    }

    func testResolveRejectsCustomIdentityWithoutSnapshot() {
        let configuration = MeetingFinalProcessingConfiguration(asrModel: "custom-gguf:\(UUID().uuidString)", languageCode: "tr")
        XCTAssertThrowsError(try MeetingProviderOptions.resolve(configuration))
    }

    func testFingerprintDiffersPerCustomModel() {
        let first = MeetingFinalProcessingConfiguration(customSpeechModel: self.makeModel(), languageCode: "tr")
        let second = MeetingFinalProcessingConfiguration(customSpeechModel: self.makeModel(), languageCode: "tr")
        XCTAssertNotEqual(first.identityFingerprint, second.identityFingerprint)
    }

    func testSavedMeetingWithCustomLanguageStaysValidAfterModelRemoval() throws {
        SettingsStore.shared.customSpeechModels = []
        let capture = MeetingCaptureConfiguration(
            mode: .inRoom,
            title: "Turkish meeting",
            languageCode: "tr",
            microphone: .init(captureDeviceID: "fixture", displayName: "Fixture")
        )
        XCTAssertNoThrow(try capture.validate())
        let session = MeetingSession(
            configuration: capture,
            timebase: .init(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
        XCTAssertNoThrow(try session.validateForPersistence())
        let restored = try JSONDecoder().decode(MeetingSession.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(restored.languageCode, "tr")
    }

    func testPersistableLanguagesIncludeEveryCatalogLanguage() {
        XCTAssertTrue(MeetingLanguageSupport.persistableLanguageIDs.contains("tr"))
        XCTAssertTrue(MeetingLanguageSupport.persistableLanguageIDs.isSuperset(of: VoiceEngineLanguageCatalog.parakeetV3LanguageIDs))
        XCTAssertFalse(MeetingLanguageSupport.persistableLanguageIDs.contains("not-a-language"))
    }

    func testSelectableLanguagesAddOnlyCapableCustomModels() {
        let parakeet = VoiceEngineLanguageCatalog.parakeetV3LanguageIDs
        XCTAssertEqual(MeetingLanguageSupport.selectableLanguageIDs(customModels: []), parakeet)
        XCTAssertEqual(
            MeetingLanguageSupport.selectableLanguageIDs(customModels: [self.makeModel(languages: ["tr"], granularity: .segment)]),
            parakeet
        )
        XCTAssertEqual(
            MeetingLanguageSupport.selectableLanguageIDs(customModels: [self.makeModel(languages: ["tr"], granularity: .token)]),
            parakeet.union(["tr"])
        )
        XCTAssertEqual(
            MeetingLanguageSupport.selectableLanguageIDs(customModels: [self.makeModel(languages: [], granularity: .token)]),
            MeetingLanguageSupport.persistableLanguageIDs
        )
    }

    func testBackendAcceptsCustomLanguages() {
        XCTAssertTrue(MeetingParakeetNemotronBackend.descriptor.supportedLanguageCodes.contains("tr"))
    }

    func testNormalizerPreservesTurkishDottedAndDotlessI() async throws {
        let segment = MeetingTranscriptSegment(
            id: UUID(),
            start: MeetingMediaTime(value: 0, timescale: 1000),
            end: MeetingMediaTime(value: 5000, timescale: 1000),
            sourceTrackID: UUID(),
            speakerID: nil,
            text: "İstanbul ofisinde ışık IŞIK sorunu var",
            revision: 0,
            status: .final,
            overlap: .none,
            completeness: .complete
        )
        let entry = SettingsStore.CustomDictionaryEntry(triggers: ["ofisinde"], replacement: "ofiste")
        let normalized = try await MeetingTranscriptNormalizer.normalize([segment], languageCode: "tr", dictionaryEntries: [entry])
        let text = try XCTUnwrap(normalized.first?.text)
        for word in ["İstanbul", "ışık", "IŞIK"] {
            XCTAssertTrue(text.contains(word), "\(word) must survive byte-for-byte: \(text)")
        }
        XCTAssertTrue(text.contains("ofiste"), "the dictionary rule still applies: \(text)")
    }
}

@MainActor
final class CustomSpeechModelMeetingLanguageTests: CustomSpeechModelSettingsTestCase {
    func testRetranscriptionOffersTurkishWhenCapableCustomModelInstalled() throws {
        let model = self.makeModel(languages: ["tr"], granularity: .token)
        try self.placeFileInDefaultDirectory(for: model)
        SettingsStore.shared.customSpeechModels = [model]
        XCTAssertEqual(MeetingRetranscriptionLanguage.canonicalCode(" tr "), "tr")
        XCTAssertTrue(MeetingRetranscriptionLanguage.choices.contains { $0.id == "tr" })
        XCTAssertTrue(MeetingRetranscriptionLanguage.choices.contains { $0.id == "de" }, "Parakeet languages stay")
    }

    func testRetranscriptionHidesTurkishWithoutCapableModel() {
        SettingsStore.shared.customSpeechModels = []
        XCTAssertNil(MeetingRetranscriptionLanguage.canonicalCode("tr"))
        SettingsStore.shared.customSpeechModels = [self.makeModel(languages: ["tr"], granularity: .segment)]
        XCTAssertNil(MeetingRetranscriptionLanguage.canonicalCode("tr"))
        XCTAssertFalse(MeetingRetranscriptionLanguage.choices.contains { $0.id == "tr" })
    }

    func testModelWithMissingFileOffersNoLanguage() {
        SettingsStore.shared.customSpeechModels = [self.makeModel(languages: ["tr"], granularity: .token)]
        XCTAssertNil(MeetingRetranscriptionLanguage.canonicalCode("tr"))
        XCTAssertFalse(MeetingRetranscriptionLanguage.choices.contains { $0.id == "tr" })
    }

    func testDisplayNameWorksAfterModelRemoval() {
        SettingsStore.shared.customSpeechModels = []
        XCTAssertEqual(MeetingRetranscriptionLanguage.displayName(for: "tr"), "Turkish")
    }

    func testSelectableLanguagesAreSortedByName() {
        let languages = MeetingLanguageSupport.selectableLanguages(
            customModels: [self.makeModel(languages: ["tr"], granularity: .token)]
        )
        XCTAssertTrue(languages.contains { $0.id == "tr" })
        XCTAssertEqual(languages.map(\.displayName), languages.map(\.displayName).sorted())
        XCTAssertEqual(Set(languages.map(\.id)), VoiceEngineLanguageCatalog.parakeetV3LanguageIDs.union(["tr"]))
    }
}

@MainActor
final class CustomSpeechModelReviewFixTests: CustomSpeechModelSettingsTestCase {
    // Important #1: an installed capable model serves its language even when another engine is selected.
    func testMeetingUsesSelectedCapableCustomModelFirst() {
        let selected = self.makeModel(name: "selected", languages: ["tr"], granularity: .token)
        let other = self.makeModel(name: "other", languages: ["tr"], granularity: .token)
        let chosen = MeetingProcessingPipeline.meetingCustomModel(
            languageCode: "tr", selected: selected, installed: [other, selected], isPresent: { _ in true }
        )
        XCTAssertEqual(chosen?.id, selected.id)
    }

    func testMeetingFallsBackToInstalledCapableModelWhenSelectionCannot() {
        let turkish = self.makeModel(name: "turkish", languages: ["tr"], granularity: .token)
        let untimed = self.makeModel(name: "untimed", languages: ["tr"], granularity: .segment)
        XCTAssertEqual(
            MeetingProcessingPipeline.meetingCustomModel(
                languageCode: "tr", selected: nil, installed: [untimed, turkish], isPresent: { _ in true }
            )?.id,
            turkish.id
        )
    }

    func testMeetingPrefersParakeetOverUnselectedCustomModel() {
        let german = self.makeModel(languages: ["de"], granularity: .token)
        XCTAssertNil(MeetingProcessingPipeline.meetingCustomModel(
            languageCode: "de", selected: nil, installed: [german], isPresent: { _ in true }
        ))
    }

    func testMeetingFallbackSkipsModelsWithMissingFiles() {
        let missing = self.makeModel(name: "missing", languages: ["tr"], granularity: .token)
        let present = self.makeModel(name: "present", languages: ["tr"], granularity: .token)
        XCTAssertEqual(
            MeetingProcessingPipeline.meetingCustomModel(
                languageCode: "tr", selected: nil, installed: [missing, present], isPresent: { $0.id == present.id }
            )?.id,
            present.id
        )
    }

    func testSelectedModelWithMissingFileIsStillChosenSoTheErrorNamesIt() {
        let selected = self.makeModel(name: "selected", languages: ["tr"], granularity: .token)
        XCTAssertEqual(
            MeetingProcessingPipeline.meetingCustomModel(
                languageCode: "tr", selected: selected, installed: [selected], isPresent: { _ in false }
            )?.id,
            selected.id
        )
    }

    // Important #2: removing the active custom model restores the previous built-in engine.
    func testSelectionFallsBackToLastBuiltInEngine() {
        let settings = SettingsStore.shared
        let model = self.makeModel()
        settings.customSpeechModels = [model]
        settings.selectedSpeechModel = .whisperSmall
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = model.id
        XCTAssertEqual(settings.lastBuiltInSpeechModel, .whisperSmall)
        settings.customSpeechModels = []
        XCTAssertEqual(settings.selectedSpeechModel, .whisperSmall)
    }

    func testUpgradedUserKeepsEngineWhenFirstSelectingCustomModel() {
        let settings = SettingsStore.shared
        let model = self.makeModel()
        settings.customSpeechModels = [model]
        settings.selectedSpeechModel = .whisperSmall
        let saved = UserDefaults.standard.string(forKey: "LastBuiltInSpeechModel")
        defer { UserDefaults.standard.set(saved, forKey: "LastBuiltInSpeechModel") }
        UserDefaults.standard.removeObject(forKey: "LastBuiltInSpeechModel") // never written before upgrade
        settings.selectedSpeechModel = .customGGUF
        settings.selectedCustomSpeechModelID = model.id
        settings.customSpeechModels = []
        XCTAssertEqual(settings.selectedSpeechModel, .whisperSmall)
    }

    // Important #3: models that declare an audio-length limit get chunked runs.
    func testChunkRangesCoverAudioWithoutOverlap() {
        XCTAssertEqual(CustomGGUFProvider.chunkRanges(sampleCount: 10, maxSamples: 0), [0 ..< 10])
        XCTAssertEqual(CustomGGUFProvider.chunkRanges(sampleCount: 10, maxSamples: 20), [0 ..< 10])
        XCTAssertEqual(CustomGGUFProvider.chunkRanges(sampleCount: 10, maxSamples: 4), [0 ..< 4, 4 ..< 8, 8 ..< 10])
        XCTAssertEqual(CustomGGUFProvider.chunkRanges(sampleCount: 0, maxSamples: 4), [0 ..< 0])
    }

    func testInspectionStoresMaxAudioLimit() {
        XCTAssertNil(self.makeModel().maxAudioMilliseconds, "entries saved before the field existed decode as unlimited")
        let decoded = try? JSONDecoder().decode(
            CustomSpeechModel.self,
            from: JSONEncoder().encode(self.makeModel())
        )
        XCTAssertNil(decoded?.maxAudioMilliseconds)
    }

    // A crafted GGUF must not overflow the sample count and crash transcription.
    func testMaxSamplesIgnoresMissingAndOverflowingLimits() {
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: nil), 0)
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: 0), 0)
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: -5), 0)
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: 30_000), 480_000)
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: Int64.max / 16 + 1), 0)
        XCTAssertEqual(CustomGGUFProvider.maxSamples(forMilliseconds: Int64.max), 0)
    }

    func testDownloadSizeMustMatchContentLength() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gguf")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("GGUF".utf8).write(to: url)
        XCTAssertNoThrow(try CustomSpeechModelDownloader.verifySize(of: url, expected: 4))
        XCTAssertNoThrow(try CustomSpeechModelDownloader.verifySize(of: url, expected: -1), "no Content-Length")
        XCTAssertThrowsError(try CustomSpeechModelDownloader.verifySize(of: url, expected: 5)) {
            XCTAssertEqual($0 as? CustomSpeechModelError, .downloadSizeMismatch)
        }
        try Data().write(to: url)
        XCTAssertThrowsError(try CustomSpeechModelDownloader.verifySize(of: url, expected: -1), "empty file")
    }

    func testBackupRestoresTheBackedUpCustomModel() {
        let settings = SettingsStore.shared
        let first = self.makeModel(name: "first")
        let second = self.makeModel(name: "second")
        settings.customSpeechModels = [first, second]
        settings.selectedCustomSpeechModelID = second.id
        settings.selectedSpeechModel = .customGGUF

        settings.restoreSpeechModelSelection(.customGGUF, customModelID: first.id)

        XCTAssertEqual(settings.selectedSpeechModel, .customGGUF)
        XCTAssertEqual(settings.selectedCustomSpeechModelID, first.id)
    }

    func testBackupOfRemovedCustomModelFallsBackToLastBuiltInEngine() {
        let settings = SettingsStore.shared
        let installed = self.makeModel(name: "installed")
        settings.customSpeechModels = [installed]
        settings.selectedSpeechModel = .whisperBase
        settings.selectedCustomSpeechModelID = installed.id
        settings.selectedSpeechModel = .customGGUF

        settings.restoreSpeechModelSelection(.customGGUF, customModelID: UUID())

        XCTAssertEqual(settings.selectedSpeechModel, .whisperBase)
    }

    func testBackupPayloadCarriesCustomModelIDAndDecodesOlderBackups() throws {
        let settings = SettingsStore.shared
        let model = self.makeModel()
        settings.customSpeechModels = [model]
        settings.selectedCustomSpeechModelID = model.id
        settings.selectedSpeechModel = .customGGUF
        let payload = settings.makeBackupPayload()
        XCTAssertEqual(payload.selectedCustomSpeechModelID, model.id)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        json.removeValue(forKey: "selectedCustomSpeechModelID")
        let older = try JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(older.selectedCustomSpeechModelID)
    }
}
