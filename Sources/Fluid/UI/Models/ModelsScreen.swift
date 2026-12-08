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
            label: self.usesAppleServers ? "Speech model · May use Apple servers" : "Speech model · On device",
            name: self.settings.selectedSpeechModel.humanReadableName,
            status: self.speechStatus,
            actionTitle: "Change",
            info: self.speechInfo
        ) {
            self.openPicker = .speech
        }
        if self.isCleanupAvailable {
            ModelsCard(
                symbol: .logo(.cleanup),
                // Dictation routed to a cloud provider or switched off leaves nothing running on this Mac.
                label: self.cleanup.routesDictationThroughPrivateAI ? "Cleanup model · On device" : "Cleanup model",
                name: self.cleanup.selectedPrivateAIModel.displayName,
                status: self.cleanupStatus,
                actionTitle: "Change",
                info: Self.cleanupInfo,
                onActivate: { self.openCleanupPicker() }
            )
        } else {
            ModelsCard(
                symbol: .logo(.cleanup),
                label: "Cleanup model",
                name: "Not in this build",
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
            heading: "Turns your voice into text",
            lines: [
                self.usesAppleServers ? "Apple may process your audio on its servers." : "Works without internet once it’s downloaded.",
                "Change also sets your language.",
            ]
        )
    }

    private static let cleanupInfo = ModelsCardInfo(
        topic: "cleanup model",
        heading: "Fluid Intelligence",
        lines: [
            "Our own models, trained on real dictation to turn what you say into finished writing.",
            "Fixes punctuation and capitals, drops filler words and repeats, and follows your corrections, like “no, make that Tuesday.”",
            "Formats lists, paragraphs and emails the way you’d type them.",
            "Runs privately on your Mac, in many languages.",
        ]
    )

    private var settingsCards: some View {
        Group {
            ModelsCard(
                symbol: .glyph("cloud"),
                label: "For cleanup, Edit Mode, and Command Mode",
                name: "Cloud AI Providers",
                status: nil,
                actionTitle: "Open",
                info: ModelsCardInfo(
                    topic: "Cloud AI Providers",
                    heading: "Your own AI provider",
                    lines: [
                        "The speech model and cleanup model above are all you need for dictation.",
                        "Want more, like the latest models from OpenAI or Anthropic? Add your own API key, or connect a local app like LM Studio or Ollama.",
                        "Text sent to a cloud provider leaves your Mac.",
                    ]
                )
            ) {
                self.section = .cloudProviders
            }
            ModelsCard(
                symbol: .glyph("text.alignleft"),
                label: "Tone, formatting, and app rules",
                name: "Cleanup Styles",
                status: nil,
                actionTitle: "Open",
                info: ModelsCardInfo(
                    topic: "Cleanup Styles",
                    heading: "How your cleaned-up text reads",
                    lines: [
                        "For example, casual in chat and formal in email.",
                        "Each app can have its own style, and each style its own model.",
                    ]
                )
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
            actionTitle: "Open",
            info: ModelsCardInfo(
                topic: "Edit Mode",
                heading: "How it works",
                lines: [
                    "Select text, press the Edit Mode shortcut, and say the change.",
                    "For example, “make this shorter”.",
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
    let info: ModelsCardInfo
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
    }

    private var isModel: Bool {
        if case .logo = self.symbol { return true }
        return false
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
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Color.clear
                        .frame(width: ModelsCardInfoButton.size, height: ModelsCardInfoButton.size)
                        .anchorPreference(key: ModelsCardInfoSlot.self, value: .bounds) { $0 }
                    if let actionTitle = self.actionTitle {
                        FluidActionLabel(title: actionTitle)
                    }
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

/// What a card's info button explains, in a heading and a few short lines.
private struct ModelsCardInfo {
    /// Names the card for VoiceOver: "About speech model".
    let topic: String
    let heading: String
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
        FluidButtonSize.small.controlHeight
    }

    @Environment(\.theme) private var theme
    let info: ModelsCardInfo
    @State private var isPresented = false

    var body: some View {
        Button {
            self.isPresented.toggle()
        } label: {
            Image(systemName: "info")
                .font(.fluidSystem(size: 12, weight: .semibold))
        }
        .fluidGlassAction(circular: true)
        .accessibilityLabel("About \(self.info.topic)")
        .fluidPopover(isPresented: self.$isPresented) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text(self.info.heading)
                    .fluidText(.rowTitle)
                    .foregroundStyle(self.theme.look.text)
                ForEach(self.info.lines, id: \.self) { line in
                    Text(line)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(self.theme.metrics.spacing.lg)
            .frame(width: 280, alignment: .leading)
        }
    }
}
