import Foundation

/// One change to the live transcript. The HTTP stream and `fluidvoice meet live` send the same JSON.
nonisolated enum MeetingLiveEvent: Equatable, Encodable {
    case started(sessionID: UUID)
    case status(MeetingLiveAvailability)
    /// Replaces any earlier partial with the same `id`.
    case partial(MeetingLiveSpeaker, MeetingLivePartial)
    /// The partial with this `id` was dropped, for example as an echo, and will not become an utterance.
    case discarded(id: UUID)
    /// Final text. Reuses the `id` of the partial it replaces.
    case utterance(MeetingLiveUtterance)
    case ended(sessionID: UUID)

    var name: String {
        switch self {
        case .started: "started"
        case .status: "status"
        case .partial: "partial"
        case .discarded: "discarded"
        case .utterance: "utterance"
        case .ended: "ended"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, sessionID, state, reason, id, speaker, text, start, end
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.name, forKey: .type)
        switch self {
        case let .started(sessionID), let .ended(sessionID):
            try container.encode(sessionID, forKey: .sessionID)
        case let .status(availability):
            let wire = MeetingLiveResponse.availability(availability)
            try container.encode(wire.state, forKey: .state)
            try container.encode(wire.reason, forKey: .reason)
        case let .partial(speaker, partial):
            try container.encode(partial.id, forKey: .id)
            try container.encode(MeetingLiveResponse.speaker(speaker), forKey: .speaker)
            try container.encode(partial.text, forKey: .text)
            try container.encode(partial.start, forKey: .start)
        case let .discarded(id):
            try container.encode(id, forKey: .id)
        case let .utterance(utterance):
            try container.encode(utterance.id, forKey: .id)
            try container.encode(MeetingLiveResponse.speaker(utterance.speaker), forKey: .speaker)
            try container.encode(utterance.text, forKey: .text)
            try container.encode(utterance.start, forKey: .start)
            try container.encode(utterance.end, forKey: .end)
        }
    }
}

/// Turns successive readings of one meeting into the events between them.
nonisolated struct MeetingLiveEventCursor {
    private var sessionID: UUID?
    private var snapshot: MeetingLiveTranscriptSnapshot?
    private var sentUtterances: [UUID: MeetingLiveUtterance] = [:]
    private(set) var hasEnded = false

    mutating func advance(to reading: MeetingLiveTranscriptReading) -> [MeetingLiveEvent] {
        guard !self.hasEnded else { return [] }
        if let sessionID = self.sessionID, reading.sessionID != sessionID {
            self.hasEnded = true
            return [.ended(sessionID: sessionID)]
        }
        guard let sessionID = reading.sessionID else { return [] }

        let next = reading.snapshot
        let previous = self.snapshot
        if let previous, previous.revision == next.revision { return [] }

        var events: [MeetingLiveEvent] = []
        if self.sessionID == nil { events.append(.started(sessionID: sessionID)) }
        if previous?.availability != next.availability { events.append(.status(next.availability)) }

        // Compared by id, not position: a late utterance can be inserted before ones already sent.
        for utterance in next.utterances where self.sentUtterances[utterance.id] != utterance {
            self.sentUtterances[utterance.id] = utterance
            events.append(.utterance(utterance))
        }
        for speaker in [MeetingLiveSpeaker.you, .them] {
            let old = previous?.partials[speaker]
            let new = next.partials[speaker]
            if let old, old.id != new?.id, self.sentUtterances[old.id] == nil {
                events.append(.discarded(id: old.id))
            }
            if let new, new != old { events.append(.partial(speaker, new)) }
        }

        self.sessionID = sessionID
        self.snapshot = next
        return events
    }
}

/// Follows the meeting being recorded until it ends. It reads the transcript only when the consumer
/// is ready for more, so a slow one skips intermediate partials instead of building up a queue.
nonisolated struct MeetingLiveEventStream {
    enum Outcome: Equatable {
        case ended
        case noMeeting
        case notAllowed
    }

    var provider: any MeetingLiveTranscriptProviding
    var interval: Duration = .milliseconds(200)
    /// `send` gets an empty array after this long without events, so a dead connection is noticed.
    var heartbeat: Duration = .seconds(15)
    var isAllowed: @Sendable () -> Bool = { true }

    func run(send: ([MeetingLiveEvent]) async throws -> Void) async throws -> Outcome {
        var cursor = MeetingLiveEventCursor()
        let clock = ContinuousClock()
        var lastSent: ContinuousClock.Instant?
        while true {
            try Task.checkCancellation()
            guard self.isAllowed() else { return .notAllowed }
            let events = await cursor.advance(to: self.provider.currentLiveTranscript())
            if events.isEmpty, lastSent == nil { return .noMeeting }
            if !events.isEmpty || lastSent.map({ clock.now - $0 >= self.heartbeat }) == true {
                try await send(events)
                lastSent = clock.now
            }
            if cursor.hasEnded { return .ended }
            try await Task.sleep(for: self.interval)
        }
    }
}
