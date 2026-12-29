import Foundation

/// Single source of truth for rendering a `MeetingSession` transcript as plain text, Markdown or JSON.
nonisolated enum MeetingTranscriptExporter {
    static func text(for session: MeetingSession, includeEchoes: Bool = false) -> String {
        let speakerNames = Dictionary(uniqueKeysWithValues: session.activeSpeakers.map { ($0.id, $0.displayName) })
        let segments = session.transcriptSegments
            .filter { includeEchoes || !$0.isEcho }
            .sorted { $0.start.seconds < $1.start.seconds }
        return segments.map { segment in
            let speaker = Self.speakerLabel(for: segment, in: session, speakerNames: speakerNames)
            return "[\(Self.timestampText(segment.start.seconds))] \(speaker): \(segment.text)"
        }.joined(separator: "\n\n")
    }

    static func markdown(for session: MeetingSession, includeEchoes: Bool = false) -> String {
        var blocks = ["# \(Self.markdownHeading(session.title))"]
        // The user's own markdown, so it is not escaped.
        if let notes = session.notes { blocks += ["## Notes", notes] }
        blocks.append(Self.transcriptSection(for: session, includeEchoes: includeEchoes))
        return blocks.joined(separator: "\n\n") + "\n"
    }

    static func transcriptSection(for session: MeetingSession, includeEchoes: Bool = false) -> String {
        let speakerNames = Dictionary(uniqueKeysWithValues: session.activeSpeakers.map { ($0.id, $0.displayName) })
        let segments = session.transcriptSegments
            .filter { includeEchoes || !$0.isEcho }
            .sorted { $0.start.seconds < $1.start.seconds }
        var blocks = ["## Transcript"]
        for segment in segments {
            let speaker = Self.markdownHeading(Self.speakerLabel(for: segment, in: session, speakerNames: speakerNames))
            blocks.append("### [\(Self.timestampText(segment.start.seconds))] \(speaker)")
            blocks.append(Self.escapeMarkdown(segment.text))
        }
        return blocks.joined(separator: "\n\n")
    }

    private static func markdownHeading(_ text: String) -> String {
        self.escapeMarkdown(text.components(separatedBy: .newlines).joined(separator: " "))
    }

    private static func escapeMarkdown(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            if "\\`*_{}[]<>()#+-.!|>".contains(character) {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }

    /// Single resolver for the label shown next to a segment, shared by text export and
    /// `MeetingTranscriptionView` so the transcript and the UI never disagree on what a segment
    /// is called. `attributionState` (when present) is authoritative; its absence means the
    /// segment predates the state and falls back to inferring from `speakerID`/`overlap`.
    static func speakerLabel(
        for segment: MeetingTranscriptSegment,
        in session: MeetingSession,
        speakerNames: [SessionSpeakerID: String]
    ) -> String {
        guard let state = segment.attributionState else {
            if let name = resolvedSpeakerName(segment.speakerID, in: session, speakerNames: speakerNames) {
                return name
            }
            return "Unknown speaker"
        }
        switch state {
        case .assigned:
            return Self.resolvedSpeakerName(segment.speakerID, in: session, speakerNames: speakerNames)
                ?? "Unknown speaker"
        case .overlappingSpeakers, .unassigned, .timingUncertain:
            return "Unknown speaker"
        }
    }

    /// Presentation grouping key: labels alone are insufficient because two distinct speakers can
    /// legitimately share a display name. The semantic attribution state keeps adjacent nil-speaker
    /// rows such as overlap and timing uncertainty from collapsing into one visual run.
    static func speakerLabelIdentity(
        for segment: MeetingTranscriptSegment,
        in session: MeetingSession,
        speakerNames: [SessionSpeakerID: String]
    ) -> String {
        let label = self.speakerLabel(for: segment, in: session, speakerNames: speakerNames)
        return [
            segment.speakerID?.uuidString ?? "nil",
            segment.attributionState?.rawValue ?? "legacy",
            segment.overlap.rawValue,
            label,
        ].joined(separator: "|")
    }

    static func json(for session: MeetingSession) throws -> Data {
        let speakers = session.activeSpeakers.map {
            ExportedSpeaker(id: $0.id, displayName: $0.displayName, isLocalUser: $0.isLocalUser)
        }
        let activeSpeakerIDs = Set(speakers.map(\.id))
        let segments = session.transcriptSegments
            .sorted { $0.start.seconds < $1.start.seconds }
            .map {
                ExportedSegment(
                    id: $0.id,
                    startSeconds: $0.start.seconds,
                    endSeconds: $0.end.seconds,
                    speakerID: Self.resolvedSpeakerID(
                        $0.speakerID,
                        in: session,
                        activeSpeakerIDs: activeSpeakerIDs
                    ),
                    text: $0.text,
                    revision: $0.revision,
                    status: $0.status.rawValue,
                    overlap: $0.overlap.rawValue,
                    completeness: $0.completeness.rawValue,
                    isLikelyEcho: $0.isEcho,
                    attributionState: $0.attributionState?.rawValue
                )
            }
        let document = ExportedTranscript(
            schemaVersion: 1,
            title: session.title,
            languageCode: session.languageCode,
            startedAt: session.startedAt,
            endedAt: session.endedAt,
            durationSeconds: session.duration,
            mode: session.mode.rawValue,
            applicationDisplayName: session.capturedApplication?.displayName,
            notes: session.notes,
            speakers: speakers,
            segments: segments
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// A segment may still point at a speaker that was merged away; walk the alias chain
    /// defensively even though post-merge segments are already repointed to the target. `nil`
    /// means no known speaker could be resolved, letting callers apply their own fallback label.
    private static func resolvedSpeakerName(
        _ speakerID: SessionSpeakerID?,
        in session: MeetingSession,
        speakerNames: [SessionSpeakerID: String]
    ) -> String? {
        guard let resolvedID = speakerID.map({ Self.resolvedAliasID($0, in: session) }) else {
            return nil
        }
        return speakerNames[resolvedID]
    }

    /// The same alias-chain walk as `resolvedSpeakerName`, but returning the id itself so JSON
    /// export never references a speaker absent from the exported `speakers` array.
    private static func resolvedSpeakerID(
        _ speakerID: SessionSpeakerID?,
        in session: MeetingSession,
        activeSpeakerIDs: Set<SessionSpeakerID>
    ) -> SessionSpeakerID? {
        guard let resolvedID = speakerID.map({ Self.resolvedAliasID($0, in: session) }) else { return nil }
        return activeSpeakerIDs.contains(resolvedID) ? resolvedID : nil
    }

    private static func resolvedAliasID(_ speakerID: SessionSpeakerID, in session: MeetingSession) -> SessionSpeakerID {
        var resolvedID = speakerID
        var hops = 0
        while let alias = session.speakers.first(where: { $0.id == resolvedID })?.mergedIntoSpeakerID, hops < session.speakers.count {
            resolvedID = alias
            hops += 1
        }
        return resolvedID
    }

    static func timestampText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private struct ExportedSpeaker: Codable {
    var id: SessionSpeakerID
    var displayName: String
    var isLocalUser: Bool
}

private struct ExportedSegment: Codable {
    var id: MeetingTranscriptSegmentID
    var startSeconds: TimeInterval
    var endSeconds: TimeInterval
    var speakerID: SessionSpeakerID?
    var text: String
    var revision: Int
    var status: String
    var overlap: String
    var completeness: String
    var isLikelyEcho: Bool
    var attributionState: String?
}

private struct ExportedTranscript: Codable {
    var schemaVersion: Int
    var title: String
    var languageCode: String
    var startedAt: Date
    var endedAt: Date?
    var durationSeconds: TimeInterval
    var mode: String
    var applicationDisplayName: String?
    var notes: String?
    var speakers: [ExportedSpeaker]
    var segments: [ExportedSegment]
}
