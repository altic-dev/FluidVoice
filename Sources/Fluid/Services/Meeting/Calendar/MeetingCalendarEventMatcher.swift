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

/// Links a recording to the meeting the call itself shows was joined: the same room link,
/// or for a desktop app that hides its room, the only invite on that app's service.
/// When the call proves nothing (an in-room meeting, a phone call, an invite without a call link),
/// it links the only meeting underway, or once stopped, the meeting the recording clearly overlapped.
/// Calendar order only settles a tie between meetings that equally match the call.
nonisolated enum MeetingCalendarEventMatcher {
    static let earlyStart: TimeInterval = 5 * 60
    static let minimumOverlap: TimeInterval = 5 * 60
    static let dominantOverlapRatio = 2.0

    static func match(
        events: [MeetingCalendarEvent],
        recordingStart: Date,
        recordingEnd: Date? = nil,
        call: MeetingCallLink?,
        calendarOrder: [String] = []
    ) -> MeetingCalendarMatch {
        let positions = Dictionary(calendarOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let rank: (MeetingCalendarEvent) -> Int = { positions[$0.calendarID] ?? positions.count }
        let eligible = self.withoutCopies(
            events
                .filter { !$0.isDeclinedByCurrentUser && $0.end > $0.start }
                .filter { self.isEligible($0, start: recordingStart, end: recordingEnd) }
                .sorted { (rank($0), $0.start, $0.id) < (rank($1), $1.start, $1.id) }
        )
        guard !eligible.isEmpty else { return .none }
        guard let call else {
            return self.clearestFit(eligible, start: recordingStart, end: recordingEnd).map { .matched($0) }
                ?? .choices(eligible)
        }

        let joined = eligible.filter { self.isJoined($0, call: call) }
        if joined.count == 1 { return .matched(joined[0]) }
        if joined.count > 1 {
            if let recordingEnd, let dominant = self.dominant(joined, start: recordingStart, end: recordingEnd) {
                return .matched(dominant)
            }
            if !positions.isEmpty, let preferred = self.onlyBest(joined, rank: rank) {
                return .matched(preferred)
            }
            return .choices(joined)
        }
        // Nothing proves which meeting was joined, so every meeting underway stays offered.
        let possible = eligible.filter { self.mightBeJoined($0, call: call) }
        if let event = self.clearestFit(possible, start: recordingStart, end: recordingEnd) {
            return .matched(event)
        }
        return .choices(possible.isEmpty ? eligible : possible)
    }

    /// While recording, the only candidate; once stopped, the only one the recording overlapped, or one it
    /// overlapped at least twice as long as any other. When a call was seen, meetings linked to a different call
    /// are left out first.
    private static func clearestFit(
        _ events: [MeetingCalendarEvent],
        start: Date,
        end: Date?
    ) -> MeetingCalendarEvent? {
        guard let end else { return events.count == 1 ? events[0] : nil }
        if events.count == 1 { return self.overlap(events[0], start: start, end: end) > 0 ? events[0] : nil }
        return self.dominant(events, start: start, end: end)
    }

    /// The same invite often shows up on several calendars; `events` is best-ranked first, so that copy is kept.
    private static func withoutCopies(_ events: [MeetingCalendarEvent]) -> [MeetingCalendarEvent] {
        var kept: [MeetingCalendarEvent] = []
        for event in events where !kept.contains(where: { self.isSameMeeting($0, event) }) {
            kept.append(event)
        }
        return kept
    }

    private static func isSameMeeting(_ lhs: MeetingCalendarEvent, _ rhs: MeetingCalendarEvent) -> Bool {
        lhs.start == rhs.start && lhs.end == rhs.end
            && lhs.title.caseInsensitiveCompare(rhs.title) == .orderedSame
            && (lhs.callLinks ?? []) == (rhs.callLinks ?? [])
    }

    private static func onlyBest(
        _ events: [MeetingCalendarEvent],
        rank: (MeetingCalendarEvent) -> Int
    ) -> MeetingCalendarEvent? {
        guard let best = events.map(rank).min() else { return nil }
        let top = events.filter { rank($0) == best }
        return top.count == 1 ? top[0] : nil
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
        let earliestStart = event.start.timeIntervalSinceReferenceDate - self.earlyStart
        let startTime = start.timeIntervalSinceReferenceDate
        let isUnderway = earliestStart <= startTime && startTime < event.end.timeIntervalSinceReferenceDate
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

    static func overlap(_ event: MeetingCalendarEvent, start: Date, end: Date) -> TimeInterval {
        max(0, min(event.end, end).timeIntervalSince(max(event.start, start)))
    }
}
