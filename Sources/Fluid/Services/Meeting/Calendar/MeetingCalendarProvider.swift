import EventKit
import Foundation

nonisolated enum MeetingCalendarAccess: Equatable {
    case notDetermined, granted, denied
}

nonisolated struct MeetingCalendarSource: Equatable, Identifiable {
    var id: String
    var title: String
    var accountTitle: String

    /// Calendars the user ranked come first, in their order; the rest keep their default order.
    static func ranked(_ calendars: [Self], order: [String]) -> [Self] {
        let positions = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return calendars.enumerated()
            .sorted { (positions[$0.element.id] ?? order.count, $0.offset) < (positions[$1.element.id] ?? order.count, $1.offset) }
            .map(\.element)
    }
}

nonisolated protocol MeetingCalendarProviding: Sendable {
    func access() -> MeetingCalendarAccess
    func requestAccess() async throws -> Bool
    func calendars() -> [MeetingCalendarSource]
    func events(from start: Date, to end: Date, excludingCalendarIDs: Set<String>) -> [MeetingCalendarEvent]
}

nonisolated struct EventKitMeetingCalendarProvider: MeetingCalendarProviding {
    func access() -> MeetingCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted, .writeOnly: .denied
        @unknown default: .denied
        }
    }

    func requestAccess() async throws -> Bool {
        try await EKEventStore().requestFullAccessToEvents()
    }

    func calendars() -> [MeetingCalendarSource] {
        guard self.access() == .granted else { return [] }
        return EKEventStore().calendars(for: .event)
            .map { MeetingCalendarSource(id: $0.calendarIdentifier, title: $0.title, accountTitle: $0.source.title) }
            .sorted { ($0.accountTitle, $0.title) < ($1.accountTitle, $1.title) }
    }

    /// A store caches its results, so each read uses a new one. This call blocks; stay off the main actor.
    func events(from start: Date, to end: Date, excludingCalendarIDs: Set<String>) -> [MeetingCalendarEvent] {
        guard self.access() == .granted else { return [] }
        let store = EKEventStore()
        // Google and Exchange events sync on a timer; this asks for a sync that later reads see.
        store.refreshSourcesIfNecessary()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.status != .canceled,
                  let calendarID = event.calendar?.calendarIdentifier,
                  !excludingCalendarIDs.contains(calendarID),
                  let eventStart = event.startDate, let eventEnd = event.endDate
            else { return nil }
            let title = MeetingCalendarAttendee.singleLine(event.title)
            guard !title.isEmpty else { return nil }
            let people = Self.attendees(of: event)
            return MeetingCalendarEvent(
                id: "\(event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? title)|\(eventStart.timeIntervalSince1970)",
                calendarID: calendarID,
                title: title,
                start: eventStart,
                end: eventEnd,
                callLinks: Self.callLinks(event),
                attendees: people.attendees,
                unnamedAttendeeCount: people.unnamedCount
            )
        }
    }

    private static func attendees(of event: EKEvent) -> (attendees: [MeetingCalendarAttendee], unnamedCount: Int) {
        let organizerURL = event.organizer?.url.absoluteString
        let participants = ([event.organizer].compactMap { $0 } + (event.attendees ?? []))
            .filter { $0.participantType != .room && $0.participantType != .resource }
        let attendees = participants.compactMap { participant in
            MeetingCalendarAttendee(
                url: participant.url.absoluteString,
                name: participant.name,
                isCurrentUser: participant.isCurrentUser,
                isOrganizer: participant.url.absoluteString == organizerURL,
                response: Self.response(participant.participantStatus)
            )
        }
        return (MeetingCalendarAttendee.merged(attendees), participants.count - attendees.count)
    }

    private static func response(_ status: EKParticipantStatus) -> MeetingCalendarResponse {
        switch status {
        case .accepted: .accepted
        case .declined: .declined
        case .tentative: .tentative
        case .pending: .pending
        default: .unknown
        }
    }

    private static func callLinks(_ event: EKEvent) -> [MeetingCallLink] {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        return MeetingCallLink.links(in: text)
    }
}
