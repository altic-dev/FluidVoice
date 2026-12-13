import Foundation

nonisolated enum CustomSpeechModelError: LocalizedError, Equatable {
    case notGGUF
    case fileMissing(name: String)
    case fileDamaged(name: String)
    case unsupportedHost
    case invalidReference
    case noGGUFFiles
    case selectionRequired
    case downloadSizeMismatch

    var errorDescription: String? {
        switch self {
        case .notGGUF:
            return "This file is not a GGUF speech model."
        case let .fileMissing(name):
            return "“\(name)” model file is missing. Re-download it or remove it in Models → Speech model."
        case let .fileDamaged(name):
            return "“\(name)” model file is damaged. Re-download it or remove it in Models → Speech model."
        case .unsupportedHost:
            return "Only Hugging Face (https://huggingface.co) links are supported."
        case .invalidReference:
            return "Enter a Hugging Face repository (owner/name) or a link to a .gguf file."
        case .noGGUFFiles:
            return "This Hugging Face repository has no .gguf files."
        case .selectionRequired:
            return "Choose one of the repository's .gguf files."
        case .downloadSizeMismatch:
            return "The download was incomplete. Please try again."
        }
    }
}

nonisolated enum CustomSpeechModelFileStatus: Equatable {
    case present, missing, damaged
}

/// Owns custom model files and their entries in `SettingsStore.customSpeechModels`.
@MainActor
final class CustomSpeechModelLibrary {
    /// Application Support, not Caches: macOS may purge Caches and silently remove a model.
    nonisolated static let defaultDirectory: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FluidVoice/CustomSpeechModels", isDirectory: true)

    private let directory: URL
    private let settings: SettingsStore
    private let inspect: (URL) throws -> CustomSpeechModelInspection

    init(
        directory: URL = CustomSpeechModelLibrary.defaultDirectory,
        settings: SettingsStore? = nil,
        inspect: @escaping (URL) throws -> CustomSpeechModelInspection = CustomSpeechModelInspector.inspect
    ) {
        self.directory = directory
        self.settings = settings ?? .shared
        self.inspect = inspect
    }

    nonisolated static func fileURL(for model: CustomSpeechModel, in directory: URL = defaultDirectory) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    nonisolated static func fileStatus(
        for model: CustomSpeechModel,
        in directory: URL = defaultDirectory
    ) -> CustomSpeechModelFileStatus {
        self.fileStatus(of: model, at: self.fileURL(for: model, in: directory))
    }

    nonisolated static func fileStatus(of model: CustomSpeechModel, at url: URL) -> CustomSpeechModelFileStatus {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else {
            return .missing
        }
        return size.int64Value == model.byteCount ? .present : .damaged
    }

    func importFile(
        at url: URL,
        displayName: String? = nil,
        sourceURL: URL? = nil,
        license: String? = nil,
        moveInsteadOfCopy: Bool = false
    ) async throws -> CustomSpeechModel {
        let id = UUID()
        let fileName = "\(id.uuidString).gguf"
        let (inspection, byteCount) = try await self.install(url, as: fileName, move: moveInsteadOfCopy)
        // `install` runs detached and ignores cancellation; a cancelled add must not save a model.
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: self.directory.appendingPathComponent(fileName))
            throw CancellationError()
        }
        let model = CustomSpeechModel(
            id: id,
            displayName: displayName ?? url.deletingPathExtension().lastPathComponent,
            fileName: fileName,
            sourceURL: sourceURL,
            license: license,
            architecture: inspection.architecture,
            languageCodes: inspection.languageCodes,
            supportsLanguageDetection: inspection.supportsLanguageDetection,
            timestampGranularity: inspection.timestampGranularity,
            byteCount: byteCount,
            maxAudioMilliseconds: inspection.maxAudioMilliseconds > 0 ? inspection.maxAudioMilliseconds : nil
        )
        self.settings.customSpeechModels.append(model)
        return model
    }

    /// Puts a file back under an existing entry, keeping its ID, name and selection.
    func restoreFile(for id: UUID, from url: URL, moveInsteadOfCopy: Bool = false) async throws -> CustomSpeechModel {
        guard let existing = self.settings.customSpeechModels.first(where: { $0.id == id }) else {
            throw CustomSpeechModelError.selectionRequired
        }
        let (inspection, byteCount) = try await self.install(url, as: existing.fileName, move: moveInsteadOfCopy)
        let restored = CustomSpeechModel(
            id: existing.id,
            displayName: existing.displayName,
            fileName: existing.fileName,
            sourceURL: existing.sourceURL,
            license: existing.license,
            architecture: inspection.architecture,
            languageCodes: inspection.languageCodes,
            supportsLanguageDetection: inspection.supportsLanguageDetection,
            timestampGranularity: inspection.timestampGranularity,
            byteCount: byteCount,
            maxAudioMilliseconds: inspection.maxAudioMilliseconds > 0 ? inspection.maxAudioMilliseconds : nil
        )
        var models = self.settings.customSpeechModels
        if let index = models.firstIndex(where: { $0.id == id }) {
            models[index] = restored
            self.settings.customSpeechModels = models
        }
        return restored
    }

    func remove(_ id: UUID) throws {
        guard let model = self.settings.customSpeechModels.first(where: { $0.id == id }) else { return }
        let url = Self.fileURL(for: model, in: self.directory)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        self.settings.customSpeechModels.removeAll { $0.id == id }
        if self.settings.selectedCustomSpeechModelID == id {
            self.settings.selectedCustomSpeechModelID = nil
        }
    }

    /// Validates, places and inspects a file; nothing is left behind when any step fails.
    private func install(
        _ source: URL,
        as fileName: String,
        move: Bool
    ) async throws -> (CustomSpeechModelInspection, Int64) {
        let directory = self.directory
        let inspect = self.inspect
        return try await Task.detached(priority: .userInitiated) {
            guard Self.hasGGUFMagic(source) else { throw CustomSpeechModelError.notGGUF }
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(fileName)
            // Stage next to the destination so a failed inspection never replaces a good file.
            let staged = directory.appendingPathComponent(".\(UUID().uuidString).partial")
            if move {
                try manager.moveItem(at: source, to: staged)
            } else {
                try manager.copyItem(at: source, to: staged)
            }
            do {
                let inspection = try inspect(staged)
                let size = try ((manager.attributesOfItem(atPath: staged.path))[.size] as? NSNumber)?.int64Value ?? 0
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try manager.moveItem(at: staged, to: destination)
                }
                return (inspection, size)
            } catch {
                try? manager.removeItem(at: staged)
                throw error
            }
        }.value
    }

    private nonisolated static func hasGGUFMagic(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("GGUF".utf8)
    }
}
