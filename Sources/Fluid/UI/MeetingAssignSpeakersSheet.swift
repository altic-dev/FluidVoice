import SwiftUI

/// Sample-quote extraction, kept separate from the view so it stays trivially testable.
nonisolated enum MeetingAssignSpeakersQuoteSource {
    /// Keeps the source paragraph so the sheet can play the quote's audio.
    nonisolated struct Quote: Hashable, Sendable {
        let segmentID: MeetingTranscriptSegmentID
        let text: String
    }

    private static let maxQuoteLength = 180

    /// First two things a speaker actually said: final, non-echo, in time order.
    static func sampleQuotes(for speakerID: SessionSpeakerID, in segments: [MeetingTranscriptSegment]) -> [Quote] {
        segments
            .filter { $0.speakerID == speakerID && !$0.isEcho && $0.status == .final }
            .sorted { $0.start.seconds < $1.start.seconds }
            .compactMap { segment -> Quote? in
                let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : Quote(segmentID: segment.id, text: Self.truncated(trimmed))
            }
            .prefix(2)
            .map { $0 }
    }

    private static func truncated(_ text: String) -> String {
        guard text.count > self.maxQuoteLength else { return text }
        let cutoff = text.index(text.startIndex, offsetBy: Self.maxQuoteLength)
        let prefix = text[text.startIndex..<cutoff]
        if let lastSpace = prefix.lastIndex(of: " ") {
            return "\(text[text.startIndex..<lastSpace])…"
        }
        return "\(prefix)…"
    }
}

