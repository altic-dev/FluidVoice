import Carbon.HIToolbox
import Foundation

/// Remembers whether Secure Input was on at any point from the start of a recording until its text is sent.
/// Secure Input hides key presses from the event tap and macOS posts no notification for it, so it is sampled.
final nonisolated class SecureInputMonitor: @unchecked Sendable {
    static let shared = SecureInputMonitor()

    struct History {
        /// A longer pause between samples could hide a short Secure Input period.
        static let maximumSampleGap: TimeInterval = 0.25

        /// Start of the current unbroken period without Secure Input, or nil while it is on.
        private(set) var clearSince: TimeInterval?
        private var lastSampleAt: TimeInterval?

        mutating func record(isEnabled: Bool, at now: TimeInterval) {
            let isContinuous = self.lastSampleAt.map { now - $0 <= Self.maximumSampleGap } ?? false
            if isEnabled {
                self.clearSince = nil
            } else if self.clearSince == nil || !isContinuous {
                self.clearSince = now
            }
            self.lastSampleAt = now
        }
    }

    private static let sampleInterval: TimeInterval = 0.05
    /// Covers transcription and AI cleanup after a recording stops. Later sends are skipped.
    private static let idleLifetime: TimeInterval = 120

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.fluidvoice.secure-input-monitor", qos: .userInitiated)
    private var history = History()
    private var timer: DispatchSourceTimer?
    private var stopsAt: TimeInterval = 0

    private var startedAt: TimeInterval?

    /// Start a new observation interval. Never carry the last recording's observations into a new send.
    func start(enabled: Bool, isRecording: Bool) -> TimeInterval {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.cancelTimer()
        guard enabled else { return ProcessInfo.processInfo.systemUptime }
        self.setStopTime(isRecording: isRecording)
        self.history = History()
        self.sample()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + Self.sampleInterval, repeating: Self.sampleInterval, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
        let capturedAt = ProcessInfo.processInfo.systemUptime
        self.startedAt = capturedAt
        return capturedAt
    }

    func stop(startedAt: TimeInterval) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.startedAt == startedAt else { return }
        self.cancelTimer()
    }

    private func cancelTimer() {
        self.timer?.cancel()
        self.timer = nil
        self.startedAt = nil
    }

    func setRecording(_ isRecording: Bool) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.setStopTime(isRecording: isRecording)
    }

    /// Start of the unbroken period without Secure Input up to now, or nil when that is not known.
    func clearSince() -> TimeInterval? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.timer != nil else { return nil }
        self.sample()
        return self.history.clearSince
    }

    private func setStopTime(isRecording: Bool) {
        self.stopsAt = isRecording ? .infinity : ProcessInfo.processInfo.systemUptime + Self.idleLifetime
    }

    private func sample() {
        self.history.record(isEnabled: IsSecureEventInputEnabled(), at: ProcessInfo.processInfo.systemUptime)
    }

    private func tick() {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard ProcessInfo.processInfo.systemUptime < self.stopsAt else {
            self.cancelTimer()
            return
        }
        self.sample()
    }
}
