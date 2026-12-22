import Foundation

/// One clock drives the segment, text, and artwork. Completion holds the last frame.
/// Only an explicit navigation action selects another scene.
nonisolated struct ReviewPlayback {
    static let duration: TimeInterval = 6
    private let length: TimeInterval
    private var elapsed: TimeInterval = 0
    private var started: TimeInterval?

    init(length: TimeInterval = Self.duration) {
        self.length = length
    }

    var running: Bool {
        self.started != nil
    }

    var finished: Bool {
        self.elapsed >= self.length
    }

    func time(at now: TimeInterval) -> TimeInterval {
        min(self.length, self.elapsed + max(0, now - (self.started ?? now)))
    }

    mutating func play(at now: TimeInterval) {
        guard !self.running, !self.finished else { return }
        self.started = now
    }

    mutating func pause(at now: TimeInterval) {
        self.elapsed = self.time(at: now)
        self.started = nil
    }
}

/// Sample springs from the playback clock so a pause freezes even staggered animations.
nonisolated struct ReviewMotion {
    let time: TimeInterval

    func spring(_ delay: TimeInterval = 0, damping: Double = 0.76) -> Double {
        let t = max(0, time - delay)
        guard t < 1.6 else { return 1 }
        let w = 10.0
        if damping >= 1 { return 1 - (1 + w * t) * exp(-w * t) }
        let decay = damping * w
        let frequency = w * sqrt(1 - damping * damping)
        return 1 - exp(-decay * t) * (cos(frequency * t) + decay / frequency * sin(frequency * t))
    }

    func ramp(_ start: TimeInterval, _ end: TimeInterval) -> Double {
        let t = min(1, max(0, (self.time - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
}
