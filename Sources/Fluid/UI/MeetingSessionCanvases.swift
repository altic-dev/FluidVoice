import AppKit
import SwiftUI

struct MeetingRecordingCanvas: View {
    let session: MeetingSession
    let trackHealth: [MeetingAudioTrackKind: MeetingTrackHealth]
    let liveTranscript: MeetingLiveTranscriptSnapshot
    let isStopping: Bool
    let notes: MeetingNotesModel
    let onStop: () -> Void
    var onRename: ((String) -> Void)? = nil
    var calendarChoices: [MeetingCalendarEvent] = []
    var onChooseCalendarEvent: (MeetingCalendarEvent) -> Void = { _ in }
    var onDeclineCalendarEvent: () -> Void = {}
    var errorMessage: String? = nil
    /// The meeting last left on the Notes tab, so the next canvas for it can open on Notes too.
    var notesTabSessionID: Binding<MeetingSessionID?> = .constant(nil)

    @Environment(\.theme) private var theme
    @State private var liveSection: MeetingDocumentSection = .captions

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: self.theme.metrics.spacing.md) {
                    Label(
                        self.isStopping ? "Saving recording" : "Recording",
                        systemImage: self.isStopping ? "stop.circle.fill" : "record.circle.fill"
                    )
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.isStopping ? self.theme.palette.warning : Color(nsColor: .systemRed))
                    Spacer(minLength: 0)
                    Text(Self.durationText(context.date.timeIntervalSince(self.session.startedAt)))
                        .font(self.theme.typography.codeCaption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "\(self.isStopping ? "Meeting recording is stopping" : "Meeting recording in progress"), " +
                        "\(Self.durationText(context.date.timeIntervalSince(self.session.startedAt))) elapsed"
                )
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                MeetingDocumentTitle(title: self.session.displayTitle)
                    .lineLimit(2)
                    .editableTitle(
                        self.session.displayTitle,
                        id: String(describing: self.session.id),
                        enabled: !self.isStopping && self.onRename != nil,
                        editorFont: .system(.largeTitle, design: .serif).weight(.medium),
                        singleClickEnabled: true,
                        submitUnchanged: true,
                        onRename: { self.onRename?($0) }
                    )
                    .accessibilityIdentifier("meeting-recording-title")
                Text(self.sourceSummary)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .lineLimit(1)
                    .help(self.sourceSummary)
                if let event = self.session.calendarLink?.event {
                    MeetingInviteeLine(event: event)
                }
                if !self.isStopping {
                    MeetingCalendarChip(
                        link: self.session.calendarLink,
                        choices: self.calendarChoices,
                        onChoose: self.onChooseCalendarEvent,
                        onDecline: self.onDeclineCalendarEvent
                    )
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("meeting-recording-action-error")
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: self.theme.metrics.spacing.xl) { self.sourceHealth }
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) { self.sourceHealth }
                }
                Divider()
            }

            if let warning = self.session.microphoneEchoWarning {
                MeetingAudioTranscriptNotice(
                    text: "Some audio may have an echo.",
                    detail: warning,
                    isSubtle: true
                )
            }
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                MeetingDocumentTabs(selection: self.$liveSection, sections: [.captions, .notes])
                if self.liveSection == .notes {
                    MeetingNotesPane(notes: self.notes, minHeight: 72, fillsHeight: true)
                        .accessibilityIdentifier("meeting-recording-notes")
                } else {
                    MeetingLiveTranscriptCard(snapshot: self.liveTranscript)
                }
            }
            // Only this area gives up height in short windows, so the header and Stop stay on screen.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()

            Divider()
            FluidGlassControlGroup {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: self.theme.metrics.spacing.lg) {
                        self.recordingFooter
                        Spacer(minLength: 0)
                        self.stopButton
                    }
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                        self.recordingFooter
                        HStack {
                            Spacer(minLength: 0)
                            self.stopButton
                        }
                    }
                }
            }
        }
        .onAppear {
            if self.notesTabSessionID.wrappedValue == self.session.id { self.liveSection = .notes }
        }
        .onChange(of: self.liveSection) { _, section in
            self.notesTabSessionID.wrappedValue = section == .notes ? self.session.id : nil
        }
    }

    private var recordingFooter: some View {
        Text(
            self.isStopping
                ? "Saving your recording before transcription begins."
                : "Speaker labels are added after recording."
        )
        .font(self.theme.typography.caption)
        .foregroundStyle(self.theme.palette.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var stopButton: some View {
        Button(action: self.onStop) {
            if self.isStopping {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Saving recording…")
                }
            } else {
                Label("Stop & Transcribe", systemImage: "stop.fill")
            }
        }
        .meetingGlassAction(prominent: true, tone: Color(nsColor: .systemRed))
        .disabled(self.isStopping)
    }

    @ViewBuilder
    private var sourceHealth: some View {
        if self.session.mode.capturesComputerAudio {
            MeetingTrackHealthRow(title: "Meeting audio", systemImage: "macwindow", health: self.trackHealth[.applicationAudio] ?? .waiting)
        }
        MeetingTrackHealthRow(title: "Microphone", systemImage: "mic", health: self.trackHealth[.microphone] ?? .waiting)
    }

    private var sourceSummary: String {
        let microphoneName = self.session.selectedMicrophone.displayName
        guard self.session.mode.capturesComputerAudio else { return microphoneName }
        let applicationName = self.session.capturedApplication?.displayName ?? "Meeting audio"
        return "\(applicationName) · \(microphoneName)"
    }

    private static func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

/// Live captions during recording only — rows identify capture source, not a person; the offline
/// diarization pipeline replaces this view's content entirely on completion.
private struct MeetingLiveTranscriptCard: View {
    let snapshot: MeetingLiveTranscriptSnapshot

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack {
                Text("Live transcript")
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(self.theme.palette.primaryText)
                Spacer()
                FluidGlassControlGroup {
                    Button {
                        MeetingRecordingPillController.shared.expand()
                    } label: {
                        Image(systemName: "captions.bubble")
                    }
                    .meetingGlassAction(circular: true)
                    .help("Show the live captions overlay")
                    .accessibilityLabel("Show live captions overlay")
                }
            }

            if let indicator = self.availabilityIndicator {
                Label(indicator, systemImage: "exclamationmark.circle")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if self.rows.isEmpty {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    Text(self.availabilityIndicator == nil ? "Listening for conversation" : "Waiting for captions")
                        .font(self.theme.typography.body)
                        .foregroundStyle(self.theme.palette.secondaryText)
                    Text("Your conversation will appear here as people speak.")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.tertiaryText)
                }
                .padding(.top, self.theme.metrics.spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                self.scrollingBubbleList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var rows: [MeetingLiveBubbleComposer.Row] {
        MeetingLiveBubbleComposer.rows(for: self.snapshot)
    }

    private var availabilityIndicator: String? {
        switch self.snapshot.availability {
        case .available:
            return nil
        case let .unavailable(reason), let .degraded(reason):
            return reason
        }
    }

    private var scrollingBubbleList: some View {
        MeetingLiveBubbleScrollList(rows: self.rows, documentStyle: true)
            .frame(minHeight: 0, maxHeight: .infinity)
    }
}

struct MeetingProcessingCanvas: View {
    let session: MeetingSession
    let stage: MeetingProcessingStage
    let notes: MeetingNotesModel

    @Environment(\.theme) private var theme

    private let stages: [MeetingProcessingStage] = [
        .saving,
        .identifyingSpeakers,
        .transcribing,
        .finalizing,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .fixedSize()
                Text("Preparing your transcript")
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                MeetingDocumentTitle(title: self.session.displayTitle)
                Text("You can close this window. Processing continues on this Mac.")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            Divider()
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xxl) {
                ForEach(Array(self.stages.enumerated()), id: \.element) { index, stage in
                    HStack(spacing: self.theme.metrics.spacing.md) {
                        Image(systemName: self.icon(for: stage, index: index))
                            .foregroundStyle(self.color(for: stage, index: index))
                            .font(self.theme.typography.sectionTitle)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                            Text(Self.title(for: stage))
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(
                                    self.stage != .completed && index > self.activeIndex
                                        ? self.theme.palette.secondaryText : self.theme.palette.primaryText
                                )
                            if stage == self.stage {
                                Text(Self.detail(for: stage))
                                    .font(self.theme.typography.caption)
                                    .foregroundStyle(self.theme.palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(Self.title(for: stage)), \(self.accessibilityStatus(for: stage, index: index))")
                }
            }
            .padding(.vertical, self.theme.metrics.spacing.sm)

            MeetingNotesSection(notes: self.notes)
                .accessibilityIdentifier("meeting-processing-notes")
        }
    }

    private var activeIndex: Int {
        self.stages.firstIndex(of: self.stage) ?? 0
    }

    private func icon(for stage: MeetingProcessingStage, index: Int) -> String {
        if self.stage == .completed || index < self.activeIndex { return "checkmark.circle.fill" }
        if stage == self.stage { return "circle.dotted" }
        return "circle"
    }

    private func color(for stage: MeetingProcessingStage, index: Int) -> Color {
        if self.stage == .completed || index < self.activeIndex { return self.theme.palette.success }
        if stage == self.stage { return self.theme.palette.accent }
        return self.theme.palette.tertiaryText
    }

    private func accessibilityStatus(for stage: MeetingProcessingStage, index: Int) -> String {
        if self.stage == .completed || index < self.activeIndex { return "complete" }
        if stage == self.stage { return "in progress" }
        return "waiting"
    }

    private static func title(for stage: MeetingProcessingStage) -> String {
        switch stage {
        case .pending: return "Waiting"
        case .saving: return "Saving"
        case .identifyingSpeakers: return "Identifying speakers"
        case .transcribing: return "Transcribing"
        case .finalizing: return "Finalizing"
        case .completed: return "Complete"
        }
    }

    private static func detail(for stage: MeetingProcessingStage) -> String {
        switch stage {
        case .pending: "Your recording is waiting to be processed."
        case .saving: "Finishing and saving the captured audio."
        case .identifyingSpeakers: "Finding the different voices in your meeting."
        case .transcribing: "Turning your conversation into text."
        case .finalizing: "Putting the transcript and speaker labels together."
        case .completed: "Your transcript is ready."
        }
    }
}

/// The notes editor and its save error. Without `fillsHeight` it has a fixed height, so inside a
/// ScrollView it scrolls internally instead of growing the page.
private struct MeetingNotesPane: View {
    @ObservedObject var notes: MeetingNotesModel
    let minHeight: CGFloat
    var fillsHeight = false

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            MeetingMarkdownEditor(text: self.$notes.text, documentID: self.notes.sessionID)
                .frame(minHeight: self.minHeight, idealHeight: self.minHeight, maxHeight: self.fillsHeight ? .infinity : self.minHeight)
            if let saveError = self.notes.saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A labelled, fixed-height notes editor for canvases that scroll.
private struct MeetingNotesSection: View {
    let notes: MeetingNotesModel

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text("Notes")
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.secondaryText)
                .accessibilityAddTraits(.isHeader)
            MeetingNotesPane(notes: self.notes, minHeight: 200)
        }
    }
}

/// Observes the notes so typing re-renders only this button, not the whole result canvas.
private struct MeetingDocumentCopyButton: View {
    @ObservedObject var notes: MeetingNotesModel
    let copiesNotes: Bool
    let canCopyTranscript: Bool
    let copied: Bool
    let action: () -> Void

    var body: some View {
        let subject = self.copiesNotes ? "notes" : "transcript"
        Button(action: self.action) {
            MeetingDocumentActionLabel(title: self.copied ? "Copied" : "Copy", symbol: self.copied ? "checkmark" : "doc.on.doc")
        }
        .meetingGlassAction()
        .disabled(self.copiesNotes ? MeetingSession.normalizedNotes(self.notes.text) == nil : !self.canCopyTranscript)
        .help("Copy \(subject)")
        .accessibilityLabel(self.copied ? "\(subject.capitalized) copied" : "Copy \(subject)")
    }
}

/// Escape also dismisses: viewing a past meeting is a detail view, not a mode.
private struct MeetingCloseTranscriptButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: self.action) {
            MeetingDocumentActionLabel(title: "Close", symbol: "xmark")
        }
        .meetingGlassAction()
        .keyboardShortcut(.cancelAction)
        .help("Close this transcript")
        .accessibilityLabel("Close transcript")
    }
}

