import Foundation

nonisolated struct IndicArchive: PinnedSpeechArchive {
    static let shared = IndicArchive()
    let folderName = "indic-transcribe-flex-coreml"
    let expectedDownloadBytes: Int64 = 628_500_480
    let archiveURL = URL(string: "https://models.fluidvoice.com/indic/transcribe-flex/1.0.0/indic-transcribe-flex-coreml.tar")
    let archiveSHA256: String? = "bc1d4a2b3fb9f2e598f3a82329b1d50168ae0dcab2c1a3b1018555ced477553b"
    /// The tar itself is pinned. Its manifest describes the decoder, not a file index.
    let manifestSHA256: String? = nil

    func cacheDirectory(in modelsDirectory: URL) -> URL {
        modelsDirectory.appendingPathComponent(self.folderName, isDirectory: true)
    }

    func artifactsAreComplete(at directory: URL) -> Bool {
        let manifest = directory.appendingPathComponent("manifest.json")
        guard (try? ParakeetArchiveInstaller.sha256(of: manifest)) == "0327a7bcb98246f8a61645ed7133c35fec2627d80a32174c438de3010ecd1d8c",
              ["LICENSE.md", "NOTICE.md"].allSatisfy({ FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) })
        else { return false }
        return IndicTranscriber.validationIssue(in: directory) == nil
    }

    func writeInstallationRevision(at directory: URL) throws {
        try self.archiveSHA256?.write(to: directory.appendingPathComponent(".fluidvoice-archive-sha256"), atomically: true, encoding: .utf8)
    }

    func isInstalled(in root: URL?) -> Bool {
        guard let root else { return false }
        return self.artifactsAreComplete(at: self.cacheDirectory(in: root))
    }
}

private actor IndicSession {
    private var model: IndicTranscriber?

    func load(_ directory: URL) throws {
        guard self.model == nil else { return }
        let loaded = try IndicTranscriber(directory: directory) { _ in }
        try Task.checkCancellation()
        self.model = loaded
    }

    func recognize(_ samples: [Float], language: String, script: String) throws -> String {
        guard let model else { throw CocoaError(.fileReadNoSuchFile) }
        try Task.checkCancellation()
        return try model.transcribe(samples: samples, language: language, script: script).text
    }

    func remove(_ directory: URL) throws {
        self.model = nil
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

final class IndicProvider: TranscriptionProvider {
    let name = "Indic"
    var isAvailable: Bool {
        CPUArchitecture.isAppleSilicon
    }

    private(set) var isReady = false
    var shouldClearCacheAfterCancellation: Bool {
        false
    }

    private let session = IndicSession()
    private let archive = IndicArchive.shared
    private let root: URL?
    private let settings: SettingsStore

    init(modelsDirectory: URL? = CohereV2SpeechModelCatalog.defaultModelsDirectory(), settings: SettingsStore = .shared) {
        self.root = modelsDirectory
        self.settings = settings
    }

    func modelsExistOnDisk() -> Bool {
        self.archive.isInstalled(in: self.root)
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)?) async throws {
        guard !self.isReady else { return }
        guard let root else { throw CocoaError(.fileNoSuchFile) }
        let relay = ModelPreparationProgressRelay(progressHandler)
        let directory = try await PinnedSpeechArchiveDownloader.ensurePresent(
            descriptor: self.archive, in: root, progressHandler: { relay.report($0) }
        )
        try Task.checkCancellation()
        relay.report(.loading)
        try await self.session.load(directory)
        try Task.checkCancellation()
        self.isReady = true
    }

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        let text = try await session.recognize(samples, language: self.settings.selectedIndicLanguage.rawValue, script: self.settings.selectedIndicScript.rawValue)
        return ASRTranscriptionResult(text: text)
    }

    func clearCache() async throws {
        self.isReady = false
        if let root { try await self.session.remove(self.archive.cacheDirectory(in: root)) }
    }
}
