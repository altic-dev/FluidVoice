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

final class MeetingSpeakingRingTests: XCTestCase {
    private func makeSegment(speakerID: UUID, trackID: UUID, start: Double, end: Double) -> MeetingTranscriptSegment {
        MeetingTranscriptSegment(
            id: UUID(),
            start: MeetingMediaTime(value: Int64(start * 1000), timescale: 1000),
            end: MeetingMediaTime(value: Int64(end * 1000), timescale: 1000),
            sourceTrackID: trackID,
            speakerID: speakerID,
            text: "spoken turn",
            revision: 0,
            status: .final,
            overlap: .none,
            completeness: .complete,
            isLikelyEcho: false
        )
    }

    func testGoogleMeetAdapterIdentifiesSoleRemoteSpeakerAndIgnoresSelfView() {
        let localTile = MeetingAXNodeSnapshot(
            role: "AXGroup",
            domClasses: ["dkjMxf", "Gt2yUd"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["kssMZb"]),
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["XEazBc"], children: [
                    MeetingAXNodeSnapshot(role: "AXStaticText", value: "Alex"),
                ]),
            ]
        )
        let remoteTile = MeetingAXNodeSnapshot(
            role: "AXGroup",
            domClasses: ["dkjMxf", "iPFm3e"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["kssMZb"]),
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["XEazBc"], children: [
                    MeetingAXNodeSnapshot(role: "AXStaticText", value: "Elena *Ross*"),
                ]),
            ]
        )
        let window = MeetingAXNodeSnapshot(role: "AXWindow", children: [localTile, remoteTile])
        XCTAssertEqual(
            MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: [window], adapter: .googleMeet),
            "Elena Ross"
        )
    }

    func testGoogleMeetAdapterReturnsNilOnSimultaneousRemoteSpeakers() {
        let alice = MeetingAXNodeSnapshot(
            role: "AXGroup",
            domClasses: ["dkjMxf", "iPFm3e"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["kssMZb"]),
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["XEazBc"], children: [
                    MeetingAXNodeSnapshot(role: "AXStaticText", value: "Alice"),
                ]),
            ]
        )
        let bob = MeetingAXNodeSnapshot(
            role: "AXGroup",
            domClasses: ["dkjMxf", "iPFm3e"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["kssMZb"]),
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["XEazBc"], children: [
                    MeetingAXNodeSnapshot(role: "AXStaticText", value: "Bob"),
                ]),
            ]
        )
        let window = MeetingAXNodeSnapshot(role: "AXWindow", children: [alice, bob])
        XCTAssertNil(MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: [window], adapter: .googleMeet))
    }

    func testSlackHuddleAdapterSkipsSelfTileAndReadsOverlayOrProfileFallback() {
        let selfTile = MeetingAXNodeSnapshot(
            role: "AXGroup",
            domIdentifier: "huddle-grid-gridcell-self_U1",
            domClasses: ["p-huddle_peer_tile"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["p-huddle_peer_tile__overlay--active_speaker"]),
            ]
        )
        let peerTile = MeetingAXNodeSnapshot(
            role: "AXGroup",
            title: "View Maya Lin's profile",
            domIdentifier: "huddle-grid-gridcell-U2",
            domClasses: ["p-huddle_peer_tile"],
            children: [
                MeetingAXNodeSnapshot(role: "AXGroup", domClasses: ["p-huddle_peer_tile__overlay--active_speaker"]),
            ]
        )
        let window = MeetingAXNodeSnapshot(role: "AXWindow", children: [selfTile, peerTile])
        XCTAssertEqual(
            MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: [window], adapter: .slackHuddle),
            "Maya Lin"
        )
    }

    func testZoomAndFaceTimeAdaptersExtractActiveSpeaker() {
        let zoomWindow = MeetingAXNodeSnapshot(role: "AXWindow", children: [
            MeetingAXNodeSnapshot(role: "AXStaticText", value: "Currently speaking: Marcus Vance"),
        ])
        XCTAssertEqual(
            MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: [zoomWindow], adapter: .zoom),
            "Marcus Vance"
        )

        let ftWindow = MeetingAXNodeSnapshot(role: "AXWindow", children: [
            MeetingAXNodeSnapshot(role: "AXGroup", description: "Nora Chen, speaking"),
        ])
        XCTAssertEqual(
            MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: [ftWindow], adapter: .faceTime),
            "Nora Chen"
        )
    }

    func testTimelineDebouncesShortFlashesAndClearsCompletely() {
        var timeline = MeetingSpeakingRingTimeline()
        // 0.3s flash ignored (< 0.8s hold)
        timeline.record(speakerName: "Noise", at: 1.0)
        timeline.record(speakerName: "Noise", at: 1.3)
        timeline.record(speakerName: nil, at: 1.6)
        // 2.5s real turn confirmed
        timeline.record(speakerName: "Elena", at: 2.0)
        timeline.record(speakerName: "Elena", at: 3.0)
        timeline.record(speakerName: "Elena", at: 4.5)
        let intervals = timeline.finish()
        XCTAssertEqual(intervals, [MeetingSpeakingRingInterval(speakerName: "Elena", startSeconds: 2.0, endSeconds: 4.5)])
        timeline.clear()
        XCTAssertTrue(timeline.intervals.isEmpty)
    }

    func testMapperAssignsSortformerGenericSpeakersOneToOneAndLeavesLocalUntouched() {
        let micTrack = UUID()
        let remoteTrack = UUID()
        let localID = UUID()
        let remote1 = UUID()
        let remote2 = UUID()

        var session = MeetingSession(
            configuration: MeetingCaptureConfiguration(
                mode: .onlineCall,
                title: "Sync",
                microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", coreAudioUID: "mic", displayName: "Mic", role: .personal)
            ),
            timebase: MeetingTimebaseMetadata(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: MeetingMediaTime(value: 0, timescale: 1000))
        )
        session.speakers = [
            MeetingSessionSpeaker(id: localID, displayName: "Speaker 1", diarizationClusterID: nil, trackKind: .microphone, isLocalUser: true, identityCandidates: []),
            MeetingSessionSpeaker(id: remote1, displayName: "Speaker 2", diarizationClusterID: nil, trackKind: .applicationAudio, isLocalUser: false, identityCandidates: []),
            MeetingSessionSpeaker(id: remote2, displayName: "Speaker 3", diarizationClusterID: nil, trackKind: .applicationAudio, isLocalUser: false, identityCandidates: []),
        ]
        session.transcriptSegments = [
            self.makeSegment(speakerID: localID, trackID: micTrack, start: 0, end: 4),
            self.makeSegment(speakerID: remote1, trackID: remoteTrack, start: 5, end: 12),
            self.makeSegment(speakerID: remote2, trackID: remoteTrack, start: 14, end: 22),
        ]

        let intervals = [
            MeetingSpeakingRingInterval(speakerName: "Elena", startSeconds: 5.0, endSeconds: 11.5),
            MeetingSpeakingRingInterval(speakerName: "Marcus", startSeconds: 14.5, endSeconds: 21.5),
        ]
        let renamed = MeetingSpeakingRingSpeakerMapper.applyNames(intervals: intervals, to: &session)
        XCTAssertEqual(renamed, 2)
        XCTAssertEqual(session.speakers.first { $0.id == localID }?.displayName, "Speaker 1")
        XCTAssertEqual(session.speakers.first { $0.id == remote1 }?.displayName, "Elena")
        XCTAssertEqual(session.speakers.first { $0.id == remote2 }?.displayName, "Marcus")
        XCTAssertEqual(
            session.speakers.first { $0.id == remote1 }?.identityCandidates.first?.source,
            MeetingSpeakingRingSpeakerMapper.identitySource
        )
    }
}