/// The same label box gives Button and Menu identical native control geometry.
private struct MeetingDocumentActionLabel: View {
    let title: String
    var symbol: String? = nil
    var disclosure = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            if let symbol {
                Image(systemName: symbol).frame(width: 14, height: 14)
            }
            Text(self.title)
            if self.disclosure {
                Image(systemName: "chevron.down")
                    .font(self.theme.typography.captionSmall)
                    .frame(width: 10, height: 14)
            }
        }
        .font(self.theme.typography.bodySmallStrong)
        .frame(height: 20)
        .contentShape(Rectangle())
    }
}

struct MeetingResultCanvas: View {
    let session: MeetingSession
    let isQuiescent: Bool
    let canUndo: Bool
    let notes: MeetingNotesModel
    @State private var showsProbableEchoes = false
    @StateObject private var playback = MeetingSegmentPlayback()
    let onCopyTranscript: (MeetingSession, Bool) -> Void
    let onExportTranscript: (MeetingSession, MeetingTranscriptExportFormat, Bool) -> Void
    let onReassignSegment: (MeetingTranscriptSegmentID, SessionSpeakerID) -> Void
    var onEditTranscriptSegment: (MeetingTranscriptSegmentID, String, Int) async -> String? = { _, _, _ in "Transcript editing is unavailable." }
    let onNameUnknownSegment: (MeetingTranscriptSegmentID, String) -> Void
    let onUndo: () async -> Bool
    let onRenameSession: (String) -> Void
    /// Nil where this macOS has no on-device model.
    var onAutoGenerateTitle: (() -> Void)? = nil
    var isGeneratingTitle = false
    let onRetranscribe: (String) -> Void
    let onAssignSpeakers: (MeetingSpeakerEdits) async -> String?
    let onClose: (() -> Void)?
    var isRetranscribing = false
    /// Opens FluidMeet settings on Integrations, so adding an agent is one step from any meeting.
    var onOpenIntegrations: (() -> Void)? = nil
    var resumesSummary = false
    var resumesNotes = false

