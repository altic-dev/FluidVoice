@testable import FluidVoice_Debug
import XCTest

final class MeetingCalendarEventMatcherTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private static func person(_ name: String, me: Bool = false, response: MeetingCalendarResponse = .accepted) -> MeetingCalendarAttendee {
        guard let attendee = MeetingCalendarAttendee(
            url: "mailto:\(name.lowercased())@example.com",
            name: name,
            isCurrentUser: me,
            isOrganizer: false,
            response: response
        ) else { preconditionFailure("Fixture attendees always have an email") }
        return attendee
    }

    private static let zoomCall = MeetingCallLink(service: .zoom)
    private static let meetRoom = MeetingCallLink(service: .googleMeet, room: "abc-defg-hij")

    private func event(
        _ id: String,
        start: TimeInterval,
        end: TimeInterval,
        links: [MeetingCallLink] = [MeetingCallLink(service: .zoom, room: "111")],
        attendees: [MeetingCalendarAttendee] = [person("Me", me: true), person("Ana")]
    ) -> MeetingCalendarEvent {
        MeetingCalendarEvent(
            id: id,
            calendarID: "work",
            title: id,
            start: self.t0.addingTimeInterval(start * 60),
            end: self.t0.addingTimeInterval(end * 60),
            callLinks: links,
            attendees: attendees
        )
    }

    private func match(_ events: [MeetingCalendarEvent], endMinutes: TimeInterval? = nil, call: MeetingCallLink? = zoomCall) -> MeetingCalendarMatch {
        MeetingCalendarEventMatcher.match(
            events: events,
            recordingStart: self.t0,
            recordingEnd: endMinutes.map { self.t0.addingTimeInterval($0 * 60) },
            call: call
        )
    }

    func testMatchesTheOnlyMeetingOnTheCallsService() {
        let sync = self.event("sync", start: -10, end: 20)
        XCTAssertEqual(self.match([sync]), .matched(sync))
    }

    func testMatchesMeetingStartingWithinFiveMinutes() {
        let sync = self.event("sync", start: 4, end: 30)
        XCTAssertEqual(self.match([sync]), .matched(sync))
    }

    func testIgnoresMeetingTooFarAhead() {
        XCTAssertEqual(self.match([self.event("later", start: 6, end: 30)]), .none)
    }

    func testIgnoresMeetingTheUserDeclined() {
        let declined = self.event("declined", start: -5, end: 25, attendees: [Self.person("Me", me: true, response: .declined), Self.person("Ana")])
        XCTAssertEqual(self.match([declined]), .none)
    }

    func testWithoutCallEvidenceMeetingIsOnlyOffered() {
        let sync = self.event("sync", start: -5, end: 25)
        XCTAssertEqual(self.match([sync], call: nil), .choices([sync]))
        XCTAssertEqual(self.match([sync], endMinutes: 30, call: nil), .choices([sync]))
    }

    func testMeetingOnAnotherServiceIsOnlyOffered() {
        let meet = self.event("meet", start: -5, end: 25, links: [Self.meetRoom])
        XCTAssertEqual(self.match([meet]), .choices([meet]))
    }

    func testRoomLinkPicksTheJoinedMeetingAmongOverlaps() {
        let other = self.event("other", start: -5, end: 25, links: [MeetingCallLink(service: .googleMeet, room: "xyz-wxyz-xyz")])
        let joined = self.event("joined", start: 0, end: 30, links: [Self.meetRoom])
        XCTAssertEqual(self.match([other, joined], call: Self.meetRoom), .matched(joined))
    }

    func testDifferentRoomIsOnlyOffered() {
        let other = self.event("other", start: -5, end: 25, links: [MeetingCallLink(service: .googleMeet, room: "xyz-wxyz-xyz")])
        XCTAssertEqual(self.match([other], call: Self.meetRoom), .choices([other]))
    }

    func testMeetingWithoutReadableLinkIsOffered() {
        let sync = self.event("sync", start: -5, end: 25, links: [])
        XCTAssertEqual(self.match([sync]), .choices([sync]))
    }

    func testOverlappingMeetingsOnTheServiceAskTheUser() {
        let first = self.event("first", start: -28, end: 2)
        let second = self.event("second", start: 2, end: 32)
        XCTAssertEqual(self.match([second, first]), .choices([first, second]))
    }

    func testStopPicksTheMeetingThatDominatedTheRecording() {
        let first = self.event("first", start: -28, end: 2)
        let second = self.event("second", start: 2, end: 32)
        XCTAssertEqual(self.match([first, second], endMinutes: 30), .matched(second))
    }

    func testStopKeepsAskingWhenOverlapIsEven() {
        let first = self.event("first", start: -15, end: 20)
        let second = self.event("second", start: 0, end: 30)
        XCTAssertEqual(self.match([first, second], endMinutes: 30), .choices([first, second]))
    }

    func testStopFindsMeetingThatBeganLongAfterRecordingStarted() {
        let sync = self.event("sync", start: 20, end: 50)
        XCTAssertEqual(self.match([sync], endMinutes: 45), .matched(sync))
    }

    func testCallLinksAreReadFromInviteText() {
        let text = """
        Join: https://us02web.zoom.us/j/81234567890?pwd=abc
        https://meet.google.com/abc-defg-hij
        https://teams.microsoft.com/l/meetup-join/19%3ameeting_ABC%40thread.v2/0?context=x
        https://example.com/agenda
        """
        XCTAssertEqual(MeetingCallLink.links(in: text), [
            MeetingCallLink(service: .zoom, room: "81234567890"),
            Self.meetRoom,
            MeetingCallLink(service: .teams, room: "19:meeting_abc@thread.v2"),
        ])
    }

    func testBrowserCallPathsGiveTheRoom() {
        XCTAssertEqual(MeetingCallLink(host: "app.zoom.us", path: "/wc/81234567890/join")?.room, "81234567890")
        XCTAssertEqual(MeetingCallLink(host: "zoom.us", path: "/wc/join/81234567890")?.room, "81234567890")
        XCTAssertEqual(MeetingCallLink(host: "meet.google.com", path: "/meet/abc-defg-hij"), Self.meetRoom)
        XCTAssertNil(MeetingCallLink(host: "example.com", path: "/j/1"))
    }

    func testAttendeeFallsBackToNameFromEmail() {
        let attendee = MeetingCalendarAttendee(url: "mailto:Jane.Doe+work@Example.com", name: nil, isCurrentUser: false, isOrganizer: false, response: .pending)
        XCTAssertEqual(attendee?.displayName, "Jane Doe")
        XCTAssertEqual(attendee?.email, "jane.doe+work@example.com")
        XCTAssertEqual(attendee?.id, "email:jane.doe+work@example.com")
    }

    func testAttendeeWithoutNameOrEmailIsDropped() {
        XCTAssertNil(MeetingCalendarAttendee(url: "urn:uuid:123", name: nil, isCurrentUser: false, isOrganizer: false, response: .unknown))
    }

    func testOrganizerAndAttendeeRowsMerge() throws {
        let organizer = try XCTUnwrap(MeetingCalendarAttendee(url: "mailto:a@example.com", name: "Ana", isCurrentUser: false, isOrganizer: true, response: .unknown))
        let attendee = try XCTUnwrap(MeetingCalendarAttendee(url: "MAILTO:A@example.com", name: "Ana", isCurrentUser: false, isOrganizer: false, response: .accepted))
        let merged = MeetingCalendarAttendee.merged([organizer, attendee])
        XCTAssertEqual(merged.count, 1)
        XCTAssertTrue(merged[0].isOrganizer)
        XCTAssertEqual(merged[0].response, .accepted)
    }
}
