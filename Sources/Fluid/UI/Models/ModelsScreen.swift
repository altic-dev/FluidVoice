import SwiftUI

/// One page for model selection, provider setup and modes.
struct ModelsScreen: View {
    @Environment(\.theme) private var theme
    @Binding var section: ModelsSection
    @Binding var cleanupStyleToReveal: String?
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?
    let openFeedback: (FeedbackDraft) -> Void

    @StateObject private var speech: VoiceEngineSettingsViewModel
    @StateObject private var enhancement: AIEnhancementSettingsViewModel
    @StateObject private var cleanup: PrivateAISettingsController
    @ObservedObject private var settings = SettingsStore.shared

    @State private var memoryBytes: UInt64?
    @State private var recommendedCleanupModelID: String?
    /// Kept here so the highlighted model survives a visit to Manage.
    @State private var highlightedCleanupModelID: String?
    @State private var selectedCleanupFiles: PrivateAIModelFiles?

    init(
        appServices: AppServices,
        menuBarManager: MenuBarManager,
        section: Binding<ModelsSection>,
        cleanupStyleToReveal: Binding<String?>,
        activeShortcutRecordingTarget: Binding<ShortcutRecordingTarget?>,
        shortcutRecordingMessage: Binding<String?>,
        openFeedback: @escaping (FeedbackDraft) -> Void
    ) {
        _section = section
        _cleanupStyleToReveal = cleanupStyleToReveal
        _activeShortcutRecordingTarget = activeShortcutRecordingTarget
        _shortcutRecordingMessage = shortcutRecordingMessage
        self.openFeedback = openFeedback
        _speech = StateObject(wrappedValue: VoiceEngineSettingsViewModel(settings: SettingsStore.shared, appServices: appServices))
        let enhancement = AIEnhancementSettingsViewModel(
            settings: SettingsStore.shared,
            menuBarManager: menuBarManager,
            promptTest: DictationPromptTestCoordinator.shared
        )
        _enhancement = StateObject(wrappedValue: enhancement)
        _cleanup = StateObject(wrappedValue: PrivateAISettingsController(viewModel: enhancement))
    }

    private var isCleanupAvailable: Bool {
        PrivateAIProviderFeature.shared.isAvailable
    }

    private var speechPreview: SettingsStore.SpeechModel? {
        guard case let .speechPreview(model) = self.section else { return nil }
        return model
    }