    @Environment(\.theme) private var theme
    @Environment(\.undoManager) private var undoManager
    @StateObject private var correctionUndo = MeetingCorrectionUndoRegistration()
    @State private var pendingEditedSegment: MeetingTranscriptSegment?
    @State private var pendingNameUnknownSegmentID: MeetingTranscriptSegmentID?
    @State private var pendingUnknownSpeakerName = ""
    @State private var isRenamingSession = false
    @State private var pendingRenameSessionText = ""
    @State private var isChoosingRetranscriptionLanguage = false
    @State private var retranscriptionLanguageCode = "en"
    @State private var isShowingAssignSpeakers = false
    @State private var assignSpeakersFocus: SessionSpeakerID?
    @State private var copied = false
    @State private var copyRevision = 0
    @State private var documentSection: MeetingDocumentSection = .transcript
    @State private var isTitleScrolledOff = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Naming is reached by clicking a speaker's name, so the sheet opens on the one clicked.
    private func presentAssignSpeakers(focusing speakerID: SessionSpeakerID?) {
        guard self.isQuiescent, !self.session.activeSpeakers.isEmpty else { return }
        self.assignSpeakersFocus = speakerID
        self.isShowingAssignSpeakers = true
    }

    private var speakerNames: [SessionSpeakerID: String] {
        Dictionary(uniqueKeysWithValues: self.session.activeSpeakers.map { ($0.id, $0.displayName) })
    }

    private func chipTint(for speaker: MeetingSessionSpeaker) -> Color? {
        speaker.isLocalUser ? self.theme.palette.accent : self.speakerTints[speaker.id]
    }

    private var speakerTints: [SessionSpeakerID: Color] {
        MeetingSpeakerPalette.tints(for: self.session.activeSpeakers)
    }

    private var canPlayAudio: Bool {
        self.session.retention.audioDeletedAt == nil && self.session.hasFinalizedAudio && self.isQuiescent
    }

    private var hasEchoSegments: Bool {
        self.session.transcriptSegments.contains(where: \.isEcho)
    }

    /// Single projection so shown and copied never disagree.
    private func visibleSegments(sorted: [MeetingTranscriptSegment]) -> [MeetingTranscriptSegment] {
        self.showsProbableEchoes ? sorted : sorted.filter { !$0.isEcho }
    }

    /// Sorted once with per-row display state — no per-row re-sorting. Compares the resolved
    /// displayed label (not the raw speaker id) so consecutive nil-speaker rows in different
    /// attribution states — e.g. `unassigned` then `timingUncertain` — each still show a label.
    private func rows(
        for visibleSegments: [MeetingTranscriptSegment]
    ) -> [(segment: MeetingTranscriptSegment, showsLabel: Bool, isLocal: Bool)] {
        let speakerNames = self.speakerNames
        var previousLabelIdentity: String?
        return visibleSegments.map { segment in
            let labelIdentity = MeetingTranscriptExporter.speakerLabelIdentity(
                for: segment,
                in: self.session,
                speakerNames: speakerNames
            )
            let showsLabel = labelIdentity != previousLabelIdentity
            previousLabelIdentity = labelIdentity
            return (segment, showsLabel, self.isLocalSegment(segment))
        }
    }

