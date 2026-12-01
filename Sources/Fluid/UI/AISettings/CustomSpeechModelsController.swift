import Combine
import Foundation

/// Drives the Custom models section of Settings → Voice Engine.
@MainActor
final class CustomSpeechModelsController: ObservableObject {
    enum Operation: Equatable {
        case idle
        case importing
        case downloading(Double)
        case choosingFile(repo: String, revision: String, files: [HuggingFaceGGUFFile], license: String?)
        case failed(String)
    }

    @Published private(set) var operation: Operation = .idle

    private let settings: SettingsStore
    private let library: CustomSpeechModelLibrary
    private let downloader: any CustomSpeechModelDownloading
    private let directory: URL
    /// Resets the transcription provider; `true` also loads the selected engine like built-in
    /// activation, `false` only resets (used when the fallback engine is not installed).
    private let activateSelectedEngine: @MainActor (_ load: Bool) -> Void
    private var task: Task<Void, Never>?
    /// Mirrors the built-in engine guard (dictation, downloads, preparation) so a custom model
    /// is never selected, replaced or deleted while the current engine is in use.
    var isActionBlocked: @MainActor () -> Bool = { false }

    init(
        settings: SettingsStore? = nil,
        library: CustomSpeechModelLibrary,
        downloader: any CustomSpeechModelDownloading,
        directory: URL = CustomSpeechModelLibrary.defaultDirectory,
        activateSelectedEngine: @escaping @MainActor (_ load: Bool) -> Void
    ) {
        self.settings = settings ?? .shared
        self.library = library
        self.downloader = downloader
        self.directory = directory
        self.activateSelectedEngine = activateSelectedEngine
    }

    var models: [CustomSpeechModel] {
        self.settings.customSpeechModels
    }

    var isBusy: Bool {
        switch self.operation {
        case .importing, .downloading: return true
        case .idle, .choosingFile, .failed: return false
        }
    }

    func isActive(_ model: CustomSpeechModel) -> Bool {
        self.settings.selectedVoiceEngineID == SettingsStore.customVoiceEngineID(model.id)
    }

    func fileStatus(_ model: CustomSpeechModel) -> CustomSpeechModelFileStatus {
        CustomSpeechModelLibrary.fileStatus(for: model, in: self.directory)
    }

    func addLocalFile(_ url: URL) async {
        await self.perform(.importing) {
            _ = try await self.library.importFile(at: url)
        }
    }

    func resolveHuggingFaceInput(_ input: String) async {
        guard let reference = HuggingFaceGGUFReference.parse(input) else {
            self.operation = .failed(CustomSpeechModelError.invalidReference.errorDescription ?? "")
            return
        }
        switch reference {
        case let .file(repo, revision, path):
            await self.download(repo: repo, revision: revision, path: path, license: nil)
        case let .repository(repo, revision):
            self.operation = .importing
            do {
                let listing = try await self.downloader.listGGUFFiles(repo: repo, revision: revision)
                // Cancel during listing returns to idle; a late listing must not reopen the flow.
                guard self.operation == .importing else { return }
                switch listing.files.count {
                case 0:
                    self.operation = .failed(CustomSpeechModelError.noGGUFFiles.errorDescription ?? "")
                case 1:
                    await self.download(repo: repo, revision: revision, path: listing.files[0].path, license: listing.license)
                default:
                    self.operation = .choosingFile(repo: repo, revision: revision, files: listing.files, license: listing.license)
                }
            } catch {
                guard self.operation == .importing else { return }
                self.operation = .failed(error.localizedDescription)
            }
        }
    }

    /// Picks one file after `resolveHuggingFaceInput` asked the user to choose.
    func download(path: String) async {
        guard case let .choosingFile(repo, revision, _, license) = self.operation else { return }
        await self.download(repo: repo, revision: revision, path: path, license: license)
    }

    func use(_ id: UUID) {
        guard !self.isActionBlocked(), let model = self.models.first(where: { $0.id == id }), self.fileStatus(model) == .present else { return }
        self.settings.selectedSpeechModel = .customGGUF
        self.settings.selectedCustomSpeechModelID = id
        self.activateSelectedEngine(true)
    }

    func remove(_ id: UUID) {
        guard !self.isActionBlocked() else { return }
        let wasActive = self.models.first(where: { $0.id == id }).map(self.isActive) ?? false
        do {
            try self.library.remove(id)
            // The loaded provider still holds the removed model. The selection falls back to the
            // previous built-in engine; load it only if installed so removal never starts a download.
            if wasActive { self.activateSelectedEngine(self.settings.selectedSpeechModel.isInstalled) }
        } catch {
            self.operation = .failed(error.localizedDescription)
        }
    }

    func redownload(_ id: UUID) async {
        guard !self.isActionBlocked() else { return }
        guard let model = self.models.first(where: { $0.id == id }),
              let source = model.sourceURL,
              case let .file(repo, revision, path)? = HuggingFaceGGUFReference.parse(source.absoluteString)
        else {
            self.operation = .failed(CustomSpeechModelError.invalidReference.errorDescription ?? "")
            return
        }
        await self.perform(.downloading(0)) {
            let (temporaryURL, _) = try await self.downloader.fetchFile(repo: repo, revision: revision, path: path) { fraction in
                Task { @MainActor in self.updateDownload(fraction) }
            }
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            _ = try await self.library.restoreFile(for: id, from: temporaryURL, moveInsteadOfCopy: true)
            self.reloadIfActive(id)
        }
    }

    func restoreFromFile(_ id: UUID, url: URL) async {
        guard !self.isActionBlocked() else { return }
        await self.perform(.importing) {
            _ = try await self.library.restoreFile(for: id, from: url)
            self.reloadIfActive(id)
        }
    }

    /// A running task keeps ownership until it unwinds, so the section stays busy and no newer
    /// operation can start that its late progress or error could overwrite.
    func cancel() {
        if let task = self.task {
            task.cancel()
        } else {
            self.operation = .idle
        }
    }

    func dismissError() {
        if case .failed = self.operation { self.operation = .idle }
    }

    private func download(repo: String, revision: String, path: String, license: String?) async {
        await self.perform(.downloading(0)) {
            _ = try await self.downloader.download(repo: repo, revision: revision, path: path, license: license) { fraction in
                Task { @MainActor in self.updateDownload(fraction) }
            }
        }
    }

    private func reloadIfActive(_ id: UUID) {
        if self.settings.selectedVoiceEngineID == SettingsStore.customVoiceEngineID(id) {
            self.activateSelectedEngine(true)
        }
    }

    private func updateDownload(_ fraction: Double) {
        guard case .downloading = self.operation else { return }
        self.operation = .downloading(fraction)
    }

    private func perform(_ state: Operation, _ work: @escaping @MainActor () async throws -> Void) async {
        self.operation = state
        let task = Task { @MainActor in
            do {
                try await work()
                self.operation = .idle
            } catch {
                self.operation = Task.isCancelled || error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
        self.task = task
        await task.value
        if self.task == task { self.task = nil }
    }
}
