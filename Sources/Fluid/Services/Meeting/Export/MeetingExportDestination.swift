import Foundation

nonisolated enum MeetingExportItem: String, Codable, CaseIterable, Identifiable {
    case transcript, notes, summary

    var id: String {
        self.rawValue
    }

    var title: String {
        switch self {
        case .transcript: "Transcript"
        case .notes: "Notes"
        case .summary: "Summary"
        }
    }
}

/// What the user turned on for one destination.
nonisolated struct MeetingExportPreferences: Codable, Equatable {
    var enabledItems: Set<MeetingExportItem> = []
    /// Where new meetings go, such as a folder path or parent page ID.
    var target: String?
}

/// One part of a meeting's note, tracked so it can be updated without touching the rest.
nonisolated struct MeetingExportSection: Codable, Equatable {
    let key: String
    /// Position in the note, lowest first.
    let order: Int
    /// Starts with the section's own heading.
    let markdown: String
}

/// A meeting's note. Holds only the sections that this export may have changed.
nonisolated struct MeetingExportDocument {
    let title: String
    let startedAt: Date
    let sections: [MeetingExportSection]
    /// Sections the user just asked for. These are added even beside a copy they changed.
    var newSectionKeys: Set<String> = []
}

/// The note as a destination last wrote it, so the next export can update it in place.
nonisolated struct MeetingExportReceipt: Codable, Equatable {
    /// Whatever finds the note again, such as a page ID.
    var location: String
    var title: String
    var sections: [MeetingExportSection]
}

/// An app that finished meetings can be exported to. Add one to `MeetingExporter.shared` to support it.
nonisolated protocol MeetingExportDestination: Sendable {
    /// Stable: it names the export record saved with each meeting.
    var id: String { get }
    var name: String { get }

    @MainActor func preferences() -> MeetingExportPreferences

    /// Creates the meeting's note, or updates the one in `previous`. Sections the user changed in the
    /// other app are left alone. With `isEdit`, so is a note they deleted: return `previous`.
    func write(
        _ document: MeetingExportDocument,
        to target: String,
        previous: MeetingExportReceipt?,
        isEdit: Bool
    ) async throws -> MeetingExportReceipt
}
