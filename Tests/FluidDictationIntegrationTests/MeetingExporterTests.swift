@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class MeetingExporterTests: XCTestCase {
    private var root: URL!
    private var vault: URL!
    private var store: MeetingSessionStore!
    private var preferences = MeetingExportPreferences()
    private var exporter: MeetingExporter!

    override func setUp() async throws {
        self.root = FileManager.default.temporaryDirectory.appendingPathComponent("Export-\(UUID().uuidString)", isDirectory: true)
        self.vault = self.root.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: self.vault, withIntermediateDirectories: true)
        self.store = MeetingSessionStore(rootDirectory: self.root.appendingPathComponent("Meetings", isDirectory: true))
        self.preferences = .init(enabledItems: Set(MeetingExportItem.allCases), target: self.vault.path)
        self.exporter = MeetingExporter(store: self.store, destinations: [self.obsidian])
    }

    override func tearDown() async throws {
        self.exporter = nil
        try? FileManager.default.removeItem(at: self.root)
    }

    func testAMeetingIsOneNoteNamedAfterItWithOrderedSections() async throws {
        let meeting = try await self.saveMeeting(title: "Roadmap review", notes: "- [ ] send deck")
        // A summary that lands first must still end up below the transcript and notes.
        try await self.summarize("Agreed to ship", meeting)
        await self.finish(meeting)
        XCTAssertEqual(try self.noteNames(), ["[FluidMeet] Roadmap review.md"])
        let text = try self.text()
        let positions = try ["## Transcript", "Ship Friday", "## Notes", "- [ ] send deck", "## Summary", "Agreed to ship"].map {
            try XCTUnwrap(text.range(of: $0)?.lowerBound, $0)
        }
        XCTAssertEqual(positions, positions.sorted())
    }

    func testEditsAndRegeneratedSummariesUpdateTheSameNote() async throws {
        var meeting = try await self.saveMeeting(notes: "First")
        await self.finish(meeting)
        try await self.summarize("One", meeting)
        try await self.summarize("Two", meeting)
        try await self.summarize("Owner: Maya", meeting, kind: .actions)
        meeting.notes = "Second"
        try await self.edit(meeting)

        XCTAssertEqual(try self.noteNames().count, 1)
        let text = try self.text()
        for expected in ["Second", "Two", "Owner: Maya"] {
            XCTAssertTrue(text.contains(expected), expected)
        }
        for stale in ["First", "One"] {
            XCTAssertFalse(text.contains(stale), stale)
        }
        XCTAssertEqual(text.components(separatedBy: "\n## Summary\n").count, 2, "Summary types share one heading")
    }

    func testRenamingTheMeetingRenamesItsNote() async throws {
        var meeting = try await self.saveMeeting(title: "Weekly sync", notes: "Notes")
        await self.finish(meeting)
        for title in ["Launch plan", "launch plan"] {
            meeting.title = title
            try await self.edit(meeting)
            XCTAssertEqual(try self.noteNames(), ["[FluidMeet] \(title).md"])
        }
    }

    func testRenamingReachesANoteThatHoldsOnlyASummary() async throws {
        self.preferences.enabledItems = [.summary]
        var meeting = try await self.saveMeeting(notes: "Notes")
        try await self.summarize("Summary", meeting)
        meeting.title = "Launch plan"
        try await self.edit(meeting)
        XCTAssertEqual(try self.noteNames(), ["[FluidMeet] Launch plan.md"])
        XCTAssertFalse(try self.text().contains("## Notes"))
    }

    func testTitlesThatFilesCannotHoldStayReadable() async throws {
        for (title, name) in [("1:1 with Sam", "1-1 with Sam"), ("Q3: plan [draft]", "Q3 - plan [draft]"), ("Plan #2 | final", "Plan 2 - final")] {
            let meeting = try await self.saveMeeting(title: title, notes: "Notes")
            await self.finish(meeting)
            XCTAssertTrue(try self.noteNames().contains("[FluidMeet] \(name).md"), title)
        }
    }

    func testTextChangedInObsidianIsKeptWhileOtherSectionsUpdate() async throws {
        var meeting = try await self.saveMeeting(notes: "First")
        await self.finish(meeting)
        let mine = try "My intro\n\n" + self.text().replacingOccurrences(of: "Ship Friday", with: "Ship Friday, says Maya")
        try mine.write(to: self.note(), atomically: true, encoding: .utf8)
        meeting.notes = "Second"
        meeting.transcriptSegments[0].text = "Ship Monday"
        try await self.edit(meeting)
        let text = try self.text()
        for expected in ["My intro", "Ship Friday, says Maya", "Second"] {
            XCTAssertTrue(text.contains(expected), expected)
        }
        XCTAssertEqual(text.components(separatedBy: "## Transcript").count, 2, "A changed section is not added again")
    }

    func testANewSummaryIsAddedBesideOneChangedInObsidian() async throws {
        let meeting = try await self.saveMeeting(notes: nil)
        try await self.summarize("One", meeting)
        try self.text().replacingOccurrences(of: "One", with: "One, edited").write(to: self.note(), atomically: true, encoding: .utf8)
        try await self.summarize("Two", meeting)
        XCTAssertEqual(try self.noteNames().count, 1)
        XCTAssertTrue(try self.text().contains("One, edited"))
        XCTAssertTrue(try self.text().contains("Two"))
    }

    func testTextAddedBelowASectionStaysAboveTheNextOne() async throws {
        let meeting = try await self.saveMeeting(notes: "- First")
        await self.finish(meeting)
        try self.text().replacingOccurrences(of: "- First", with: "- First\n- Mine").write(to: self.note(), atomically: true, encoding: .utf8)
        try await self.summarize("Agreed to ship", meeting)
        let text = try self.text()
        let positions = try ["- First\n- Mine", "## Summary", "Agreed to ship"].map {
            try XCTUnwrap(text.range(of: $0)?.lowerBound, $0)
        }
        XCTAssertEqual(positions, positions.sorted())
    }

    func testSummariesCannotLoadRemoteContent() async throws {
        let meeting = try await self.saveMeeting(notes: nil)
        try await self.summarize(
            "### Plan\n\n- **Ship** [notes](https://example.com)\n- a < b\n\n![](https://example.com/a) ![\u{301}](https://example.com/c) \\![](https://example.com/b) <img src=x> \\<iframe src=x>",
            meeting
        )
        let text = try self.text()
        for blocked in ["![", "<img", "<iframe"] {
            XCTAssertNil(text.range(of: blocked, options: .literal), blocked)
        }
        XCTAssertTrue(text.contains("### Plan\n\n- **Ship** [notes](https://example.com)\n- a < b"), "Other Markdown is kept")
    }

    func testAMovedNoteIsUpdatedAndADeletedOneStaysDeleted() async throws {
        var meeting = try await self.saveMeeting(notes: "First")
        await self.finish(meeting)
        let archive = self.vault.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let moved = archive.appendingPathComponent("My name.md")
        try FileManager.default.moveItem(at: self.note(), to: moved)

        meeting.notes = "Second"
        try await self.edit(meeting)
        XCTAssertTrue(try String(contentsOf: moved, encoding: .utf8).contains("Second"))
        XCTAssertTrue(try self.noteNames().isEmpty)

        try FileManager.default.removeItem(at: moved)
        meeting.notes = "Third"
        try await self.edit(meeting)
        XCTAssertTrue(try self.noteNames().isEmpty)
    }

    func testMeetingsWithTheSameNameNeverShareANote() async throws {
        for text in ["First", "Second", "Third", "Fourth", "Fifth"] {
            let meeting = try await self.saveMeeting(notes: text)
            await self.finish(meeting)
        }
        XCTAssertEqual(try self.noteNames().count, 5)
        XCTAssertTrue(try self.noteNames().contains("[FluidMeet] Weekly sync.md"))
    }

    func testOnlyEnabledSectionsAreExported() async throws {
        self.preferences.enabledItems = [.notes]
        let meeting = try await self.saveMeeting(notes: "Notes")
        await self.finish(meeting)
        try await self.summarize("Summary", meeting)
        XCTAssertFalse(try self.text().contains("## Transcript"))
        XCTAssertFalse(try self.text().contains("## Summary"))
    }

    func testEditingAMeetingThatWasNeverExportedDoesNotExportIt() async throws {
        let meeting = try await self.saveMeeting(notes: "Old meeting")
        try await self.edit(meeting)
        XCTAssertTrue(try self.noteNames().isEmpty)
    }

    func testMissingFolderIsReportedAndTheNextEditRetries() async throws {
        try FileManager.default.removeItem(at: self.vault)
        let meeting = try await self.saveMeeting(notes: "Notes")
        await self.finish(meeting)
        XCTAssertNotNil(self.exporter.failures["obsidian"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: self.vault.path))

        try FileManager.default.createDirectory(at: self.vault, withIntermediateDirectories: true)
        try await self.edit(meeting)
        XCTAssertNil(self.exporter.failures["obsidian"])
        XCTAssertEqual(try self.noteNames().count, 1)
    }

    func testQuittingExportsAMeetingStillWaitingForItsTitle() async throws {
        let meeting = try await self.saveMeeting(notes: "Notes")
        let title = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { title.cancel() }
        self.exporter.meetingFinished(meeting.id) { await title.value }
        XCTAssertTrue(try self.noteNames().isEmpty)
        await self.exporter.finishPending()
        XCTAssertEqual(try self.noteNames().count, 1)
    }

    func testDestinationsExportIndependently() async throws {
        let broken = StubDestination(id: "broken", fails: true)
        let working = StubDestination(id: "working")
        self.exporter = MeetingExporter(store: self.store, destinations: [broken, working, self.obsidian])
        var meeting = try await self.saveMeeting(notes: "First")
        await self.finish(meeting)
        XCTAssertNotNil(self.exporter.failures["broken"])
        XCTAssertNil(self.exporter.failures["working"])
        XCTAssertEqual(try self.noteNames().count, 1)

        meeting.notes = "Second"
        try await self.edit(meeting)
        let previous = await working.previousLocations
        XCTAssertEqual(previous, [nil, "page-1"], "Each destination gets back its own receipt")
    }

    // MARK: - Fixtures

    private var obsidian: ObsidianMeetingExportDestination {
        ObsidianMeetingExportDestination { [weak self] in self?.preferences ?? .init() }
    }

    private func finish(_ meeting: MeetingSession) async {
        self.exporter.meetingFinished(meeting.id) {}
        await self.exporter.finishPending()
    }

    private func edit(_ meeting: MeetingSession) async throws {
        try await self.store.save(meeting)
        self.exporter.meetingEdited(meeting.id)
        await self.exporter.finishPending()
    }

    private func summarize(_ text: String, _ meeting: MeetingSession, kind: MeetingSummaryKind = .executive) async throws {
        let saved = MeetingSummaryController.SavedSummary(transcriptHash: "hash", modelID: "model", text: text, providerID: "fixture")
        let directory = try await self.store.sessionDirectory(for: meeting.id)
        try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("manual-summary-\(kind.rawValue).json"))
        self.exporter.meetingSummarized(meeting.id, kind: kind)
        await self.exporter.finishPending()
    }

    private func noteNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: self.vault.path).filter { $0.hasSuffix(".md") }
    }

    private func note() throws -> URL {
        try self.vault.appendingPathComponent(XCTUnwrap(self.noteNames().first))
    }

    private func text() throws -> String {
        try String(contentsOf: self.note(), encoding: .utf8)
    }

    private func saveMeeting(title: String = "Weekly sync", notes: String?) async throws -> MeetingSession {
        var session = MeetingSession(
            configuration: MeetingCaptureConfiguration(
                mode: .inRoom,
                title: title,
                microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")
            ),
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            timebase: MeetingTimebaseMetadata(startedHostTime: 1, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
        let track = MeetingAudioTrack(
            id: UUID(),
            kind: .microphone,
            sourceIdentifier: "mic",
            sourceDisplayName: "Mic",
            format: nil,
            timebase: session.timebase,
            health: .waiting,
            chunks: []
        )
        session.audioTracks = [track]
        session.transcriptSegments = [MeetingTranscriptSegment(
            id: UUID(),
            start: MeetingMediaTime(value: 0, timescale: 1000),
            end: MeetingMediaTime(value: 1000, timescale: 1000),
            sourceTrackID: track.id,
            speakerID: nil,
            text: "Ship Friday",
            revision: 1,
            status: .final,
            overlap: .none,
            completeness: .complete
        )]
        session.endedAt = session.startedAt.addingTimeInterval(60)
        session.state = .completed
        session.notes = notes
        try await self.store.create(session)
        return session
    }
}

@MainActor
final class MeetingLifecycleTests: XCTestCase {
    private let id = UUID()
    private let other = UUID()

    func testLateCaptureEventsCannotReviveAStoppedRecording() {
        for state in [MeetingCoordinatorState.stopping(self.id), .processing(self.id, .pending), .completed(self.id), .interrupted(self.id)] {
            XCTAssertNil(state.next(on: .degrade(self.id)))
            XCTAssertNil(state.next(on: .recover(self.id)))
            XCTAssertNil(state.next(on: .startRecording(self.id, degraded: false)))
        }
    }

    func testAnotherMeetingCannotTakeOverOneInProgress() {
        let states: [MeetingCoordinatorState] = [
            .preparing(self.id), .recording(self.id), .recordingDegraded(self.id), .stopping(self.id), .processing(self.id, .pending),
        ]
        for state in states {
            for action in [MeetingAction.prepare(self.other), .process(self.other, .pending), .finish(self.other), .interrupt(self.other)] {
                XCTAssertNil(state.next(on: action), "\(action) in \(state)")
            }
        }
    }
}

/// Stands in for an app reached by API: its target and receipts are page IDs, not files.
private actor StubDestination: MeetingExportDestination {
    nonisolated let id: String
    nonisolated let name = "Stub"
    private let fails: Bool
    private(set) var previousLocations: [String?] = []

    init(id: String, fails: Bool = false) {
        self.id = id
        self.fails = fails
    }

    @MainActor func preferences() -> MeetingExportPreferences {
        .init(enabledItems: [.notes], target: "parent-page")
    }

    func write(
        _ document: MeetingExportDocument,
        to _: String,
        previous: MeetingExportReceipt?,
        isEdit _: Bool
    ) async throws -> MeetingExportReceipt {
        if self.fails { throw URLError(.notConnectedToInternet) }
        self.previousLocations.append(previous?.location)
        return .init(location: "page-\(self.previousLocations.count)", title: document.title, sections: document.sections)
    }
}

@MainActor
final class RecordingMeetingHook: MeetingLifecycleHook {
    private(set) var finished: [MeetingSessionID] = []
    private(set) var edited: [MeetingSessionID] = []
    private(set) var summarized: [MeetingSummaryKind] = []

    func meetingFinished(_ id: MeetingSessionID, afterTitle _: @escaping @MainActor () async -> Void) {
        self.finished.append(id)
    }

    func meetingEdited(_ id: MeetingSessionID) {
        self.edited.append(id)
    }

    func meetingSummarized(_: MeetingSessionID, kind: MeetingSummaryKind) {
        self.summarized.append(kind)
    }
}
