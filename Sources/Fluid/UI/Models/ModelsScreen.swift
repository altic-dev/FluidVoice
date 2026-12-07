import SwiftUI

/// One page for model selection, provider setup and modes.
struct ModelsScreen: View {
    /// The open pop-up carries its own data, so a sheet can never open before its content exists.
    private enum Picker: Identifiable {
        case speech
        case cleanup(CleanupModelPickerContent, managing: Bool)

        var id: String {
            switch self {
            case .speech: "speech"
            case .cleanup: "cleanup"
            }
        }
    }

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

    @State private var openPicker: Picker?
    @State private var memoryBytes: UInt64?
    @State private var recommendedCleanupModelID: String?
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

    private var isCleanupAvailable: Bool { PrivateAIProviderFeature.shared.isAvailable }

    var body: some View {
        Group {
            switch self.section {
            case .overview, .speechPicker:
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
            if section == .speechPicker {
                self.section = .overview
                self.openPicker = .speech
            }
        }
        .fluidCanvas()
        .fluidPageActions(enabled: self.section == .overview && self.isCleanupAvailable) {
            Button("Manage") { self.openCleanupPicker(managing: true) }
                .help("Manage cleanup models")
                .accessibilityLabel("Manage cleanup models")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openScreenContextSettings)) { _ in
            self.openPicker = nil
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
        .task(id: "\(self.cleanup.privateAISelectedModelID)|\(self.cleanup.isBusy)") {
            guard !self.cleanup.isBusy else { return }
            let selected = self.cleanup.selectedPrivateAIModel
            let files = await PrivateAISettingsController.readModelFiles([selected])
            guard !Task.isCancelled else { return }
            self.selectedCleanupFiles = files[selected.id]
        }
        .fluidPopup(item: self.$openPicker) { picker in
            switch picker {
            case .speech:
                SpeechModelPicker(viewModel: self.speech, settings: self.settings, memoryBytes: self.memoryBytes) {
                    self.openPicker = nil
                }
            case let .cleanup(content, managing):
                CleanupModelPicker(
                    controller: self.cleanup,
                    content: content,
                    memoryBytes: self.memoryBytes,
                    showsManagement: managing,
                    close: { self.openPicker = nil },
                    sendFeedback: { model in self.sendCleanupFeedback(model, content: content) }
                ) {
                    self.enhancementContent(.cleanupManagement)
                }
            }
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

    private func modelsDetail<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let page = content()
        return FluidScrollView {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                Button("Back to \(SidebarItem.models.title)", systemImage: "chevron.left") {
                    self.section = .overview
                }
                .fluidAction()

                page
            }
            .fluidPageContent()
        }
    }

    @ViewBuilder
    private var modelCards: some View {
        ModelsCard(
            symbol: .logo(.speech(self.settings.selectedSpeechModel)),
            label: "Speech model & language",
            name: self.settings.selectedSpeechModel.humanReadableName,
            status: self.speechStatus,
            actionTitle: "Change"
        ) {
            self.openPicker = .speech
        }
        if self.isCleanupAvailable {
            ModelsCard(
                symbol: .logo(.cleanup),
                label: "Tidies up your words",
                name: self.cleanup.selectedPrivateAIModel.displayName,
                status: self.cleanupStatus,
                actionTitle: "Change",
                onActivate: { self.openCleanupPicker() }
            )
        } else {
            ModelsCard(
                symbol: .logo(.cleanup),
                label: "Tidies up your words",
                name: "Not in this build",
                status: "Fluid Intelligence isn’t included here.",
                actionTitle: nil
            ) {}
        }
    }

    private var settingsCards: some View {
        Group {
            ModelsCard(
                symbol: .glyph("cloud"),
                label: "For cleanup, Edit Mode, and Command Mode",
                name: "Cloud AI Providers",
                status: nil,
                actionTitle: "Open"
            ) {
                self.section = .cloudProviders
            }
            ModelsCard(
                symbol: .glyph("text.alignleft"),
                label: "Tone, formatting, and app rules",
                name: "Cleanup Styles",
                status: nil,
                actionTitle: "Open"
            ) {
                self.section = .cleanupStyles
            }
        }
    }

    private var editModeCard: some View {
        ModelsCard(
            symbol: .glyph("pencil.line"),
            label: "Edit selected text with your voice",
            name: "Edit Mode (Beta)",
            status: nil,
            actionTitle: "Open"
        ) {
            self.section = .editMode
        }
    }

    /// Only states that differ from "working normally"; the card itself already says this model is in use.
    private var speechStatus: String? {
        if let model = self.speech.downloadingModel {
            return "Downloading \(model.humanReadableName) · \(Int((self.speech.downloadProgress * 100).rounded()))%"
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

    private func openCleanupPicker(managing: Bool = false) {
        let languageID = VoiceEngineLanguageCatalog.preferredLanguageID(settings: self.settings)
        let content = CleanupModelPickerContent(
            languageID: languageID,
            languageName: VoiceEngineLanguageCatalog.displayName(forLanguageID: languageID),
            models: PrivateAIModelRegistry.modelIDs().compactMap { PrivateAIModelRegistry.model(id: $0) },
            recommendedModelID: self.recommendedCleanupModelID
        )
        self.openPicker = .cleanup(content, managing: managing)
    }

    private func sendCleanupFeedback(_ model: PrivateAIRegisteredModel, content: CleanupModelPickerContent) {
        let draft = FeedbackDraft(
            category: .issue,
            message: """
            I’d like better cleanup for \(content.languageName).
            Cleanup model: \(model.displayName)
            Speech model: \(self.settings.selectedSpeechModel.humanReadableName)
            """,
            includeDetails: true
        )
        self.openPicker = nil
        self.openFeedback(draft)
    }
}

private struct ModelsCard: View {
    /// A model shows its maker's logo; a settings page shows a symbol.
    enum Symbol {
        case logo(FluidModelLogo.Mark)
        case glyph(String)
    }

    @Environment(\.theme) private var theme
    let symbol: Symbol
    let label: String
    let name: String
    /// Shown only when the model is not simply working.
    let status: String?
    let actionTitle: String?
    let onActivate: () -> Void

    var body: some View {
        let padding = self.theme.metrics.spacing.xl
        Group {
            if let actionTitle = self.actionTitle {
                Button(action: self.onActivate) { self.content }
                    .fluidCardButton(padding: padding)
                    .accessibilityLabel(self.name)
                    .accessibilityValue([self.label, self.status].compactMap(\.self).joined(separator: ", "))
                    .accessibilityHint(actionTitle)
            } else {
                FluidSurfaceCard(padding: padding) { self.content }
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The symbol and action sit above the description and name.
    /// Fills the height the row gives it, so side-by-side cards stay level.
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                switch self.symbol {
                case let .logo(mark): FluidModelLogo(mark: mark, size: 44)
                case let .glyph(name): FluidGlyphTile(systemImage: name, size: 44)
                }
                Spacer(minLength: 0)
                if let actionTitle = self.actionTitle {
                    FluidActionLabel(title: actionTitle)
                }
            }
            Spacer(minLength: self.theme.metrics.spacing.xxl)
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                Text(self.label)
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.tertiaryText)
                Text(self.name)
                    .fluidText(.itemTitle)
                    .foregroundStyle(self.theme.look.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let status = self.status {
                    Text(status)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
