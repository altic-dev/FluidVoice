import AppKit
import SwiftUI

struct MeetingHomeActions {
    let openMeeting: (MeetingSessionID) -> Void
    let startRecording: () -> Void
    let retry: (MeetingSessionID) -> Void
    let revealAudio: (MeetingSession) -> Void
    let exportAudio: (MeetingSession) -> Void
    let exportTranscript: (MeetingSession, MeetingTranscriptExportFormat) -> Void
    let requestAudioDeletion: (MeetingSessionID) -> Void
    let requestDeletion: (MeetingSessionID) -> Void
    let rename: (MeetingSessionID, String) -> Void
    let recordAgain: (MeetingSession) -> Void
    let openIntegrations: () -> Void
    let openSettings: () -> Void
    /// Nil where this macOS has no on-device model.
    var autoGenerateTitle: ((MeetingSessionID) -> Void)? = nil
    var assignFolders: ((MeetingSessionID, [String]) -> Void)? = nil
    var createFolder: ((String, [String]) -> Void)? = nil
}

extension EditableTitleMenuAction {
    /// Shown wherever Rename is offered for a finished meeting.
    static func autoGenerateTitle(isGenerating: Bool, isEnabled: Bool, action: @escaping () -> Void) -> Self {
        Self(
            title: isGenerating ? "Generating title…" : "Auto-generate title",
            systemImage: "apple.intelligence",
            isEnabled: isEnabled && !isGenerating,
            action: action
        )
    }
}

struct MeetingHomeList: View {
    let sessions: [MeetingSession]
    let historyErrorMessage: String?
    let actionErrorMessage: String?
    let isLoading: Bool
    let isQuiescent: Bool
    let canStartRecording: Bool
    let actions: MeetingHomeActions
    var titlesBeingGenerated: Set<MeetingSessionID> = []
    var folders: [MeetingFolder] = []

    @State private var renameSessionID: MeetingSessionID?
    @State private var renameDraft = ""
    @State private var searchText = ""
    @State private var selectedFolderFilter: String? = nil // nil = All, "unfiled" = Unfiled, else folder.id
    @State private var showCreateFolderSheet = false
    @State private var newFolderName = ""
    @State private var newFolderDomains = ""
    @ObservedObject private var calendarConnection = MeetingCalendarConnection.shared

    @Environment(\.theme) private var theme

    /// Row highlights extend past the text so it lines up with the header.
    private var rowOutset: CGFloat {
        self.theme.metrics.spacing.md
    }