    var body: some View {
        Group {
            switch self.section {
            case .speechPicker, .speechPreview:
                SpeechModelPicker(viewModel: self.speech, settings: self.settings, memoryBytes: self.memoryBytes, preview: self.speechPreview) {
                    self.backButton()
                }
                .id(self.speechPreview)
            case .cleanupPicker where self.isCleanupAvailable, .cleanupPreview where self.isCleanupAvailable:
                CleanupModelPicker(
                    controller: self.cleanup,
                    content: self.cleanupPickerContent,
                    memoryBytes: self.memoryBytes,
                    selectedModelID: self.$highlightedCleanupModelID,
                    sendFeedback: self.sendCleanupFeedback
                ) {
                    self.backButton()
                }
            case .cleanupManagement where self.isCleanupAvailable:
                self.modelsDetail(backTo: .cleanupPicker, title: "cleanup models") {
                    Text("Manage cleanup models")
                        .fluidText(.detailTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    self.enhancementContent(.cleanupManagement)
                }
            case .overview, .cleanupPicker, .cleanupPreview, .cleanupManagement:
                self.cardsPage
            case .cloudProviders:
                self.modelsDetail {
                    self.enhancementContent(.cloudProviders)
                }
            case .cleanupStyles:
                self.cleanupStylesPage
            case .editMode:
                self.modelsDetail {
                    self.enhancementContent(.editMode)
                }
            }
        }
        .onChange(of: self.section, initial: true) { _, section in
            if section == .overview { self.highlightedCleanupModelID = nil }
            if case let .cleanupPreview(id) = section {
                // Consume the preview once so Manage and Back preserve later manual choices.
                self.highlightedCleanupModelID = self.cleanupPickerContent.listed.first { $0.id == id }?.id
                self.section = .cleanupPicker
            }
        }
        .fluidCanvas()
        .fluidPageActions(enabled: (self.section == .overview || self.section == .cleanupPicker) && self.isCleanupAvailable) {
            Button("Manage") { self.section = .cleanupManagement }
                .help("Manage cleanup models")
                .accessibilityLabel("Manage cleanup models")
        }
        .onAppear {
            self.speech.onAppear()
            self.enhancement.onAppear()
            self.cleanup.synchronizeSelection()
            self.cleanup.refreshPrivateAILoadState()
        }
        .task {
            let hardware = await PrivateAIMacHardware.current()
            let recommendation = await PrivateAIHardwareRecommendation.current()
            guard !Task.isCancelled else { return }
            self.memoryBytes = hardware.memoryBytes
            self.recommendedCleanupModelID = recommendation.model.rawValue
        }
        .task(id: "\(self.cleanup.privateAISelectedModelID)|\(self.cleanup.isBusy)|\(self.cleanup.modelFilesRevision)") {
            guard !self.cleanup.isBusy else { return }
            let selected = self.cleanup.selectedPrivateAIModel
            let files = await PrivateAISettingsController.readModelFiles([selected])
            guard !Task.isCancelled else { return }
            self.selectedCleanupFiles = files[selected.id]
        }
    }

    private var cardsPage: some View {
        let spacing = self.theme.metrics.spacing.md
        return ScrollView(.vertical) {
            ViewThatFits(in: .horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: spacing, verticalSpacing: spacing) {
                    GridRow { self.modelCards }
                    GridRow { self.settingsCards }
                    GridRow { self.editModeCard }
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: spacing) {
                    self.modelCards
                    self.settingsCards
                    self.editModeCard
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .fluidPageContent(width: .expanding)
        }
    }

    private var cleanupStylesPage: some View {
        self.modelsDetail {
            self.enhancementContent(.cleanupStyles)
        }
        .task(id: self.cleanupStyleToReveal) {
            guard let id = self.cleanupStyleToReveal else { return }
            self.cleanupStyleToReveal = nil
            guard let profile = self.settings.dictationPromptProfiles.first(where: { $0.id == id }) else { return }
            self.enhancement.openEditor(for: profile)
        }
    }

    private func enhancementContent(_ content: AIEnhancementSettingsView.Content) -> some View {
        AIEnhancementSettingsView(
            content: content,
            viewModel: self.enhancement,
            privateAIController: self.cleanup,
            settings: self.settings,
            promptTest: self.enhancement.promptTest,
            theme: self.theme,
            activeShortcutRecordingTarget: self.$activeShortcutRecordingTarget,
            shortcutRecordingMessage: self.$shortcutRecordingMessage
        )
    }

    private func backButton(to section: ModelsSection = .overview, title: String = SidebarItem.models.title) -> some View {
        Button("Back to \(title)", systemImage: "chevron.left") { self.section = section }
            .fluidAction()
    }

    private func modelsDetail<Content: View>(
        backTo section: ModelsSection = .overview,
        title: String = SidebarItem.models.title,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let page = content()
        return VStack(spacing: 0) {
            self.backButton(to: section, title: title)
                .fluidBackBar()
            FluidScrollView {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) { page }
                    .fluidPageContent()
            }
        }
    }

    @ViewBuilder
    private var modelCards: some View {
        ModelsCard(
            symbol: .logo(.speech(self.settings.selectedSpeechModel)),
            title: "Speech model",
            detail: self.settings.selectedSpeechModel.humanReadableName,
            placement: self.usesAppleServers ? .mayUseAppleServers : .onDevice,
            status: self.speechStatus,
            actionTitle: "Change",
            info: self.speechInfo
        ) {
            self.section = .speechPicker
        }
        if self.isCleanupAvailable {
            ModelsCard(
                symbol: .logo(.cleanup),
                title: "Cleanup model",
                detail: self.cleanup.selectedPrivateAIModel.displayName,
                // Where the model runs, whether or not dictation uses it right now; the status says when it doesn't.
                placement: .onDevice,
                status: self.cleanupStatus,
                actionTitle: "Change",
                info: Self.cleanupInfo,
                onActivate: { self.section = .cleanupPicker }
            )
        } else {
            ModelsCard(
                symbol: .logo(.cleanup),
                title: "Cleanup model",
                detail: "Not in this build",
                status: "Fluid Intelligence isn’t included here.",
                actionTitle: nil,
                info: Self.cleanupInfo
            ) {}
        }
    }

    /// Apple's older speech engine may send audio to Apple; every other speech model runs here.
    private var usesAppleServers: Bool {
        self.settings.selectedSpeechModel == .appleSpeech
    }

    private var speechInfo: ModelsCardInfo {
        ModelsCardInfo(
            topic: "speech model",
            heading: "Writes down what you say",
            lines: [
                "Hears you and types each word as you speak.",
                self.usesAppleServers
                    ? "Apple may process your audio on its servers. Change it to switch language."
                    : "Runs on this Mac, even offline. Change it to switch language.",
            ]
        )
    }

    private static let cleanupInfo = ModelsCardInfo(
        topic: "cleanup model",
        heading: "Turns speech into clean writing",
        example: ModelsCardInfo.Example(
            said: "um so send it tuesday, no, make that wednesday",
            result: "Send it Wednesday."
        ),
        lines: ["Fluid Intelligence, our own models made for dictation. Private, on your Mac."]
    )

    private var settingsCards: some View {
        Group {
            ModelsCard(
                symbol: .glyph("cloud"),
                title: "Cloud AI Providers",
                detail: "For cleanup, Edit Mode, and Command Mode",
                status: nil,
                actionTitle: "Open",
                info: ModelsCardInfo(
                    topic: "Cloud AI Providers",
                    heading: "Bring your own AI",
                    lines: [
                        "Not needed for dictation. Add an OpenAI or Anthropic key, or connect LM Studio or Ollama.",
                        "Text sent to a cloud provider leaves your Mac.",
                    ]
                )
            ) {
                self.section = .cloudProviders
            }
            ModelsCard(
                symbol: .glyph("text.alignleft"),
                title: "Cleanup Styles",
                detail: "Tone, formatting, and app rules",
                status: nil,
                actionTitle: "Open",
                info: ModelsCardInfo(
                    topic: "Cleanup Styles",
                    heading: "Pick how your text sounds",
                    example: ModelsCardInfo.Example(
                        said: "hey can you send me the file",
                        resultLabel: "In Mail",
                        result: "Hi, could you send me the file?"
                    ),
                    lines: ["Casual in chat, formal in email. Each app can have its own style."]
                )
            ) {
                self.section = .cleanupStyles
            }
        }
    }

    private var editModeCard: some View {
        ModelsCard(
            symbol: .glyph("pencil.line"),
            title: "Edit Mode (Beta)",
            detail: "Edit selected text with your voice",
            status: nil,
            actionTitle: "Open",
            info: ModelsCardInfo(
                topic: "Edit Mode",
                heading: "Change text by saying how",
                lines: [
                    "Select text, press the Edit Mode shortcut, and say “make it shorter”.",
                    "Works in any app you can type in.",
                ]
            )
        ) {
            self.section = .editMode
        }
    }

    /// Only states that differ from "working normally"; the card itself already says this model is in use.
    private var speechStatus: String? {
        if let model = self.speech.downloadingModel {
            switch self.speech.downloadStep {
            case .starting: return "Downloading \(model.humanReadableName)"
            case let .downloading(percent): return "Downloading \(model.humanReadableName)" + (percent.map { " · \($0)%" } ?? "")
            case let .settingUp(percent): return "Setting up \(model.humanReadableName)" + (percent.map { " · \($0)%" } ?? "…")
            case .cancelling: return "Cancelling…"
            }
        }
        return self.speech.isPreparingSelectedModel ? "Preparing…" : nil
    }

    private var isCleanupActive: Bool {
        self.cleanup.isActive(self.cleanup.selectedPrivateAIModel, installed: self.selectedCleanupFiles?.installed == true)
    }

    /// Only states that differ from "working normally".
    private var cleanupStatus: String? {
        let model = self.cleanup.selectedPrivateAIModel
        let state = self.cleanup.privateAILoadState
        if state.isDownloading(model.id) { return PrivateAIModelDownloadProgressText.detailText(for: state.downloadProgress(for: model.id)) }
        if state.isLoading(model.id) { return "Preparing…" }
        if self.isCleanupActive { return nil }
        return self.cleanup.routesDictationThroughPrivateAI ? "Not set up yet" : "Off for dictation"
    }

    private var cleanupPickerContent: CleanupModelPickerContent {
        let languageID = VoiceEngineLanguageCatalog.preferredLanguageID(settings: self.settings)
        return CleanupModelPickerContent(
            languageID: languageID,
            languageName: VoiceEngineLanguageCatalog.displayName(forLanguageID: languageID),
            models: PrivateAIModelRegistry.modelIDs().compactMap { PrivateAIModelRegistry.model(id: $0) },
            recommendedModelID: self.recommendedCleanupModelID
        )
    }

    private func sendCleanupFeedback(_ model: PrivateAIRegisteredModel) {
        let draft = FeedbackDraft(
            category: .issue,
            message: """
            I’d like better cleanup for \(self.cleanupPickerContent.languageName).
            Cleanup model: \(model.displayName)
            Speech model: \(self.settings.selectedSpeechModel.humanReadableName)
            """,
            includeDetails: true
        )
        self.openFeedback(draft)
    }
}

private struct ModelsCard: View {
    /// A model shows its maker's logo; a settings page shows a symbol.
    enum Symbol {
        case logo(FluidModelLogo.Mark)
        case glyph(String)
    }

