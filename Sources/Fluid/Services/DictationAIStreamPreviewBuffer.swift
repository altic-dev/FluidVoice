import Foundation

final nonisolated class DictationAIStreamPreviewBuffer: @unchecked Sendable {
    typealias Publisher = @MainActor @Sendable (String) -> Void

    private let lock = NSLock()
    private let minimumUpdateInterval: TimeInterval
    private let publisher: Publisher
    private var bufferedText = ""
    private var lastPublishedText = ""
    private var nextEligibleUIUpdate: TimeInterval
    private var isUIUpdateScheduled = false

    init(
        minimumUpdateInterval: TimeInterval = 0.033,
        initialUpdateDelay: TimeInterval = 0.5,
        publisher: @escaping Publisher
    ) {
        self.minimumUpdateInterval = minimumUpdateInterval
        self.nextEligibleUIUpdate = ProcessInfo.processInfo.systemUptime + initialUpdateDelay
        self.publisher = publisher
    }

    var hasPublished: Bool {
        self.lock.withLock { !self.lastPublishedText.isEmpty }
    }

    func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        let shouldSchedule = self.lock.withLock {
            self.bufferedText += chunk
            guard !self.isUIUpdateScheduled,
                  ProcessInfo.processInfo.systemUptime >= self.nextEligibleUIUpdate
            else {
                return false
            }
            self.isUIUpdateScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        Task { @MainActor [weak self] in
            self?.publishScheduledUpdate()
        }
    }

    @MainActor
    func flush() {
        guard let text = self.takeTextForPublishing(requiresScheduledUpdate: false) else { return }
        self.publisher(text)
    }

    /// Flushes remaining buffered text only when streaming has already published at least
    /// one visible update; fast local runs that finished before `initialUpdateDelay` skip
    /// the extra SwiftUI layout pass and 1-frame flash right before overlay dismissal.
    @MainActor
    func flushIfStreamed() {
        let shouldFlush = self.lock.withLock {
            if self.lastPublishedText.isEmpty {
                self.isUIUpdateScheduled = false
                return false
            }
            return true
        }
        guard shouldFlush else { return }
        self.flush()
    }

    @MainActor
    private func publishScheduledUpdate() {
        guard let text = self.takeTextForPublishing(requiresScheduledUpdate: true) else { return }
        self.publisher(text)
    }

    private func takeTextForPublishing(requiresScheduledUpdate: Bool) -> String? {
        self.lock.withLock {
            if requiresScheduledUpdate, !self.isUIUpdateScheduled {
                return nil
            }
            self.isUIUpdateScheduled = false
            self.nextEligibleUIUpdate = ProcessInfo.processInfo.systemUptime + self.minimumUpdateInterval
            guard self.bufferedText != self.lastPublishedText else { return nil }
            self.lastPublishedText = self.bufferedText
            return self.bufferedText
        }
    }
}
