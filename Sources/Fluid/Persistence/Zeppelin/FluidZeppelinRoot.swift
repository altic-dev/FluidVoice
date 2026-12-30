import Foundation
import ZeppelinEmbed

/// The Zeppelin database at `~/Library/Application Support/FluidVoice/zeppelin/`.
///
/// Each namespace is one directory under the root, created on demand and independent
/// of the others. Every namespace here is a derived copy of a store the app already
/// keeps, so the library's default `derived` durability applies and one that cannot
/// be read is reset and rebuilt from its source.
actor FluidZeppelinRoot {
    static let shared = FluidZeppelinRoot()

    /// Errors that mean the bytes on disk cannot be interpreted. `.io` is absent: a
    /// full disk or a lost volume is not a reason to throw the index away.
    private static let unreadable: Set<ZeppelinError> = [.corrupt, .epochMismatch, .schemaMismatch]

    private let root: URL
    private var namespaces: [String: Task<ZeppelinStore, Error>] = [:]
    private var stopped = false

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidVoice/zeppelin", isDirectory: true)
    }

    /// Opens a namespace, or returns the handle already open for it.
    ///
    /// A second open of the same directory fails on its writer lock, so the open is
    /// cached as a task: concurrent first callers share one open instead of racing.
    func namespace(_ name: String, spec: NamespaceSpec) async throws -> ZeppelinStore {
        guard !self.stopped else { throw CancellationError() }
        if let open = self.namespaces[name] {
            return try await open.value
        }
        let open = Task { try await self.open(name, spec: spec) }
        self.namespaces[name] = open
        do {
            return try await open.value
        } catch {
            self.namespaces[name] = nil
            throw error
        }
    }

    private func open(_ name: String, spec: NamespaceSpec) async throws -> ZeppelinStore {
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        do {
            return try await ZeppelinStore.openNamespace(root: self.root, name: name, spec: spec, options: OpenOptions())
        } catch let error as ZeppelinError where Self.unreadable.contains(error) {
            await DebugLogger.shared.error(
                "Zeppelin namespace \(name) could not be read (\(error)); resetting it",
                source: "FluidZeppelinRoot"
            )
            try FileManager.default.removeItem(at: self.root.appendingPathComponent(name, isDirectory: true))
            return try await ZeppelinStore.openNamespace(root: self.root, name: name, spec: spec, options: OpenOptions())
        }
    }

    /// Closes cached handles. This is reusable; app termination uses `shutdown`.
    /// SearchIndex seals large active indexes before closure to avoid WAL replay.
    func closeAll() async {
        let pending = self.namespaces
        self.namespaces.removeAll()
        for (name, open) in pending {
            do {
                try await open.value.close()
            } catch {
                await DebugLogger.shared.warning(
                    "Zeppelin namespace \(name) did not close cleanly: \(error)",
                    source: "FluidZeppelinRoot"
                )
            }
        }
    }

    /// App termination permanently rejects new opens before draining old ones.
    func shutdown() async {
        self.stopped = true
        await self.closeAll()
    }
}