nonisolated enum MeetingAssignSpeakersValidation {
    /// Only a collision the user just created blocks the save. Two speakers can already share a
    /// name — the pipeline emits a bare "Speaker" for re-matched clusters — and that transcript
    /// must stay nameable rather than deadlocking on a duplicate nobody typed.
    static func duplicateName(
        current: [(id: SessionSpeakerID, displayName: String)],
        drafts: [SessionSpeakerID: String]
    ) -> String? {
        let resulting = current.map { speaker -> (name: String, changed: Bool) in
            let typed = (drafts[speaker.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = typed.isEmpty ? speaker.displayName : typed
            return (name, name != speaker.displayName)
        }
        for index in resulting.indices {
            for other in resulting[(index + 1)...]
                where other.name.caseInsensitiveCompare(resulting[index].name) == .orderedSame
            {
                guard resulting[index].changed || other.changed else { continue }
                return other.name
            }
        }
        return nil
    }
}

struct MeetingAssignSpeakersSheet: View {
    private struct MergeRequest {
        let source: SessionSpeakerID
        let target: SessionSpeakerID
    }

    let speakers: [MeetingSessionSpeaker]
    let quotesBySpeaker: [SessionSpeakerID: [MeetingAssignSpeakersQuoteSource.Quote]]
    /// Nil when the meeting's audio is deleted or not ready, so quotes show no play button.
    let audioPlayback: (player: MeetingSegmentPlayback, sessionID: MeetingSessionID)?
    let tints: [SessionSpeakerID: Color]
    let accentColor: Color
    let focusedSpeakerID: SessionSpeakerID?
    let session: MeetingSession?
    let onSave: (MeetingSpeakerEdits) async -> String?
    let onCancel: () -> Void

    @Environment(\.theme) private var theme
    @State private var edits: MeetingSpeakerEdits
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var pendingMerge: MergeRequest?
    @FocusState private var focusedField: SessionSpeakerID?

    init(
        speakers: [MeetingSessionSpeaker],
        quotesBySpeaker: [SessionSpeakerID: [MeetingAssignSpeakersQuoteSource.Quote]],
        audioPlayback: (player: MeetingSegmentPlayback, sessionID: MeetingSessionID)? = nil,
        tints: [SessionSpeakerID: Color],
        accentColor: Color,
        focusedSpeakerID: SessionSpeakerID? = nil,
        session: MeetingSession? = nil,
        onSave: @escaping (MeetingSpeakerEdits) async -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.speakers = speakers
        self.quotesBySpeaker = quotesBySpeaker
        self.audioPlayback = audioPlayback
        self.tints = tints
        self.accentColor = accentColor
        self.focusedSpeakerID = focusedSpeakerID
        self.session = session
        self.onSave = onSave
        self.onCancel = onCancel
        self._edits = State(initialValue: MeetingSpeakerEdits(names: Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0.displayName) })))
    }

    var body: some View {
        VStack(spacing: 0) {
            self.header

            Divider()

            ScrollViewReader { proxy in
                FluidScrollView {
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
                        ForEach(self.speakers) { speaker in
                            self.row(for: speaker).id(speaker.id)
                        }
                    }
                    .padding(self.theme.metrics.spacing.xl)
                }
                .onAppear {
                    guard let focusedSpeakerID = self.focusedSpeakerID else { return }
                    proxy.scrollTo(focusedSpeakerID, anchor: .center)
                    self.focusedField = focusedSpeakerID
                }
            }

            if let audioPlayback = self.audioPlayback {
                MeetingSamplePlaybackError(playback: audioPlayback.player)
            }

            if let errorMessage {
                Divider()
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
                    .padding(.horizontal, self.theme.metrics.spacing.xl)
                    .padding(.vertical, self.theme.metrics.spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            FluidGlassControlGroup {
                HStack(spacing: self.theme.metrics.spacing.md) {
                    Button("Cancel", action: self.onCancel)
                        .meetingGlassAction()
                        .keyboardShortcut(.cancelAction)
                        .disabled(self.isSaving)
                    Spacer()
                    Button(self.isSaving ? "Saving…" : "Save changes") { Task { await self.save() } }
                        .meetingGlassAction(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(self.isSaving)
                }
            }
            .padding(self.theme.metrics.spacing.lg)
        }
        .frame(minWidth: 480, idealWidth: 560, maxWidth: 560)
        .frame(minHeight: 420, idealHeight: 560)
        .background(self.theme.palette.windowBackground)
        .alert(
            "Merge speakers?",
            isPresented: Binding(
                get: { self.pendingMerge != nil },
                set: { if !$0 { self.pendingMerge = nil } }
            ),
            presenting: self.pendingMerge
        ) { request in
            Button("Cancel", role: .cancel) { self.pendingMerge = nil }
            Button("Confirm merge") {
                self.edits.setMerge(source: request.source, into: request.target)
                self.pendingMerge = nil
            }
        } message: { request in
            Text("All of \(self.speakerName(request.source))’s transcript will belong to \(self.speakerName(request.target)) when you save changes.")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                Text("Edit speakers")
                    .font(self.theme.typography.title)
                Text("Rename voices or merge duplicate speakers. Changes apply when you save.")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
            Spacer()
            Button("Close", systemImage: "xmark") { self.onCancel() }
                .labelStyle(.iconOnly)
                .meetingGlassAction(circular: true)
                .disabled(self.isSaving)
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, self.theme.metrics.spacing.xl)
        .padding(.vertical, self.theme.metrics.spacing.lg)
    }

    @ViewBuilder
    private func calendarContext(for speaker: MeetingSessionSpeaker) -> some View {
        if MeetingCalendarSpeakerNamer.isCalendarNamed(speaker) {
            Text("Name from calendar invite")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
        }
    }

    @ViewBuilder
    private func inviteeMenu(for speaker: MeetingSessionSpeaker) -> some View {
        if let session = self.session, self.edits.merges[speaker.id] == nil {
            let invitees = MeetingCalendarSpeakerNamer.suggestions(for: speaker, in: session, draftNames: self.edits.names)
            if !invitees.isEmpty {
                Menu("Invitees") {
                    ForEach(invitees) { attendee in
                        Button(attendee.isCurrentUser ? "\(attendee.displayName) (you)" : attendee.displayName) {
                            self.edits.names[speaker.id] = attendee.displayName
                        }
                    }
                }
                .meetingGlassAction()
                .fixedSize()
                .disabled(self.isSaving)
                .accessibilityLabel("Choose a name for \(speaker.displayName) from the invite")
            }
        }
    }

    @ViewBuilder
    private func row(for speaker: MeetingSessionSpeaker) -> some View {
        let tint = speaker.isLocalUser ? self.accentColor : (self.tints[speaker.id] ?? self.theme.palette.tertiaryText)
        let targets = self.mergeTargets(for: speaker)
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Circle()
                    .fill(tint)
                    .frame(width: 10, height: 10)
                Text(speaker.displayName)
                    .font(self.theme.typography.captionSmall)
                    .tracking(1.1)
                    .textCase(.uppercase)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            let quotes = self.quotesBySpeaker[speaker.id] ?? []
            if quotes.isEmpty {
                Text("No transcript sample")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.tertiaryText)
                    .padding(.leading, self.theme.metrics.spacing.md)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(tint.opacity(0.35)).frame(width: 2)
                    }
            } else {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    ForEach(quotes, id: \.self) { quote in
                        HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.sm) {
                            Text(quote.text)
                                .font(self.theme.typography.bodySmall)
                                .foregroundStyle(self.theme.palette.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let audioPlayback = self.audioPlayback {
                                MeetingQuotePlayButton(
                                    playback: audioPlayback.player,
                                    progress: audioPlayback.player.progress,
                                    sessionID: audioPlayback.sessionID,
                                    segmentID: quote.segmentID,
                                    speakerName: self.speakerName(speaker.id)
                                )
                                .disabled(self.isSaving)
                            }
                        }
                        .padding(.leading, self.theme.metrics.spacing.md)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(tint.opacity(0.35)).frame(width: 2)
                        }
                    }
                }
            }

            HStack(spacing: self.theme.metrics.spacing.md) {
                TextField(
                    speaker.displayName,
                    text: Binding(
                        get: { self.edits.names[speaker.id] ?? speaker.displayName },
                        set: { self.edits.names[speaker.id] = $0 }
                    ),
                    prompt: Text(speaker.displayName)
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .accessibilityLabel("Name for \(speaker.displayName)")
                .focused(self.$focusedField, equals: speaker.id)
                .disabled(self.isSaving || self.edits.merges[speaker.id] != nil)

                self.inviteeMenu(for: speaker)

                if self.edits.merges[speaker.id] == nil, !speaker.isLocalUser, !targets.isEmpty {
                    Menu("Merge…") {
                        ForEach(targets) { target in
                            Button(self.speakerName(target.id)) {
                                self.pendingMerge = MergeRequest(source: speaker.id, target: target.id)
                            }
                        }
                    }
                    .meetingGlassAction()
                    .fixedSize()
                    .disabled(self.isSaving)
                    .accessibilityLabel("Merge \(self.speakerName(speaker.id)) with another speaker")
                }
            }

            self.calendarContext(for: speaker)

            if let target = self.edits.merges[speaker.id] {
                HStack(spacing: self.theme.metrics.spacing.md) {
                    Text("Will merge into \(self.speakerName(target))")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel merge") { self.edits.setMerge(source: speaker.id, into: nil) }
                        .meetingGlassAction()
                        .disabled(self.isSaving)
                }
            } else if speaker.isLocalUser || targets.isEmpty {
                Text(
                    speaker.isLocalUser ? "Your microphone voice is kept separate" :
                        (speaker.trackKind == .microphone ? "No other microphone speakers" : "No other meeting-audio speakers")
                )
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.tertiaryText)
            }
        }
    }

    private func mergeTargets(for speaker: MeetingSessionSpeaker) -> [MeetingSessionSpeaker] {
        self.speakers.filter {
            $0.id != speaker.id && !$0.isLocalUser && $0.trackKind == speaker.trackKind
                && self.edits.merges[$0.id] == nil
        }
    }

    private func speakerName(_ id: SessionSpeakerID) -> String {
        let name = self.edits.names[id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? (self.speakers.first { $0.id == id }?.displayName ?? "Speaker") : name
    }

    private func save() async {
        self.errorMessage = nil

        if let duplicate = MeetingAssignSpeakersValidation.duplicateName(
            current: self.speakers.filter { self.edits.merges[$0.id] == nil }.map { (id: $0.id, displayName: $0.displayName) },
            drafts: self.edits.names
        ) {
            self.errorMessage = "Two speakers are both named \"\(duplicate)\". Give them different names, or merge them here."
            return
        }

        self.isSaving = true
        let message = await self.onSave(self.edits)
        self.isSaving = false

        if let message {
            self.errorMessage = message
        } else {
            // No separate "dismiss" callback: onCancel is just "close the sheet" either way.
            self.onCancel()
        }
    }
}

