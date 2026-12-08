//
//  AISettingsView+AdvancedSettings.swift
//  fluid
//
//  Extracted from AISettingsView.swift to keep view body under lint limit.
//

import AppKit
import SwiftUI

extension AIEnhancementSettingsView {
    var advancedSettingsCard: some View {
        let mode = SettingsStore.PromptMode.dictate
        let profiles = self.viewModel.dictationPromptProfiles.filter { $0.mode.normalized == mode }

        return VStack(alignment: .leading, spacing: FluidSettingsLayout.groupSpacing) {
            FluidPageHeader(
                title: "Choose how dictation is cleaned up",
                subtitle: "Used everywhere unless an app rule below says otherwise."
            )
            self.defaultStyleCards
            self.appPromptBindingsSection(mode: mode, profiles: profiles)
            self.moreStyles
            VStack(alignment: .leading, spacing: 0) {
                FluidGroupHeader(title: "Your own styles") {
                    Button("Add Style", systemImage: "plus") {
                        self.viewModel.openNewPromptEditor(prefillMode: mode)
                    }
                    .fluidAction(.primary)
                }
                FluidSettingsGroup {
                    if profiles.isEmpty {
                        FluidSettingsRow(
                            title: "No custom styles yet",
                            description: "Create a style for tone, formatting, or word choice."
                        )
                    } else {
                        ForEach(profiles) { profile in
                            self.customStyleRow(profile)
                        }
                    }
                }
            }
        }
        .sheet(item: self.$viewModel.promptEditorMode) { mode in
            self.promptEditorSheet(mode: mode)
        }
    }

