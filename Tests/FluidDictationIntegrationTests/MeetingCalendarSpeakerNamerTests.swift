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

    /// Microphone and call turns take turns by default, as they do in a conversation.
    private func segment(_ speakerID: UUID, track: UUID, echo: Bool = false) -> MeetingTranscriptSegment {
        let start: Double = track == self.micTrack ? 0 : 1
        return self.segment(speakerID, track: track, from: start, to: start + 1, echo: echo)
    }

    private func segment(_ speakerID: UUID, track: UUID, from start: Double, to end: Double, echo: Bool = false) -> MeetingTranscriptSegment {
        MeetingTranscriptSegment(
            id: UUID(),
            start: MeetingMediaTime(value: Int64(start * 1000), timescale: 1000),
            end: MeetingMediaTime(value: Int64(end * 1000), timescale: 1000),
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

    private func track(_ id: UUID, _ kind: MeetingAudioTrackKind) -> MeetingAudioTrack {
        let start = MeetingMediaTime(value: 0, timescale: 1000)
        return MeetingAudioTrack(
            id: id,
            kind: kind,
            sourceIdentifier: "\(kind)",
            sourceDisplayName: "\(kind)",
            format: nil,
            timebase: MeetingTimebaseMetadata(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: start),
            health: MeetingTrackHealth(status: .stopped, lastPresentationTime: start, lastSampleAt: nil, level: 0, droppedSampleCount: 0, detail: nil),
            chunks: []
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
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
    }

    // MARK: - Local voice without a calendar invitation

    private func sessionWithoutCalendar(mode: MeetingCaptureMode = .onlineCall) -> MeetingSession {
        var session = self.session(attendees: [])
        session.calendarLink = nil
        session.mode = mode
        return session
    }

    func testAccountNameNamesTheLocalVoiceWithoutACalendar() throws {
        var session = self.sessionWithoutCalendar()
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: " Filipe Esteves ")
        let local = try XCTUnwrap(session.speakers.first { $0.id == self.micSpeaker })
        XCTAssertEqual(local.displayName, "Filipe Esteves")
        XCTAssertTrue(local.isLocalUser)
        XCTAssertEqual(local.identityCandidates.first?.source, MeetingCalendarSpeakerNamer.accountNameSource)
        XCTAssertFalse(MeetingCalendarSpeakerNamer.isCalendarNamed(local))
        XCTAssertEqual(self.name(self.remoteSpeaker, in: session), "Speaker 2")
    }

    func testSystemAudioRecordingNamesTheLocalVoice() {
        var session = self.sessionWithoutCalendar(mode: .systemAudio)
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Filipe")
    }

    func testEmptyAccountNameLeavesTheLocalVoiceUnnamed() {
        var session = self.sessionWithoutCalendar()
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "  ")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
        XCTAssertEqual(session.speakers.first { $0.id == self.micSpeaker }?.isLocalUser, false)
    }

    func testCallAudioLeakingIntoTheMicrophoneIsNotTheLocalVoice() {
        // The user talks while the call is quiet; a second microphone voice only repeats the call.
        let leak = UUID()
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(leak, "Speaker 3", .microphone))
        session.transcriptSegments = [
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 10, to: 40),
            self.segment(leak, track: self.micTrack, from: 12, to: 38),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Filipe")
        XCTAssertEqual(self.name(leak, in: session), "Speaker 3")
        XCTAssertEqual(session.speakers.first { $0.id == leak }?.isLocalUser, false)
    }

    func testCalendarNameReachesTheLocalVoiceDespiteLeakedCallAudio() {
        let leak = UUID()
        var session = self.session(attendees: [self.attendee("Rohan", me: true), self.attendee("Ana"), self.attendee("Bo")])
        session.speakers.append(self.speaker(leak, "Speaker 3", .microphone))
        session.transcriptSegments.append(self.segment(leak, track: self.micTrack, from: 1, to: 2))
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Rohan")
        XCTAssertEqual(self.name(leak, in: session), "Speaker 3")
    }

    func testMicrophoneThatOnlyCarriesCallAudioIsNotNamed() {
        var session = self.sessionWithoutCalendar()
        session.transcriptSegments = [
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 0, to: 20),
            self.segment(self.micSpeaker, track: self.micTrack, from: 2, to: 18),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
    }

    func testTwoComparableMicrophoneVoicesStayUnnamed() {
        let roommate = UUID()
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(roommate, "Speaker 3", .microphone))
        session.transcriptSegments = [
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
            self.segment(roommate, track: self.micTrack, from: 10, to: 18),
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 20, to: 30),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
        XCTAssertEqual(self.name(roommate, in: session), "Speaker 3")
    }

    func testSecondVoiceWithExactlyHalfTheSpeechLeavesBothUnnamed() {
        let roommate = UUID()
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(roommate, "Speaker 3", .microphone))
        session.transcriptSegments = [
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
            self.segment(roommate, track: self.micTrack, from: 10, to: 15),
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 20, to: 30),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
    }

    func testSimultaneousCallVoicesCountOnce() {
        // Two call voices over the same 4 s: 40% of the user's 10 s, not 80%.
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(self.secondRemoteSpeaker, "Speaker 3", .applicationAudio))
        session.transcriptSegments = [
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 0, to: 4),
            self.segment(self.secondRemoteSpeaker, track: self.remoteTrack, from: 0, to: 4),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Filipe")
    }

    func testCallSpeechWithoutAResolvedSpeakerStillCounts() {
        var session = self.sessionWithoutCalendar()
        session.audioTracks = [self.track(self.micTrack, .microphone), self.track(self.remoteTrack, .applicationAudio)]
        var unresolved = self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 0, to: 20)
        unresolved.speakerID = nil
        session.transcriptSegments = [unresolved, self.segment(self.micSpeaker, track: self.micTrack, from: 2, to: 18)]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
    }

    func testWholeChunkCallFallbackDoesNotHideTheLocalVoice() {
        // Remote diarization failed: one transcript spans the whole 60 s chunk.
        let fallback = MeetingProcessingPipeline.remoteFallbackSpeakerID
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(fallback, "Meeting audio", .applicationAudio))
        session.transcriptSegments = [
            self.segment(fallback, track: self.remoteTrack, from: 0, to: 60),
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Filipe")
    }

    func testWholeChunkMicrophoneFallbackIsNotTheLocalVoice() {
        let fallback = MeetingProcessingPipeline.microphoneFallbackSpeakerID
        var session = self.sessionWithoutCalendar()
        session.speakers.append(self.speaker(fallback, "Microphone / Unknown", .microphone))
        session.transcriptSegments = [
            self.segment(fallback, track: self.micTrack, from: 60, to: 120),
            self.segment(self.micSpeaker, track: self.micTrack, from: 0, to: 10),
            self.segment(self.remoteSpeaker, track: self.remoteTrack, from: 10, to: 20),
        ]
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Filipe")
        XCTAssertEqual(self.name(fallback, in: session), "Microphone / Unknown")
    }

    func testMicrophoneOnlyRecordingIsNotNamed() {
        var session = self.sessionWithoutCalendar(mode: .inRoom)
        MeetingCalendarSpeakerNamer.applyNames(to: &session, accountName: "Filipe")
        XCTAssertEqual(self.name(self.micSpeaker, in: session), "Speaker 1")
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

final class MeetingGeneratedTitleTests: XCTestCase {
    private func automaticallyNamedSession() -> MeetingSession {
        let configuration = MeetingCaptureConfiguration(
            mode: .inRoom,
            title: "Meeting",
            microphone: .init(captureDeviceID: "fixture", displayName: "Fixture"),
            timestampDefaultTitle: true
        )
        let timebase = MeetingTimebaseMetadata(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        return MeetingSession(configuration: configuration, startedAt: Date(timeIntervalSince1970: 1_800_000_000), timebase: timebase)
    }

    private func event(_ title: String) -> MeetingCalendarEvent {
        MeetingCalendarEvent(id: title, calendarID: "work", title: title, start: Date(), end: Date(), attendees: [])
    }

    func testGeneratedTitleReplacesOnlyAnAutomaticName() {
        var session = self.automaticallyNamedSession()
        let automatic = session.title
        XCTAssertTrue(session.applyGeneratedTitle("Launch budget review"))
        XCTAssertEqual(session.title, "Launch budget review")
        XCTAssertNil(session.defaultTitleBase)
        XCTAssertEqual(session.generatedTitle, MeetingGeneratedTitle(title: "Launch budget review", replacedTitle: automatic, replacedTitleBase: "Meeting"))
        XCTAssertFalse(session.applyGeneratedTitle("Second try"), "A meeting is named once")
        XCTAssertEqual(session.title, "Launch budget review")

        var typed = self.automaticallyNamedSession()
        typed.title = "Weekly planning"
        typed.defaultTitleBase = nil
        XCTAssertFalse(typed.applyGeneratedTitle("Launch budget review"))
        XCTAssertEqual(typed.title, "Weekly planning")
        XCTAssertNil(typed.generatedTitle)
    }

    func testCalendarLinkedFirstKeepsItsName() {
        var session = self.automaticallyNamedSession()
        session.linkCalendarEvent(self.event("Design review"), source: .automatic)
        XCTAssertFalse(session.applyGeneratedTitle("Launch budget review"))
        XCTAssertEqual(session.title, "Design review")
    }

    func testCalendarReplacesAGeneratedTitleAndUnlinkBringsItBack() {
        var session = self.automaticallyNamedSession()
        session.applyGeneratedTitle("Launch budget review")
        XCTAssertEqual(session.automaticTitleBase, "Meeting", "Record again starts from the automatic name")
        session.linkCalendarEvent(self.event("Design review"), source: .automatic)
        XCTAssertEqual(session.title, "Design review")
        XCTAssertNil(session.automaticTitleBase)
        session.unlinkCalendarEvent(declined: true)
        XCTAssertEqual(session.title, "Launch budget review")
        XCTAssertNil(session.defaultTitleBase)
        XCTAssertFalse(session.applyGeneratedTitle("Second try"))
    }

    func testOldManifestsDecodeWithoutAGeneratedTitle() throws {
        var session = self.automaticallyNamedSession()
        session.applyGeneratedTitle("Launch budget review")
        let restored = try JSONDecoder().decode(MeetingSession.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(restored.generatedTitle, session.generatedTitle)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        json.removeValue(forKey: "generatedTitle")
        let old = try JSONDecoder().decode(MeetingSession.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.generatedTitle)
        XCTAssertFalse(old.isShowingGeneratedTitle)
    }

    func testRepliesAreCleanedToOneShortTitle() {
        let clean = { MeetingTitleGeneration.cleaned($0, replacing: "Meeting") }
        XCTAssertEqual(clean("\"Launch budget review.\""), "Launch budget review")
        XCTAssertEqual(clean("Title: **Hiring plan for Q3**\nThis meeting covered hiring."), "Hiring plan for Q3")
        XCTAssertEqual(clean("  “Roadmap   sync”  "), "Roadmap sync")
        XCTAssertEqual(clean("Why did sales drop?"), "Why did sales drop?")
        XCTAssertEqual(clean("Kundentermin zur Vertragsverlängerung."), "Kundentermin zur Vertragsverlängerung")
        XCTAssertEqual(clean("'Project X' kickoff"), "'Project X' kickoff")
        XCTAssertNil(clean("meeting."), "No better than the automatic name")
        XCTAssertNil(clean("   \n  "))
        XCTAssertNil(clean("The team talked about many different things including the budget and hiring today"))
        XCTAssertEqual(clean("Budget and hiring plan for next quarter"), "Budget and hiring plan for next quarter")
        XCTAssertNil(clean("Budget and hiring plan for the next quarter"), "Eight words is a sentence")
        let long = clean("Quarterly infrastructure modernization and observability consolidation roadmap") ?? ""
        XCTAssertLessThanOrEqual(long.count, MeetingTitleGeneration.maximumCharacters)
        XCTAssertEqual(long, "Quarterly infrastructure modernization and observability")
    }

    func testShortTranscriptsAreSkipped() {
        XCTAssertFalse(MeetingTitleGeneration.hasEnoughWords(["Hello there", "Can you hear me"]))
        let words = Array(repeating: "budget", count: MeetingTitleGeneration.minimumWords)
        XCTAssertTrue(MeetingTitleGeneration.hasEnoughWords([words.prefix(20).joined(separator: " "), words.suffix(20).joined(separator: " ")]))
    }

    func testExcerptKeepsTheOpeningAndSamplesTheRestWithinBudget() {
        let lines = (0..<400).map { "Line \($0) says something about the meeting topic." }
        XCTAssertEqual(MeetingTitleGeneration.excerpt(Array(lines.prefix(3)), characterBudget: 4000), lines.prefix(3).joined(separator: "\n"))

        let excerpt = MeetingTitleGeneration.excerpt(lines, characterBudget: 2000)
        XCTAssertLessThanOrEqual(excerpt.count, 2000 + 4 * 3)
        XCTAssertTrue(excerpt.hasPrefix(lines[0]))
        XCTAssertEqual(excerpt.components(separatedBy: "\n…\n").count, 5)
        let used = excerpt.components(separatedBy: "\n").compactMap { line in lines.firstIndex(of: line) }
        XCTAssertEqual(used, used.sorted(), "Passages stay in time order")
        XCTAssertGreaterThan(used.last ?? 0, 300, "The last passage comes from the end of the meeting")

        let monologue = (0..<2000).map { "w\($0)" }.joined(separator: " ")
        let oneLongSegment = MeetingTitleGeneration.excerpt([monologue], characterBudget: 500)
        XCTAssertLessThanOrEqual(oneLongSegment.count, 500 + 4 * 3)
        XCTAssertEqual(oneLongSegment.components(separatedBy: "\n…\n").count, 5, "One long segment is still sampled across the meeting")
        let lastWord = oneLongSegment.components(separatedBy: "\n…\n").last?.split(separator: " ").first
        XCTAssertGreaterThan(Int(lastWord?.dropFirst() ?? "") ?? 0, 1500, "The last passage comes from the end")
    }
}