    var body: some View {
        let speakerNames = self.speakerNames
        let sorted = self.session.transcriptSegments.sorted { $0.start.seconds < $1.start.seconds }
        let visibleSegments = self.visibleSegments(sorted: sorted)
        let visibleSpeakerIDs = Set(visibleSegments.compactMap(\.speakerID))
        let activeSpeakers = self.session.activeSpeakers.filter { visibleSpeakerIDs.contains($0.id) }
        let rows = self.rows(for: visibleSegments)
        // One scroller preserves a readable document at short window heights.
        FluidScrollView {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xxl) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
                    self.documentHeader(hasText: !visibleSegments.isEmpty)
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).maxY < 0 } action: { self.isTitleScrolledOff = $0 }
                    MeetingDocumentTabs(selection: self.$documentSection)
                }

                switch self.documentSection {
                case .summary:
                    if let chapters = self.session.chapters, !chapters.isEmpty {
                        MeetingChaptersOverviewCard(chapters: chapters)
                    }
                    MeetingSummaryView(session: self.session, isQuiescent: self.isQuiescent)
                        .id(self.session.id)
                case .notes:
                    MeetingNotesPane(notes: self.notes, minHeight: 320)
                        .accessibilityIdentifier("meeting-result-notes")
                case .transcript, .captions:
                    if let chapters = self.session.chapters, !chapters.isEmpty {
                        MeetingChaptersOverviewCard(chapters: chapters)
                    }
                    if let warning = self.session.microphoneEchoWarning {
                        MeetingAudioTranscriptNotice(
                            text: "Some audio may have an echo.",
                            detail: warning,
                            isSubtle: true
                        )
                    }
                    if self.session.hasIncompleteTranscriptCoverage {
                        MeetingAudioTranscriptNotice(text: "Transcription may be incomplete.")
                    }
                    LazyVStack(alignment: .leading, spacing: self.theme.metrics.spacing.xxl, pinnedViews: [.sectionHeaders]) {
                        Section {
                            if !activeSpeakers.isEmpty, self.session.state == .completed,
                               let note = Self.speakerAccuracyNote(speakerCount: self.session.activeSpeakers.count)
                            {
                                self.speakerAccuracyNoteView(note, speakerCount: self.session.activeSpeakers.count)
                                    // Cancels the stack spacing so the note stays attached to the strip, as before pinning.
                                    .padding(.top, -self.theme.metrics.spacing.xxl)
                            }
                            if let errorMessage = self.playback.errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.triangle")
                                    .font(self.theme.typography.caption)
                                    .foregroundStyle(self.theme.palette.warning)
                            }
                            if visibleSegments.isEmpty {
                                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                                    Text("No transcript text")
                                        .font(self.theme.typography.bodyStrong)
                                        .foregroundStyle(self.theme.palette.primaryText)
                                    Text(self.emptyTranscriptDescription)
                                        .font(self.theme.typography.body)
                                        .foregroundStyle(self.theme.palette.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.vertical, self.theme.metrics.spacing.sm)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(rows, id: \.segment.id) { row in
                                    MeetingTranscriptSegmentRow(
                                        segment: row.segment,
                                        speakerName: MeetingTranscriptExporter.speakerLabel(
                                            for: row.segment,
                                            in: self.session,
                                            speakerNames: speakerNames
                                        ),
                                        speakerTint: row.segment.speakerID.flatMap { self.speakerTints[$0] },
                                        onNameUnknown: {
                                            self.pendingNameUnknownSegmentID = row.segment.id
                                            self.pendingUnknownSpeakerName = ""
                                        },
                                        onRenameSpeaker: { self.presentAssignSpeakers(focusing: row.segment.speakerID) },
                                        isLocalUser: row.isLocal,
                                        reassignTargets: activeSpeakers.filter { $0.id != row.segment.speakerID },
                                        isQuiescent: self.isQuiescent,
                                        onReassign: { speakerID in self.onReassignSegment(row.segment.id, speakerID) },
                                        canPlayAudio: self.canPlayAudio,
                                        isAudioExpanded: self.playback.activeSegmentID == row.segment.id,
                                        playback: self.playback,
                                        isLoadingAudio: self.playback.activeSegmentID == row.segment.id && self.playback.isLoading,
                                        onPlayAudio: { self.playback.toggle(sessionID: self.session.id, segmentID: row.segment.id) },
                                        isEditingText: self.isQuiescent && self.pendingEditedSegment?.id == row.segment.id,
                                        onEditText: { if self.isQuiescent { self.pendingEditedSegment = row.segment } },
                                        onSaveText: { text in
                                            guard let editing = self.pendingEditedSegment, editing.id == row.segment.id else {
                                                return "This paragraph is no longer being edited."
                                            }
                                            let error = await self.onEditTranscriptSegment(editing.id, text, editing.revision)
                                            if error == nil, self.pendingEditedSegment?.id == editing.id {
                                                self.pendingEditedSegment = nil
                                            }
                                            return error
                                        },
                                        onCancelEditText: {
                                            if self.pendingEditedSegment?.id == row.segment.id { self.pendingEditedSegment = nil }
                                        }
                                    )
                                }
                            }
                        } header: {
                            if !activeSpeakers.isEmpty {
                                self.speakerStrip(activeSpeakers, showsCompactTitle: self.isTitleScrolledOff)
                                    .padding(.vertical, self.theme.metrics.spacing.sm)
                                    .background(self.theme.palette.windowBackground)
                                    .overlay(alignment: .bottom) {
                                        Rectangle()
                                            .fill(self.theme.palette.separator)
                                            .frame(height: 1)
                                            .opacity(self.isTitleScrolledOff ? 1 : 0)
                                            .accessibilityHidden(true)
                                    }
                                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.isTitleScrolledOff)
                            }
                        }
                    }
                    .padding(.bottom, self.theme.metrics.spacing.xxl)
                }
            }
            .fluidPageContent()
        }
        .id(self.session.id)
        .onAppear { self.refreshUndoRegistration() }
        .onDisappear {
            self.playback.stop()
            self.correctionUndo.detach()
        }
        .onChange(of: self.canRegisterUndo) { _, _ in self.refreshUndoRegistration() }
        .onChange(of: self.session.updatedAt) { _, _ in self.refreshUndoRegistration() }
        .onChange(of: self.undoManager) { _, _ in self.refreshUndoRegistration() }
        .onChange(of: self.session.id) { _, _ in
            self.playback.stop()
            self.pendingEditedSegment = nil
            self.refreshUndoRegistration()
        }
        .onChange(of: self.session.retention.audioDeletedAt) { _, _ in self.playback.stop() }
        .onChange(of: self.isQuiescent) { _, value in if !value { self.playback.stop() } }
        .onChange(of: self.documentSection) { _, _ in
            self.playback.stop()
            self.copied = false
            // A summary generated right after typing must see the last keystrokes.
            self.notes.flush()
        }
        // The sheet plays samples through the same player; never leave a row player open behind or after it.
        .onChange(of: self.isShowingAssignSpeakers) { _, _ in self.playback.stop() }
        .onChange(of: self.showsProbableEchoes) { _, _ in self.playback.stop() }
        .task(id: self.copyRevision) {
            guard self.copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self.copied = false
        }
        .alert(
            "Name Unknown Speaker",
            isPresented: Binding(
                get: { self.pendingNameUnknownSegmentID != nil },
                set: { if !$0 { self.pendingNameUnknownSegmentID = nil } }
            )
        ) {
            TextField("Speaker name", text: self.$pendingUnknownSpeakerName)
            Button("Cancel", role: .cancel) { self.pendingNameUnknownSegmentID = nil }
            Button("Save") {
                if let segmentID = self.pendingNameUnknownSegmentID {
                    self.onNameUnknownSegment(segmentID, self.pendingUnknownSpeakerName)
                }
                self.pendingNameUnknownSegmentID = nil
            }
        } message: {
            Text("This name applies only to this transcript turn.")
        }
        .alert("Rename Meeting", isPresented: self.$isRenamingSession) {
            TextField("Meeting title", text: self.$pendingRenameSessionText)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { self.onRenameSession(self.pendingRenameSessionText) }
        } message: {
            Text("Enter a new title for this meeting.")
        }
        .sheet(isPresented: self.$isChoosingRetranscriptionLanguage) {
            MeetingRetranscriptionLanguageSheet(
                languages: MeetingRetranscriptionLanguage.choices,
                currentLanguageCode: self.session.languageCode,
                selection: self.$retranscriptionLanguageCode,
                isBusy: self.isRetranscribing,
                onCancel: { self.isChoosingRetranscriptionLanguage = false },
                onConfirm: {
                    let languageCode = self.retranscriptionLanguageCode
                    self.isChoosingRetranscriptionLanguage = false
                    self.onRetranscribe(languageCode)
                }
            )
        }
        // Prevents an echo toggle left on for one meeting from leaking into the next.
        .onChange(of: self.session.id, initial: true) { _, _ in
            self.documentSection = self.resumesSummary ? .summary : self.resumesNotes ? .notes : .transcript
            self.copied = false
            self.showsProbableEchoes = false
            self.isShowingAssignSpeakers = false
            self.pendingNameUnknownSegmentID = nil
            self.isTitleScrolledOff = false
        }
        .sheet(isPresented: self.$isShowingAssignSpeakers) {
            MeetingAssignSpeakersSheet(
                speakers: self.session.activeSpeakers,
                quotesBySpeaker: Dictionary(uniqueKeysWithValues: self.session.activeSpeakers.map {
                    ($0.id, MeetingAssignSpeakersQuoteSource.sampleQuotes(for: $0.id, in: self.session.transcriptSegments))
                }),
                audioPlayback: self.canPlayAudio ? (self.playback, self.session.id) : nil,
                tints: self.speakerTints,
                accentColor: self.theme.palette.accent,
                focusedSpeakerID: self.assignSpeakersFocus,
                session: self.session,
                onSave: self.onAssignSpeakers,
                onCancel: { self.isShowingAssignSpeakers = false }
            )
        }
    }

    /// Actions sit beside the title so the header has no empty corner above the tabs.
    private func documentHeader(hasText: Bool) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.lg) {
                MeetingDocumentTitle(title: self.session.displayTitle)
                    .editableTitle(
                        self.session.displayTitle,
                        id: String(describing: self.session.id),
                        enabled: self.isQuiescent,
                        editorFont: .system(.largeTitle, design: .serif).weight(.medium),
                        menuAction: self.autoGenerateTitleAction,
                        onRename: self.onRenameSession
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                FluidGlassControlGroup {
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        self.transcriptActions(hasText: hasText)
                    }
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                self.meetingMetadata
                if let event = self.session.calendarLink?.event {
                    MeetingInviteeLine(event: event)
                }
            }
            if self.session.state != .completed { self.documentStatus }
        }
    }

    private var documentStatus: some View {
        Label(self.statusText, systemImage: self.statusIcon)
            .font(self.theme.typography.caption)
            .foregroundStyle(self.statusColor)
            .fixedSize()
    }

    /// Diarization stays dependable up to this many voices; beyond it, speakers merge or split.
    static let reliableSpeakerLimit = 8

    /// Uses the same count as the history row, so both places describe the same number.
    static func speakerAccuracyNote(speakerCount: Int) -> String? {
        guard speakerCount > 0 else { return nil }
        guard speakerCount > self.reliableSpeakerLimit else {
            return "Speaker labels are automatic. Name speakers above; use Edit on a paragraph to fix its text."
        }
        return "\(speakerCount) speakers found. Above \(self.reliableSpeakerLimit), labels are less reliable: one person may show up twice, or two people as one."
    }

    private func speakerAccuracyNoteView(_ note: String, speakerCount: Int) -> some View {
        Label {
            Text(note).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: speakerCount > Self.reliableSpeakerLimit ? "exclamationmark.circle" : "info.circle")
        }
        .font(self.theme.typography.caption)
        .foregroundStyle(self.theme.palette.tertiaryText)
        .accessibilityElement(children: .combine)
    }

    private func speakerStrip(_ speakers: [MeetingSessionSpeaker], showsCompactTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    // Collapses to zero width while hidden, so "Speakers" keeps its place; the row's height never changes.
                    HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.sm) {
                        Text(self.session.title)
                            .font(.system(.headline, design: .serif))
                            .foregroundStyle(self.theme.palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("·")
                            .font(self.theme.typography.caption)
                            .foregroundStyle(self.theme.palette.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.trailing, self.theme.metrics.spacing.sm)
                    .frame(maxWidth: showsCompactTitle ? nil : 0, alignment: .leading)
                    .clipped()
                    .opacity(showsCompactTitle ? 1 : 0)
                    .accessibilityHidden(!showsCompactTitle)
                    Text("Speakers")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.tertiaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Edit speakers", systemImage: "pencil") {
                    self.presentAssignSpeakers(focusing: nil)
                }
                .fluidGlassAction()
                .disabled(!self.isQuiescent)
            }
            FluidScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: self.theme.metrics.spacing.lg) {
                    ForEach(speakers) { speaker in
                        MeetingSpeakerChip(
                            title: self.displayName(for: speaker),
                            systemImage: speaker.isLocalUser
                                ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                            tint: self.chipTint(for: speaker) ?? self.theme.palette.primaryText,
                            action: { self.presentAssignSpeakers(focusing: speaker.id) }
                        )
                        .disabled(!self.isQuiescent)
                    }
                }
                .padding(.vertical, self.theme.metrics.spacing.xs)
            }
        }
    }

    @ViewBuilder private func transcriptActions(hasText: Bool) -> some View {
        // Copy follows the open tab, so the Notes tab needs no second Copy button.
        let copiesNotes = self.documentSection == .notes
        MeetingDocumentCopyButton(
            notes: self.notes,
            copiesNotes: copiesNotes,
            canCopyTranscript: hasText && self.documentSection == .transcript,
            copied: self.copied
        ) {
            if copiesNotes {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(self.notes.text, forType: .string)
            } else {
                self.onCopyTranscript(self.session, self.showsProbableEchoes)
            }
            self.copied = true
            self.copyRevision += 1
        }
        Menu {
            Menu("Export", systemImage: "square.and.arrow.up") {
                Button("Text…") { self.onExportTranscript(self.session, .text, self.showsProbableEchoes) }
                Button("Markdown…") { self.onExportTranscript(self.session, .markdown, self.showsProbableEchoes) }
                Button("JSON…") { self.onExportTranscript(self.session, .json, self.showsProbableEchoes) }
            }
            .disabled(!hasText || self.documentSection != .transcript)
            Divider()
            self.renameMeetingAction
            if let autoGenerateTitle = self.autoGenerateTitleAction {
                autoGenerateTitle.button
            }
            Button("Redo transcript…", systemImage: "arrow.clockwise") {
                self.retranscriptionLanguageCode = self.session.languageCode
                self.isChoosingRetranscriptionLanguage = true
            }
            .disabled(!self.isQuiescent || !self.session.hasRetryableAudio || self.isRetranscribing)
            if self.hasEchoSegments {
                Divider()
                Toggle("Show probable echo", isOn: self.$showsProbableEchoes)
            }
            if let onOpenIntegrations {
                Divider()
                Button("Integrations…", systemImage: "link", action: onOpenIntegrations)
            }
            if let onClose {
                Divider()
                Button("Close transcript", systemImage: "xmark", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        } label: {
            MeetingDocumentActionLabel(title: "More", disclosure: true)
        }
        .fluidGlassMenuAction()
        .meetingHoverFeedback()
        .help("More transcript actions")
        .accessibilityLabel("More transcript actions")
    }

    private var autoGenerateTitleAction: EditableTitleMenuAction? {
        self.onAutoGenerateTitle.map {
            .autoGenerateTitle(isGenerating: self.isGeneratingTitle, isEnabled: self.isQuiescent, action: $0)
        }
    }

    private var renameMeetingAction: some View {
        Button("Rename meeting…", systemImage: "pencil") {
            self.pendingRenameSessionText = self.session.title
            self.isRenamingSession = true
        }
        .disabled(!self.isQuiescent)
    }

    private var canRegisterUndo: Bool {
        self.canUndo && self.isQuiescent && self.documentSection == .transcript
            && self.pendingEditedSegment == nil
            && self.pendingNameUnknownSegmentID == nil && !self.isRenamingSession
            && !self.isShowingAssignSpeakers
    }

    private func refreshUndoRegistration() {
        self.correctionUndo.refresh(
            manager: self.undoManager,
            sessionID: self.session.id,
            isEnabled: self.canRegisterUndo,
            action: self.onUndo
        )
    }

    private func displayName(for speaker: MeetingSessionSpeaker) -> String {
        guard speaker.isLocalUser,
              speaker.displayName.caseInsensitiveCompare("You") != .orderedSame
        else {
            return speaker.displayName
        }
        return "\(speaker.displayName) (You)"
    }

    /// Only explicitly persisted legacy ownership metadata receives the local-user treatment.
    private func isLocalSegment(_ segment: MeetingTranscriptSegment) -> Bool {
        guard let speakerID = segment.speakerID,
              let speaker = self.session.speakers.first(where: { $0.id == speakerID })
        else { return false }
        return speaker.isLocalUser
    }

    private var meetingMetadata: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            Text(self.session.startedAt.formatted(date: .abbreviated, time: .omitted))
                .fixedSize()
                .help(self.session.startedAt.formatted(date: .complete, time: .shortened))
            Text("·").accessibilityHidden(true)
            Label(Self.durationText(self.session.duration), systemImage: "clock")
                .fixedSize()
            Text("·").accessibilityHidden(true)
            Label(self.sourceName, systemImage: self.session.mode.capturesComputerAudio ? "macwindow" : "person.2")
                .lineLimit(1)
                .help("\(self.sourceName)\nMicrophone: \(self.session.selectedMicrophone.displayName)")
            Text("·").accessibilityHidden(true)
            Label(self.transcriptLanguageName, systemImage: "globe")
                .lineLimit(1)
                .help("Transcript language")
        }
        .font(self.theme.typography.caption)
        .foregroundStyle(self.theme.palette.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(self.session.startedAt.formatted(date: .abbreviated, time: .shortened)), " +
                "\(Self.durationText(self.session.duration)), \(self.sourceName), " +
                "microphone: \(self.session.selectedMicrophone.displayName), " +
                "language: \(self.transcriptLanguageName)"
        )
    }

    private var transcriptLanguageName: String {
        MeetingRetranscriptionLanguage.displayName(for: self.session.languageCode)
    }

    private var sourceName: String {
        self.session.captureSourceName
    }

    private var emptyTranscriptDescription: String {
        if self.hasEchoSegments, !self.showsProbableEchoes {
            return "All transcript turns are marked as probable echo. Choose Show probable echo from the More menu to view them."
        }
        if self.session.retention.audioDeletedAt != nil {
            return "No transcript text is available. The captured audio has been deleted."
        }
        if self.session.hasRetryableAudio {
            return "No transcript text is available. The captured audio is saved on this Mac."
        }
        if self.session.hasFinalizedAudio {
            return "No transcript text is available. Some captured audio is saved on this Mac."
        }
        return "There is no transcript text or saved audio available for this meeting."
    }

    private var statusText: String {
        switch self.session.state {
        case .completed: "Completed"
        case .failed: "Failed"
        case .interrupted: "Interrupted"
        case .processing: "Processing"
        case .recording, .recordingDegraded, .preparing, .stopping: "Recording"
        }
    }

    private var statusIcon: String {
        switch self.session.state {
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .interrupted: "exclamationmark.circle.fill"
        case .processing: "ellipsis.circle.fill"
        case .recording, .recordingDegraded, .preparing, .stopping: "record.circle.fill"
        }
    }

    private var statusColor: Color {
        switch self.session.state {
        case .completed: self.theme.palette.success
        case .failed: Color(nsColor: .systemRed)
        case .interrupted: self.theme.palette.warning
        case .processing: self.theme.palette.accent
        case .recording, .recordingDegraded, .preparing, .stopping: self.theme.palette.warning
        }
    }

    private static func durationText(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

struct MeetingFailureCanvas: View {
    let session: MeetingSession?
    let message: String
    let isRetrying: Bool
    let onRetrySession: (MeetingSession) -> Void
    let onRevealAudio: (MeetingSession) -> Void
    let onRecordAgain: (MeetingSession) -> Void
    let onClose: (() -> Void)?
    let notes: MeetingNotesModel

    @Environment(\.theme) private var theme

    private var hasRecoverableAudio: Bool {
        self.session?.hasRetryableAudio == true
    }

    private var title: String {
        guard let session else { return "Meeting setup failed" }
        let lastFailureDomain = session.failures.last?.domain
        if lastFailureDomain == .processing ||
            (session.state == .interrupted && !session.processingAttempts.isEmpty)
        {
            return session.state == .interrupted
                ? "Meeting transcription was interrupted"
                : "Meeting transcription failed"
        }
        if self.hasRecoverableAudio {
            return session.state == .interrupted
                ? "Meeting recording was interrupted"
                : "Meeting recording failed"
        }
        return "Meeting setup failed"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            HStack(spacing: self.theme.metrics.spacing.lg) {
                Label(self.title, systemImage: "exclamationmark.circle")
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let onClose {
                    FluidGlassControlGroup {
                        MeetingCloseTranscriptButton(action: onClose)
                    }
                }
            }
            MeetingDocumentTitle(title: self.session?.title ?? "Recording setup")
            Divider()
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
                Text(self.message)
                    .font(self.theme.typography.body)
                    .foregroundStyle(self.theme.palette.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if self.hasRecoverableAudio {
                    Label {
                        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                            Text("Your captured audio is preserved")
                                .font(self.theme.typography.bodyStrong)
                            Text("Retry transcription, or open the audio files on this Mac.")
                                .font(self.theme.typography.caption)
                                .foregroundStyle(self.theme.palette.secondaryText)
                        }
                    } icon: {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(self.theme.palette.success)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            FluidGlassControlGroup {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: self.theme.metrics.spacing.sm) { self.recoveryActions }
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) { self.recoveryActions }
                }
            }
            if self.session != nil {
                MeetingNotesSection(notes: self.notes)
                    .accessibilityIdentifier("meeting-failure-notes")
            }
        }
    }

    @ViewBuilder
    private var recoveryActions: some View {
        if let session, self.hasRecoverableAudio {
            Button(action: { self.onRetrySession(session) }) {
                if self.isRetrying {
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Retrying…")
                    }
                } else {
                    Label("Retry transcription", systemImage: "arrow.clockwise")
                }
            }
            .meetingGlassAction(prominent: true)
            .disabled(self.isRetrying)
            Button("Show audio", systemImage: "folder", action: { self.onRevealAudio(session) })
                .meetingGlassAction()
        }
        if let session {
            Button("Record again", systemImage: "arrow.counterclockwise.circle") {
                self.onRecordAgain(session)
            }
            .meetingGlassAction(prominent: !self.hasRecoverableAudio)
            .disabled(self.isRetrying)
        }
    }
}