    /// The style main dictation uses, picked from one card each. The page leads with these.
    private var defaultStyleCards: some View {
        let main = self.settings.dictationPromptSelection(for: .primary)
        let fluidAvailable = self.viewModel.isPrivateAIPromptAvailable()
        let stylesSupported = fluidAvailable && PrivateAIIntegrationService.readsDictationContext(
            model: PrivateAIIntegrationService.selectedModel.id
        )
        let fluidStyles: [FluidIntelligenceStyle] = fluidAvailable ? (stylesSupported ? FluidIntelligenceStyle.allCases : [.standard]) : []
        let chosen: CleanupStyleChoice? = switch main {
        case .off: .noCleanup
        case .privateAI: .fluid(stylesSupported ? self.settings.fluidIntelligenceStyle : .standard)
        case .default, .profile: nil
        }
        let choices = fluidStyles.map(CleanupStyleChoice.fluid) + [.noCleanup]
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 190), spacing: self.theme.metrics.spacing.md, alignment: .top)],
            alignment: .leading,
            spacing: self.theme.metrics.spacing.md
        ) {
            ForEach(choices, id: \.self) { choice in
                CleanupStyleCard(choice: choice, isSelected: choice == chosen) {
                    self.chooseDefaultStyle(choice)
                }
            }
        }
    }

    private func chooseDefaultStyle(_ choice: CleanupStyleChoice) {
        switch choice {
        case let .fluid(style):
            guard self.viewModel.isPrivateAIPromptAvailable() else { return }
            self.settings.fluidIntelligenceStyle = style
            self.settings.setDictationPromptSelection(.privateAI, for: .primary)
        case .noCleanup:
            self.settings.setDictationPromptSelection(.off, for: .primary)
        }
        NotificationCenter.default.post(name: .dictationPromptShortcutsChanged, object: nil)
    }

    /// Everything that is not one of the cards: Fluid Intelligence's own key and the cloud default.
    private var moreStyles: some View {
        let mode = SettingsStore.PromptMode.dictate
        let main = self.settings.dictationPromptSelection(for: .primary)
        let external = self.styleDetails(for: .default)
        let shortcut = self.settings.dictationPromptConfiguration(for: .privateAI).shortcut
        return FluidSettingsGroup(title: "More styles") {
            if self.viewModel.isPrivateAIPromptAvailable() {
                FluidSettingsRow(
                    title: "Fluid Intelligence key",
                    description: "A key of its own that always cleans up on this Mac.",
                    footnote: shortcut.map { "Shortcut \($0.displayString)" }
                ) {
                    Button("Edit shortcut") { self.viewModel.openPrivateAIPromptEditor() }
                        .fluidAction()
                        .fixedSize()
                }
            }
            FluidSettingsRow(
                title: SettingsStore.DictationModeLabels.externalDefault,
                description: external.summary,
                footnote: external.shortcut.map { "Shortcut \($0)" }
            ) {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    if main == .default { FluidStatusLabel(text: "Your default") }
                    Button(external.isReady ? "Edit style" : "Set up") {
                        self.viewModel.openDefaultPromptViewer(for: mode)
                    }
                    .fluidAction()
                }
                .fixedSize()
            }
        }
    }

    private func customStyleRow(_ profile: SettingsStore.DictationPromptProfile) -> some View {
        let name = profile.name.isEmpty ? "Untitled Style" : profile.name
        let details = self.styleDetails(for: .profile(profile.id))
        return FluidSettingsRow(
            title: name,
            description: details.summary,
            footnote: details.shortcut.map { "Shortcut \($0)" }
        ) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                if self.settings.dictationPromptSelection(for: .primary) == .profile(profile.id) {
                    FluidStatusLabel(text: "Your default")
                }
                Button("Edit style") { self.viewModel.openEditor(for: profile) }
                    .fluidAction()
                    .accessibilityLabel("Edit \(name)")
                Button(role: .destructive) {
                    self.viewModel.requestDeletePrompt(profile)
                } label: {
                    Image(systemName: "trash").fluidToolbarIcon()
                }
                .buttonStyle(FluidHoverIconButtonStyle())
                .help("Delete style")
                .accessibilityLabel("Delete \(name)")
            }
            .fixedSize()
        }
    }

    private func styleDetails(for selection: SettingsStore.DictationPromptSelection) -> (summary: String, shortcut: String?, isReady: Bool) {
        let configuration = self.settings.dictationPromptConfiguration(for: selection)
        let configuredProviderID = configuration.providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerID = configuredProviderID.isEmpty ? self.defaultExternalPromptProviderID : configuredProviderID
        let shortcut = configuration.shortcut?.displayString
        guard !providerID.isEmpty else { return ("Choose an AI provider", shortcut, false) }

        let provider = self.styleProviderName(for: providerID)
        let configuredModel = configuration.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = configuredModel.isEmpty ? self.viewModel.selectedModel(for: providerID) : configuredModel
        guard !model.isEmpty, self.viewModel.connectionStatus(for: providerID) == .success else {
            return ("\(provider) · Setup required", shortcut, false)
        }
        return ("\(provider) · \(ModelDisplayName.forID(model))", shortcut, true)
    }

    private func styleProviderName(for id: String) -> String {
        self.viewModel.cachedProviderItems.first { $0.id == id }?.name ?? self.viewModel.providerDisplayName(for: id)
    }

    private var defaultExternalPromptProviderID: String {
        DictationProviderRoute.externalFallbackProviderID(from: self.settings.selectedProviderID)
    }

    private func promptEditorSelection(for mode: PromptEditorMode) -> SettingsStore.DictationPromptSelection? {
        switch mode {
        case let .defaultPrompt(promptMode):
            guard promptMode.normalized == .dictate else { return nil }
            return .default
        case let .edit(promptID):
            guard self.viewModel.draftPromptMode.normalized == .dictate else { return nil }
            return .profile(promptID)
        case .newPrompt:
            return nil
        case .privateAI:
            return .privateAI
        }
    }

    private func preparePromptEditorConfigurationDraft(mode: PromptEditorMode) {
        self.promptEditorPrimarySelectionDraft = self.viewModel.dictationPromptSelection(for: .primary)

        if case .newPrompt = mode {
            let pending = self.viewModel.pendingNewPromptConfiguration
            self.promptEditorOriginalConfiguration = nil
            self.promptEditorShortcutDraft = pending?.shortcut
            let providerID = pending?.providerID.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.promptEditorProviderIDDraft = providerID.isEmpty
                ? self.viewModel.defaultVerifiedPromptProviderID()
                : providerID
            self.promptEditorModelDraft = pending?.modelName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if self.promptEditorModelDraft.isEmpty, !self.promptEditorProviderIDDraft.isEmpty {
                self.promptEditorModelDraft = self.viewModel.selectedModel(for: self.promptEditorProviderIDDraft)
            }
            return
        }

        let selection = self.promptEditorSelection(for: mode)
        let configuration = selection.map { self.settings.dictationPromptConfiguration(for: $0) }
        self.promptEditorOriginalConfiguration = configuration
        self.promptEditorShortcutDraft = configuration?.shortcut

        let providerID = configuration?.providerID.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.promptEditorProviderIDDraft = providerID.isEmpty ? self.viewModel.defaultVerifiedPromptProviderID() : providerID
        self.promptEditorModelDraft = configuration?.modelName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if self.promptEditorModelDraft.isEmpty, !self.promptEditorProviderIDDraft.isEmpty {
            self.promptEditorModelDraft = self.viewModel.selectedModel(for: self.promptEditorProviderIDDraft)
        }

        if mode.isPrivateAI {
            self.promptEditorProviderIDDraft = PrivateAIProviderFeature.shared.providerID
            self.promptEditorModelDraft = PrivateAIIntegrationService.configuredModelID
        }

        if mode.isDefault, let promptMode = mode.mode {
            self.viewModel.draftPromptMode = promptMode.normalized
        }
    }

    private func applyPromptEditorConfigurationDraft(mode: PromptEditorMode) {
        if case .newPrompt = mode {
            let providerID = self.promptEditorProviderIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let modelName = self.promptEditorModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            self.viewModel.pendingNewPromptConfiguration = SettingsStore.DictationPromptConfiguration(
                shortcut: self.promptEditorShortcutDraft,
                providerID: providerID,
                modelName: modelName
            )
            return
        }

        if let selection = self.promptEditorSelection(for: mode) {
            if self.promptEditorPrimarySelectionDraft == selection {
                self.viewModel.setDictationPromptSelection(selection, for: .primary)
            }
            let providerID = self.promptEditorProviderIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let modelName = self.promptEditorModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuration = SettingsStore.DictationPromptConfiguration(
                shortcut: self.promptEditorShortcutDraft,
                providerID: providerID,
                modelName: modelName
            )
            self.settings.setDictationPromptConfiguration(configuration, for: selection)
            NotificationCenter.default.post(name: .dictationPromptShortcutsChanged, object: nil)
        }
    }

    private func restorePromptEditorConfigurationDraft(mode: PromptEditorMode) {
        guard let selection = self.promptEditorSelection(for: mode) else { return }
        if let original = self.promptEditorOriginalConfiguration {
            self.settings.setDictationPromptConfiguration(original, for: selection)
        } else {
            self.settings.removeDictationPromptConfiguration(for: selection)
        }
        NotificationCenter.default.post(name: .dictationPromptShortcutsChanged, object: nil)
    }

    private func hasDefaultPromptCustomization(for mode: SettingsStore.PromptMode) -> Bool {
        if self.viewModel.hasDefaultPromptOverride(for: mode) {
            return true
        }
        guard mode.normalized == .dictate else { return false }
        let configuration = self.settings.dictationPromptConfiguration(for: .default)
        return configuration.shortcut != nil ||
            !configuration.providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !configuration.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func resetDefaultPrompt(for mode: SettingsStore.PromptMode) {
        self.viewModel.resetDefaultPromptOverride(for: mode)
        if mode.normalized == .dictate {
            self.settings.removeDictationPromptConfiguration(for: .default)
            self.promptEditorOriginalConfiguration = nil
            self.promptEditorShortcutDraft = nil
            self.promptEditorProviderIDDraft = ""
            self.promptEditorModelDraft = ""
            NotificationCenter.default.post(name: .dictationPromptShortcutsChanged, object: nil)
        }
        self.viewModel.openDefaultPromptViewer(for: mode)
    }

    private func syncDraftToPendingConfig() {
        guard self.viewModel.promptEditorMode?.isNewPrompt == true else { return }
        self.viewModel.pendingNewPromptConfiguration = SettingsStore.DictationPromptConfiguration(
            shortcut: self.promptEditorShortcutDraft,
            providerID: self.promptEditorProviderIDDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: self.promptEditorModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func shouldShowPromptEditorConfigurationPanel(for mode: PromptEditorMode) -> Bool {
        if case .newPrompt = mode {
            return self.viewModel.draftPromptMode.normalized == .dictate
        }
        if case .privateAI = mode {
            return true
        }
        return self.promptEditorSelection(for: mode) != nil
    }

    private func promptEditorConfigurationPanel(mode: PromptEditorMode) -> some View {
        let providers = self.viewModel.verifiedPromptProviders()
        return FluidSettingsGroup(title: mode.isPrivateAI ? nil : "Setup") {
            self.promptEditorShortcutRow(mode: mode)
            if !mode.isPrivateAI {
                self.promptEditorProviderRow
                self.promptEditorModelRow
                if providers.isEmpty {
                    FluidSettingsRow(title: "An AI provider is required") {
                        Button("Set up AI provider") { self.showingPromptProviderSetup = true }
                            .fluidAction()
                    }
                }
            }
        }
        .sheet(isPresented: self.$showingPromptProviderSetup) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                HStack {
                    Text("AI providers")
                        .fluidText(.detailTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { self.showingPromptProviderSetup = false }
                        .keyboardShortcut(.cancelAction)
                        .fluidAction()
                }
                FluidScrollView { self.addedExternalProvidersSection() }
            }
            .padding(self.theme.metrics.spacing.xxl)
            .frame(width: 640, height: 520)
            .background(self.theme.look.sheet)
            .appTheme(self.theme)
        }
    }

    private func promptEditorRecordingTarget(for mode: PromptEditorMode) -> ShortcutRecordingTarget? {
        if mode.isNewPrompt { return .newPrompt }
        guard let selection = self.promptEditorSelection(for: mode),
              let key = self.settings.dictationPromptConfigurationKey(for: selection)
        else { return nil }
        return .dictationPrompt(key)
    }

    private func stopPromptEditorShortcutRecording(for mode: PromptEditorMode) {
        guard let target = self.promptEditorRecordingTarget(for: mode),
              self.activeShortcutRecordingTarget == target
        else { return }
        self.activeShortcutRecordingTarget = nil
        self.shortcutRecordingMessage = nil
    }

    private func promptEditorShortcutRow(mode: PromptEditorMode) -> some View {
        let target = self.promptEditorRecordingTarget(for: mode)
        let isRecording = target != nil && self.activeShortcutRecordingTarget == target

        return FluidSettingsRow(
            title: "Shortcut",
            description: isRecording ? "Press a shortcut…" : self.promptEditorShortcutDraft?.displayString,
            error: isRecording ? self.shortcutRecordingMessage : nil
        ) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                if self.promptEditorShortcutDraft != nil && !isRecording {
                    Button("Clear") { self.promptEditorShortcutDraft = nil }
                        .fluidAction()
                }
                Button(isRecording ? "Stop recording" : (self.promptEditorShortcutDraft == nil ? "Add shortcut" : "Change")) {
                    if isRecording {
                        self.stopPromptEditorShortcutRecording(for: mode)
                    } else {
                        self.shortcutRecordingMessage = nil
                        self.activeShortcutRecordingTarget = target
                    }
                }
                .fluidAction()
                .disabled(target == nil)
                if mode.isPrivateAI {
                    Button("Settings") {
                        self.stopPromptEditorShortcutRecording(for: mode)
                        self.viewModel.closePromptEditor()
                        AppNavigationRouter.shared.request(.dictationShortcuts)
                    }
                    .fluidAction()
                }
            }
            .fixedSize()
        }
    }

    private var promptEditorProviderRow: some View {
        FluidSettingsRow(title: "AI provider") {
            Menu {
                let providers = self.viewModel.verifiedPromptProviders()
                if providers.isEmpty {
                    Text("No verified providers")
                } else {
                    ForEach(providers) { provider in
                        Button {
                            self.promptEditorProviderIDDraft = provider.id
                            let models = self.viewModel.models(for: provider.id)
                            if !models.contains(self.promptEditorModelDraft) {
                                self.promptEditorModelDraft = self.viewModel.selectedModel(for: provider.id)
                            }
                            self.syncDraftToPendingConfig()
                        } label: {
                            Label(provider.name, systemImage: provider.id == self.promptEditorProviderIDDraft ? "checkmark" : "")
                        }
                    }
                }
            } label: {
                Text(self.promptEditorProviderIDDraft.isEmpty ? "Choose provider" : self.styleProviderName(for: self.promptEditorProviderIDDraft))
            }
            .fluidDropdownStyle(fillsWidth: true)
            .frame(width: AISettingsLayout.promptEditorControlColumnWidth)
            .accessibilityLabel("AI provider")
        }
    }

    private var promptEditorModelRow: some View {
        FluidSettingsRow(title: "Model") {
            HStack(spacing: 8) {
                SearchableModelPicker(
                    models: self.viewModel.models(for: self.promptEditorProviderIDDraft),
                    selectedModel: self.promptEditorModelBinding,
                    onRefresh: nil,
                    selectionEnabled: !self.viewModel.models(for: self.promptEditorProviderIDDraft).isEmpty,
                    // The searchable control adds its horizontal padding outside its content width.
                    controlWidth: AISettingsLayout.promptEditorControlColumnWidth
                        - AISettingsLayout.providerRowControlHeight - 8
                        - 2 * SearchablePickerControlChrome.horizontalPadding,
                    controlHeight: AISettingsLayout.controlHeight
                )

                self.companionIconButton(
                    isRefreshing: self.viewModel.refreshingProviderID == self.promptEditorProviderIDDraft,
                    disabled: !self.canFetchModels(for: self.promptEditorProviderIDDraft),
                    opacity: self.canFetchModels(for: self.promptEditorProviderIDDraft) ? 1 : 0.45,
                    help: "Refresh model list"
                ) {
                    Task { await self.viewModel.fetchModels(for: self.promptEditorProviderIDDraft) }
                }
            }
        }
    }

    private var promptEditorModelBinding: Binding<String> {
        Binding(
            get: { self.promptEditorModelDraft },
            set: { newValue in
                self.promptEditorModelDraft = newValue
                self.syncDraftToPendingConfig()
            }
        )
    }

    private func shortcutKeycap(_ shortcut: String) -> some View {
        Text(shortcut)
            .fluidText(.label)
            .foregroundStyle(self.theme.look.secondaryText)
            .fluidFieldChrome(isFocused: false, padding: self.theme.metrics.spacing.xs)
            .accessibilityLabel("Shortcut \(shortcut)")
    }

    /// One titled part of the page. The title says what the part is for, so people
    /// never have to work it out from the controls inside.
    private func stylesSection<Trailing: View, Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .fluidText(.groupTitle)
                        .foregroundStyle(self.theme.look.text)
                    Text(subtitle)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                trailing()
            }
            content()
        }
    }

    /// Edit Mode picks its own model, apart from dictation's. Every choice gets its own
    /// row, and the download only appears when the model on this Mac is the one in use.
    var editModeSection: some View {
        let providerID = self.activeEditModeProviderID
        let providers = self.editModeVerifiedProviders
        return self.stylesSection(
            title: "Edit Mode (Beta)",
            subtitle: "Select text and say what to change. Edit Mode uses its own model, separate from dictation."
        ) {
            FluidSurfaceCard(padding: FluidSettingsLayout.rowInset) {
                VStack(alignment: .leading, spacing: 14) {
                    FluidManagementRow(title: "Runs on", detail: "Where your edits are processed.") {
                        FluidDropdownPicker(
                            "Runs on",
                            selectedTitle: self.editModeRunsOnTitle(providers: providers),
                            selection: self.editModeRunsOnBinding
                        ) {
                            ForEach(providers) { provider in
                                Text(provider.name).tag(provider.id)
                            }
                        }
                        .fluidDropdownStyle()
                        .labelsHidden()
                        .fixedSize()
                    }
                    FluidHairline()
                    if self.isPrivateAIProviderID(providerID) {
                        EditModeLocalModelRow()
                        FluidHairline()
                        EditModeScreenContextSettings(settings: self.settings)
                    } else {
                        self.editModeProviderModelRow(providerID: providerID)
                    }
                    FluidHairline()
                    FluidManagementRow(
                        title: "Shortcut",
                        detail: self.settings.rewriteModeShortcutEnabled
                            ? "Press it and say what you want."
                            : "Off. Turn it on in Settings to use Edit Mode."
                    ) {
                        HStack(spacing: 10) {
                            self.shortcutKeycap(self.settings.rewriteModeHotkeyShortcut.displayString)
                            Button("Change") { AppNavigationRouter.shared.request(.dictationShortcuts) }
                                .fluidGlassAction()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            self.settings.makeEditModeIndependentIfNeeded()
            if !providers.isEmpty { self.normalizeEditModeProviderSelection() }
        }
    }

    @ViewBuilder
    private func editModeProviderModelRow(providerID: String) -> some View {
        let models = self.editModeModels(for: providerID)
        if providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            FluidManagementRow(title: "Model", detail: "Add an AI provider to use Edit Mode.") {
                Button("Cloud AI Providers") { AppNavigationRouter.shared.request(.cloudProviders) }
                    .fluidGlassAction()
            }
        } else {
            FluidManagementRow(
                title: "Model",
                detail: "Which of your provider's models to use."
            ) {
                SearchableModelPicker(
                    models: models,
                    selectedModel: self.editModeModelBinding(for: providerID),
                    onRefresh: {
                        guard !self.isPrivateAIProviderID(providerID) else { return }
                        await self.viewModel.fetchModels(for: providerID)
                    },
                    isRefreshing: self.viewModel.refreshingProviderID == providerID,
                    refreshEnabled: self.canFetchModels(for: providerID),
                    selectionEnabled: !models.isEmpty,
                    controlWidth: AISettingsLayout.editModeControlWidth,
                    controlHeight: AISettingsLayout.controlHeight
                )
            }
        }
    }

    private func editModeRunsOnTitle(providers: [AIEnhancementSettingsViewModel.ProviderItemData]) -> String {
        providers.first(where: { $0.id == self.editModeSelectedProviderID })?.name ?? "Choose provider"
    }

    private var editModeRunsOnBinding: Binding<String> {
        Binding(
            get: { self.editModeSelectedProviderID },
            set: { selection in
                self.settings.rewriteModeSelectedProviderID = selection
                let models = self.editModeModels(for: selection)
                if !models.contains(self.settings.rewriteModeSelectedModel ?? "") {
                    self.settings.rewriteModeSelectedModel = models.first
                }
            }
        )
    }

    private func appPromptBindingsSection(
        mode: SettingsStore.PromptMode,
        profiles: [SettingsStore.DictationPromptProfile]
    ) -> some View {
        let bindings = self.viewModel.appBindings(for: mode)
        let scope = self.viewModel.promptRoutingScope(for: mode)
        return FluidSettingsGroup {
            Button {
                self.showsAppSpecificStyles.toggle()
            } label: {
                FluidSettingsBlock {
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        Text("App rules")
                            .fluidText(.rowTitle)
                            .foregroundStyle(self.theme.look.text)
                        Spacer(minLength: self.theme.metrics.spacing.sm)
                        if scope == .selectedAppsOnly {
                            Text("Listed apps only")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                        }
                        if !bindings.isEmpty {
                            Text(bindings.count == 1 ? "1 app" : "\(bindings.count) apps")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                        }
                        Image(systemName: self.showsAppSpecificStyles ? "chevron.down" : "chevron.right")
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.secondaryText)
                            .accessibilityHidden(true)
                    }
                }
            }
            .fluidSelectableRow(isSelected: false)
            .accessibilityValue(self.showsAppSpecificStyles ? "Expanded" : "Collapsed")

            if self.showsAppSpecificStyles {
                FluidSettingsRow(
                    title: "Where custom styles apply",
                    description: scope == .selectedAppsOnly ? "Other apps use a built-in style." : nil
                ) {
                    FluidDropdownPicker(
                        "Where custom styles apply",
                        selectedTitle: scope == .selectedAppsOnly ? "Listed apps only" : "All apps",
                        selection: Binding(
                            get: { self.viewModel.promptRoutingScope(for: mode) },
                            set: { self.viewModel.setPromptRoutingScope($0, for: mode) }
                        )
                    ) {
                        Text("All apps").tag(SettingsStore.PromptRoutingScope.allApps)
                        Text("Listed apps only").tag(SettingsStore.PromptRoutingScope.selectedAppsOnly)
                    }
                    .fluidDropdownStyle()
                    .fixedSize()
                }
                FluidSettingsRow(
                    title: "Apps with their own style",
                    description: bindings.isEmpty ? "Add an app to give it its own style." : nil
                ) {
                    Menu {
                        let targets = self.viewModel.appBindingTargets(for: mode)
                        if targets.isEmpty {
                            Text("No unassigned running apps")
                        } else {
                            ForEach(targets) { target in
                                Button(self.appBindingTargetMenuTitle(target)) {
                                    self.viewModel.addAppPromptBinding(for: mode, appBundleID: target.bundleID, appName: target.name)
                                }
                            }
                        }
                        Divider()
                        Button("Choose App…") { self.viewModel.addAppPromptBindingFromFilePicker(for: mode) }
                    } label: {
                        Text("Add App")
                    }
                    .fluidDropdownStyle()
                    .fixedSize()
                }
                ForEach(bindings) { binding in
                    self.appPromptBindingRow(binding, mode: mode, profiles: profiles)
                }
            }
        }
    }

    private func appPromptBindingRow(
        _ binding: SettingsStore.AppPromptBinding,
        mode: SettingsStore.PromptMode,
        profiles: [SettingsStore.DictationPromptProfile]
    ) -> some View {
        FluidSettingsRow(title: binding.appName) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Menu {
                    Button {
                        self.viewModel.setPromptID(nil, for: binding)
                    } label: {
                        Label(
                            SettingsStore.DictationModeLabels.externalDefault,
                            systemImage: binding.promptID == nil ? "checkmark" : ""
                        )
                    }
                    ForEach(profiles) { profile in
                        Button {
                            self.viewModel.setPromptID(profile.id, for: binding)
                        } label: {
                            Label(
                                profile.name.isEmpty ? "Untitled Style" : profile.name,
                                systemImage: binding.promptID == profile.id ? "checkmark" : ""
                            )
                        }
                    }
                    Divider()
                    Button("Add Style…") { self.viewModel.openNewPromptEditor(prefillMode: mode) }
                } label: {
                    Text(self.viewModel.promptName(for: mode, promptID: binding.promptID))
                        .lineLimit(2)
                }
                .fluidDropdownStyle(fillsWidth: true)
                .frame(maxWidth: AISettingsLayout.pickerWidth)
                .accessibilityLabel("Cleanup style for \(binding.appName)")
                .help(self.viewModel.promptName(for: mode, promptID: binding.promptID))

                Button(role: .destructive) {
                    self.viewModel.removeAppPromptBinding(binding)
                } label: {
                    Image(systemName: "trash").fluidToolbarIcon()
                }
                .buttonStyle(FluidHoverIconButtonStyle())
                .help("Remove app rule")
                .accessibilityLabel("Remove app rule for \(binding.appName)")
            }
        }
    }

    private var editModeVerifiedProviders: [AIEnhancementSettingsViewModel.ProviderItemData] {
        var providers = self.viewModel.cachedVerifiedProviderItems
        // The on-device Edit Mode model has its own download, so choosing it never
        // depends on dictation having verified a model.
        let feature = PrivateAIProviderFeature.shared
        if EditModeModelController.shared.model == nil {
            providers.removeAll { $0.id == feature.providerID }
        }
        if EditModeModelController.shared.model != nil, !providers.contains(where: { $0.id == feature.providerID }) {
            providers.append(.init(id: feature.providerID, name: feature.providerName, isBuiltIn: true))
        }
        return providers
            .sorted { lhs, rhs in
                lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    private var editModeSelectedProviderID: String {
        let current = self.settings.rewriteModeSelectedProviderID
        if self.isPrivateAIProviderID(current), EditModeModelController.shared.model == nil { return "" }
        if self.editModeVerifiedProviders.contains(where: { $0.id == current }) {
            return current
        }
        return self.editModeVerifiedProviders.first?.id ?? current
    }

    private var activeEditModeProviderID: String {
        self.editModeSelectedProviderID
    }

    private func editModeModelBinding(for providerID: String) -> Binding<String> {
        Binding(
            get: {
                let models = self.editModeModels(for: providerID)
                return ModelRepository.eligibleModel(
                    preferred: self.settings.rewriteModeSelectedModel,
                    from: models
                ) ?? ""
            },
            set: { newModel in
                self.settings.rewriteModeSelectedModel = newModel
            }
        )
    }

    private func normalizeEditModeProviderSelection() {
        // An unsupported local choice needs an explicit replacement, never an automatic API fallback.
        if self.isPrivateAIProviderID(self.settings.rewriteModeSelectedProviderID), EditModeModelController.shared.model == nil { return }
        guard let first = self.editModeVerifiedProviders.first else { return }
        let current = self.settings.rewriteModeSelectedProviderID
        if !self.editModeVerifiedProviders.contains(where: { $0.id == current }) {
            self.settings.rewriteModeSelectedProviderID = first.id
        }

        let providerID = self.settings.rewriteModeSelectedProviderID
        let models = self.editModeModels(for: providerID)
        let currentModel = self.settings.rewriteModeSelectedModel ?? ""
        if !models.contains(currentModel) {
            self.settings.rewriteModeSelectedModel = models.first
        }
    }

    private func editModeModels(for providerID: String) -> [String] {
        if self.isPrivateAIProviderID(providerID) {
            return ModelRepository.shared.defaultModels(for: providerID, task: .edit)
        }
        return self.viewModel.models(for: providerID)
    }

    private func isPrivateAIProviderID(_ providerID: String) -> Bool {
        PrivateFeatures.privateAIProvider &&
            providerID.trimmingCharacters(in: .whitespacesAndNewlines)
            == PrivateAIProviderFeature.shared.providerID
    }

    private func canFetchModels(for providerID: String) -> Bool {
        let apiKey = self.viewModel.providerAPIKey(for: providerID)
        let hasAPIKey = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let baseURL: String
        if let saved = self.viewModel.savedProviders.first(where: { $0.id == providerID }) {
            baseURL = saved.baseURL
        } else {
            baseURL = ModelRepository.shared.defaultBaseURL(for: providerID)
        }
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = self.viewModel.isLocalEndpoint(trimmedBaseURL)

        return isLocal ? !trimmedBaseURL.isEmpty : (hasAPIKey && !trimmedBaseURL.isEmpty)
    }

    private func appBindingTargetMenuTitle(_ target: AIEnhancementSettingsViewModel.AppBindingTarget) -> String {
        if target.name.caseInsensitiveCompare(target.bundleID) == .orderedSame {
            return target.bundleID
        }
        return "\(target.name) (\(target.bundleID))"
    }

    func promptEditorSheet(mode: PromptEditorMode) -> some View {
        let spacing = self.theme.metrics.spacing
        let target = self.promptEditorRecordingTarget(for: mode)
        let isRecording = target != nil && self.activeShortcutRecordingTarget == target
        let title: String
        switch mode {
        case .defaultPrompt: title = "Edit \(SettingsStore.DictationModeLabels.externalDefault)"
        case .newPrompt: title = "Add Style"
        case .edit: title = "Edit Style"
        case .privateAI: title = "\(SettingsStore.DictationModeLabels.smart) shortcut"
        }

        return VStack(spacing: 0) {
            Text(title)
                .fluidText(.detailTitle)
                .foregroundStyle(self.theme.look.text)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, spacing.xxl)
                .padding(.vertical, spacing.lg)

            FluidScrollView {
                VStack(alignment: .leading, spacing: FluidSettingsLayout.groupSpacing) {
                    if !mode.isPrivateAI {
                        self.promptEditorInstructions(mode: mode)
                    }
                    if self.shouldShowPromptEditorConfigurationPanel(for: mode) {
                        self.promptEditorConfigurationPanel(mode: mode)
                    }
                    if self.viewModel.draftPromptMode == .dictate && !mode.isPrivateAI {
                        self.promptEditorTest
                    } else if self.promptTest.isActive {
                        Text("Testing is available for dictation styles.")
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.secondaryText)
                            .onAppear { self.promptTest.deactivate() }
                    }
                }
                .padding(.horizontal, spacing.xxl)
                .padding(.bottom, spacing.lg)
            }

            FluidHairline()

            HStack(spacing: spacing.sm) {
                if mode.isDefault,
                   let promptMode = mode.mode,
                   self.hasDefaultPromptCustomization(for: promptMode)
                {
                    Button("Reset Default") { self.resetDefaultPrompt(for: promptMode) }
                        .fluidAction()
                        .disabled(isRecording)
                        .help("Clear the custom instructions, provider, model, and shortcut")
                }

                Spacer(minLength: 0)

                Button("Cancel") {
                    self.stopPromptEditorShortcutRecording(for: mode)
                    self.restorePromptEditorConfigurationDraft(mode: mode)
                    self.viewModel.closePromptEditor()
                }
                .keyboardShortcut(.cancelAction)
                .fluidAction()

                Button("Save") {
                    self.applyPromptEditorConfigurationDraft(mode: mode)
                    self.viewModel.savePromptEditor(mode: mode)
                }
                .fluidAction(.primary)
                .disabled(isRecording || (!mode.isDefault && self.viewModel.draftPromptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .padding(.horizontal, spacing.xxl)
            .padding(.vertical, spacing.lg)
        }
        .frame(width: mode.isPrivateAI ? 620 : FluidPageLayout.Width.form.maximum)
        .frame(
            minHeight: mode.isPrivateAI ? 220 : 420,
            idealHeight: mode.isPrivateAI ? 230 : 700,
            maxHeight: mode.isPrivateAI ? 260 : 720
        )
        .background(self.theme.look.sheet)
        .onAppear {
            self.preparePromptEditorConfigurationDraft(mode: mode)
        }
        .onDisappear {
            self.stopPromptEditorShortcutRecording(for: mode)
            self.promptTest.deactivate()
        }
        .onChange(of: self.viewModel.promptEditorSessionID) { _, _ in
            self.preparePromptEditorConfigurationDraft(mode: mode)
        }
        .onChange(of: self.promptEditorProviderIDDraft) { _, providerID in
            self.promptTest.updateDraftConfiguration(providerID: providerID, model: self.promptEditorModelDraft)
        }
        .onChange(of: self.promptEditorModelDraft) { _, model in
            self.promptTest.updateDraftConfiguration(providerID: self.promptEditorProviderIDDraft, model: model)
        }
        .onChange(of: self.activeShortcutRecordingTarget) { oldValue, newValue in
            if case .newPrompt = mode {
                if newValue == nil, oldValue != nil {
                    if let pending = self.viewModel.pendingNewPromptConfiguration {
                        self.promptEditorShortcutDraft = pending.shortcut
                    } else {
                        self.promptEditorShortcutDraft = nil
                    }
                }
                return
            }
            guard newValue == nil, oldValue != nil,
                  let selection = self.promptEditorSelection(for: mode)
            else {
                return
            }
            self.promptEditorShortcutDraft = self.settings.dictationPromptConfiguration(for: selection).shortcut
        }
        .onChange(of: self.viewModel.selectedProviderID) { _, _ in
            self.autoDisablePromptTestIfNeeded()
        }
        .onChange(of: self.viewModel.providerAPIKeys) { _, _ in
            self.autoDisablePromptTestIfNeeded()
        }
        .onChange(of: self.viewModel.savedProviders) { _, _ in
            self.autoDisablePromptTestIfNeeded()
        }
    }

    private func promptEditorInstructions(mode: PromptEditorMode) -> some View {
        FluidSettingsGroup {
            if !mode.isDefault {
                FluidSettingsRow(title: "Name") {
                    TextField("Style name", text: self.$viewModel.draftPromptName)
                        .textFieldStyle(.plain)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.text)
                        .focused(self.$isPromptNameFocused)
                        .fluidFieldChrome(isFocused: self.isPromptNameFocused)
                        .frame(width: AISettingsLayout.promptEditorControlColumnWidth)
                        .accessibilityLabel("Style name")
                }
            }
            FluidSettingsBlock {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    Text("Instructions")
                        .fluidText(.rowTitle)
                        .foregroundStyle(self.theme.look.text)
                    PromptTextView(
                        text: self.$viewModel.draftPromptText,
                        contentInset: self.theme.metrics.spacing.md
                    )
                    .id(self.viewModel.promptEditorSessionID)
                    .frame(height: 144)
                    .fluidFieldChrome(isFocused: false, padding: 0)
                    .accessibilityLabel("Instructions")
                    .onChange(of: self.viewModel.draftPromptText) { _, newValue in
                        guard self.viewModel.draftPromptMode == .dictate else { return }
                        let combined = self.viewModel.combinedDraftPrompt(newValue, mode: self.viewModel.draftPromptMode)
                        self.promptTest.updateDraftPromptText(combined)
                    }
                }
            }
            if self.viewModel.draftPromptMode != .dictate {
                FluidSettingsBlock {
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                        Text("Selected text is added automatically.")
                            .fluidText(.body)
                            .foregroundStyle(self.theme.look.secondaryText)
                        Text(SettingsStore.contextTemplateText())
                            .fluidText(.label)
                            .fontDesign(.monospaced)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fluidFieldChrome(isFocused: false)
                    }
                }
            }
        }
    }

    private var promptEditorTest: some View {
        let shortcut = self.settings.primaryDictationShortcutDisplayString
        let canTest = DictationAIPostProcessingGate.isProviderConfigured(
            providerID: self.promptEditorProviderIDDraft,
            model: self.promptEditorModelDraft
        )
        return FluidSettingsGroup {
            FluidSettingsRow(
                title: "Test this style",
                description: canTest
                    ? (self.promptTest.isActive ? "Press \(shortcut) to dictate a sample. The result appears here." : nil)
                    : "Choose an AI provider and model to test."
            ) {
                Toggle("Test this style", isOn: Binding(
                    get: { self.promptTest.isActive },
                    set: { enabled in
                        if enabled {
                            let combined = self.viewModel.combinedDraftPrompt(self.viewModel.draftPromptText, mode: self.viewModel.draftPromptMode)
                            self.promptTest.activate(
                                draftPromptText: combined,
                                providerID: self.promptEditorProviderIDDraft,
                                model: self.promptEditorModelDraft
                            )
                        } else {
                            self.promptTest.deactivate()
                        }
                    }
                ))
                .labelsHidden()
                .fluidSwitch()
                .fixedSize()
                .disabled(!canTest)
            }
            if self.promptTest.isActive {
                if self.promptTest.isProcessing {
                    FluidSettingsBlock {
                        ProgressView("Cleaning up text…").controlSize(.small)
                    }
                }
                if !self.promptTest.lastError.isEmpty {
                    FluidSettingsBlock {
                        Label(self.promptTest.lastError, systemImage: "exclamationmark.triangle")
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.text)
                            .textSelection(.enabled)
                    }
                }
                FluidSettingsBlock {
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                        self.promptTestResult("Raw transcription", text: self.promptTest.lastTranscriptionText)
                        self.promptTestResult("Cleaned-up text", text: self.promptTest.lastOutputText)
                    }
                }
            }
        }
    }

    private func promptTestResult(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text(title)
                .fluidText(.rowTitle)
                .foregroundStyle(self.theme.look.text)
            PromptTextView(text: .constant(text), isEditable: false, contentInset: self.theme.metrics.spacing.md)
                .frame(height: 96)
                .fluidFieldChrome(isFocused: false, padding: 0)
                .accessibilityLabel(title)
        }
    }

    private func autoDisablePromptTestIfNeeded() {
        guard self.promptTest.isActive else { return }
        if !self.viewModel.isAIPostProcessingConfiguredForDictation() {
            self.promptTest.deactivate()
        }
    }

    func openDefaultPromptViewer(for mode: SettingsStore.PromptMode) {
        self.viewModel.openDefaultPromptViewer(for: mode)
    }

    func openNewPromptEditor(prefillMode: SettingsStore.PromptMode = .edit) {
        self.viewModel.openNewPromptEditor(prefillMode: prefillMode)
    }

    func openPrivateAIPromptEditor() {
        self.viewModel.openPrivateAIPromptEditor()
    }

    func openEditor(for profile: SettingsStore.DictationPromptProfile) {
        self.viewModel.openEditor(for: profile)
    }

    func closePromptEditor() {
        self.viewModel.closePromptEditor()
    }

    // MARK: - Prompt Test Gating

    func isAIPostProcessingConfiguredForDictation() -> Bool {
        self.viewModel.isAIPostProcessingConfiguredForDictation()
    }

    func savePromptEditor(mode: PromptEditorMode) {
        self.viewModel.savePromptEditor(mode: mode)
    }
}

