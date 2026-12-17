import CryptoKit
import Foundation

nonisolated enum MeetingCalendarResponse: String, Codable {
    case accepted, declined, tentative, pending, unknown
}

/// Saved with the meeting, so it keeps names only: no email addresses reach the manifest.
nonisolated struct MeetingCalendarAttendee: Codable, Equatable, Identifiable {
    /// A digest of the invite address, enough to merge one person's organizer and attendee rows.
    var id: String
    var displayName: String
    var isCurrentUser: Bool
    var isOrganizer: Bool
    var response: MeetingCalendarResponse
    /// Bare company email domain (never stores the local part or `@`) for client folder matching and title context.
    /// Optional so pre-existing manifests decode cleanly.
    var emailDomain: String? = nil

    /// EventKit exposes email only through the participant URL, and often omits the name.
    init?(
        url: String?,
        name: String?,
        isCurrentUser: Bool,
        isOrganizer: Bool,
        response: MeetingCalendarResponse
    ) {
        let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = Self.email(from: rawURL)
        let trimmedName = Self.singleLine(name)
        let usableName = trimmedName.contains("@") ? "" : trimmedName
        guard let displayName = usableName.isEmpty ? email.map(Self.name(fromEmail:)) : usableName,
              !displayName.isEmpty
        else { return nil }
        guard let key = email ?? (rawURL.isEmpty ? nil : rawURL.lowercased()) else { return nil }
        self.id = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        self.displayName = displayName
        self.isCurrentUser = isCurrentUser
        self.isOrganizer = isOrganizer
        self.response = response
        self.emailDomain = email.flatMap(Self.companyDomain(fromEmail:))
    }

    static func merged(_ attendees: [Self]) -> [Self] {
        var result: [Self] = []
        for attendee in attendees {
            guard let index = result.firstIndex(where: { $0.id == attendee.id }) else {
                result.append(attendee)
                continue
            }
            result[index].isCurrentUser = result[index].isCurrentUser || attendee.isCurrentUser
            result[index].isOrganizer = result[index].isOrganizer || attendee.isOrganizer
            if result[index].response == .unknown { result[index].response = attendee.response }
            if result[index].emailDomain == nil { result[index].emailDomain = attendee.emailDomain }
        }
        return result
    }

    /// Invitations come from other people, and these strings reach summary prompts.
    static func singleLine(_ value: String?) -> String {
        (value ?? "").components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func email(from url: String) -> String? {
        var value = url
        if value.lowercased().hasPrefix("mailto:") { value.removeFirst("mailto:".count) }
        value = value.removingPercentEncoding ?? value
        guard !value.contains("/"), value.filter({ $0 == "@" }).count == 1,
              !value.hasPrefix("@"), !value.hasSuffix("@")
        else { return nil }
        return value.lowercased()
    }

    private static func name(fromEmail email: String) -> String {
        let local = email.prefix { $0 != "@" }.prefix { $0 != "+" }
        return local.split(whereSeparator: { ".-_".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    private static func companyDomain(fromEmail email: String) -> String? {
        guard let domain = MeetingFolderMatcher.normalizedDomain(from: email),
              !MeetingFolderMatcher.ignoredEmailDomains.contains(domain)
        else { return nil }
        return domain
    }
}

nonisolated struct MeetingCalendarEvent: Codable, Equatable, Identifiable {
    var id: String
    var calendarID: String
    var title: String
    var start: Date
    var end: Date
    // Optional so events saved before call links still decode.
    // swiftlint:disable:next discouraged_optional_collection
    var callLinks: [MeetingCallLink]? = nil
    var attendees: [MeetingCalendarAttendee]
    /// Invitees with no usable name or email. They still count as people on the call.
    var unnamedAttendeeCount: Int? = nil

    init(
        id: String,
        calendarID: String,
        title: String,
        start: Date,
        end: Date,
        callLinks: [MeetingCallLink] = [],
        attendees: [MeetingCalendarAttendee],
        unnamedAttendeeCount: Int? = nil
    ) {
        self.id = id
        self.calendarID = calendarID
        self.title = title
        self.start = start
        self.end = end
        self.callLinks = callLinks
        self.attendees = attendees
        self.unnamedAttendeeCount = unnamedAttendeeCount
    }

    var currentUser: MeetingCalendarAttendee? {
        self.attendees.first(where: \.isCurrentUser)
    }

    /// Declined invitees are not expected to speak.
    var otherAttendees: [MeetingCalendarAttendee] {
        self.attendees.filter { !$0.isCurrentUser && $0.response != .declined }
    }

    var isDeclinedByCurrentUser: Bool {
        self.currentUser?.response == .declined
    }
}

nonisolated struct MeetingCalendarLink: Codable, Equatable {
    enum Source: String, Codable {
        case automatic, user
    }

    var event: MeetingCalendarEvent
    var source: Source
    /// Set only when the event title replaced an automatic or generated title, so unlinking can restore it.
    var replacedTitle: String? = nil
    var replacedTitleBase: String? = nil
}

extension MeetingSession {
    /// A title the user typed is never replaced. An automatic or generated one is.
    nonisolated mutating func linkCalendarEvent(_ event: MeetingCalendarEvent, source: MeetingCalendarLink.Source) {
        self.unlinkCalendarEvent(declined: false)
        var link = MeetingCalendarLink(event: event, source: source)
        self.calendarTitle = event.title
        if self.defaultTitleBase != nil || self.isShowingGeneratedTitle {
            link.replacedTitle = self.title
            link.replacedTitleBase = self.defaultTitleBase
            self.title = event.title
            self.defaultTitleBase = nil
        }
        self.calendarLink = link
        self.calendarLinkDeclined = nil
        self.updatedAt = Date()
    }

    nonisolated mutating func unlinkCalendarEvent(declined: Bool) {
        if let link = self.calendarLink {
            if let title = link.replacedTitle, self.title == link.event.title {
                self.title = title
                self.defaultTitleBase = link.replacedTitleBase
            }
            self.calendarLink = nil
            self.updatedAt = Date()
        }
        if declined { self.calendarLinkDeclined = true }
    }
}

/// Only the fields displayed before a recording. No attendee names or invitation body leave the query.
nonisolated struct MeetingInviteSummary: Equatable, Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date

    init(_ event: MeetingCalendarEvent) {
        self.init(id: event.id, title: event.title, start: event.start, end: event.end)
    }

    init(id: String, title: String, start: Date, end: Date) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
    }

    static func upcoming(_ invites: [Self], at now: Date) -> [Self] {
        var seen = Set<String>()
        return Array(
            invites.filter { $0.end > now && $0.end > $0.start }
                .sorted { ($0.start, $0.title, $0.id) < ($1.start, $1.title, $1.id) }
                .filter { seen.insert($0.id).inserted }.prefix(3)
        )
    }
}