private struct MeetingAudioTranscriptNotice: View {
    let text: String
    var detail: String? = nil
    var isSubtle = false
    @Environment(\.theme) private var theme

    var body: some View {
        Label(self.text, systemImage: self.isSubtle ? "info.circle" : "exclamationmark.triangle")
            .font(self.theme.typography.caption)
            .foregroundStyle(self.isSubtle ? self.theme.palette.secondaryText : self.theme.palette.warning)
            .fixedSize(horizontal: false, vertical: true)
            .help(self.detail ?? self.text)
    }
}

private struct MeetingTrackHealthRow: View {
    let title: String
    let systemImage: String
    let health: MeetingTrackHealth

    @Environment(\.theme) private var theme

    private var statusText: String {
        switch self.health.status {
        case .waiting: return "Waiting for audio"
        case .healthy: return "Receiving audio"
        case .degraded: return self.health.detail ?? "Audio source degraded"
        case .unavailable: return self.health.detail ?? "Audio source unavailable"
        case .stopped: return "Stopped"
        }
    }

    private var statusColor: Color {
        switch self.health.status {
        case .healthy: self.theme.palette.success
        case .degraded, .unavailable: self.theme.palette.warning
        case .waiting, .stopped: self.theme.palette.secondaryText
        }
    }

    private var statusIcon: String {
        switch self.health.status {
        case .healthy: "checkmark.circle.fill"
        case .degraded, .unavailable: "exclamationmark.circle.fill"
        case .waiting: "ellipsis.circle"
        case .stopped: "stop.circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Label(self.title, systemImage: self.systemImage)
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize()
                ProgressView(value: min(max(Double(self.health.level), 0), 1))
                    .progressViewStyle(.linear)
                    .frame(width: 44)
                    .accessibilityLabel("\(self.title) level")
                Image(systemName: self.statusIcon)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.statusColor)
                    .accessibilityLabel(self.statusText)
            }
            if self.health.status == .degraded || self.health.status == .unavailable {
                Text(self.statusText)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("\(self.title): \(self.statusText)")
    }
}

