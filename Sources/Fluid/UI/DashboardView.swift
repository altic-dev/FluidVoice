import AppKit
import AVFoundation
import SwiftUI

/// Uses available detail width, not window width (the sidebar can resize independently).
struct DashboardLayout {
    static let inset = FluidPageLayout.inset
    static let gap: CGFloat = 28
    static let actionWidth: CGFloat = 300
    let contentWidth: CGFloat

    init(width: CGFloat) {
        self.contentWidth = max(0, width - Self.inset * 2)
    }

    var hasActionColumn: Bool {
        self.contentWidth >= 640 + Self.gap + Self.actionWidth
    }

    var mainWidth: CGFloat {
        self.hasActionColumn ? self.contentWidth - Self.gap - Self.actionWidth : self.contentWidth
    }

    var hasHorizontalActions: Bool {
        !self.hasActionColumn && self.contentWidth >= 620
    }

    func setupColumns(count: Int) -> Int {
        guard count > 0 else { return 1 }
        return self.contentWidth >= CGFloat(count) * 280 + CGFloat(count - 1) * 10 ? count : 1
    }

    func statisticColumns(count: Int) -> Int {
        if self.mainWidth >= CGFloat(count) * 160 + 40 { return count }
        return count == 4 && self.mainWidth >= 360 ? 2 : 1
    }
}

struct DashboardSetupStatus {
    enum Requirement: CaseIterable { case voiceModel, microphone, typingAccess, screenCapture }
    let voiceModelReady: Bool
    let microphoneReady: Bool
    let typingAccessReady: Bool
    let screenCaptureReady: Bool

    var missing: [Requirement] {
        Requirement.allCases.filter {
            switch $0 {
            case .voiceModel: !self.voiceModelReady
            case .microphone: !self.microphoneReady
            case .typingAccess: !self.typingAccessReady
            case .screenCapture: !self.screenCaptureReady
            }
        }
    }
}

/// Home reuses the history and stats snapshots; no polling or duplicate aggregation.
struct DashboardView: View {
    @ObservedObject var asr: ASRService
    @ObservedObject var meetingHistory: MeetingHistorySnapshot
    @Binding var selectedSidebarItem: SidebarItem?
    @Binding var requestedMeetingRoute: MeetingRoute?
    let accessibilityEnabled: Bool
    let openAccessibilitySettings: () -> Void
    let openFluidIntelligenceDemo: () -> Void
    let openShortcutSettings: () -> Void

    @ObservedObject private var history = TranscriptionHistoryStore.shared
    @ObservedObject private var stats = StatsSnapshotStore.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var contentState = NotchContentState.shared
    @Environment(\.theme) private var theme
    @StateObject private var recommendations: DashboardRecommendationsController
    @StateObject private var screenPermission = DictationScreenPermissionController()
    @State private var screenPermissionRequestTask: Task<Void, Never>?
    @State private var statsOwner = UUID()
    @AppStorage("yearReview.homeDismissed") private var dismissedReviewYear = 0
    @FocusState private var statisticsFocused: Bool

    init(
        asr: ASRService,
        meetingHistory: MeetingHistorySnapshot,
        selectedSidebarItem: Binding<SidebarItem?>,
        requestedMeetingRoute: Binding<MeetingRoute?>,
        accessibilityEnabled: Bool,
        openAccessibilitySettings: @escaping () -> Void,
        openFluidIntelligenceDemo: @escaping () -> Void,
        openShortcutSettings: @escaping () -> Void,
        recommendations: DashboardRecommendationsController? = nil
    ) {
        self.asr = asr
        self.meetingHistory = meetingHistory
        self._selectedSidebarItem = selectedSidebarItem
        self._requestedMeetingRoute = requestedMeetingRoute
        self.accessibilityEnabled = accessibilityEnabled
        self.openAccessibilitySettings = openAccessibilitySettings
        self.openFluidIntelligenceDemo = openFluidIntelligenceDemo
        self.openShortcutSettings = openShortcutSettings
        self._recommendations = StateObject(wrappedValue: recommendations ?? DashboardRecommendationsController(asr: asr))
    }

    private var busy: Bool {
        self.asr.isRunning || self.asr.isStarting || self.contentState.isProcessing
    }

    private var shortcut: String {
        self.settings.primaryDictationShortcutDisplayString
    }