/// One card on the Cleanup Styles page: a Fluid Intelligence style, or no cleanup at all.
enum CleanupStyleChoice: Hashable {
    case fluid(FluidIntelligenceStyle)
    case noCleanup

    var title: String {
        switch self {
        case .fluid(.standard): "Standard"
        case .fluid(.lightTouch): "Light touch"
        case .fluid(.prose): "Prose"
        case .fluid(.structured): "Structured"
        case .noCleanup: "No cleanup"
        }
    }

    var summary: String {
        switch self {
        case .fluid(.standard): "Fixes punctuation and drops fillers"
        case .fluid(.lightTouch): "Keeps your wording, only drops fillers"
        case .fluid(.prose): "Writes paragraphs, rarely lists"
        case .fluid(.structured): "Uses more lists and paragraphs"
        case .noCleanup: "Your exact words, no AI"
        }
    }
}

private struct CleanupStyleCard: View {
    @Environment(\.theme) private var theme
    let choice: CleanupStyleChoice
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: self.choose) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(self.choice.title)
                        .fluidText(.itemTitle)
                        .foregroundStyle(self.theme.look.text)
                    Spacer(minLength: self.theme.metrics.spacing.sm)
                    if self.isSelected {
                        Image(systemName: "checkmark")
                            .fluidText(.rowTitle)
                            .foregroundStyle(self.theme.look.text)
                            .accessibilityHidden(true)
                    }
                }
                Text(self.choice.summary)
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        }
        .fluidCardButton(padding: self.theme.metrics.spacing.lg)
        .fluidLeadGlow(isOn: self.isSelected)
        .accessibilityLabel(self.choice.title)
        .accessibilityValue(self.isSelected ? "Your default" : "")
        .accessibilityHint("Use for every dictation")
        .accessibilityAddTraits(self.isSelected ? .isSelected : [])
    }
}