    /// Where a model runs, beside the card's title.
    enum Placement {
        case onDevice
        case mayUseAppleServers

        var text: String {
            switch self {
            case .onDevice: "On device"
            case .mayUseAppleServers: "May use Apple servers"
            }
        }
    }

    @Environment(\.theme) private var theme
    let symbol: Symbol
    /// What the card is for: "Speech model", "Cloud AI Providers".
    let title: String
    /// The model in use, or what the page behind the card holds.
    let detail: String
    var placement: Placement?
    /// Shown only when the model is not simply working.
    let status: String?
    let actionTitle: String?
    let info: ModelsCardInfo
    let onActivate: () -> Void

    @State private var isNoteShown = false
    @State private var noteDelay: Task<Void, Never>?

    /// Long enough that moving the pointer across the page opens nothing.
    private static let noteHoverDelay: Duration = .milliseconds(350)

    var body: some View {
        let padding = self.theme.metrics.spacing.xl
        Group {
            if let actionTitle = self.actionTitle {
                Button(action: self.onActivate) { self.content }
                    .fluidCardButton(padding: padding)
                    .accessibilityLabel(self.title)
                    .accessibilityValue([self.detail, self.placement?.text, self.status].compactMap(\.self).joined(separator: ", "))
                    .accessibilityHint(actionTitle)
            } else {
                FluidSurfaceCard(padding: padding) { self.content }
            }
        }
        // The info button sits over the card, where the card leaves room for it, so pressing it
        // never also presses the card.
        .overlayPreferenceValue(ModelsCardInfoSlot.self) { slot in
            GeometryReader { proxy in
                if let slot {
                    let frame = proxy[slot]
                    ModelsCardInfoButton(info: self.info)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        // The two models in use lead the page; the settings cards stay plain.
        .fluidLeadGlow(isOn: self.isModel)
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { self.showNote(false) }
    }

    private var isModel: Bool {
        if case .logo = self.symbol { return true }
        return false
    }

    /// The symbol and action sit above the title and detail.
    /// Fills the height the row gives it, so side-by-side cards stay level.
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                switch self.symbol {
                case let .logo(mark): FluidModelLogo(mark: mark, size: 44)
                case let .glyph(name): FluidGlyphTile(systemImage: name, size: 32)
                }
                Spacer(minLength: 0)
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Color.clear
                        .frame(width: ModelsCardInfoButton.size, height: ModelsCardInfoButton.size)
                        .anchorPreference(key: ModelsCardInfoSlot.self, value: .bounds) { $0 }
                    if let actionTitle = self.actionTitle {
                        FluidActionLabel(title: actionTitle)
                    }
                }
            }
            Spacer(minLength: self.isModel ? self.theme.metrics.spacing.xxl : self.theme.metrics.spacing.lg)
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                if self.isModel {
                    self.modelHeading
                } else {
                    Text(self.title)
                        .fluidText(.groupTitle)
                        .foregroundStyle(self.theme.look.text)
                }
                Text(self.detail)
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let status = self.status {
                    Text(status)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// What the model is for and where it runs, the first thing read on the page. Resting the pointer
    /// on it opens the same note as the info button.
    private var modelHeading: some View {
        HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.sm) {
            Text(self.title)
                .fluidText(.detailTitle)
                .foregroundStyle(self.theme.look.text)
            if let placement = self.placement {
                FluidChip(
                    text: placement.text,
                    systemImage: placement == .onDevice ? "lock.fill" : nil,
                    style: placement == .onDevice ? .accent : .neutral
                )
            }
        }
        .contentShape(Rectangle())
        .onHover { self.showNote($0) }
        .fluidPopover(isPresented: self.$isNoteShown, takesFocus: false) {
            ModelsCardInfoNote(info: self.info)
        }
    }

    private func showNote(_ show: Bool) {
        self.noteDelay?.cancel()
        self.noteDelay = nil
        guard show else {
            self.isNoteShown = false
            return
        }
        self.noteDelay = Task { @MainActor in
            try? await Task.sleep(for: Self.noteHoverDelay)
            guard !Task.isCancelled else { return }
            self.isNoteShown = true
        }
    }
}

/// What a card's info button explains: a heading, an example read at a glance, and a line or two.
private struct ModelsCardInfo {
    /// What goes in and what comes out.
    struct Example {
        let said: String
        var resultLabel = "You get"
        let result: String
    }

