import Combine
import Foundation

/// Sends finished meetings and new summaries to every destination the user turned on.
@MainActor
final class MeetingExporter: ObservableObject, MeetingLifecycleHook {
    /// Explicitly nonisolated: on macOS 15.4+ the synthesized main-actor deinit can abort until the OS runtime has the fix (swiftlang/swift#88036).
    nonisolated deinit {}

    static let shared = MeetingExporter(destinations: [ObsidianMeetingExportDestination()])

    nonisolated enum Trigger {
        case meetingFinished
        case meetingEdited
        case summarySaved(MeetingSummaryKind)
    }

    /// Why the latest export failed, by destination ID; cleared when one succeeds.
    @Published private(set) var failures: [String: String] = [:]

    private let store: any MeetingSessionStoring
    private let destinations: [any MeetingExportDestination]
    private var tails: [String: Task<Void, Never>] = [:]
    /// Finished meetings whose export waits for a title generated from the transcript.
    private var awaitingTitle: [MeetingSessionID: UUID] = [:]

    init(store: any MeetingSessionStoring = MeetingSessionStore.shared, destinations: [any MeetingExportDestination]) {
        self.store = store
        self.destinations = destinations
    }

    /// Waits for the final title, so a new note is not renamed moments after it appears.
    func meetingFinished(_ id: MeetingSessionID, afterTitle: @escaping @MainActor () async -> Void) {
        let token = UUID()
        self.awaitingTitle[id] = token
        Task {
            await afterTitle()
            guard self.awaitingTitle[id] == token else { return }
            self.awaitingTitle[id] = nil
            self.export(id, .meetingFinished)
        }
    }

    func meetingEdited(_ id: MeetingSessionID) {
        self.export(id, .meetingEdited)
    }

    func meetingSummarized(_ id: MeetingSessionID, kind: MeetingSummaryKind) {
        self.export(id, .summarySaved(kind))
    }

    private func export(_ id: MeetingSessionID, _ trigger: Trigger) {
        let store = self.store
        for destination in self.destinations {
            let preferences = destination.preferences()
            guard let target = preferences.target, !preferences.enabledItems.isEmpty else { continue }
            let previous = self.tails[destination.id]
            // One at a time per destination, so an older snapshot never lands on top of a newer one
            // and a slow app does not hold up the others.
            self.tails[destination.id] = Task {
                await previous?.value
                do {
                    let exported = try await Task.detached(priority: .utility) {
                        try await MeetingExportRun.run(
                            sessionID: id, trigger: trigger, items: preferences.enabledItems, target: target, destination: destination, store: store
                        )
                    }.value
                    if exported { self.failures[destination.id] = nil }
                } catch {
                    self.failures[destination.id] = error.localizedDescription
                    DebugLogger.shared.error("Meeting \(id) was not exported to \(destination.name): \(error.localizedDescription)", source: "MeetingExporter")
                }
            }
        }
    }

    /// Quit calls this: exports still waiting for a title go out under the current one.
    func finishPending() async {
        let waiting = self.awaitingTitle.keys
        self.awaitingTitle = [:]
        for id in waiting {
            self.export(id, .meetingFinished)
        }
        for tail in self.tails.values {
            await tail.value
        }
    }
}

nonisolated enum MeetingExportRun {
    /// Kept in the meeting's own directory, one per destination.
    private struct Record: Codable {
        /// Set when the meeting ended with export on. Editing an older meeting does not export it.
        var includesMeeting = false
        var receipt: MeetingExportReceipt?
    }

    /// Returns false when there was nothing to export.
    static func run(
        sessionID: MeetingSessionID,
        trigger: MeetingExporter.Trigger,
        items: Set<MeetingExportItem>,
        target: String,
        destination: any MeetingExportDestination,
        store: any MeetingSessionStoring
    ) async throws -> Bool {
        guard let session = try await store.loadTranscript(id: sessionID),
              let directory = try await store.existingSessionDirectory(for: sessionID)
        else { return false }
        let recordURL = directory.appendingPathComponent("\(destination.id)-export.json")
        var record = (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: recordURL))) ?? Record()

        var isEdit = false
        var sections: [MeetingExportSection] = []
        var newSectionKeys: Set<String> = []
        switch trigger {
        case .meetingFinished:
            record.includesMeeting = true
            // Saved first, so an edit retries an export that fails below.
            try JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
            sections = self.meetingSections(for: session, items: items)
        case .meetingEdited:
            guard session.state == .completed else { return false }
            isEdit = true
            if record.includesMeeting { sections = self.meetingSections(for: session, items: items) }
        case let .summarySaved(kind):
            guard items.contains(.summary) else { return false }
            sections = try self.summarySections(kind, directory: directory)
            newSectionKeys = Set(sections.map(\.key).filter { $0 != self.summaryHeadingKey })
        }
        // An edit without sections can still rename the note.
        guard !sections.isEmpty || (isEdit && record.receipt != nil) else { return false }

        let document = MeetingExportDocument(
            title: "[FluidMeet] \(session.displayTitle)", startedAt: session.startedAt, sections: sections, newSectionKeys: newSectionKeys
        )
        record.receipt = try await destination.write(document, to: target, previous: record.receipt, isEdit: isEdit)
        try JSONEncoder().encode(record).write(to: recordURL, options: .atomic)
        return true
    }

    private static let summaryHeadingKey = "summary"

    private static func meetingSections(for session: MeetingSession, items: Set<MeetingExportItem>) -> [MeetingExportSection] {
        var sections: [MeetingExportSection] = []
        if items.contains(.transcript), session.transcriptSegments.contains(where: { !$0.isEcho }) {
            sections.append(.init(key: "transcript", order: 0, markdown: MeetingTranscriptExporter.transcriptSection(for: session)))
        }
        if items.contains(.notes), let notes = session.notes {
            sections.append(.init(key: "notes", order: 1, markdown: "## Notes\n\n\(notes)"))
        }
        return sections
    }

    /// Each summary type is its own section under one heading, so generating one leaves the others alone.
    private static func summarySections(_ kind: MeetingSummaryKind, directory: URL) throws -> [MeetingExportSection] {
        let saved = try JSONDecoder().decode(
            MeetingSummaryController.SavedSummary.self,
            from: Data(contentsOf: directory.appendingPathComponent("manual-summary-\(kind.rawValue).json"))
        )
        let title = kind == .custom ? "Custom summary" : kind.title
        let order = 3 + (MeetingSummaryKind.allCases.firstIndex(of: kind) ?? 0)
        // A transcript can steer the model into adding an image or HTML that loads when the note is opened.
        // Entities rather than backslashes, which a backslash already in the text would undo.
        let text = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "![", with: "&#33;[", options: .literal)
            .replacingOccurrences(of: "<(?=[A-Za-z/!?])", with: "&lt;", options: .regularExpression)
        return [
            .init(key: self.summaryHeadingKey, order: 2, markdown: "## Summary"),
            .init(key: "summary-\(kind.rawValue)", order: order, markdown: "### \(title)\n\n\(text)\n\n*\(saved.notice)*"),
        ]
    }
}
