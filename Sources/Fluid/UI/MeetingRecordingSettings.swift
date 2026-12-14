import AppKit
import SwiftUI

enum MeetingSettingsSection: String {
    case recording = "Recording"
    case automation = "Automation & storage"
    case integrations = "Integrations"
}

struct MeetingRecordingSettings: View {
    @Binding var draft: MeetingTranscriptionSetupDraft
    @Binding var retentionPolicy: MeetingAudioRetentionPolicy
    @ObservedObject private var dismissalAdvisor = MeetingAutoDetectDismissalAdvisor.shared
    @ObservedObject private var appServices = AppServices.shared

    let applications: [MeetingApplicationOption]
    let microphones: [MeetingMicrophoneOption]
    let readiness: MeetingSetupReadiness
    let isFirstSetup: Bool
    let onRefreshSources: () -> Void
    let onModelImported: @MainActor () -> Void
    let onOpenMicrophoneSettings: @MainActor @Sendable () -> Void
    let onOpenScreenRecordingSettings: @MainActor @Sendable () -> Void
    let onOpenVoiceEngine: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Bool

    @Environment(\.theme) private var theme

    /// The most recently loaded or saved recording preferences.
    @State private var openedDraft: MeetingTranscriptionSetupDraft
    @State private var openedRetentionPolicy: MeetingAudioRetentionPolicy

    /// The caller owns the recording preferences and applies changes when saved.
    init(
        draft: Binding<MeetingTranscriptionSetupDraft>,
        retentionPolicy: Binding<MeetingAudioRetentionPolicy>,
        applications: [MeetingApplicationOption],
        microphones: [MeetingMicrophoneOption],
        readiness: MeetingSetupReadiness,
        isFirstSetup: Bool,
        onRefreshSources: @escaping () -> Void,
        onOpenMicrophoneSettings: @escaping @MainActor @Sendable () -> Void,
        onOpenScreenRecordingSettings: @escaping @MainActor @Sendable () -> Void,
        onOpenVoiceEngine: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onSave: @escaping () -> Bool,
        onModelImported: @escaping @MainActor () -> Void = {}
    ) {
        self._draft = draft
        self._retentionPolicy = retentionPolicy
        self.applications = applications
        self.microphones = microphones
        self.readiness = readiness
        self.isFirstSetup = isFirstSetup
        self.onRefreshSources = onRefreshSources
        self.onModelImported = onModelImported
        self.onOpenMicrophoneSettings = onOpenMicrophoneSettings
        self.onOpenScreenRecordingSettings = onOpenScreenRecordingSettings
        self.onOpenVoiceEngine = onOpenVoiceEngine
        self.onCancel = onCancel
        self.onSave = onSave
        self._openedDraft = State(initialValue: draft.wrappedValue)
        self._openedRetentionPolicy = State(initialValue: retentionPolicy.wrappedValue)
    }

    private var hasUnsavedChanges: Bool {
        self.draft != self.openedDraft || self.retentionPolicy != self.openedRetentionPolicy
    }

    static func showsSaveActions(isFirstSetup: Bool, hasUnsavedChanges: Bool) -> Bool {
        hasUnsavedChanges || isFirstSetup
    }

    private var canSave: Bool {
        guard MeetingLanguageSupport.selectableLanguageIDs(customModels: MeetingLanguageSupport.availableCustomModels)
            .contains(self.draft.languageCode)
        else { return false }
        guard self.microphones.contains(where: { $0.id == self.draft.selectedMicrophoneID }) else { return false }
        return self.draft.mode == .systemAudio
            || self.draft.usesAutomaticApplication
            || self.applications.contains { $0.id == self.draft.selectedApplicationID }
    }

