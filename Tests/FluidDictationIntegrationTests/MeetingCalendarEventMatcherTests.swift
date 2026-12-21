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
        calendar: String = "work",
        title: String? = nil,
        start: TimeInterval,
        end: TimeInterval,
        links: [MeetingCallLink] = [MeetingCallLink(service: .zoom, room: "111")],
        attendees: [MeetingCalendarAttendee] = [person("Me", me: true), person("Ana")]
    ) -> MeetingCalendarEvent {
        MeetingCalendarEvent(
            id: id,
            calendarID: calendar,
            title: title ?? id,
            start: self.t0.addingTimeInterval(start * 60),
            end: self.t0.addingTimeInterval(end * 60),
            callLinks: links,
            attendees: attendees
        )
    }

    @MainActor
    func testPreRecordingPromptOnlyNamesAnUnambiguousCalendarMatch() {
        var request = MeetingAutoDetector.PromptRequest(episodeID: UUID(), bundleIdentifier: "com.apple.Safari", pid: 24, tier: .browserTier2)
        request.browserCallEvidence = "meet.google.com/abc-defg-hij"
        let invite = self.event("Design review", start: 2, end: 32, links: [Self.meetRoom])
        let other = self.event("Other room", start: 2, end: 62, links: [.init(service: .googleMeet, room: "xyz-test-xyz")])
        XCTAssertEqual(request.matchingInvite(in: [other, invite], at: self.t0), MeetingInviteSummary(invite))
        XCTAssertNil(request.matchingInvite(in: [other], at: self.t0))
        XCTAssertNil(request.matchingInvite(in: [self.event("Errand", start: 0, end: 30, links: [])], at: self.t0))
        let overlapping = self.event("Second invite", start: 2, end: 47, links: [Self.meetRoom])
        XCTAssertNil(request.matchingInvite(in: [invite, overlapping], at: self.t0))
        XCTAssertNil(request.matchingInvite(in: [invite], at: invite.end))
        request.browserCallEvidence = nil
        XCTAssertNil(request.matchingInvite(in: [invite], at: self.t0))
    }

    func testNextIsTheSoonestInviteThatHasNotStarted() {
        let list = [("past", -20, 0), ("now", -5, 5), ("next", 2, 32), ("next", 2, 32), ("later", 5, 10), ("last", 6, 10)]
        let invites = list.map { MeetingInviteSummary(self.event($0.0, start: Double($0.1), end: Double($0.2))) }
        XCTAssertEqual(MeetingInviteSummary.next(in: invites.reversed(), after: self.t0)?.title, "next")
        XCTAssertEqual(MeetingInviteSummary.next(in: invites, after: self.t0.addingTimeInterval(120))?.title, "later")
        XCTAssertNil(MeetingInviteSummary.next(in: invites, after: self.t0.addingTimeInterval(3600)))
    }

    private func match(
        _ events: [MeetingCalendarEvent],
        endMinutes: TimeInterval? = nil,
        call: MeetingCallLink? = zoomCall,
        order: [String] = []
    ) -> MeetingCalendarMatch {
        MeetingCalendarEventMatcher.match(
            events: events,
            recordingStart: self.t0,
            recordingEnd: endMinutes.map { self.t0.addingTimeInterval($0 * 60) },
            call: call,
            calendarOrder: order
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

    func testIncludesTheFiveMinuteBoundaryButExcludesAnEndedMeeting() {
        let sync = self.event("sync", start: 5, end: 30)
        let ended = self.event("ended", start: -5, end: 0)
        XCTAssertEqual(self.match([sync, ended]), .matched(sync))
        XCTAssertEqual(self.match([ended]), .none)
    }

    func testIgnoresMeetingTooFarAhead() {
        XCTAssertEqual(self.match([self.event("later", start: 6, end: 30)]), .none)
    }

    func testIgnoresMeetingTheUserDeclined() {
        let declined = self.event("declined", start: -5, end: 25, attendees: [Self.person("Me", me: true, response: .declined), Self.person("Ana")])
        XCTAssertEqual(self.match([declined]), .none)
    }

    func testWithoutCallEvidenceTheOnlyMeetingIsLinkedRightAway() {
        let sync = self.event("sync", start: -5, end: 25, links: [])
        XCTAssertEqual(self.match([sync], call: nil), .matched(sync))
        XCTAssertEqual(self.match([sync], endMinutes: 30, call: nil), .matched(sync))
    }

    func testWithoutCallEvidenceOverlappingMeetingsWaitForStop() {
        let first = self.event("first", start: -28, end: 2, links: [])
        let second = self.event("second", start: 2, end: 32, links: [])
        XCTAssertEqual(self.match([first, second], call: nil), .choices([first, second]))
    }

    func testStopDropsMeetingThatNeverStarted() {
        let soon = self.event("soon", start: 4, end: 30, links: [])
        XCTAssertEqual(self.match([soon], call: nil), .matched(soon))
        XCTAssertEqual(self.match([soon], endMinutes: 2, call: nil), .choices([soon]))
    }

    func testWithoutCallEvidenceStopPicksDominantOverlap() {
        let first = self.event("first", start: -28, end: 2, links: [])
        let second = self.event("second", start: 2, end: 32, links: [])
        XCTAssertEqual(self.match([first, second], endMinutes: 30, call: nil), .matched(second))
    }

    func testWithoutCallEvidenceStopKeepsAskingWhenOverlapIsEven() {
        let first = self.event("first", start: -15, end: 20, links: [])
        let second = self.event("second", start: 0, end: 30, links: [])
        XCTAssertEqual(self.match([first, second], endMinutes: 30, call: nil), .choices([first, second]))
    }

    func testMeetingOnAnotherServiceIsOnlyOffered() {
        let meet = self.event("meet", start: -5, end: 25, links: [Self.meetRoom])
        XCTAssertEqual(self.match([meet]), .choices([meet]))
        XCTAssertEqual(self.match([meet], endMinutes: 30), .choices([meet]))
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

    func testLoneMeetingWithoutReadableLinkIsLinked() {
        let sync = self.event("sync", start: -5, end: 25, links: [])
        XCTAssertEqual(self.match([sync]), .matched(sync))
        XCTAssertEqual(self.match([sync], endMinutes: 30), .matched(sync))
    }

    func testServiceCallPicksItsMeetingAmongOverlaps() {
        let meet = self.event("meet", start: -10, end: 20, links: [Self.meetRoom])
        let zoom = self.event("zoom", start: 0, end: 30)
        XCTAssertEqual(self.match([meet, zoom]), .matched(zoom))
    }

    func testCallRulesOutMeetingOnAnotherServiceLeavingTheUnlinkedOne() {
        let meet = self.event("meet", start: -10, end: 20, links: [Self.meetRoom])
        let room = self.event("room", start: 0, end: 30, links: [])
        XCTAssertEqual(self.match([meet, room]), .matched(room))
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

    func testSameInviteOnTwoCalendarsMatchesOnce() {
        let work = self.event("work-copy", calendar: "work", title: "Sync", start: -5, end: 25)
        let shared = self.event("shared-copy", calendar: "shared", title: "sync", start: -5, end: 25)
        guard case .matched = self.match([work, shared]) else { return XCTFail("Copies of one invite should not need a choice") }
        XCTAssertEqual(self.match([work, shared], order: ["shared", "work"]), .matched(shared))
    }

    func testCalendarOrderSettlesTieBetweenJoinedMeetings() {
        let work = self.event("work", calendar: "work", start: -5, end: 25)
        let side = self.event("side", calendar: "side", start: 0, end: 30)
        XCTAssertEqual(self.match([work, side]), .choices([work, side]))
        XCTAssertEqual(self.match([work, side], order: ["side", "work"]), .matched(side))
    }

    func testCalendarOrderDoesNotPickBetweenMeetingsOnOneCalendar() {
        let first = self.event("first", start: -5, end: 25)
        let second = self.event("second", start: 0, end: 30)
        XCTAssertEqual(self.match([first, second], order: ["work"]), .choices([first, second]))
    }

    func testCalendarOrderDoesNotPickBetweenUnrankedCalendars() {
        let first = self.event("first", calendar: "a", start: -5, end: 25)
        let second = self.event("second", calendar: "b", start: 0, end: 30)
        XCTAssertEqual(self.match([first, second], order: ["work"]), .choices([first, second]))
    }

    func testCalendarOrderNeverBeatsARoomMatch() {
        let joined = self.event("joined", calendar: "side", start: 0, end: 30, links: [Self.meetRoom])
        let other = self.event("other", calendar: "work", start: -5, end: 25, links: [MeetingCallLink(service: .googleMeet, room: "xyz-wxyz-xyz")])
        XCTAssertEqual(self.match([other, joined], call: Self.meetRoom, order: ["work", "side"]), .matched(joined))
    }

    func testDominantOverlapWinsOverCalendarOrder() {
        let first = self.event("first", calendar: "work", start: -28, end: 2)
        let second = self.event("second", calendar: "side", start: 2, end: 32)
        XCTAssertEqual(self.match([first, second], endMinutes: 30, order: ["work", "side"]), .matched(second))
    }

    func testChoicesWithoutCallEvidenceFollowCalendarOrder() {
        let work = self.event("work", calendar: "work", start: -5, end: 25)
        let side = self.event("side", calendar: "side", start: 0, end: 30)
        XCTAssertEqual(self.match([work, side], call: nil, order: ["side", "work"]), .choices([side, work]))
    }

    func testRankedCalendarsPutUnrankedOnesLast() {
        let calendars = ["a", "b", "c"].map { MeetingCalendarSource(id: $0, title: $0, accountTitle: "") }
        XCTAssertEqual(MeetingCalendarSource.ranked(calendars, order: ["c"]).map(\.id), ["c", "a", "b"])
        XCTAssertEqual(MeetingCalendarSource.ranked(calendars, order: []).map(\.id), ["a", "b", "c"])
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

    func testAttendeeFallsBackToNameFromEmailAndSavesNoAddress() throws {
        let attendee = MeetingCalendarAttendee(url: "mailto:Jane.Doe+work@Example.com", name: nil, isCurrentUser: false, isOrganizer: false, response: .pending)
        XCTAssertEqual(attendee?.displayName, "Jane Doe")
        let saved = try XCTUnwrap(String(bytes: JSONEncoder().encode(XCTUnwrap(attendee)), encoding: .utf8))
        XCTAssertFalse(saved.contains("@"), saved)
        XCTAssertFalse(saved.lowercased().contains("jane.doe"), saved)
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