    private var filteredSessions: [MeetingSession] {
        let folderFiltered: [MeetingSession]
        if let filter = self.selectedFolderFilter {
            if filter == "unfiled" {
                folderFiltered = self.sessions.filter { ($0.folderIDs ?? []).isEmpty }
            } else {
                folderFiltered = self.sessions.filter { ($0.folderIDs ?? []).contains(filter) }
            }
        } else {
            folderFiltered = self.sessions
        }
        let query = self.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return folderFiltered }
        return folderFiltered.filter { session in
            session.title.localizedCaseInsensitiveContains(query) ||
                session.capturedApplication?.displayName.localizedCaseInsensitiveContains(query) == true ||
                session.activeSpeakers.contains(where: { $0.displayName.localizedCaseInsensitiveContains(query) }) ||
                (session.folderNames ?? []).contains(where: { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    /// Sessions arrive newest-first, so a first-seen-order bucket walk keeps groups chronological.
    private var groupedSessions: [(key: String, sessions: [MeetingSession])] {
        let calendar = Calendar.current
        var order: [String] = []
        var buckets: [String: [MeetingSession]] = [:]
        for session in self.filteredSessions {
            let key = Self.dayLabel(for: session.startedAt, calendar: calendar)
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)
            }
            buckets[key]?.append(session)
        }
        return order.map { (key: $0, sessions: buckets[$0] ?? []) }
    }

    private static func dayLabel(for date: Date, calendar: Calendar) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day())
        if calendar.isDateInToday(date) { return "Today, \(day)" }
        if calendar.isDateInYesterday(date) { return "Yesterday, \(day)" }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }

    var body: some View {
        VStack(spacing: 0) {
            self.header
            self.content
        }
        .fluidPageColumn(.standard)
        .background(self.theme.palette.windowBackground)
        .alert("Rename Meeting", isPresented: Binding(
            get: { self.renameSessionID != nil },
            set: { if !$0 { self.renameSessionID = nil } }
        )) {
            TextField("Meeting title", text: self.$renameDraft)
            Button("Cancel", role: .cancel) { self.renameSessionID = nil }
            Button("Rename") {
                if self.isQuiescent, let id = self.renameSessionID,
                   self.sessions.contains(where: { $0.id == id })
                {
                    self.actions.rename(id, self.renameDraft)
                }
                self.renameSessionID = nil
            }
            .disabled(!self.isQuiescent || self.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("New Client Folder", isPresented: self.$showCreateFolderSheet) {
            TextField("Folder name (e.g. Acme Corp)", text: self.$newFolderName)
            TextField("Auto-match domains (comma-separated)", text: self.$newFolderDomains)
            Button("Cancel", role: .cancel) {
                self.newFolderName = ""
                self.newFolderDomains = ""
            }
            Button("Create") {
                let name = self.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                let domains = self.newFolderDomains
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                if !name.isEmpty {
                    self.actions.createFolder?(name, domains)
                }
                self.newFolderName = ""
                self.newFolderDomains = ""
            }
            .disabled(self.newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            MeetingCalendarConnectBanner(connection: self.calendarConnection)
            // Sits right above the list it searches.
            self.controlRow
            if !self.folders.isEmpty || self.actions.createFolder != nil {
                self.folderFilterBar
            }
            if let actionErrorMessage, !actionErrorMessage.isEmpty {
                Label(actionErrorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let historyErrorMessage, !self.sessions.isEmpty {
                Text(historyErrorMessage)
                    .font(.fluidSystem(.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, FluidPageLayout.inset)
        .padding(.top, FluidPageLayout.inset)
        .padding(.bottom, self.theme.metrics.spacing.md)
        .task { await self.calendarConnection.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await self.calendarConnection.refresh() }
        }
    }

    private var controlRow: some View {
        FluidListHeader(
            searchText: self.$searchText,
            total: self.sessions.count,
            itemName: "meeting",
            itemsName: "meetings",
            searchLeads: true
        ) {
            FluidGlassControlGroup {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Button(action: self.actions.startRecording) {
                        Label("Start recording", systemImage: "record.circle")
                    }
                    .meetingGlassAction(prominent: true)
                    .disabled(!self.canStartRecording)
                    .keyboardShortcut("n", modifiers: .command)

                    Button(action: self.actions.openSettings) {
                        Label("FluidMeet settings", systemImage: "gearshape")
                            .foregroundStyle(self.theme.palette.primaryText)
                    }
                    .labelStyle(.iconOnly)
                    .meetingGlassAction(circular: true)
                    .help("FluidMeet settings")
                    .accessibilityHint("Change the saved recording application, microphone, and meeting defaults")
                }
            }
            .fixedSize()
        }
    }

    private var folderFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: self.theme.metrics.spacing.xs) {
                self.folderPill(
                    title: "All",
                    count: self.sessions.count,
                    isSelected: self.selectedFolderFilter == nil
                ) {
                    self.selectedFolderFilter = nil
                }

                ForEach(self.folders) { folder in
                    let count = self.sessions.filter { ($0.folderIDs ?? []).contains(folder.id) }.count
                    self.folderPill(
                        title: folder.name,
                        count: count,
                        isSelected: self.selectedFolderFilter == folder.id
                    ) {
                        self.selectedFolderFilter = (self.selectedFolderFilter == folder.id) ? nil : folder.id
                    }
                }

                let unfiledCount = self.sessions.filter { ($0.folderIDs ?? []).isEmpty }.count
                self.folderPill(
                    title: "Unfiled",
                    count: unfiledCount,
                    isSelected: self.selectedFolderFilter == "unfiled"
                ) {
                    self.selectedFolderFilter = (self.selectedFolderFilter == "unfiled") ? nil : "unfiled"
                }

                if self.actions.createFolder != nil {
                    Button {
                        self.showCreateFolderSheet = true
                    } label: {
                        Label("New folder", systemImage: "folder.badge.plus")
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().strokeBorder(self.theme.palette.primaryText.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func folderPill(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Text("\(count)")
                    .foregroundStyle(isSelected ? self.theme.palette.primaryText.opacity(0.8) : self.theme.look.tertiaryText)
            }
            .fluidText(.label)
            .foregroundStyle(isSelected ? self.theme.palette.primaryText : self.theme.look.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(
                    isSelected
                        ? self.theme.palette.primaryText.opacity(0.14)
                        : self.theme.palette.primaryText.opacity(0.05)
                )
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var content: some View {
        if let historyErrorMessage, self.sessions.isEmpty {
            ContentUnavailableView(
                "History unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(historyErrorMessage)
            )
        } else if self.isLoading, self.sessions.isEmpty {
            ProgressView("Loading meetings…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if self.filteredSessions.isEmpty {
            ContentUnavailableView(
                self.searchText.isEmpty ? "No meetings yet" : "No matching meetings",
                systemImage: self.searchText.isEmpty ? "person.2.wave.2" : "magnifyingglass",
                description: Text(
                    self.searchText.isEmpty
                        ? "Completed meetings will appear here."
                        : "Try a different title, app, or speaker."
                )
            )
        } else {
            self.sessionList
        }
    }

    private var sessionList: some View {
        FluidScrollView {
            MeetingSessionStack(isShort: self.filteredSessions.count <= 40) {
                ForEach(self.groupedSessions, id: \.key) { group in
                    Section {
                        ForEach(group.sessions, content: self.row(for:))
                    } header: {
                        Text(group.key)
                            .fluidText(.sectionLabel)
                            .foregroundStyle(self.theme.look.tertiaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, self.rowOutset)
                            .padding(.top, self.theme.metrics.spacing.xl)
                            .padding(.bottom, self.theme.metrics.spacing.sm)
                    }
                }
            }
            .padding(.horizontal, FluidPageLayout.inset - self.rowOutset)
            .padding(.bottom, FluidPageLayout.inset)
        }
    }

    private func row(for session: MeetingSession) -> some View {
        MeetingHomeRow(
            session: session,
            isQuiescent: self.isQuiescent,
            onSelect: { self.actions.openMeeting(session.id) },
            onRetry: { self.actions.retry(session.id) },
            onRename: { self.actions.rename(session.id, $0) },
            onRecordAgain: { self.actions.recordAgain(session) },
            autoGenerateTitle: self.autoGenerateTitleAction(for: session)
        )
        .contextMenu { self.contextMenu(for: session) }
        .overlay(alignment: .topTrailing) {
            Menu { self.contextMenu(for: session) } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .meetingHoverFeedback()
            .accessibilityLabel("Actions for \(session.title)")
            .padding(self.theme.metrics.spacing.sm)
        }
    }

    private func autoGenerateTitleAction(for session: MeetingSession) -> EditableTitleMenuAction? {
        guard let autoGenerateTitle = self.actions.autoGenerateTitle, session.state == .completed else { return nil }
        return .autoGenerateTitle(
            isGenerating: self.titlesBeingGenerated.contains(session.id),
            isEnabled: self.isQuiescent
        ) { autoGenerateTitle(session.id) }
    }

    @ViewBuilder
    private func contextMenu(for session: MeetingSession) -> some View {
        Button("Rename…", systemImage: "pencil") {
            self.renameDraft = session.displayTitle
            self.renameSessionID = session.id
        }
        .disabled(!self.isQuiescent)
        if let autoGenerateTitle = self.autoGenerateTitleAction(for: session) {
            autoGenerateTitle.button
        }
        if let assignFolders = self.actions.assignFolders, !self.folders.isEmpty {
            Menu("Folders", systemImage: "folder") {
                let currentIDs = Set(session.folderIDs ?? [])
                ForEach(self.folders) { folder in
                    let isAssigned = currentIDs.contains(folder.id)
                    Button {
                        var updated = currentIDs
                        if isAssigned {
                            updated.remove(folder.id)
                        } else {
                            updated.insert(folder.id)
                        }
                        assignFolders(session.id, Array(updated).sorted())
                    } label: {
                        if isAssigned {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(folder.name)
                        }
                    }
                }
                if !currentIDs.isEmpty {
                    Divider()
                    Button("Remove from all folders") {
                        assignFolders(session.id, [])
                    }
                }
            }
            .disabled(!self.isQuiescent)
        }
        Divider()
        if session.hasRetryableAudio, session.state == .failed || session.state == .interrupted {
            Button("Retry Transcription", systemImage: "arrow.clockwise") {
                self.actions.retry(session.id)
            }
            .disabled(!self.isQuiescent)
        }
        Button("Reveal Audio", systemImage: "folder") {
            self.actions.revealAudio(session)
        }
        Button("Export Audio…", systemImage: "square.and.arrow.up") {
            self.actions.exportAudio(session)
        }
        .disabled(!session.hasFinalizedAudio)
        Button("Export Transcript (Text)…", systemImage: "doc.text") {
            self.actions.exportTranscript(session, .text)
        }
        .disabled(!session.transcriptSegments.contains(where: { !$0.isEcho }))
        Button("Export Transcript (Markdown)…", systemImage: "doc.richtext") {
            self.actions.exportTranscript(session, .markdown)
        }
        .disabled(!session.transcriptSegments.contains(where: { !$0.isEcho }))
        Button("Export Transcript (JSON)…", systemImage: "curlybraces") {
            self.actions.exportTranscript(session, .json)
        }
        .disabled(session.transcriptSegments.isEmpty)
        if session.hasFinalizedAudio, session.retention.audioDeletedAt == nil, session.state == .completed {
            Button("Delete Audio (Keep Transcript)…", systemImage: "waveform.slash") {
                self.actions.requestAudioDeletion(session.id)
            }
            .disabled(!self.isQuiescent)
        }
        Divider()
        Button("Integrations…", systemImage: "link", action: self.actions.openIntegrations)
        Divider()
        Button("Delete Meeting…", systemImage: "trash", role: .destructive) {
            self.actions.requestDeletion(session.id)
        }
        .disabled(!self.isQuiescent)
    }
}

private struct MeetingHomeRow: View {
    let session: MeetingSession
    let isQuiescent: Bool
    let onSelect: () -> Void
    let onRetry: () -> Void
    let onRename: (String) -> Void
    let onRecordAgain: () -> Void
    var autoGenerateTitle: EditableTitleMenuAction? = nil

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Button(action: self.onSelect) {
                HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                    FluidGlyphTile(systemImage: self.tileIcon, size: Self.tileSize)
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                        // The day heading and the time line already say when it was.
                        Text(self.session.displayTitle)
                            .fluidText(.rowTitle)
                            .foregroundStyle(self.theme.look.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.trailing, self.theme.metrics.spacing.xxl)
                        self.secondaryLine
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, self.theme.metrics.spacing.md)
                .padding(.vertical, self.theme.metrics.spacing.md)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The button's label replaces its children's, so the notes icon is announced here.
            .accessibilityLabel("\(self.session.title), \(self.statusText), \(self.sourceName)\(self.session.notes != nil ? ", has notes" : "")")
            .editableTitle(
                self.session.displayTitle,
                id: String(describing: self.session.id),
                enabled: self.isQuiescent,
                menuAction: self.autoGenerateTitle,
                onRename: self.onRename
            )
            if let actionLabel {
                Button(actionLabel, action: self.performAction)
                    .buttonStyle(.borderless)
                    .meetingHoverFeedback()
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.text)
                    .disabled(!self.isQuiescent)
                    .accessibilityLabel(self.actionAccessibilityLabel ?? actionLabel)
                    .padding(.leading, Self.tileSize + self.theme.metrics.spacing.md * 2)
                    .padding(.bottom, self.theme.metrics.spacing.sm)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.rowBackground)
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.14), value: self.isHovered && self.isEnabled)
        }
        .contentShape(Rectangle())
        .onHover { self.isHovered = $0 && self.isEnabled }
        .onChange(of: self.isEnabled) { _, enabled in
            if !enabled { self.isHovered = false }
        }
        .onDisappear { self.isHovered = false }
        .accessibilityElement(children: .contain)
    }

    private static let tileSize: CGFloat = 36

    private var secondaryLine: some View {
        HStack(spacing: self.theme.metrics.spacing.xs) {
            ForEach(Array(self.secondaryTextParts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Text("·").foregroundStyle(self.theme.look.tertiaryText)
                }
                Text(part)
            }
            if self.session.notes != nil {
                Image(systemName: "note.text")
                    .padding(.leading, self.theme.metrics.spacing.xs)
                    .help("Has notes")
            }
            if let folderNames = self.session.folderNames, !folderNames.isEmpty {
                ForEach(folderNames.prefix(2), id: \.self) { name in
                    Text(name)
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(self.theme.palette.primaryText.opacity(0.08))
                        )
                }
            }
        }
        .fluidText(.body)
        .foregroundStyle(self.theme.look.secondaryText)
        .lineLimit(1)
    }

    private func performAction() {
        switch self.session.state {
        case .interrupted: self.onRetry()
        case .failed: self.onRecordAgain()
        default: break
        }
    }

    private var timeText: String {
        self.session.startedAt.formatted(date: .omitted, time: .shortened)
    }

    private var secondaryTextParts: [String] {
        switch self.session.state {
        case .completed:
            return [self.timeText]
        case .interrupted:
            return [self.timeText, "Interrupted"]
        case .failed:
            return [self.timeText, "Failed"]
        case .processing:
            return [self.timeText, "Processing"]
        case .recording, .recordingDegraded, .preparing, .stopping:
            return [self.timeText, "Recording"]
        }
    }

    private var actionLabel: String? {
        switch self.session.state {
        case .interrupted: return self.session.hasRetryableAudio ? "Retry" : nil
        case .failed: return "Record again"
        default: return nil
        }
    }

    /// The row shows a short "Retry"; spoken output keeps the full sentence.
    private var actionAccessibilityLabel: String? {
        switch self.session.state {
        case .interrupted: return self.session.hasRetryableAudio ? "Retry transcription" : nil
        case .failed: return "Record again"
        default: return nil
        }
    }

    private var rowBackground: Color {
        if self.isHovered && self.isEnabled { return self.theme.palette.primaryText.opacity(0.06) }
        return .clear
    }

    private var sourceName: String {
        self.session.mode == .inRoom ? "In-room" : self.session.captureSourceName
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

    private var tileIcon: String {
        switch self.session.state {
        case .interrupted: "exclamationmark.triangle"
        case .failed: "xmark.circle"
        default: "doc.text"
        }
    }
}

/// A lazy stack rebuilds its rows whenever the cached page returns to the window.
private struct MeetingSessionStack<Content: View>: View {
    let isShort: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if self.isShort {
            VStack(alignment: .leading, spacing: 2) { self.content }
        } else {
            LazyVStack(alignment: .leading, spacing: 2) { self.content }
        }
    }
}