private struct MeetingSpeakerChip: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    @Environment(\.theme) private var theme
    var body: some View {
        Button(action: self.action) {
            HStack(spacing: self.theme.metrics.spacing.xs) {
                Label(self.title, systemImage: self.systemImage)
                Image(systemName: "chevron.right")
                    .font(.fluidSystem(size: 9, weight: .semibold))
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
            .font(self.theme.typography.captionStrong)
            .foregroundStyle(self.tint)
        }
        .buttonStyle(.borderless)
        .meetingHoverFeedback()
        .help("Edit speaker names")
        .accessibilityLabel("Edit speaker name: \(self.title)")
    }
}

private struct MeetingTranscriptSegmentRow: View {
    let segment: MeetingTranscriptSegment
    let speakerName: String
    let speakerTint: Color?
    let onNameUnknown: () -> Void
    let onRenameSpeaker: () -> Void
    let isLocalUser: Bool
    let reassignTargets: [MeetingSessionSpeaker]
    let isQuiescent: Bool
    let onReassign: (SessionSpeakerID) -> Void
    let canPlayAudio: Bool
    let isAudioExpanded: Bool
    let playback: MeetingSegmentPlayback
    let isLoadingAudio: Bool
    let onPlayAudio: () -> Void
    let isEditingText: Bool
    let onEditText: () -> Void
    let onSaveText: (String) async -> String?
    let onCancelEditText: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: self.theme.metrics.spacing.lg) {
            Text(MeetingTranscriptExporter.timestampText(self.segment.start.seconds))
                .font(self.theme.typography.codeCaption)
                .foregroundStyle(self.theme.palette.secondaryText)
                .frame(width: 58, alignment: .leading)
                .frame(height: 28)
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    self.speakerLabel
                    Spacer(minLength: self.theme.metrics.spacing.md)
                    if self.segment.speakerID == nil {
                        Menu {
                            ForEach(self.reassignTargets) { target in
                                Button(target.displayName) {
                                    self.playback.stop()
                                    self.onReassign(target.id)
                                }
                            }
                            Divider()
                            Button("New speaker…", action: self.onNameUnknown)
                        } label: {
                            Label("Assign speaker", systemImage: "tag")
                        }
                        .fluidGlassAction()
                        .disabled(!self.isQuiescent || self.isEditingText)
                        .help("Tag this unknown paragraph with a speaker")
                        .accessibilityLabel("Assign speaker to unknown paragraph")
                    }
                    Button("Edit", systemImage: "pencil", action: self.beginEditing)
                        .fluidGlassAction()
                        .disabled(!self.isQuiescent || self.isEditingText)
                        .help("Edit this paragraph's text")
                        .accessibilityLabel("Edit text for \(self.speakerName)'s paragraph")
                    Button {
                        if self.isAudioExpanded { self.playback.stop() } else { self.onPlayAudio() }
                    } label: {
                        Label(self.isAudioExpanded ? "Close" : "Audio", systemImage: self.isAudioExpanded ? "xmark" : "play.fill")
                            .frame(minWidth: 54)
                    }
                    .fluidGlassAction()
                    .disabled(!self.canPlayAudio && !self.isAudioExpanded)
                    .help(self.isAudioExpanded ? "Close audio player" : (self.canPlayAudio ? "Play this speaker chunk" : "Audio unavailable"))
                    .accessibilityLabel(self.isAudioExpanded ? "Close audio player" : "Play audio chunk for \(self.speakerName)")
                }
                .frame(minHeight: 28)
                if self.isEditingText {
                    MeetingTranscriptTextEditor(
                        text: self.segment.text,
                        onSave: self.onSaveText,
                        onCancel: self.onCancelEditText
                    )
                } else {
                    Text(self.segment.text)
                        .font(self.theme.typography.body)
                        .foregroundStyle(self.theme.palette.primaryText)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture(count: 2).onEnded { self.beginEditing() })
                        .accessibilityAction(named: Text("Edit text")) { self.beginEditing() }
                }
                if self.segment.isEcho {
                    Text("Probable echo").font(self.theme.typography.caption).foregroundStyle(.secondary)
                }
                if self.isAudioExpanded {
                    MeetingSegmentAudioPlayer(playback: self.playback, isLoading: self.isLoadingAudio)
                        .frame(maxWidth: 360)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .opacity(self.segment.isEcho ? 0.6 : 1)
        .contextMenu {
            Button("Edit text", systemImage: "pencil") { self.beginEditing() }
                .disabled(!self.isQuiescent || self.isEditingText)
            if self.segment.speakerID == nil {
                Divider()
                ForEach(self.reassignTargets) { target in
                    Button("Assign to \(target.displayName)") {
                        self.playback.stop()
                        self.onReassign(target.id)
                    }
                    .disabled(!self.isQuiescent)
                }
            } else {
                Divider()
                Button("Rename \(self.speakerName)…", systemImage: "person.text.rectangle") { self.onRenameSpeaker() }
                    .disabled(!self.isQuiescent)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(MeetingTranscriptExporter.timestampText(self.segment.start.seconds)), \(self.speakerName), \(self.segment.text)"
        )
    }

    private func beginEditing() {
        guard self.isQuiescent else { return }
        self.playback.stop()
        self.onEditText()
    }

    private var speakerLabel: some View {
        Text(self.speakerName)
            .foregroundColor(self.nameColor)
            .fontWeight(.semibold)
            .font(self.theme.typography.bodySmallStrong)
    }

    private var nameColor: Color {
        if self.isLocalUser { return self.theme.palette.accent }
        return self.speakerTint ?? self.theme.palette.tertiaryText
    }
}

