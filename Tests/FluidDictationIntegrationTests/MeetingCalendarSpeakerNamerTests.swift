@testable import FluidVoice_Debug
import XCTest

final class MeetingCalendarSpeakerNamerTests: XCTestCase {
    private let micSpeaker = UUID()
    private let remoteSpeaker = UUID()
    private let secondRemoteSpeaker = UUID()
    private let micTrack = UUID()
    private let remoteTrack = UUID()

    private func attendee(_ name: String, me: Bool = false, response: MeetingCalendarResponse = .accepted) -> MeetingCalendarAttendee {
        guard let attendee = MeetingCalendarAttendee(
            url: "mailto:\(name.lowercased())@example.com",
            name: name,
            isCurrentUser: me,
            isOrganizer: false,
            response: response
        ) else { preconditionFailure("Fixture attendees always have an email") }
        return attendee
    }

    private func speaker(_ id: UUID, _ name: String, _ kind: MeetingAudioTrackKind) -> MeetingSessionSpeaker {
        MeetingSessionSpeaker(id: id, displayName: name, diarizationClusterID: nil, trackKind: kind, isLocalUser: false, identityCandidates: [])
    }

    private func segment(_ speakerID: UUID, track: UUID, echo: Bool = false) -> MeetingTranscriptSegment {
        MeetingTranscriptSegment(
            id: UUID(),
            start: MeetingMediaTime(value: 0, timescale: 1000),
            end: MeetingMediaTime(value: 1000, timescale: 1000),
            sourceTrackID: track,
            speakerID: speakerID,
            text: "hello",
            revision: 0,
            status: .final,
            overlap: .none,
            completeness: .complete,
            isLikelyEcho: echo
        )
    }

    private func session(attendees: [MeetingCalendarAttendee], secondRemote: Bool = false) -> MeetingSession {
        var session = MeetingSession(
            configuration: MeetingCaptureConfiguration(
                mode: .onlineCall,
                title: "Meeting",
                microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", coreAudioUID: "mic", displayName: "Mic", role: .personal)
            ),
            timebase: MeetingTimebaseMetadata(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: MeetingMediaTime(value: 0, timescale: 1000))
        )
        session.speakers = [self.speaker(self.micSpeaker, "Speaker 1", .microphone), self.speaker(self.remoteSpeaker, "Speaker 2", .applicationAudio)]
        session.transcriptSegments = [self.segment(self.micSpeaker, track: self.micTrack), self.segment(self.remoteSpeaker, track: self.remoteTrack)]
        if secondRemote {
            session.speakers.append(self.speaker(self.secondRemoteSpeaker, "Speaker 3", .applicationAudio))
            session.transcriptSegments.append(self.segment(self.secondRemoteSpeaker, track: self.remoteTrack))
        }
        session.calendarLink = MeetingCalendarLink(
            event: MeetingCalendarEvent(id: "e", calendarID: "c", title: "Sync", start: Date(), end: Date().addingTimeInterval(1800), attendees: attendees),
            source: .automatic
        )
        return session
    }

    private func name(_ id: UUID, in session: MeetingSession) -> String? {
        session.speakers.first { $0.id == id }?.displayName
    }

    func testOneOnOneNamesBothSides() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana")])
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Rohan")
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Ana")
        XCTAssertEqual(session.speakers.first { $0.id == self.micSpeaker }?.isLocalUser, true)
        XCTAssertEqual(session.speakers.first { $0.id == self.remoteSpeaker }?.identityCandidates.first?.source, MeetingCalendarSpeakerNamer.oneOnOneSource)
    }

    func testDeclinedInviteeDoesNotBlockOneOnOne() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana"), self.attendee("Bo", response: .declined)])
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Ana")
    }

    func testGroupMeetingNamesOnlyTheLocalUser() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana"), self.attendee("Bo")], secondRemote: true)
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Rohan")
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
        XCTAssertEqual(self.name(self.secondRemoteSpeaker, in: session), "Speaker 3")
    }

    func testTwoRemoteVoicesWithOneInviteeStayUnnamed() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana")], secondRemote: true)
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
    }

    func testNothingIsNamedWhenTheUserIsNotOnTheInvite() {
        var session = self.session(attendees: [self.attendee("Ana")])
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
    }

    func testUnnamedInviteeBlocksOneOnOneNaming() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana")])
        session.calendarLink?.event.unnamedAttendeeCount = 1
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Rohan")
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
    }

    func testEchoOnlySpeakerDoesNotCount() {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana")], secondRemote: true)
        session.transcriptSegments.removeAll { $0.speakerID == self.secondRemoteSpeaker }
        session.transcriptSegments.append(self.segment(self.secondRemoteSpeaker, track: self.remoteTrack, echo: true))
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Ana")
    }

    func testSuggestionsSkipNamesAlreadyUsedAndDeclinedInvitees() throws {
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana"), self.attendee("Bo"), self.attendee("Cy", response: .declined)], secondRemote: true)
        MeetingCalendarSpeakerNamer.applyNames(to: &session)
        let target = try XCTUnwrap(session.speakers.first { $0.id == self.remoteSpeaker })
        let names = MeetingCalendarSpeakerNamer.suggestions(for: target, in: session, draftNames: [self.secondRemoteSpeaker: "Bo"]).map(\.displayName)
        XCTAssertEqual(names, ["Ana"])
    }

    func testLinkReplacesAutomaticTitleAndUnlinkRestoresIt() throws {
        var session = self.session(attendees: [self.attendee("Ana")])
        let event = try XCTUnwrap(session.calendarLink).event
        session.calendarLink = nil
        session.title = "Meeting · Nov 18"
        session.defaultTitleBase = "Meeting"
        session.linkCalendarEvent(event, source: .automatic)
        XCTAssertEqual(session.title, "Sync")
        XCTAssertNil(session.defaultTitleBase)
        session.unlinkCalendarEvent(declined: true)
        XCTAssertEqual(session.title, "Meeting · Nov 18")
        XCTAssertEqual(session.defaultTitleBase, "Meeting")
        XCTAssertEqual(session.calendarLinkDeclined, true)
    }

    func testInviteeLineDropsNamesBeforeHidingThemAll() {
        XCTAssertEqual(MeetingInviteeLine.visibleCounts(total: 7), [7, 4, 3, 2, 1, 0])
        XCTAssertEqual(MeetingInviteeLine.visibleCounts(total: 2), [2, 1, 0])
        XCTAssertEqual(MeetingInviteeLine.visibleCounts(total: 1), [1])
    }

    func testLinkKeepsATitleTheUserTyped() throws {
        var session = self.session(attendees: [self.attendee("Ana")])
        let event = try XCTUnwrap(session.calendarLink).event
        session.calendarLink = nil
        session.title = "Budget review"
        session.defaultTitleBase = nil
        session.linkCalendarEvent(event, source: .automatic)
        XCTAssertEqual(session.title, "Budget review")
        XCTAssertNotNil(session.calendarLink)
    }
}
