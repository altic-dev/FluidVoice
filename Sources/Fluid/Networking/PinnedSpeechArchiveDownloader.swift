import Darwin
import Foundation

nonisolated protocol PinnedSpeechArchive: Sendable {
    var folderName: String { get }
    var expectedDownloadBytes: Int64 { get }
    var archiveURL: URL? { get }
    var archiveSHA256: String? { get }
    var manifestSHA256: String? { get }
    func cacheDirectory(in modelsDirectory: URL) -> URL
    func artifactsAreComplete(at directory: URL) -> Bool
    func writeInstallationRevision(at directory: URL) throws
}

nonisolated enum PinnedSpeechArchiveDownloader {
    typealias Transport = @Sendable (URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> (URL, URLResponse)

    enum DownloadError: LocalizedError {
        case invalidDescriptor
        case invalidResponse
        case checksumMismatch
        case incompleteModel
        case targetExists
        case insufficientSpace(required: Int64, available: Int64)
        case capacityUnavailable

        var errorDescription: String? {
            switch self {
            case .invalidDescriptor:
                return "This voice model has no valid pinned download."
            case .invalidResponse:
                return "The model server did not return the expected archive. Please try again."
            case .checksumMismatch:
                return "The downloaded voice model failed verification. Please try again."
            case .incompleteModel:
                return "The voice model archive is incomplete."
            case .targetExists:
                return "A different or incomplete voice model is already cached. Delete this model in Speech & AI, then download it again."
            case .insufficientSpace:
                return "There is not enough free disk space to safely install this voice model. Free some space and try again."
            case .capacityUnavailable:
                return "Available disk space could not be checked. Please try again."
            }
        }
    }

    static func ensurePresent(
        descriptor: any PinnedSpeechArchive,
        in modelsDirectory: URL,
        progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void = { _ in },
        transport: Transport? = nil
    ) async throws -> URL {
        let task = Task.detached(priority: .utility) {
            try await self.install(
                descriptor: descriptor,
                modelsDirectory: modelsDirectory,
                progressHandler: progressHandler,
                transport: transport
            )
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func install(
        descriptor: any PinnedSpeechArchive,
        modelsDirectory: URL,
        progressHandler: @escaping @Sendable (ModelPreparationProgress) -> Void,
        transport: Transport?
    ) async throws -> URL {
        try Task.checkCancellation()
        guard self.isComponent(descriptor.folderName), modelsDirectory.isFileURL else {
            throw DownloadError.invalidDescriptor
        }
        let target = descriptor.cacheDirectory(in: modelsDirectory)
        if descriptor.artifactsAreComplete(at: target) {
            progressHandler(.loading)
            return target
        }
        guard let archiveURL = descriptor.archiveURL,
              archiveURL.scheme == "https",
              archiveURL.host == SpeechModelFeed.host,
              archiveURL.port == nil, archiveURL.user == nil, archiveURL.password == nil,
              let checksum = descriptor.archiveSHA256,
              checksum.count == 64,
              checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              descriptor.expectedDownloadBytes > 0,
              descriptor.expectedDownloadBytes <= CohereV2SpeechModelCatalog.maximumArchiveBytes
        else {
            throw DownloadError.invalidDescriptor
        }

        let manager = FileManager.default
        try manager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        if (try? manager.attributesOfItem(atPath: target.path)) != nil {
            throw DownloadError.targetExists
        }

        let required = descriptor.expectedDownloadBytes * 2 + (32 * 1024 * 1024)
        let available = try self.availableCapacity(at: modelsDirectory)
        guard available >= required else {
            throw DownloadError.insufficientSpace(required: required, available: available)
        }

        let stage = modelsDirectory.appendingPathComponent(".\(descriptor.folderName)-\(UUID().uuidString).staging", isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }

        progressHandler(.preparingDownload)
        let (downloaded, response): (URL, URLResponse)
        if let transport {
            (downloaded, response) = try await transport(archiveURL) { bytes, _ in
                let bounded = max(0, min(bytes, descriptor.expectedDownloadBytes))
                progressHandler(.downloading(Double(bounded) / Double(descriptor.expectedDownloadBytes)))
            }
        } else {
            let archiveSpec = CompactSpeechModelArchiveTransport.ArchiveSpec(
                url: archiveURL,
                folderName: descriptor.folderName,
                sha256: checksum,
                expectedBytes: descriptor.expectedDownloadBytes,
                maximumBytes: CohereV2SpeechModelCatalog.maximumArchiveBytes
            )
            (downloaded, response) = try await CompactSpeechModelArchiveTransport.downloadArchive(
                archiveSpec,
                in: modelsDirectory,
                progress: { bytes, _ in
                    let bounded = max(0, min(bytes, descriptor.expectedDownloadBytes))
                    progressHandler(.downloading(Double(bounded) / Double(descriptor.expectedDownloadBytes)))
                }
            )
        }
        try Task.checkCancellation()

        let archive = stage.appendingPathComponent("archive.tar")
        try manager.moveItem(at: downloaded, to: archive)
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              http.url?.scheme == "https",
              let attrs = try? manager.attributesOfItem(atPath: archive.path),
              (attrs[.size] as? NSNumber)?.int64Value == descriptor.expectedDownloadBytes
        else {
            throw DownloadError.invalidResponse
        }
        guard try ParakeetArchiveInstaller.sha256(of: archive) == checksum else {
            throw DownloadError.checksumMismatch
        }

        progressHandler(.optimizing)
        let extraction = stage.appendingPathComponent("extracted", isDirectory: true)
        let extracted = try ParakeetArchiveInstaller.unpack(
            archive: archive,
            folderName: descriptor.folderName,
            staging: extraction,
            manifestSHA256: descriptor.manifestSHA256,
            maximumBytes: CohereV2SpeechModelCatalog.maximumArchiveBytes
        )
        guard descriptor.artifactsAreComplete(at: extracted) else {
            throw DownloadError.incompleteModel
        }
        try descriptor.writeInstallationRevision(at: extracted)
        try Task.checkCancellation()

        let result = extracted.withUnsafeFileSystemRepresentation { source in
            target.withUnsafeFileSystemRepresentation { destination in
                renameatx_np(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        progressHandler(.loading)
        return target
    }

    private static func availableCapacity(at directory: URL) throws -> Int64 {
        if let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           capacity >= 0
        {
            return capacity
        }
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let bytes = attributes[.systemFreeSize] as? NSNumber, bytes.int64Value >= 0 else {
            throw DownloadError.capacityUnavailable
        }
        return bytes.int64Value
    }

    private static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}
