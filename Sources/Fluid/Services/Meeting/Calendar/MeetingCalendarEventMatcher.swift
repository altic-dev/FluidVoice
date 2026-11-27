import Foundation

nonisolated enum MeetingCalendarMatch: Equatable {
    case none
    case matched(MeetingCalendarEvent)
    /// Plausible events the app must not choose between without the user.
    case choices([MeetingCalendarEvent])

    var logDescription: String {
        switch self {
        case .none: "no meeting underway"
        case .matched: "matched one meeting"
        case let .choices(events): "offered \(events.count) meetings"
        }
    }
}

/// Links a recording only to the meeting the call itself shows was joined: the same room link,
/// or for a desktop app that hides its room, the only invite on that app's service.
nonisolated enum MeetingCalendarEventMatcher {
    static let earlyStart: TimeInterval = 5 * 60
    static let minimumOverlap: TimeInterval = 5 * 60
    static let dominantOverlapRatio = 2.0

    static func match(
        events: [MeetingCalendarEvent],
        recordingStart: Date,
        recordingEnd: Date? = nil,
        call: MeetingCallLink?
    ) -> MeetingCalendarMatch {
        let eligible = events
            .filter { !$0.isDeclinedByCurrentUser && $0.end > $0.start }
            .filter { self.isEligible($0, start: recordingStart, end: recordingEnd) }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        guard !eligible.isEmpty else { return .none }
        guard let call else { return .choices(eligible) }

        let joined = eligible.filter { self.isJoined($0, call: call) }
        if joined.count == 1 { return .matched(joined[0]) }
        if joined.count > 1 {
            if let recordingEnd, let dominant = self.dominant(joined, start: recordingStart, end: recordingEnd) {
                return .matched(dominant)
            }
            return .choices(joined)
        }
        // Nothing proves which meeting was joined, so every meeting underway stays offered.
        let possible = eligible.filter { self.mightBeJoined($0, call: call) }
        return .choices(possible.isEmpty ? eligible : possible)
    }

    private static func isJoined(_ event: MeetingCalendarEvent, call: MeetingCallLink) -> Bool {
        let links = (event.callLinks ?? []).filter { $0.service == call.service }
        guard let room = call.room else { return !links.isEmpty }
        return links.contains { $0.room == room }
    }

    /// No readable call link, or a link on the call's service whose room could not be read.
    private static func mightBeJoined(_ event: MeetingCalendarEvent, call: MeetingCallLink) -> Bool {
        let links = event.callLinks ?? []
        if links.isEmpty { return true }
        return call.room != nil && links.contains { $0.service == call.service && $0.room == nil }
    }

    private static func isEligible(_ event: MeetingCalendarEvent, start: Date, end: Date?) -> Bool {
        let isUnderway = event.start.addingTimeInterval(-self.earlyStart) <= start && start < event.end
        guard let end else { return isUnderway }
        let required = min(self.minimumOverlap, max(0, end.timeIntervalSince(start)) / 2)
        return isUnderway || (self.overlap(event, start: start, end: end) >= required && required > 0)
    }

    private static func dominant(
        _ events: [MeetingCalendarEvent],
        start: Date,
        end: Date
    ) -> MeetingCalendarEvent? {
        let ranked = events
            .map { (event: $0, overlap: self.overlap($0, start: start, end: end)) }
            .sorted { $0.overlap > $1.overlap }
        guard ranked.count >= 2, ranked[0].overlap > 0,
              ranked[0].overlap >= ranked[1].overlap * self.dominantOverlapRatio
        else { return nil }
        return ranked[0].event
    }

    private static func overlap(_ event: MeetingCalendarEvent, start: Date, end: Date) -> TimeInterval {
        max(0, min(event.end, end).timeIntervalSince(max(event.start, start)))
    }
}
