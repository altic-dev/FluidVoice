@testable import FluidVoice_Debug
import Foundation
import XCTest

final class MeetingFoldersAndTemplatesTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        self.tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MeetingFoldersTemplates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: self.tempRoot)
    }

    // MARK: - Structured Titles, People Context & Templates

    func testCalendarTitleIsDefaultAndPreservedSeparatelyAfterRename() throws {
        var session = self.makeCompletedSession(
            title: "Meeting",
            defaultTitleBase: "Meeting",
            startedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        let attendee = try XCTUnwrap(MeetingCalendarAttendee(
            url: "mailto:alex@acme.example",
            name: "Alex Rivera",
            isCurrentUser: false,
            isOrganizer: true,
            response: .accepted
        ))
        XCTAssertEqual(attendee.emailDomain, "acme.example")

        let event = MeetingCalendarEvent(
            id: "evt-acme-1",
            calendarID: "cal-work",
            title: "Acme Corp — Portal Migration & API Rollout",
            start: session.startedAt,
            end: session.startedAt.addingTimeInterval(1800),
            attendees: [attendee]
        )
        session.linkCalendarEvent(event, source: .automatic)

        XCTAssertEqual(session.title, "Acme Corp — Portal Migration & API Rollout")
        XCTAssertEqual(session.calendarTitle, "Acme Corp — Portal Migration & API Rollout")
        XCTAssertFalse(session.canTakeGeneratedTitle, "Non-generic calendar invite title should stay default")

        // User renames meeting: calendarTitle remains preserved separately.
        session.title = "Acme API Kickoff"
        XCTAssertEqual(session.calendarTitle, "Acme Corp — Portal Migration & API Rollout")
    }

    func testGenericCalendarTitleAllowsAITitleWhilePreservingCalendarTitle() throws {
        var session = self.makeCompletedSession(
            title: "Meeting",
            defaultTitleBase: "Meeting",
            startedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        let event = MeetingCalendarEvent(
            id: "evt-generic",
            calendarID: "cal-work",
            title: "Zoom Meeting",
            start: session.startedAt,
            end: session.startedAt.addingTimeInterval(1800),
            attendees: []
        )
        session.linkCalendarEvent(event, source: .automatic)
        XCTAssertTrue(MeetingTitleGeneration.isGenericCalendarTitle("Zoom Meeting"))
        XCTAssertTrue(MeetingTitleGeneration.isGenericCalendarTitle("Meeting"))
        XCTAssertFalse(MeetingTitleGeneration.isGenericCalendarTitle("Acme Architecture Review"))
        XCTAssertTrue(session.canTakeGeneratedTitle)

        XCTAssertTrue(session.applyGeneratedTitle("Alex & Jordan — Weekly Engineering Sync"))
        XCTAssertEqual(session.title, "Alex & Jordan — Weekly Engineering Sync")
        XCTAssertEqual(session.calendarTitle, "Zoom Meeting")
    }

    func testAdHocTitleContextIncludesAttendeesDomainsFolderAndTitleCaseUpTo80Chars() async throws {
        let acmeFolder = MeetingFolder(
            id: "fol_acme",
            name: "Acme Corp",
            diskFolderName: "Acme Corp",
            domainRules: ["acme.example"],
            titleKeywords: ["acme"]
        )
        var session = self.makeCompletedSession(
            title: "Meeting",
            defaultTitleBase: "Meeting",
            startedAt: Date(timeIntervalSince1970: 1_765_000_000),
            transcriptText: Array(repeating: "portal migration support for Acme Corp API rollout", count: 10).joined(separator: " ")
        )
        session.speakers[0].displayName = "Jordan Lee"
        let externalAttendee = try XCTUnwrap(MeetingCalendarAttendee(
            url: "mailto:ops@acme.example",
            name: "Alex Rivera",
            isCurrentUser: false,
            isOrganizer: false,
            response: .accepted
        ))
        let genericEvent = MeetingCalendarEvent(
            id: "evt-1",
            calendarID: "cal-1",
            title: "Meeting",
            start: session.startedAt,
            end: session.startedAt.addingTimeInterval(1800),
            attendees: [externalAttendee]
        )
        session.linkCalendarEvent(genericEvent, source: .automatic)

        let context = MeetingTitleGeneration.promptContext(
            for: session,
            folders: [acmeFolder]
        )
        XCTAssertTrue(context.attendees.contains("Alex Rivera"))
        XCTAssertTrue(context.attendees.contains("Jordan Lee"))
        XCTAssertTrue(context.domains.contains("acme.example"))
        XCTAssertTrue(context.folderNames.contains("Acme Corp"))

        let outcome = await MeetingTitleGeneration.title(
            for: session,
            folders: [acmeFolder],
            generateContext: { _ in "acme corp — portal migration and api rollout plan" }
        )
        guard case let .titled(generated) = outcome else {
            return XCTFail("Expected generated title, got \(outcome)")
        }
        XCTAssertEqual(generated, "Acme Corp — Portal Migration and API Rollout Plan")
        XCTAssertLessThanOrEqual(generated.count, 80)

        // Brand camelCase and acronyms are preserved verbatim.
        XCTAssertEqual(
            MeetingTitleGeneration.cleaned("FluidVoice SwiftUI API Review", replacing: "Meeting", normalizeTitleCase: true),
            "FluidVoice SwiftUI API Review"
        )
    }

    func testSummaryTemplatesAndStructuredPromptPreserveRawNotes() throws {
        XCTAssertEqual(MeetingSummaryTemplate.builtIn.count, 7)
        XCTAssertEqual(MeetingSummaryTemplate.resolve("one_on_one").title, "1-on-1")
        XCTAssertEqual(MeetingSummaryTemplate.resolve("73d51b00-c2e0-4e2d-b787-369709ad7586").id, "one_on_one")
        XCTAssertEqual(MeetingSummaryTemplate.resolve("unknown").id, "default")

        let acmeFolder = MeetingFolder(
            id: "fol_acme",
            name: "Acme Corp",
            diskFolderName: "Acme Corp",
            domainRules: ["acme.example"]
        )
        var session = self.makeCompletedSession(title: "Acme Architecture Review")
        session.notes = "- Check SwiftUI layout\n- Confirm Q3 milestones"
        session.assignFolders([acmeFolder])
        let peopleContext = MeetingSummaryInput.peopleContext(for: session)
        XCTAssertTrue(peopleContext.contains("Client / Folder: Acme Corp"))

        let prompt = MeetingSummaryRemoteService.prompt(
            for: .detailed,
            template: .clientDiscovery,
            peopleContext: peopleContext
        )
        XCTAssertTrue(prompt.contains("### <Topic Heading>"))
        XCTAssertTrue(prompt.contains("### Next Steps"))
        XCTAssertTrue(prompt.contains("- **Action** (Owner)"))
        XCTAssertTrue(prompt.contains("### Pain Points & Needs"))
        XCTAssertTrue(prompt.contains("Attendees"))
        // User's raw private notes on the session remain completely untouched.
        XCTAssertEqual(session.notes, "- Check SwiftUI layout\n- Confirm Q3 milestones")
    }

    // MARK: - User-Configurable Folders & Domain Auto-Assignment

    func testFolderRegistryDefaultsEmptyAndSupportsDomainAutoAssignmentRules() throws {
        let meetingsRoot = self.tempRoot.appendingPathComponent("Meetings", isDirectory: true)
        let initialized = try MeetingFolderStore.ensureInitialized(in: meetingsRoot)
        XCTAssertTrue(initialized.folders.isEmpty, "Default folder list must start empty for upstream users")

        let acme = try MeetingFolderStore.createFolder(
            name: "Acme Corp",
            domainRules: ["acme.example", "subsidiary.example"],
            titleKeywords: ["acme"],
            in: meetingsRoot
        )
        let northwind = try MeetingFolderStore.createFolder(
            name: "Northwind",
            domainRules: ["northwind.example"],
            titleKeywords: ["northwind"],
            in: meetingsRoot
        )
        let ops = try MeetingFolderStore.createFolder(
            name: "Ops",
            domainRules: ["ops.example"],
            titleKeywords: ["ops"],
            in: meetingsRoot
        )

        let reloaded = MeetingFolderStore.load(from: meetingsRoot)
        XCTAssertEqual(reloaded.folders.map(\.name), ["Acme Corp", "Northwind", "Ops"])

        // Domain auto-match checks
        XCTAssertEqual(
            MeetingFolderMatcher.matchFolders(title: "Weekly Call", attendeeDomains: ["acme.example"], in: reloaded.folders).map(\.name),
            ["Acme Corp"]
        )
        XCTAssertEqual(
            MeetingFolderMatcher.matchFolders(title: "Check-in", attendeeEmails: ["alex@subsidiary.example"], in: reloaded.folders).map(\.name),
            ["Acme Corp"]
        )
        XCTAssertEqual(
            MeetingFolderMatcher.matchFolders(title: "Sync", attendeeDomains: ["northwind.example"], in: reloaded.folders).map(\.name),
            ["Northwind"]
        )

        // Consumer domains & substring false positives do NOT match ("drops" must not match "Ops")
        XCTAssertTrue(
            MeetingFolderMatcher.matchFolders(title: "Latency drops review", attendeeEmails: ["alex@gmail.com"], in: reloaded.folders).isEmpty
        )

        // Manual folder assignment is never overwritten by auto-assignment
        var session = self.makeCompletedSession(title: "Acme Review")
        session.assignFolders([ops])
        XCTAssertFalse(session.autoAssignFoldersIfEmpty(from: reloaded.folders))
        XCTAssertEqual(session.folderNames, ["Ops"])
        XCTAssertEqual(acme.name, "Acme Corp")
        XCTAssertEqual(northwind.name, "Northwind")
    }

    func testCLIExposesFoldersAndFolderFiltering() throws {
        let meetingsRoot = self.tempRoot.appendingPathComponent("Meetings", isDirectory: true)
        _ = try MeetingFolderStore.ensureInitialized(in: meetingsRoot)
        let acme = try MeetingFolderStore.createFolder(
            name: "Acme Corp",
            domainRules: ["acme.example"],
            in: meetingsRoot
        )
        let northwind = try MeetingFolderStore.createFolder(
            name: "Northwind",
            domainRules: ["northwind.example"],
            in: meetingsRoot
        )

        var s1 = self.makeCompletedSession(title: "Acme API Scope", transcriptText: "We need JSON and SVG export from the service.")
        s1.assignFolders([acme])
        var s2 = self.makeCompletedSession(title: "Northwind Portal", transcriptText: "Portal migration and release support items.")
        s2.assignFolders([northwind])
        let s3 = self.makeCompletedSession(title: "Internal Brainstorm", transcriptText: "General roadmap ideas.")

        try self.writeSession(s1, in: meetingsRoot)
        try self.writeSession(s2, in: meetingsRoot)
        try self.writeSession(s3, in: meetingsRoot)

        // CLI: meet folders + --folder filter
        let foldersCLI = FluidServeCommand.run(arguments: ["meet", "folders"], root: meetingsRoot, accessEnabled: true)
        XCTAssertEqual(foldersCLI.exitCode, 0)
        XCTAssertTrue(foldersCLI.output.contains("Acme Corp"))
        XCTAssertTrue(foldersCLI.output.contains("acme.example"))

        let filteredCLI = FluidServeCommand.run(arguments: ["meet", "list", "--folder", "Acme Corp"], root: meetingsRoot, accessEnabled: true)
        XCTAssertEqual(filteredCLI.exitCode, 0)
        XCTAssertTrue(filteredCLI.output.contains("Acme API Scope"))
        XCTAssertFalse(filteredCLI.output.contains("Northwind Portal"))

        let unfiledCLI = FluidServeCommand.run(arguments: ["meet", "list", "--folder", "unfiled"], root: meetingsRoot, accessEnabled: true)
        XCTAssertEqual(unfiledCLI.exitCode, 0)
        XCTAssertTrue(unfiledCLI.output.contains("Internal Brainstorm"))
        XCTAssertFalse(unfiledCLI.output.contains("Acme API Scope"))

        let searchCLI = FluidServeCommand.run(arguments: ["meet", "search", "--folder", "Acme Corp", "SVG"], root: meetingsRoot, accessEnabled: true)
        XCTAssertEqual(searchCLI.exitCode, 0)
        XCTAssertTrue(searchCLI.output.contains("JSON and SVG"))
    }

    // MARK: - Helpers

    private func makeCompletedSession(
        title: String,
        defaultTitleBase: String? = nil,
        startedAt: Date = Date(timeIntervalSince1970: 1_765_000_000),
        transcriptText: String = "We reviewed architecture milestones and next steps."
    ) -> MeetingSession {
        let mic = MeetingMicrophoneIdentity(captureDeviceID: "mic-1", displayName: "Built-in Mic")
        let config = MeetingCaptureConfiguration(mode: .inRoom, title: title, microphone: mic)
        let timebase = MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        var session = MeetingSession(configuration: config, startedAt: startedAt, timebase: timebase)
        session.defaultTitleBase = defaultTitleBase
        let trackID = UUID()
        let speakerID = UUID()
        session.speakers = [
            MeetingSessionSpeaker(
                id: speakerID,
                displayName: "Speaker 1",
                diarizationClusterID: nil,
                trackKind: .microphone,
                isLocalUser: true,
                identityCandidates: []
            ),
        ]
        session.transcriptSegments = [
            MeetingTranscriptSegment(
                id: UUID(),
                start: MeetingMediaTime(value: 0, timescale: 1),
                end: MeetingMediaTime(value: 10, timescale: 1),
                sourceTrackID: trackID,
                speakerID: speakerID,
                text: transcriptText,
                revision: 0,
                status: .final,
                overlap: .none,
                completeness: .complete
            ),
        ]
        session.state = .completed
        session.endedAt = startedAt.addingTimeInterval(600)
        return session
    }

    private func writeSession(_ session: MeetingSession, in root: URL) throws {
        let dir = root.appendingPathComponent(session.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(session)
        try data.write(to: dir.appendingPathComponent("session.json"), options: .atomic)
    }
}