    private var supportsScreenContext: Bool {
        PrivateAIProviderFeature.shared.isAvailable && CPUArchitecture.isAppleSilicon
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = DashboardLayout(width: geometry.size.width)
            Group {
                FluidScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        self.header
                        self.finishSetup()
                        if layout.hasActionColumn {
                            HStack(alignment: .top, spacing: 28) {
                                self.mainColumn(layout: layout)
                                    .frame(maxWidth: .infinity)
                                self.actionColumn(horizontal: false)
                                    .frame(width: DashboardLayout.actionWidth)
                            }
                        } else {
                            self.mainColumn(layout: layout)
                            self.actionColumn(horizontal: layout.hasHorizontalActions)
                        }
                    }
                    .fluidPageContent(width: .overview)
                }
            }
        }
        .fluidCanvas()
        .onAppear {
            self.stats.activate(self.statsOwner)
        }
        .task { if self.supportsScreenContext { await self.screenPermission.refresh() } }
        .task(id: self.settings.fluidMeetEnabled) {
            if self.settings.fluidMeetEnabled { await self.meetingHistory.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if self.settings.fluidMeetEnabled {
                Task { await self.meetingHistory.refresh() }
            }
            guard self.supportsScreenContext else { return }
            Task { await self.screenPermission.refresh() }
        }
        .onChange(of: self.busy) { _, busy in
            if busy { self.screenPermissionRequestTask?.cancel() }
        }
        .onDisappear {
            self.recommendations.operation.cancel()
            self.stats.deactivate(self.statsOwner)
            self.screenPermissionRequestTask?.cancel()
        }
        .onChange(of: self.stats.snapshot?.hasFluidIntelligenceUse, initial: true) { _, hasUsed in
            if hasUsed == true { self.settings.recordFluidIntelligenceUse(output: "existing successful use") }
        }
    }

    private var header: some View {
        // Ticks so the greeting stays right when the window is left open.
        TimelineView(.everyMinute) { context in
            let hour = Calendar.current.component(.hour, from: context.date)
            let salutation = switch hour {
            case 5..<12: "Good morning"
            case 12..<18: "Good afternoon"
            default: "Good evening"
            }
            let name = MacUser.firstName
            Text(name.isEmpty ? salutation : "\(salutation), \(name)")
                .font(.fluidSystem(size: 34, weight: .regular, design: .serif))
                .foregroundStyle(self.theme.look.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func mainColumn(layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            self.statistics(layout: layout)
            self.recents
            if self.settings.fluidMeetEnabled {
                self.recentMeetings
            }
            // Last, because they appear once stats load and must not push the lists down.
            if self.stats.snapshot != nil, FluidIntelligenceInvitation.shouldShow(
                available: PrivateAIProviderFeature.shared.isAvailable,
                dismissed: self.settings.fluidIntelligenceInvitationDismissed,
                hasUsed: self.settings.hasUsedFluidIntelligence || self.stats.snapshot?.hasFluidIntelligenceUse == true
            ) {
                self.intelligenceInvitation
            }
            if let year = self.stats.snapshot?.yearReview?.period.year, year != self.dismissedReviewYear {
                ReviewHomeBanner(year: year) {
                    AppNavigationRouter.shared.request(.yearReview(YearReviewRequest(year: year, source: .home)))
                } dismiss: {
                    self.dismissedReviewYear = year
                }
                .disabled(self.busy)
            }
        }
    }

    private func statistics(layout: DashboardLayout) -> some View {
        let today = self.history.todaySummary
        let streak = self.stats.snapshot?.usingWeekdays(self.settings.weekendsDontBreakStreak).currentStreak
        let fixed = self.stats.snapshot?.fluidFixedWords ?? 0
        return Button { self.selectedSidebarItem = .stats } label: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .leading), count: layout.statisticColumns(count: fixed > 0 ? 4 : 3)), alignment: .leading, spacing: 20) {
                self.stat("Today", value: today.words.formatted(), detail: "words dictated")
                self.stat("Time saved", value: today.words == 0 ? "0m" : today.formattedTimeSaved(typingWPM: self.settings.userTypingWPM), detail: "estimated today")
                self.stat("Streak", value: streak.map { $0.formatted() } ?? "—", detail: streak == 1 ? "day in a row" : "days in a row")
                // Quiet proof that Smart mode earns its keep; absent until it has fixed something.
                if fixed > 0 {
                    self.stat("Fluid Intelligence", value: fixed.formatted(), detail: "words fixed for you")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .fluidCardButton(isHighlighted: self.statisticsFocused)
        .fluidLeadGlow()
        .focused(self.$statisticsFocused)
        .focusEffectDisabled()
        .disabled(self.busy)
        .help("Open your full stats")
        .accessibilityHint("Opens the Stats page")
    }

    private func stat(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(self.theme.typography.caption).foregroundStyle(.secondary)
            Text(value).font(.fluidSystem(size: 27, weight: .semibold)).fluidMonospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(self.theme.typography.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recent dictations").font(self.theme.typography.sectionTitle)
                Spacer()
                Button("View all") { self.selectedSidebarItem = .history }
                    .fluidAction(quiet: true)
                    .disabled(self.busy)
            }
            FluidSurfaceCard(padding: 0) {
                if self.history.isLoading && self.history.entries.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(0..<4, id: \.self) { _ in
                            DashboardRowLayout(title: "A dictation of about this length", details: ["App name", "1h ago"]) {
                                HistoryAppIcon(appName: "")
                            }
                        }
                    }
                    .fluidPlaceholder("Loading dictations")
                } else if self.history.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "text.bubble").font(.fluidSystem(size: 24)).foregroundStyle(self.theme.look.secondaryText)
                        Text("No dictations yet").font(self.theme.typography.bodyStrong)
                        Text("Your recent dictations will appear here after you speak.")
                            .font(self.theme.typography.bodySmall).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                } else {
                    // "6m ago" stays true while the cached page sits open.
                    TimelineView(.everyMinute) { _ in
                        VStack(spacing: 2) {
                            ForEach(Array(self.history.entries.prefix(4))) { entry in
                                DashboardRecentRow(entry: entry)
                            }
                        }
                    }
                }
            }
        }
    }

    private var recentMeetings: some View {
        let sessions = Array(self.meetingHistory.sessions.lazy.filter { $0.state == .completed }.prefix(4))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Recent meeting transcriptions").font(self.theme.typography.sectionTitle)
                Spacer()
                Button("View all") { self.openMeetings(.home) }
                    .fluidAction(quiet: true)
                    .disabled(self.busy)
                    .accessibilityLabel("View all meetings")
            }
            FluidSurfaceCard(padding: 0) {
                if !self.meetingHistory.hasLoaded {
                    VStack(spacing: 2) {
                        ForEach(0..<4, id: \.self) { _ in
                            DashboardRowLayout(title: "Meeting title", details: ["30m", "1d ago"]) {
                                Image(systemName: "person.2.wave.2").frame(width: 24)
                            }
                        }
                    }
                    .fluidPlaceholder("Loading meetings")
                } else if let errorMessage = self.meetingHistory.errorMessage, sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage).font(self.theme.typography.bodySmall).foregroundStyle(.secondary)
                        Button("Try again") { Task { await self.meetingHistory.refresh() } }
                            .fluidAction()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                } else if sessions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "person.2.wave.2").font(.fluidSystem(size: 24)).foregroundStyle(self.theme.look.secondaryText)
                        Text("No meetings yet").font(self.theme.typography.bodyStrong)
                        Text("Record a meeting in FluidMeet to see its transcript here.")
                            .font(self.theme.typography.bodySmall).foregroundStyle(.secondary)
                        Button("Open FluidMeet") { self.openMeetings(.home) }
                            .fluidAction()
                            .disabled(self.busy)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                } else {
                    TimelineView(.everyMinute) { _ in
                        VStack(spacing: 2) {
                            ForEach(sessions) { session in
                                DashboardRecentMeetingRow(session: session) { self.openMeetings(.meeting(session.id)) }
                                    .disabled(self.busy)
                            }
                        }
                    }
                }
            }
        }
    }

    private func openMeetings(_ route: MeetingRoute) {
        self.requestedMeetingRoute = route
        self.selectedSidebarItem = .meetingTranscription
    }

    private struct SetupItem {
        let title: String
        let icon: String
        let detail: String
        var actionTitle = "Set up"
        let action: () -> Void
    }

    private func setupItem(for requirement: DashboardSetupStatus.Requirement) -> SetupItem {
        switch requirement {
        case .voiceModel:
            .init(title: "Voice model", icon: "waveform", detail: "Choose a speech model", action: { AppNavigationRouter.shared.request(.speechModel) })
        case .microphone:
            .init(title: "Microphone", icon: "mic", detail: "Set up voice input", action: {
                if self.asr.micStatus == .notDetermined { self.asr.requestMicAccess() } else { self.asr.openSystemSettingsForMic() }
            })
        case .typingAccess:
            .init(title: "Typing access", icon: "keyboard", detail: "Dictate in any app", action: self.openAccessibilitySettings)
        case .screenCapture:
            .init(
                title: "Screen Capture",
                icon: "display",
                detail: "Optional · Helps with Edit Mode and on-screen context.",
                actionTitle: self.screenPermission.requiresSettings ? "Open settings" : "Set up",
                action: self.requestScreenAccess
            )
        }
    }

    @ViewBuilder
    private func finishSetup() -> some View {
        let missing = DashboardSetupStatus(
            voiceModelReady: self.asr.modelsExistOnDisk || self.asr.isAsrReady,
            microphoneReady: self.asr.micStatus == .authorized,
            typingAccessReady: self.accessibilityEnabled,
            screenCaptureReady: !self.supportsScreenContext || !self.screenPermission.hasChecked || self.screenPermission.isAllowed
        ).missing
        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Finish setup").font(self.theme.typography.sectionTitle)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(missing, id: \.self) { requirement in
                        let item = self.setupItem(for: requirement)
                        DashboardSetupCard(title: item.title, detail: item.detail, icon: item.icon, actionTitle: item.actionTitle, action: item.action)
                            .disabled(self.busy || (requirement == .screenCapture && self.screenPermission.isRequesting))
                    }
                }
            }
        }
    }

    private func requestScreenAccess() {
        guard !self.busy, self.screenPermissionRequestTask == nil else { return }
        if self.screenPermission.requiresSettings {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        self.screenPermissionRequestTask = Task {
            defer { self.screenPermissionRequestTask = nil }
            await self.screenPermission.requestIfNeeded { !self.busy && !Task.isCancelled }
        }
    }

    private func actionColumn(horizontal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            self.quickActions(horizontal: horizontal)
            DashboardRecommendationsView(asr: self.asr, controller: self.recommendations)
        }
    }

    private func quickActions(horizontal: Bool) -> some View {
        let layout = horizontal
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 18))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
        return VStack(alignment: .leading, spacing: 18) {
            Text("Customize").font(self.theme.typography.sectionTitle)
            FluidGlassControlGroup {
                layout {
                    if !self.shortcut.isEmpty {
                        self.shortcutCard
                            .disabled(self.busy)
                    }
                    FluidSurfaceCard(padding: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            FluidNavigationRow(title: "Vocabulary", detail: "Names & terms") {
                                self.selectedSidebarItem = .customDictionary
                            }
                            .disabled(self.busy)
                            FluidNavigationRow.separator()
                            FluidNavigationRow(title: "Writing style", detail: "Tone and cleanup") {
                                AppNavigationRouter.shared.request(.cleanupStyles)
                            }
                            .disabled(self.busy)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var intelligenceInvitation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Try Fluid Intelligence", systemImage: "sparkles")
                        .font(self.theme.typography.sectionTitle)
                    Text("Turn spoken thoughts into lists, emails, and polished paragraphs.")
                        .font(self.theme.typography.bodySmall).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                FluidCloseButton(title: "Dismiss Fluid Intelligence invitation") { self.settings.fluidIntelligenceInvitationDismissed = true }
                    .help("Hide this invitation. You can still try it from Help.")
            }
            Button("Try it", systemImage: "arrow.up.right", action: self.openFluidIntelligenceDemo)
                .fluidAction(.primary)
                .disabled(self.busy || DictationPromptTestCoordinator.shared.isActive)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The key that starts dictation, with any extra shortcuts counted beside it.
    private var shortcutCard: some View {
        let look = self.theme.look
        let spacing = self.theme.metrics.spacing
        let extra = self.settings.primaryDictationShortcuts.count - 1
        return Button(action: self.openShortcutSettings) {
            HStack(spacing: spacing.md) {
                VStack(alignment: .leading, spacing: spacing.xs) {
                    Text("Dictation shortcut")
                        .fluidText(.label)
                        .foregroundStyle(look.secondaryText)
                    HStack(alignment: .firstTextBaseline, spacing: spacing.sm) {
                        Text(self.settings.primaryDictationShortcuts.first?.displayString ?? "Off")
                            .fluidText(.itemTitle)
                            .foregroundStyle(look.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if extra > 0 {
                            Text("+\(extra) more")
                                .fluidText(.label)
                                .foregroundStyle(look.tertiaryText)
                        }
                    }
                }
                Spacer(minLength: 0)
                FluidActionLabel(title: "Change")
            }
        }
        .fluidCardButton()
        .help("Change your dictation shortcuts")
        .accessibilityLabel("Dictation shortcuts: \(self.shortcut)")
        .accessibilityHint("Change")
    }
}

/// The shape every recent row shares, so loading placeholders take the same space.
private struct DashboardRowLayout<Icon: View, Trailing: View>: View {
    let title: String
    var titleFont: Font?
    var titleLines = 2
    let details: [String]
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            self.icon()
            VStack(alignment: .leading, spacing: 5) {
                Text(self.title).font(self.titleFont ?? self.theme.typography.bodySmall).lineLimit(self.titleLines)
                Text(self.details.joined(separator: "  ·  "))
                    .font(self.theme.typography.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            self.trailing()
        }
        .padding(18)
        .contentShape(Rectangle())
    }
}

extension DashboardRowLayout where Trailing == EmptyView {
    init(title: String, details: [String], @ViewBuilder icon: @escaping () -> Icon) {
        self.init(title: title, details: details, icon: icon) { EmptyView() }
    }
}

private struct DashboardRecentRow: View {
    let entry: TranscriptionHistoryEntry
    @Environment(\.theme) private var theme
    @State private var copied = false
    @State private var copyRevision = 0

    var body: some View {
        Button {
            guard let text = self.entry.clipboardText else { return }
            ClipboardAudit.record("ui_copy_begin")
            NSPasteboard.general.clearContents()
            self.copied = NSPasteboard.general.setString(text, forType: .string)
            ClipboardAudit.record("ui_copy_end")
            self.copyRevision += 1
        } label: {
            DashboardRowLayout(
                title: self.entry.previewText,
                details: [self.entry.appName.isEmpty ? "Unknown app" : self.entry.appName, self.entry.relativeTimeString]
            ) {
                HistoryAppIcon(appName: self.entry.appName)
            } trailing: {
                if self.copied {
                    Text("Copied").font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.look.secondaryText)
                }
                Image(systemName: self.copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(self.copied ? self.theme.look.text : self.theme.look.secondaryText)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius)
        .disabled(self.entry.clipboardText == nil)
        .help(self.copied ? "Copied" : "Click anywhere to copy dictation")
        .accessibilityLabel(self.copied ? "Copied dictation" : "Copy dictation")
        .accessibilityValue(self.entry.previewText)
        .task(id: self.copyRevision) {
            guard self.copyRevision > 0 else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self.copied = false
        }
    }
}

private struct DashboardRecentMeetingRow: View {
    let session: MeetingSession
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: self.action) {
            DashboardRowLayout(
                title: self.session.displayTitle,
                titleFont: self.theme.typography.bodySmallStrong,
                titleLines: 1,
                details: [MeetingTimeText.duration(self.session.duration), MeetingTimeText.relative(self.session.startedAt)]
            ) {
                Image(systemName: "person.2.wave.2")
                    .foregroundStyle(self.theme.look.secondaryText)
                    .frame(width: 24)
            } trailing: {
                Image(systemName: "chevron.right")
                    .font(.fluidSystem(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius)
        .help("Open meeting transcript")
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the meeting transcript in FluidMeet")
    }
}

private struct DashboardSetupCard: View {
    let title: String
    let detail: String
    let icon: String
    var actionTitle = "Set up"
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: 12) {
                Image(systemName: self.icon)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(self.title).font(self.theme.typography.bodySmallStrong).lineLimit(1)
                    Text(self.detail).font(self.theme.typography.caption).foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(self.actionTitle)
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fluidCardButton(padding: self.theme.metrics.spacing.sm)
        .accessibilityLabel("\(self.title), \(self.detail)")
    }
}
