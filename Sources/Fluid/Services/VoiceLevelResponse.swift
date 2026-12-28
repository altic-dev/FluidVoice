import Foundation

/// Turns a raw microphone level into how much the visualizer should move, adapting to the room
/// on its own. The room level follows quiet moments down at once and rises only slowly, so steady
/// noise settles to rest; the loudest recent level sets the range, so a quiet voice still moves.
/// Same rule and constants as the iPhone keyboard (FV-iOS `VoiceLevelResponse`).
nonisolated struct VoiceLevelResponse {
    static let speechAboveRoom = 0.04
    static let narrowestRange = 0.15
    static let roomRisePerSecond = 0.05
    static let loudestFallPerSecond = 0.08
    static let quietLift = 0.5

    private(set) var roomLevel: Double?
    private(set) var loudest: Double = 0

    mutating func shown(_ level: Double, dt: Double) -> Double {
        guard level.isFinite else { return 0 }
        let level = min(max(level, 0), 1)
        let elapsed = dt.isFinite ? min(max(dt, 0), 1) : 0
        let room: Double
        if let previous = self.roomLevel, level >= previous {
            room = previous + (level - previous) * (1 - exp(-Self.roomRisePerSecond * elapsed))
        } else {
            room = level
        }
        self.roomLevel = room
        self.loudest = max(level, self.loudest - Self.loudestFallPerSecond * elapsed)
        let range = max(self.loudest - room, Self.narrowestRange) - Self.speechAboveRoom
        let speech = level - room - Self.speechAboveRoom
        guard speech > 0 else { return 0 }
        return pow(min(speech / range, 1), Self.quietLift)
    }

    mutating func reset() {
        self.roomLevel = nil
        self.loudest = 0
    }
}