    private var saveHelp: String? {
        guard !self.canSave else { return nil }
        if !self.microphones.contains(where: { $0.id == self.draft.selectedMicrophoneID }) {
            return "Choose an available microphone to save this setup."
        }
        if self.draft.mode == .onlineCall, !self.draft.usesAutomaticApplication,
           !self.applications.contains(where: { $0.id == self.draft.selectedApplicationID })
        {
            return "Choose an available meeting application to save this setup."
        }
        return self.readiness.blockingMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            self.sectionHeading(.recording)
            self.recordingSettings
            self.sectionHeading(.automation)
            self.automationSettings
            if Self.showsSaveActions(isFirstSetup: self.isFirstSetup, hasUnsavedChanges: self.hasUnsavedChanges) {
                self.settingsActions
            }
            self.sectionHeading(.integrations)
                .settingsSearchTarget(.meetingIntegrations)
            self.integrationSettings
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionHeading(_ section: MeetingSettingsSection) -> some View {
        Text(section.rawValue)
            .fluidText(.groupTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private var settingsActions: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            if let saveHelp {
                Text(saveHelp)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Spacer(minLength: 0)
                if self.hasUnsavedChanges {
                    Button("Cancel") {
                        self.onCancel()
                        self.openedDraft = self.draft
                        self.openedRetentionPolicy = self.retentionPolicy
                    }
                    .fluidAction()
                }
                Button(self.isFirstSetup ? "Save setup" : "Save") {
                    guard self.onSave() else { return }
                    self.openedDraft = self.draft
                    self.openedRetentionPolicy = self.retentionPolicy
                }
                .fluidAction(.primary)
                .disabled(!self.canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var recordingSettings: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            VStack(alignment: .leading, spacing: 0) {
                FluidGroupHeader(title: "Audio sources") {
                    Button(action: self.onRefreshSources) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .fluidGlassAction(circular: true, quiet: true)
                    .disabled(self.readiness.isCheckingSources)
                    .accessibilityLabel("Refresh audio sources")
                    .accessibilityValue(self.readiness.isCheckingSources ? "Refreshing" : "")
                    .help("Rescan meeting apps and microphones.")
                }
                MeetingSettingsGroup {
                    VStack(spacing: 0) {
                        Group {
                            MeetingAdaptiveSetupRow(
                                title: "Meeting audio",
                                detail: "Saved for future recordings. Automatic captures all computer audio, including music and notifications."
                            ) {
                                Menu {
                                    self.applicationMenuEntry(title: "Automatic · all computer audio + mic", id: nil)
                                    ForEach(self.meetingApplications) { option in
                                        self.applicationMenuEntry(title: self.applicationDisplayName(option), id: option.id)
                                    }
                                    if !self.otherApplications.isEmpty {
                                        Divider()
                                        Menu("Other audio sources") {
                                            ForEach(self.otherApplications) { option in
                                                self.applicationMenuEntry(title: self.applicationDisplayName(option), id: option.id)
                                            }
                                        }
                                    }
                                } label: {
                                    Text(self.selectedApplicationName)
                                }
                                .fluidDropdownStyle(fillsWidth: true)
                                .accessibilityLabel("Meeting audio source")
                            }
                        }

                        FluidHairline()
                        MeetingAdaptiveSetupRow(
                            title: "Microphone",
                            detail: "Capture your side of the conversation."
                        ) {
                            Menu {
                                Picker("Microphone", selection: self.$draft.selectedMicrophoneID) {
                                    Text("Choose microphone…").tag(String?.none)
                                    ForEach(self.microphones) { option in
                                        Text(option.identity.displayName).tag(Optional(option.id))
                                    }
                                }
                                .pickerStyle(.inline)
                            } label: {
                                Text(self.microphones.first(where: { $0.id == self.draft.selectedMicrophoneID })?.identity.displayName ?? "Choose microphone…")
                            }
                            .fluidDropdownStyle(fillsWidth: true)
                            .accessibilityLabel("Default meeting microphone")
                        }
                    }
                }
            }

            MeetingSettingsGroup(title: "Transcript language") {
                MeetingAdaptiveSetupRow(
                    title: "Language",
                    detail: "Final transcripts support Parakeet's 25 languages plus any language your custom voice engines handle with word timings. Live captions are English-only."
                ) {
                    Menu {
                        Picker("Meeting language", selection: self.$draft.languageCode) {
                            ForEach(MeetingLanguageSupport.selectableLanguages(customModels: MeetingLanguageSupport.availableCustomModels)) { language in
                                Text(language.displayName).tag(language.id)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text(self.draft.languageCode.isEmpty ? "Choose language…" : VoiceEngineLanguageCatalog.displayName(forLanguageID: self.draft.languageCode))
                    }
                    .fluidDropdownStyle(fillsWidth: true)
                    .accessibilityLabel("Meeting transcript language")
                }
            }

            MeetingModelSettingsSection(onModelImported: self.onModelImported)

            if self.readiness.showMicrophoneSettingsAction || self.readiness.showScreenRecordingSettingsAction {
                MeetingSettingsGroup(title: "Permissions need attention") {
                    Text("Allow the requested access in macOS Settings, then refresh your sources.")
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                    FluidGlassControlGroup {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: self.theme.metrics.spacing.sm) { self.repairActions }
                            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) { self.repairActions }
                        }
                    }
                }
            }
        }
    }

    private var applicationSelection: Binding<String?> {
        Binding(
            get: { self.draft.usesAutomaticApplication ? nil : self.draft.selectedApplicationID },
            set: {
                self.draft.applicationSelectionWasEdited = true
                self.draft.mode = $0 == nil ? .systemAudio : .onlineCall
                self.draft.usesAutomaticApplication = $0 == nil
                self.draft.selectedApplicationID = $0
                self.draft.preferredApplicationBundleIdentifier = self.applications.first(where: { $0.id == self.draft.selectedApplicationID })?.identity.bundleIdentifier
            }
        )
    }

    private func applicationMenuEntry(title: String, id: String?) -> some View {
        MeetingApplicationMenuEntry(
            title: title,
            icon: self.applications.first(where: { $0.id == id })?.icon,
            selected: self.applicationSelection.wrappedValue == id,
            systemImage: id == nil ? "wand.and.stars" : "app"
        ) { self.applicationSelection.wrappedValue = id }
    }

    private var meetingApplications: [MeetingApplicationOption] {
        self.applications.pickerSections.usual
    }

    private var otherApplications: [MeetingApplicationOption] {
        self.applications.pickerSections.others
    }

    private var selectedApplicationName: String {
        guard !self.draft.usesAutomaticApplication else { return "Automatic" }
        guard let selected = self.applications.first(where: { $0.id == self.draft.selectedApplicationID }) else {
            return "Source unavailable"
        }
        return self.applicationDisplayName(selected)
    }

    private func applicationDisplayName(_ option: MeetingApplicationOption) -> String {
        let name = option.identity.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let bundleIdentifier = option.identity.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bundleIdentifier.isEmpty { return bundleIdentifier }
        if let processID = option.identity.processID { return "Audio source (\(processID))" }
        return "Audio source"
    }

    private var automationSettings: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            MeetingSettingsGroup(title: "Your preferences") {
                VStack(spacing: 0) {
                    MeetingAdaptiveSetupRow(
                        title: "Keep recordings",
                        detail: "Includes past meetings. Transcripts are always kept."
                    ) {
                        Menu {
                            Picker("Keep audio", selection: self.$retentionPolicy) {
                                ForEach(MeetingAudioRetentionPolicy.allCases, id: \.self) { policy in
                                    Text(policy.displayName).tag(policy)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Text(self.retentionPolicy.displayName)
                        }
                        .fluidDropdownStyle(fillsWidth: true)
                        .accessibilityLabel("Audio retention")
                    }

                    FluidHairline()
                    MeetingAdaptiveSetupRow(
                        title: "Detect meetings automatically",
                        detail: "Offer to record Zoom, Teams, and Webex meetings. Recording always starts with you.",
                        trailingSwitch: true
                    ) {
                        Toggle("Detect meetings automatically", isOn: self.$draft.autoDetectEnabled)
                            .fluidSettingsSwitch()
                            .accessibilityLabel("Detect meetings automatically")
                    }

                    if self.draft.autoDetectEnabled {
                        FluidHairline()
                        MeetingAdaptiveSetupRow(
                            title: "Include browser meetings",
                            detail: "Check the frontmost tab for supported meeting sites. Tab addresses are never stored or sent.",
                            trailingSwitch: true
                        ) {
                            Toggle("Include browser meetings", isOn: self.$draft.browserDetectionEnabled)
                                .fluidSettingsSwitch()
                                .accessibilityLabel("Also check browser tabs")
                        }
                    }
                }
            }

            if self.draft.autoDetectEnabled,
               self.appServices.meetingAutoDetectHealth == .zoomWindowTitleUnreadable
            {
                MeetingAdaptiveSetupRow(
                    title: "Zoom window access needs repair",
                    detail: "Screen Recording or Accessibility access is preventing FluidVoice from reading Zoom meeting windows. Recording has not started."
                ) {
                    Button("Open Screen Recording Settings") {
                        self.onOpenScreenRecordingSettings()
                    }
                    .meetingGlassAction()
                }
            }

            if self.dismissalAdvisor.shouldSuggest {
                MeetingSettingsGroup(title: "Fewer interruptions") {
                    Text("You’ve dismissed several meeting prompts recently. You can turn off detection and still record manually.")
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                    FluidGlassControlGroup {
                        HStack(spacing: self.theme.metrics.spacing.sm) {
                            Button("Turn off detection") {
                                self.draft.autoDetectEnabled = false
                                self.draft.browserDetectionEnabled = false
                                self.dismissalAdvisor.shouldSuggest = false
                            }
                            .meetingGlassAction()
                            Button("Keep it on") {
                                self.dismissalAdvisor.shouldSuggest = false
                            }
                            .meetingGlassAction()
                        }
                    }
                }
            }

            Text("Expired audio is removed while FluidVoice is running.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }

    private var integrationSettings: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
            MeetingCalendarSettings()

            MeetingAgentIntegrations()

            Label("A meeting an agent reads is sent to that agent.", systemImage: "lock.fill")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var repairActions: some View {
        if self.readiness.showMicrophoneSettingsAction {
            Button("Microphone Settings", systemImage: "mic.fill", action: self.onOpenMicrophoneSettings)
                .meetingGlassAction()
        }
        if self.readiness.showScreenRecordingSettingsAction {
            Button(
                "Screen Recording Settings",
                systemImage: "rectangle.inset.filled.and.person.filled",
                action: self.onOpenScreenRecordingSettings
            )
            .meetingGlassAction()
        }
    }
}

private struct MeetingAdaptiveSetupRow<Content: View>: View {
    let title: String
    var detail: String?
    let trailingSwitch: Bool
    @ViewBuilder let content: Content

    @Environment(\.theme) private var theme

    init(
        title: String,
        detail: String? = nil,
        trailingSwitch: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.detail = detail
        self.trailingSwitch = trailingSwitch
        self.content = content()
    }

    var body: some View {
        Group {
            if self.trailingSwitch {
                HStack(alignment: .center, spacing: self.theme.metrics.spacing.lg) {
                    self.label.frame(maxWidth: .infinity, alignment: .leading)
                    self.content.fixedSize()
                }
            } else {
                HStack(alignment: .center, spacing: self.theme.metrics.spacing.xl) {
                    self.label.frame(maxWidth: .infinity, alignment: .leading)
                    self.content
                        .frame(width: 240, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, self.theme.metrics.spacing.sm)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
            Text(self.title)
                .fluidText(.rowTitle)
                .foregroundStyle(self.theme.look.text)
            if let detail {
                Text(detail)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A titled card of meeting settings on the shared look.
private struct MeetingSettingsGroup<Content: View>: View {
    @Environment(\.theme) private var theme
    var title: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        FluidSettingsGroup(title: self.title, separated: false) {
            FluidSettingsBlock {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg, content: self.content)
            }
        }
    }
}
