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
            "“Turkish” model file is missing. Re-download it or remove it in Settings → Voice Engine."
        )
        XCTAssertEqual(
            CustomSpeechModelError.fileDamaged(name: "Turkish").errorDescription,
            "“Turkish” model file is damaged. Re-download it or remove it in Settings → Voice Engine."
        )
    }
}