    /// Names the card for VoiceOver: "About speech model".
    let topic: String
    let heading: String
    var example: Example?
    let lines: [String]
}

/// Where a card leaves room for its info button, beside the card's action.
private struct ModelsCardInfoSlot: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? {
        nil
    }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// A round "i" beside a card's action that opens a short note on what the card is for. The note
/// closes on a click elsewhere or Escape.
private struct ModelsCardInfoButton: View {
    static var size: CGFloat {
        FluidActionSize.regular.height
    }

    let info: ModelsCardInfo
    @State private var isPresented = false

    var body: some View {
        Button {
            self.isPresented.toggle()
        } label: {
            Image(systemName: "info")
        }
        .fluidAction(size: .icon)
        .accessibilityLabel("About \(self.info.topic)")
        .fluidPopover(isPresented: self.$isPresented) {
            ModelsCardInfoNote(info: self.info)
        }
    }
}

/// The note a card's info button opens, and its title opens on hover.
private struct ModelsCardInfoNote: View {
    @Environment(\.theme) private var theme
    let info: ModelsCardInfo

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.info.heading)
                .fluidText(.rowTitle)
                .foregroundStyle(self.theme.look.text)
            if let example = self.info.example {
                Grid(alignment: .topLeading, horizontalSpacing: self.theme.metrics.spacing.md, verticalSpacing: self.theme.metrics.spacing.sm) {
                    GridRow {
                        Text("You say").foregroundStyle(self.theme.look.tertiaryText)
                        Text("“\(example.said)”").foregroundStyle(self.theme.look.secondaryText)
                    }
                    GridRow {
                        Text(example.resultLabel).foregroundStyle(self.theme.look.tertiaryText)
                        Text(example.result).foregroundStyle(self.theme.look.text)
                    }
                }
                .fluidText(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(self.theme.metrics.spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(self.theme.look.quietFill, in: RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous))
            }
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                ForEach(self.info.lines, id: \.self) { line in
                    Text(line)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 300, alignment: .leading)
    }
}