/// Inline paragraph editing: no sheet and no recording/model work. Keep the draft on save
/// failure; the caller holds the starting segment revision for stale-edit protection.
struct MeetingTranscriptTextEditor: View {
    let onSave: (String) async -> String?
    let onCancel: () -> Void
    @Environment(\.theme) private var theme
    @State private var text: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    init(text: String, onSave: @escaping (String) async -> String?, onCancel: @escaping () -> Void) {
        self._text = State(initialValue: text)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            TextField("Transcript text", text: self.$text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(self.theme.typography.body)
                .foregroundStyle(self.theme.palette.primaryText)
                .lineSpacing(5)
                .lineLimit(1...20)
                .padding(self.theme.metrics.spacing.sm)
                .background(self.theme.palette.cardBackground, in: RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm))
                .overlay {
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm)
                        .strokeBorder(self.theme.palette.accent.opacity(0.45), lineWidth: 1)
                }
                .focused(self.$isFocused)
                .disabled(self.isSaving)
                .accessibilityLabel("Edit transcript paragraph")
                .onSubmit { self.save() }
                .onKeyPress(.return) {
                    self.save()
                    return .handled
                }
                .onExitCommand { if !self.isSaving { self.onCancel() } }
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    self.isFocused = true
                }
            if let errorMessage {
                Text(errorMessage)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
            }
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Text("Enter to save · Escape to cancel")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                Spacer(minLength: 0)
                FluidGlassControlGroup {
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        Button("Cancel", action: self.onCancel)
                            .fluidGlassAction()
                            .disabled(self.isSaving)
                        Button(self.isSaving ? "Saving…" : "Save", action: self.save)
                            .fluidGlassAction(prominent: true)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(self.isSaving || self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        guard !self.isSaving, !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self.isSaving = true
        Task { @MainActor in
            self.errorMessage = await self.onSave(self.text)
            self.isSaving = false
            if self.errorMessage != nil { self.isFocused = true }
        }
    }
}