/// Plays the whole source paragraph of a quote; shares the transcript's single player.
private struct MeetingQuotePlayButton: View {
    @ObservedObject var playback: MeetingSegmentPlayback
    /// The player keeps the segment active after it ends; only progress says it stopped sounding.
    @ObservedObject var progress: MeetingPlaybackProgress
    let sessionID: MeetingSessionID
    let segmentID: MeetingTranscriptSegmentID
    let speakerName: String

    private var isSounding: Bool {
        self.playback.activeSegmentID == self.segmentID && (self.playback.isLoading || self.progress.isPlaying)
    }

    var body: some View {
        Button {
            if self.isSounding {
                self.playback.stop()
            } else {
                // For a finished sample this replays it from the start.
                self.playback.toggle(sessionID: self.sessionID, segmentID: self.segmentID)
            }
        } label: {
            Group {
                if self.isSounding, self.playback.isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: self.isSounding ? "stop.fill" : "play.fill")
                }
            }
            .frame(width: 16, height: 16)
        }
        .meetingGlassAction(circular: true)
        .help(self.isSounding ? "Stop" : "Play this sample")
        .accessibilityLabel(self.isSounding ? "Stop sample from \(self.speakerName)" : "Play sample from \(self.speakerName)")
    }
}

/// The transcript behind the sheet shows playback errors too, but the sheet covers it.
private struct MeetingSamplePlaybackError: View {
    @Environment(\.theme) private var theme
    @ObservedObject var playback: MeetingSegmentPlayback

    var body: some View {
        if let errorMessage = self.playback.errorMessage {
            Divider()
            Label(errorMessage, systemImage: "exclamationmark.triangle")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.warning)
                .padding(.horizontal, self.theme.metrics.spacing.xl)
                .padding(.vertical, self.theme.metrics.spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
