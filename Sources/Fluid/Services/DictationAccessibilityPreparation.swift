import AppKit
import ApplicationServices

/// Requests Electron's documented accessibility support before a dictation
/// captures its destination. Never changes focus, reads text or sends input.
@MainActor
final class DictationAccessibilityPreparation {
    static let shared = DictationAccessibilityPreparation()
    private let worker = DictationAccessibilityPreparationWorker()
    private var observer: NSObjectProtocol?
    private var pending: Task<Void, Never>?

    nonisolated deinit {}

    func start() {
        guard self.observer == nil else { return }
        self.prepare(NSWorkspace.shared.frontmostApplication)
        self.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.prepare(app) }
        }
    }

    private func prepare(_ app: NSRunningApplication?) {
        self.pending?.cancel()
        guard let app, app.processIdentifier != getpid(), let bundleURL = app.bundleURL else { return }
        let reportedPID = app.processIdentifier
        let launchedAt = app.launchDate
        let executablePath = app.executableURL?.path
        self.pending = Task(priority: .utility) {
            guard let pid = await self.worker.processID(reported: reportedPID, executablePath: executablePath) else { return }
            let request = DictationAccessibilityPreparationWorker.Request(
                pid: pid, launchedAt: launchedAt, bundleURL: bundleURL
            )
            let result = await self.worker.prepare(request)
            guard !Task.isCancelled, result == .enabled else { return }
            DebugLogger.shared.info("FOCUS_ACCESSIBILITY enabled pid=\(request.pid)", source: "DictationAccessibilityPreparation")
        }
    }
}

actor DictationAccessibilityPreparationWorker {
    nonisolated struct Request: Hashable {
        let pid: pid_t
        let launchedAt: Date?
        let bundleURL: URL
    }

    nonisolated enum Outcome: Equatable {
        case enabled, unsupported, untrusted, stale, cancelled
        case failed(Int32)
    }

    private let isTrusted: @Sendable () -> Bool
    private let supportsPreparation: @Sendable (Request) -> Bool
    private let enable: @Sendable (Request) -> Outcome
    private let capacity: Int
    private var prepared: [Request: Outcome] = [:]
    private var order: [Request] = []

    init(
        capacity: Int = 64,
        isTrusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        supportsPreparation: @escaping @Sendable (Request) -> Bool = { request in
            DictationAccessibilityPreparationWorker.isElectronApp(bundleURL: request.bundleURL)
        },
        enable: @escaping @Sendable (Request) -> Outcome = { request in
            guard let app = NSRunningApplication(processIdentifier: request.pid),
                  !app.isTerminated, app.bundleURL == request.bundleURL, app.launchDate == request.launchedAt
            else { return .stale }
            let element = AXUIElementCreateApplication(request.pid)
            AXUIElementSetMessagingTimeout(element, 0.15)
            let result = AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            return result == .success ? .enabled : .failed(result.rawValue)
        }
    ) {
        self.capacity = max(1, capacity)
        self.isTrusted = isTrusted
        self.supportsPreparation = supportsPreparation
        self.enable = enable
    }

    nonisolated static func isElectronApp(bundleURL: URL) -> Bool {
        FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
    }

    /// macOS can report -1 for a running app, seen with Discord. Its real process is then
    /// the only one running the app's executable; anything ambiguous returns nil.
    func processID(reported: pid_t, executablePath: String?) -> pid_t? {
        if reported > 0 { return reported }
        guard let executablePath else { return nil }
        return Self.processID(executablePath: executablePath, in: Self.runningProcessPaths())
    }

    nonisolated static func processID(executablePath: String, in processes: [(pid: pid_t, path: String)]) -> pid_t? {
        let matches = processes.filter { $0.path == executablePath }
        return matches.count == 1 ? matches.first?.pid : nil
    }

    private nonisolated static func runningProcessPaths() -> [(pid: pid_t, path: String)] {
        // Spare room covers processes that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(count)).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            return (pid, String(cString: buffer))
        }
    }

    func prepare(_ request: Request) -> Outcome {
        guard !Task.isCancelled else { return .cancelled }
        guard request.pid > 0, request.pid != getpid() else { return .stale }
        // A missing permission is not cached: granting it must permit a later attempt.
        guard self.isTrusted() else { return .untrusted }
        if let previous = self.prepared[request] { return previous }
        let result = self.supportsPreparation(request) ? self.enable(request) : .unsupported
        // Failed requests may succeed on the next activation; never poll or retry
        // during a recording. Successful/unsupported processes are bounded in memory.
        if result == .enabled || result == .unsupported {
            if self.order.count == self.capacity { self.prepared.removeValue(forKey: self.order.removeFirst()) }
            self.order.append(request)
            self.prepared[request] = result
        }
        return result
    }
}