private struct MeetingRetranscriptionLanguageSheet: View {
    let languages: [VoiceEngineLanguage]
    let currentLanguageCode: String
    @Binding var selection: String
    let isBusy: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            Text("Redo transcript")
                .fluidText(.detailTitle)
            Text("Transcribe saved audio again with your latest saved replacements. Keep the current language or choose another. This replaces the transcript.")
                .fluidText(.body)
                .foregroundStyle(self.theme.look.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Menu {
                Picker("Language", selection: self.$selection) {
                    ForEach(self.languages) { language in
                        Text(language.displayName).tag(language.id)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(MeetingRetranscriptionLanguage.displayName(for: self.selection))
            }
            .fluidDropdownStyle(fillsWidth: true)
            .accessibilityLabel("Transcript language")
            .disabled(self.isBusy || self.languages.isEmpty)
            HStack {
                Button("Cancel", action: self.onCancel)
                    .meetingGlassAction()
                    .keyboardShortcut(.cancelAction)
                    .disabled(self.isBusy)
                Spacer()
                Button(self.isBusy ? "Transcribing…" : "Transcribe", action: self.onConfirm)
                    .meetingGlassAction(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        self.isBusy || !MeetingRetranscriptionLanguage.canRetranscribe(
                            selection: self.selection,
                            currentLanguageCode: self.currentLanguageCode,
                            allowsSameLanguage: true
                        )
                    )
            }
        }
        .padding(self.theme.metrics.spacing.xl)
        .frame(width: 460)
        .background(self.theme.look.sheet)
        .interactiveDismissDisabled(self.isBusy)
    }
}

/// Renders topic chapters with [mm:ss–mm:ss] spans and summaries inside a meeting view.
struct MeetingChaptersOverviewCard: View {
    let chapters: [MeetingChapter]

    @Environment(\.theme) private var theme
    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Button {
                self.isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: self.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.fluidSystem(size: 10, weight: .semibold))
                        .foregroundStyle(self.theme.palette.secondaryText)
                    Text("Chapters (\(self.chapters.count))")
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.theme.palette.primaryText)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if self.isExpanded {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    ForEach(self.chapters.sorted { $0.startSeconds < $1.startSeconds }) { chapter in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(FluidServeMeetings.timestampText(chapter.startSeconds))–\(FluidServeMeetings.timestampText(chapter.endSeconds))")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(self.theme.palette.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(self.theme.palette.primaryText.opacity(0.06))
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chapter.title)
                                    .font(self.theme.typography.bodyStrong)
                                    .foregroundStyle(self.theme.palette.primaryText)
                                if !chapter.summary.isEmpty {
                                    Text(chapter.summary)
                                        .font(self.theme.typography.caption)
                                        .foregroundStyle(self.theme.palette.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(self.theme.palette.elevatedCardBackground.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(self.theme.palette.separator.opacity(0.4), lineWidth: 1)
        )
    }
}
