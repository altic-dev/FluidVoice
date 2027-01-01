import AppKit
import AVFoundation
import Combine
import SwiftUI

/// Presentation only: preserve the user's selected model and the language catalog's order.
enum OnboardingModelRecommendation {
    static func defaultRoutes(forLanguageID languageID: String, from availableRoutes: [VoiceEngineLanguageRoute], memoryBytes: UInt64) -> [VoiceEngineLanguageRoute] {
        guard let first = availableRoutes.first else { return [] }
        if let model = DashboardModelRecommendationPolicy.speechModel(
            memoryBytes: memoryBytes, language: languageID, available: availableRoutes.map(\.model)
        ), let route = availableRoutes.first(where: { $0.model == model }) {
            return [route]
        }
        guard languageID == "en" else { return [first] }
        // Keep the established fallbacks when the current model is unavailable.
        var routes = [first]
        if let builtIn = availableRoutes.first(where: { $0.model == .appleSpeech || $0.model == .appleSpeechAnalyzer }),
           builtIn.id != first.id
        {
            routes.append(builtIn)
        }
        return routes
    }
}

struct WelcomeView: View {
    @EnvironmentObject var appServices: AppServices
    @ObservedObject var meetingHistory: MeetingHistorySnapshot
    @Binding var selectedSidebarItem: SidebarItem?
    @Binding var requestedMeetingRoute: MeetingRoute?
    let accessibilityEnabled: Bool
    let openAccessibilitySettings: () -> Void
    let openFluidIntelligenceDemo: () -> Void
    let openShortcutSettings: () -> Void

    var body: some View {
        DashboardView(
            asr: self.appServices.asr,
            meetingHistory: self.meetingHistory,
            selectedSidebarItem: self.$selectedSidebarItem,
            requestedMeetingRoute: self.$requestedMeetingRoute,
            accessibilityEnabled: self.accessibilityEnabled,
            openAccessibilitySettings: self.openAccessibilitySettings,
            openFluidIntelligenceDemo: self.openFluidIntelligenceDemo,
            openShortcutSettings: self.openShortcutSettings
        )
        .task {
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
            await AudioStartupGate.shared.waitUntilOpen()
            guard !Task.isCancelled else { return }
            self.appServices.asr.micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            await self.appServices.asr.checkIfModelsExistAsync()
        }
    }
}

struct OnboardingFlowView: View {
    @EnvironmentObject var appServices: AppServices
    private var asr: ASRService {
        self.appServices.asr
    }

    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var installations = SpeechModelInstallationSnapshot.shared
    @StateObject private var aiSetup = OnboardingAISetupController.live
    @ObservedObject private var modelSetup = OnboardingModelSetup.live
    @State private var recommendationMemoryBytes: UInt64 = 0

    @Binding var currentStep: Int
    let accessibilityEnabled: Bool
    let accessibilitySetupInProgress: Bool
    let finishOnboardingAtGettingStarted: () -> Void
    let openAccessibilitySettings: () -> Void
    let restartApp: () -> Void
    let menuBarManager: MenuBarManager
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?
    @Binding var tryout: OnboardingTryout
    let theme: AppTheme

    @State private var selectedLanguageID = SettingsStore.shared.onboardingSelectedLanguageID
    @State private var selectedModelRouteID: String?
    @State private var typingAccess = TypingAccess.current
    @State private var onboardingInputDevices: [AudioDevice.Device] = []
    @State private var selectedOnboardingInputUID = ""
    @State private var previewedOnboardingInputUID: String?
    @State private var onboardingMicrophoneLevel: CGFloat = 0
    @State private var lastOnboardingMicrophoneLevelUpdate: TimeInterval = 0
    @State private var microphonePreviewTask: Task<Void, Never>?
    @State private var microphonePreviewGeneration: UInt64 = 0
    @State private var onboardingMicrophoneRefreshGeneration: UInt64 = 0
    @State private var isOnboardingFlowVisible = false
    @State private var isShowingAllLanguages = false
    /// Advanced's picks. They take effect when its main button is clicked.
    @State private var pickedVoiceRouteID: String?
    @State private var pickedCleanup: OnboardingCleanupChoice?
    @State private var existingCleanup: OnboardingExistingCleanup?
    @State private var languageSearchText = ""
    @FocusState private var isLanguageSearchFocused: Bool
    @State private var hasPlayedLandingWelcomeSound = false
    private var step: OnboardingStep {
        OnboardingStep(rawValue: self.currentStep) ?? .voiceModel
    }

    private var progress: OnboardingProgress {
        OnboardingProgress(step: self.step.rawValue + 1, total: OnboardingStep.allCases.count)
    }

    private var recommendedRoute: VoiceEngineLanguageRoute? {
        self.defaultDisplayedModelRoutes.first
    }

    /// Some builds have no cleanup engine, and some Macs can't run it.
    private var isCleanupAvailable: Bool {
        PrivateFeatures.privateAIProvider && self.aiSetup.phase != .unavailable
    }

    /// Nil when cleanup isn't used.
    private var cleanupState: OnboardingModelState? {
        guard self.isCleanupAvailable else { return nil }
        if self.settings.isOnboardingCleanupPending {
            if self.aiSetup.errorMessage != nil, !self.aiSetup.isBusy { return .failed("Couldn't set up text cleanup") }
            return .preparing(
                status: self.aiSetup.statusText,
                fraction: self.aiSetup.phase == .downloading ? self.aiSetup.progress?.fraction : nil
            )
        }
        return self.settings.dictationPromptSelection == .privateAI ? .ready : nil
    }

    private var selectedCleanupID: String? {
        switch self.cleanupState {
        case .preparing, .failed: self.settings.onboardingCleanupModelID ?? self.aiSetup.model?.id
        case .ready: PrivateAIIntegrationService.configuredModelID
        case nil: nil
        }
    }

    private var isVoiceModelSetupRunning: Bool {
        self.modelSetup.voiceModel == .preparing
    }

    private var popularOnboardingLanguages: [VoiceEngineLanguage] {
        VoiceEngineLanguageCatalog.popularLanguages()
    }

    private var selectedOnboardingLanguage: VoiceEngineLanguage {
        VoiceEngineLanguageCatalog.language(id: self.selectedLanguageID)
            ?? VoiceEngineLanguageCatalog.language(id: "en")
            ?? VoiceEngineLanguage(id: "en", displayName: "English", aliases: [], isPopular: true)
    }

    private var searchedOnboardingLanguages: [VoiceEngineLanguage] {
        VoiceEngineLanguageCatalog.searchableLanguages(query: self.languageSearchText)
    }

    private var selectedLanguageRoutes: [VoiceEngineLanguageRoute] {
        VoiceEngineLanguageCatalog.routes(for: self.selectedOnboardingLanguage)
    }

    private var selectedOnboardingRoute: VoiceEngineLanguageRoute? {
        if let selectedModelRouteID,
           let selectedRoute = self.selectedLanguageRoutes.first(where: { $0.id == selectedModelRouteID })
        {
            return selectedRoute
        }

        // A saved model is adopted once, by syncOnboardingSelectionFromSettings. Otherwise, until the user taps a card,
        // the choice is the featured recommendation; a model this flow applied for an earlier language is not a choice.
        return self.defaultDisplayedModelRoutes.first
    }

    private var defaultDisplayedModelRoutes: [VoiceEngineLanguageRoute] {
        OnboardingModelRecommendation.defaultRoutes(
            forLanguageID: self.selectedOnboardingLanguage.id,
            from: self.selectedLanguageRoutes,
            memoryBytes: self.recommendationMemoryBytes
        )
    }

    /// Every model for the language, recommended ones first.
    private var advancedModelRoutes: [VoiceEngineLanguageRoute] {
        let recommendedIDs = Set(self.defaultDisplayedModelRoutes.map(\.id))
        return self.defaultDisplayedModelRoutes + self.selectedLanguageRoutes.filter { !recommendedIDs.contains($0.id) }
    }

    private var isModelPreparationInProgress: Bool {
        guard self.step == .voiceModel else {
            return false
        }
        return self.asr.hasActiveModelPreparation
            || self.asr.hasActiveModelDownload
            || self.asr.isCancellingModelPreparation
            || self.asr.isDownloadingModel
            || (self.asr.isLoadingModel && !self.asr.isAsrReady)
    }

    private var isMicrophoneReady: Bool {
        self.asr.micStatus == .authorized
    }

    private var isAccessibilityReady: Bool {
        self.typingAccess == .allowed
    }

    private var isPermissionsReady: Bool {
        self.isMicrophoneReady && self.isAccessibilityReady
    }

    private var isPlaygroundReady: Bool {
        self.settings.onboardingPlaygroundValidated || self.settings.onboardingPlaygroundSkipped
    }

    private var onboardingShortcuts: [String] {
        self.settings.primaryDictationShortcuts.map(\.displayString)
    }

    private var isRecordingAnyShortcut: Bool {
        self.activeShortcutRecordingTarget != nil
    }

    private var isRecordingPrimaryShortcut: Bool {
        self.activeShortcutRecordingTarget?.isPrimaryDictation == true
    }

    private var canContinue: Bool {
        if self.step == .voiceModel, self.settings.onboardingSetupChoice == .recommended, self.isVoiceModelSetupRunning {
            return true
        }
        if self.step == .voiceModel, self.isShowingAdvancedModels {
            return !self.asr.isRunning && self.modelChoiceAction != .wait
        }
        guard !self.isModelPreparationInProgress else {
            return false
        }

        switch self.step {
        case .landing:
            return true
        case .language:
            return !self.selectedLanguageRoutes.isEmpty
        case .voiceModel:
            // Cancelling takes a moment; starting again before it ends would do nothing.
            return self.recommendedRoute != nil && !self.isVoiceModelSetupRunning
        case .permissions:
            return self.isPermissionsReady
        case .playground:
            return self.isPlaygroundReady && !self.asr.isRunning && !self.isRecordingAnyShortcut
        }
    }

    var body: some View {
        self.stepContent
            .task {
                let hardware = await PrivateAIMacHardware.current()
                guard !Task.isCancelled else { return }
                self.recommendationMemoryBytes = hardware.memoryBytes
            }
            .onAppear {
                self.installations.refresh()
                Task {
                    let catalog = CompactSpeechModelReleaseCatalog.shared
                    let revision = catalog.revision
                    await catalog.refreshIfNeeded()
                    if catalog.revision != revision { self.installations.refresh() }
                }
                self.isOnboardingFlowVisible = true
                self.syncOnboardingSelectionFromSettings()
                self.modelSetup.resume()
                self.playLandingWelcomeSoundIfNeeded()
                self.refreshOnboardingMicrophoneAuthorization(checkModels: true)
                let origin = self.settings.analyticsOnboardingOrigin
                AnalyticsService.shared.recordOnboardingStarted(origin: origin)
                AnalyticsService.shared.recordOnboardingStepViewed(self.step.analyticsStep, origin: origin)
            }
            .onChange(of: self.currentStep) { _, _ in
                if self.step != .voiceModel, !self.isVoiceModelSetupRunning {
                    self.cancelOnboardingModelPreparation()
                }
                if self.step == .permissions, self.isMicrophoneReady {
                    self.refreshOnboardingMicrophones(startPreview: true)
                } else {
                    self.stopOnboardingMicrophonePreview()
                }
                self.playLandingWelcomeSoundIfNeeded()
                AnalyticsService.shared.recordOnboardingStepViewed(
                    self.step.analyticsStep,
                    origin: self.settings.analyticsOnboardingOrigin
                )
            }
            .onChange(of: self.accessibilityEnabled) { _, _ in
                self.typingAccess = .current
            }
            .onChange(of: self.isMicrophoneReady) { _, isReady in
                guard self.step == .permissions else { return }
                if isReady {
                    self.refreshOnboardingMicrophones(startPreview: true)
                } else {
                    self.stopOnboardingMicrophonePreview()
                }
            }
            .onChange(of: self.asr.isStarting) { _, isStarting in
                guard self.isOnboardingFlowVisible,
                      self.step == .permissions,
                      self.isMicrophoneReady
                else { return }
                if isStarting {
                    self.suspendOnboardingMicrophonePreviewForDictation()
                }
            }
            .onReceive(self.asr.audioCaptureStateDidSettle) {
                guard self.isOnboardingFlowVisible,
                      self.step == .permissions,
                      self.isMicrophoneReady
                else { return }
                if self.asr.isRunning || self.asr.isStarting {
                    self.suspendOnboardingMicrophonePreviewForDictation()
                } else {
                    self.refreshOnboardingMicrophones(startPreview: true)
                }
            }
            .onDisappear {
                self.isOnboardingFlowVisible = false
                self.onboardingMicrophoneRefreshGeneration &+= 1
                if !self.isVoiceModelSetupRunning {
                    self.cancelOnboardingModelPreparation()
                }
                self.stopOnboardingMicrophonePreview()
            }
            .onReceive(self.asr.audioLevelPublisher) { level in
                guard self.step == .permissions,
                      self.isMicrophoneReady,
                      self.asr.isMicrophonePreviewActive,
                      self.asr.isRunning == false,
                      self.asr.isStarting == false
                else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard level == 0 || now - self.lastOnboardingMicrophoneLevelUpdate >= 0.05 else {
                    return
                }
                self.lastOnboardingMicrophoneLevelUpdate = now
                self.onboardingMicrophoneLevel = level
            }
            .onChange(of: self.appServices.audioObserver.changeTick) { _, _ in
                guard self.step == .permissions, self.isMicrophoneReady else { return }
                self.refreshOnboardingMicrophones(startPreview: true)
            }
            .onChange(of: self.appServices.audioObserver.inputAvailabilityTick) { _, _ in
                guard self.step == .permissions, self.isMicrophoneReady else { return }
                self.refreshOnboardingMicrophones(startPreview: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                self.typingAccess = .current
                self.syncOnboardingSelectionFromSettings()
                self.refreshOnboardingMicrophoneAuthorization()
            }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch self.step {
        case .landing:
            self.landingStep
        case .language:
            self.languageStep
        case .voiceModel:
            self.voiceModelStep
        case .permissions:
            self.permissionsStep
        case .playground:
            self.playgroundStep
        }
    }

    private var landingStep: some View {
        OnboardingPage(progress: self.progress) {
            VStack(spacing: 24) {
                OnboardingAppIcon(size: 88)
                VStack(spacing: 8) {
                    Text("Just speak.\nWe'll handle the rest.")
                        .fluidText(.pageTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("Accurate. Fast. Private. Free.")
                        .fluidText(.subtitle)
                        .foregroundStyle(self.theme.look.secondaryText)
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        } footer: {
            HStack {
                Spacer()
                self.footerButton("Get started", role: .primary, isEnabled: true) { self.goNext() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func stepPage(
        title: String,
        subtitle: String? = nil,
        continueTitle: String = "Continue",
        contentWidth: CGFloat = 560,
        skip: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        OnboardingPage(progress: self.progress, contentWidth: contentWidth) {
            VStack(alignment: .leading, spacing: 24) {
                FluidPageHeader(title: title, subtitle: subtitle)
                content()
            }
        } footer: {
            self.footer(continueTitle: continueTitle, skip: skip)
        }
    }

    private func playLandingWelcomeSoundIfNeeded() {
        guard self.step == .landing, !self.hasPlayedLandingWelcomeSound else { return }
        Task { @MainActor in
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
            await AudioStartupGate.shared.waitUntilOpen()
            guard self.isOnboardingFlowVisible,
                  self.step == .landing,
                  self.hasPlayedLandingWelcomeSound == false
            else { return }
            self.hasPlayedLandingWelcomeSound = true
            OnboardingSoundPlayer.shared.playWelcomeSound()
        }
    }

    private var languageStep: some View {
        self.stepPage(title: "What language will you speak most?") {
            VStack(spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(self.popularOnboardingLanguages) { language in
                        self.languageChoiceCard(for: language)
                    }
                    self.otherLanguageCard
                }

                if self.isShowingAllLanguages {
                    self.allLanguagesPicker
                }
            }
        }
    }

    private func languageChoiceCard(for language: VoiceEngineLanguage) -> some View {
        let isSelected = self.selectedLanguageID == language.id
        return self.languageTile(
            language.popularDisplayName,
            symbol: isSelected ? "checkmark" : nil,
            isSelected: isSelected
        ) {
            self.selectOnboardingLanguage(language)
        }
        .accessibilityLabel(language.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var otherLanguageCard: some View {
        let isSelected = !self.selectedOnboardingLanguage.isPopular
        return self.languageTile(
            isSelected ? self.selectedOnboardingLanguage.displayName : "Other",
            symbol: self.isShowingAllLanguages ? "chevron.up" : "chevron.down",
            isSelected: isSelected
        ) {
            self.toggleAllLanguagesPicker()
        }
        .accessibilityLabel("Other languages")
        .accessibilityValue(self.isShowingAllLanguages ? "Expanded" : "Collapsed")
    }

    private func languageTile(_ title: String, symbol: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: FluidSettingsLayout.cornerRadius, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .fluidText(.rowTitle)
                    .foregroundStyle(self.theme.look.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                Spacer(minLength: 0)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.fluidSystem(size: 11, weight: .medium))
                        .foregroundStyle(self.theme.look.secondaryText)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
        }
        .fluidSelectableRow(isSelected: isSelected, cornerRadius: FluidSettingsLayout.cornerRadius)
        .fluidLit(self.theme.look.card, in: shape)
        .overlay(shape.strokeBorder(self.theme.look.text.opacity(isSelected ? 0.6 : 0)).allowsHitTesting(false))
    }

    private var allLanguagesPicker: some View {
        VStack(spacing: 10) {
            FluidSearchField(
                text: self.$languageSearchText,
                placeholder: "Search supported languages",
                focus: self.$isLanguageSearchFocused
            )

            Menu("Choose a language") {
                ForEach(self.searchedOnboardingLanguages) { language in
                    Button(language.displayName) { self.selectOnboardingLanguage(language) }
                }
            }
            .fluidDropdownStyle()
        }
    }

    private func footer(continueTitle: String, skip: (() -> Void)?) -> some View {
        let isBusy = self.asr.isRunning || self.isRecordingAnyShortcut

        return HStack(spacing: 12) {
            self.footerButton("Back", isEnabled: !self.isModelPreparationInProgress && !isBusy) { self.goBack() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if let skip {
                self.footerButton("Skip", isEnabled: !isBusy, action: skip)
            }
            self.footerButton(continueTitle, role: .primary, isEnabled: self.canContinue) { self.handlePrimaryAction() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func footerButton(
        _ title: String,
        role: FluidActionRole = .secondary,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).frame(minWidth: 96)
        }
        .fluidAction(role, size: .large)
        .disabled(!isEnabled)
    }

    private func toggleAllLanguagesPicker() {
        if self.isShowingAllLanguages {
            self.isShowingAllLanguages = false
            self.isLanguageSearchFocused = false
            self.languageSearchText = ""
        } else {
            self.isShowingAllLanguages = true
            self.isLanguageSearchFocused = true
        }
    }

    private func selectOnboardingLanguage(_ language: VoiceEngineLanguage) {
        guard self.selectedLanguageID != language.id else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.selectedLanguageID = language.id
            self.settings.onboardingSelectedLanguageID = language.id
            self.selectedModelRouteID = nil
            self.pickedVoiceRouteID = nil
            self.pickedCleanup = nil
            self.settings.onboardingSetupChoice = nil
            self.modelSetup.cancel()
            self.isLanguageSearchFocused = false
            if language.isPopular {
                self.isShowingAllLanguages = false
                self.languageSearchText = ""
            }
            self.resetTryoutValidationForSetupChange()
        }
    }

    private func syncOnboardingSelectionFromSettings() {
        let allRoutes = VoiceEngineLanguageCatalog.allLanguages()
            .flatMap { VoiceEngineLanguageCatalog.routes(for: $0) }

        let storedLanguageID = self.settings.onboardingSelectedLanguageID
        let storedLanguageRoutes = VoiceEngineLanguageCatalog.routes(forLanguageID: storedLanguageID)
        let languageID: String
        let routeID: String?
        if let route = storedLanguageRoutes.first(where: { self.isRouteModelAndLanguageSettingsSelected($0) }) {
            (languageID, routeID) = (route.language.id, route.id)
        } else if !storedLanguageRoutes.isEmpty {
            // No saved model fits this language, so the featured recommendation stays the choice.
            (languageID, routeID) = (storedLanguageID, nil)
        } else if let route = allRoutes.first(where: { self.isRouteModelAndLanguageSettingsSelected($0) }) {
            (languageID, routeID) = (route.language.id, route.id)
        } else {
            return
        }

        guard self.selectedLanguageID != languageID || self.selectedModelRouteID != routeID else {
            return
        }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.selectedLanguageID = languageID
            self.selectedModelRouteID = routeID
            self.languageSearchText = ""
            self.isLanguageSearchFocused = false
        }
    }

    private var isShowingAdvancedModels: Bool {
        self.settings.onboardingSetupChoice == .custom
    }

    private var voiceModelContinueTitle: String {
        switch self.settings.onboardingSetupChoice {
        case nil: "Use recommended"
        case .recommended: "Continue"
        case .custom: self.modelChoiceAction.title
        }
    }

    private var voiceModelStep: some View {
        self.stepPage(
            title: "Set up your models",
            subtitle: self.isShowingAdvancedModels
                ? "Models for \(self.selectedOnboardingLanguage.displayName)."
                : "Picked for \(self.selectedOnboardingLanguage.displayName) on this Mac.",
            continueTitle: self.voiceModelContinueTitle,
            contentWidth: self.isShowingAdvancedModels && self.isCleanupAvailable ? 840 : 560
        ) {
            VStack(spacing: 16) {
                if self.isShowingAdvancedModels {
                    self.advancedModels
                } else {
                    self.recommendedModels
                }

                Button {
                    if self.isShowingAdvancedModels {
                        self.settings.onboardingSetupChoice = nil
                        self.modelSetup.cancel()
                        self.settings.isOnboardingCleanupPending = false
                        self.settings.onboardingCleanupModelID = nil
                        self.aiSetup.forgetModel()
                        self.aiSetup.refresh()
                    } else {
                        self.pickedVoiceRouteID = nil
                        self.pickedCleanup = nil
                        self.settings.onboardingSetupChoice = .custom
                    }
                } label: {
                    HStack {
                        Text(self.isShowingAdvancedModels ? "Back to recommended" : "Advanced: choose your own models")
                            .fluidText(.rowTitle)
                            .foregroundStyle(self.theme.look.text)
                        Spacer()
                        Image(systemName: self.isShowingAdvancedModels ? "chevron.up" : "chevron.down")
                            .font(.fluidSystem(size: 11, weight: .medium))
                            .foregroundStyle(self.theme.look.tertiaryText)
                    }
                    .padding(.horizontal, FluidSettingsLayout.rowInset)
                    .frame(height: 44)
                }
                .fluidSelectableRow(isSelected: false, cornerRadius: FluidSettingsLayout.cornerRadius)
                .disabled(self.isModelPreparationInProgress || self.aiSetup.isBusy)
            }
            // One height for both views, so the title stays put when switching.
            .frame(height: 424, alignment: .top)
        }
        .task {
            // Checking again would hide an earlier failure and its Try again button.
            if self.aiSetup.errorMessage == nil { self.aiSetup.refresh() }
        }
    }

    private var recommendedModels: some View {
        FluidSettingsGroup(title: "Recommended") {
            if let model = self.recommendedRoute?.model {
                self.recommendedModelRow(
                    name: model.humanReadableName,
                    purpose: "Turns your speech into text",
                    size: self.installations.downloadSize(for: model),
                    isDownloaded: model.expectedDownloadBytes > 0 && self.installations.isInstalled(modelID: model.id)
                )
            }
            if self.isCleanupAvailable {
                self.recommendedModelRow(
                    name: self.aiSetup.model?.name ?? "Text cleanup",
                    purpose: "Fixes mistakes and formats your text",
                    size: self.aiSetup.model?.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                    isDownloaded: self.aiSetup.model?.installed == true
                )
            }
            if self.isVoiceModelSetupRunning || self.aiSetup.isBusy {
                FluidSettingsBlock {
                    HStack(spacing: 16) {
                        if self.isVoiceModelSetupRunning {
                            self.recommendedSetupStatus
                        } else {
                            VStack(alignment: .leading, spacing: 7) {
                                FluidProgressBar(fraction: self.aiSetup.phase == .downloading ? self.aiSetup.progress?.fraction : nil)
                                Text(self.aiSetup.statusText)
                                    .font(self.theme.typography.captionStrong)
                                    .fluidMonospacedDigit()
                                    .foregroundStyle(self.theme.look.secondaryText)
                            }
                        }
                        Button("Cancel") {
                            self.settings.onboardingSetupChoice = nil
                            self.modelSetup.cancel()
                            self.cancelOnboardingModelPreparation()
                            self.cancelCleanupSetup()
                        }
                        .fluidAction()
                        .disabled(self.aiSetup.phase == .cancelling)
                    }
                }
            }
        }
    }

    private func recommendedModelRow(name: String, purpose: String, size: String?, isDownloaded: Bool) -> some View {
        FluidSettingsRow(title: name, description: purpose) {
            if let label = isDownloaded ? "Downloaded" : size {
                Text(label)
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
        }
    }

    private var pickedVoiceRoute: VoiceEngineLanguageRoute? {
        self.advancedModelRoutes.first { $0.id == self.pickedVoiceRouteID } ?? self.selectedOnboardingRoute
    }

    private var pickedCleanupModel: OnboardingAISetupController.Model? {
        guard case let .model(id) = self.pickedCleanup else { return nil }
        return self.aiSetup.choices.first { $0.id == id }
    }

    private var modelChoiceAction: OnboardingModelChoiceAction {
        OnboardingModelChoiceAction(
            voice: self.voiceChoiceStatus,
            cleanup: self.isCleanupAvailable ? self.cleanupChoiceStatus : nil
        )
    }

    private var voiceChoiceStatus: OnboardingModelChoiceStatus {
        guard let route = self.pickedVoiceRoute else { return .checking }
        if self.isRouteSelectedInSettings(route) {
            if self.asr.isCancellingModelPreparation || self.asr.isCancellingModelDownload { return .cancelling }
            if self.isVoiceModelSetupRunning || self.isModelPreparationInProgress {
                return .settingUp(.preparing(status: self.asr.modelPreparationStatusText, fraction: self.asr.downloadProgress))
            }
            if self.asr.isAsrReady { return .settingUp(.ready) }
            if case let .failed(message) = self.modelSetup.voiceModel { return .settingUp(.failed(message)) }
        }
        guard self.installations.canUseModelActions else { return .checking }
        guard self.installations.isInstalled(modelID: route.model.id) else {
            return .needsDownload(bytes: self.installations.downloadBytes(for: route.model))
        }
        return .available(label: self.voiceModelDetail(route.model))
    }

    private var cleanupChoiceStatus: OnboardingModelChoiceStatus {
        if self.aiSetup.phase == .cancelling { return .cancelling }
        switch self.pickedCleanup {
        case nil:
            return .checking
        case .off:
            return .notNeeded
        case .existing:
            return self.isExistingCleanupInUse ? .settingUp(.ready) : .available(label: "Ready")
        case let .model(id):
            if id == self.selectedCleanupID, let cleanupState { return .settingUp(cleanupState) }
            guard let model = self.pickedCleanupModel else { return .checking }
            return model.installed ? .available(label: "Downloaded") : .needsDownload(bytes: model.byteCount)
        }
    }

    private var isExistingCleanupInUse: Bool {
        !self.settings.isOnboardingCleanupPending && self.settings.dictationPromptSelection == self.existingCleanup?.promptSelection
    }

    private var pickedCleanupName: String? {
        switch self.pickedCleanup {
        case nil: nil
        case .off: "None"
        case .existing: self.existingCleanup?.name
        case .model: self.pickedCleanupModel?.name
        }
    }

    private func voiceModelDetail(_ model: SettingsStore.SpeechModel) -> String {
        let isDownloaded = self.installations.downloadBytes(for: model) != nil && self.installations.isInstalled(modelID: model.id)
        return isDownloaded ? "Downloaded" : self.installations.downloadSize(for: model)
    }

    private var advancedModels: some View {
        HStack(alignment: .top, spacing: 16) {
            self.voiceModelColumn
            if self.isCleanupAvailable {
                self.cleanupModelColumn.frame(width: 344)
            }
        }
        .frame(height: 384)
        .task(id: self.aiSetup.model) {
            await self.aiSetup.loadChoices()
            guard !Task.isCancelled, self.pickedCleanup == nil else { return }
            if self.existingCleanup == nil { self.existingCleanup = .current(in: self.settings) }
            self.pickedCleanup = self.suggestedCleanup
        }
    }

    /// Keeps cleanup that's already set up. Otherwise suggests the recommended model.
    private var suggestedCleanup: OnboardingCleanupChoice? {
        if let selectedCleanupID { return .model(id: selectedCleanupID) }
        if self.existingCleanup != nil, self.isExistingCleanupInUse { return .existing }
        return self.aiSetup.choices.first.map { .model(id: $0.id) }
    }

    private var voiceModelColumn: some View {
        let status = self.voiceChoiceStatus
        return OnboardingModelColumn(
            title: "Transcription",
            purpose: "Turns your speech into text",
            systemImage: "waveform",
            showsRatings: true,
            pickedName: self.pickedVoiceRoute?.model.humanReadableName,
            status: status,
            isLocked: status.isWorking || self.asr.isRunning,
            onRetry: self.modelSetup.setUpSelectedModel,
            onCancel: {
                self.modelSetup.cancel()
                self.cancelOnboardingModelPreparation()
            }
        ) {
            if !self.installations.canUseModelActions, !self.installations.isChecking {
                FluidSettingsRow(title: "Couldn't check downloaded models") {
                    Button("Try again") { self.installations.refresh() }
                        .fluidAction()
                }
            }
            ForEach(self.advancedModelRoutes) { route in
                let model = route.model
                OnboardingModelRow(
                    title: model.humanReadableName,
                    detail: self.voiceModelDetail(model),
                    logo: .speech(model),
                    ratings: OnboardingModelRow.Ratings(
                        speed: model.hasPerformanceRatings ? Int((model.speedPercent * 100).rounded()) : nil,
                        accuracy: model.hasPerformanceRatings ? Int((model.accuracyPercent * 100).rounded()) : nil
                    ),
                    isSelected: route.id == self.pickedVoiceRoute?.id,
                    onSelect: { self.pickedVoiceRouteID = route.id }
                )
                .help(self.onboardingModelTooltip(for: route))
            }
        }
    }

    private var cleanupModelColumn: some View {
        let status = self.cleanupChoiceStatus
        return OnboardingModelColumn(
            title: "Text cleanup",
            purpose: "Fixes mistakes and formats your text",
            systemImage: "text.badge.checkmark",
            pickedName: self.pickedCleanupName,
            status: status,
            isLocked: status.isWorking || self.pickedCleanup == nil,
            onRetry: self.aiSetup.enableRecommendedForDictation,
            onCancel: self.cancelCleanupSetup
        ) {
            OnboardingModelRow(
                title: "None",
                detail: "Keeps your words as spoken",
                isSelected: self.pickedCleanup == .off,
                onSelect: { self.pickedCleanup = .off }
            )
            if let existingCleanup {
                OnboardingModelRow(
                    title: existingCleanup.name,
                    detail: "Your current provider",
                    isSelected: self.pickedCleanup == .existing,
                    onSelect: { self.pickedCleanup = .existing }
                )
            }
            ForEach(self.aiSetup.choices, id: \.id) { model in
                OnboardingModelRow(
                    title: model.name,
                    detail: model.installed ? "Downloaded" : OnboardingModelChoiceStatus.needsDownload(bytes: model.byteCount).text,
                    isSelected: self.pickedCleanup == .model(id: model.id),
                    onSelect: { self.pickedCleanup = .model(id: model.id) }
                )
            }
        }
    }

    /// Sets up both picks at the same time.
    private func applyModelChoices() {
        if self.isCleanupAvailable, let pickedCleanup {
            self.applyCleanup(pickedCleanup)
        }
        guard let route = self.pickedVoiceRoute, !self.isVoiceModelSetupRunning, !self.isOnboardingRouteReady(route) else { return }
        self.selectOnboardingRoute(route)
        self.modelSetup.setUpSelectedModel()
    }

    private func useRecommendedSetup() {
        guard let route = self.recommendedRoute else { return }
        self.settings.onboardingSetupChoice = .recommended
        self.settings.isOnboardingCleanupPending = self.isCleanupAvailable
        self.settings.onboardingCleanupModelID = nil
        self.aiSetup.forgetModel()
        self.selectOnboardingRoute(route)
        self.modelSetup.setUpSelectedModel()
    }

    private func applyCleanup(_ choice: OnboardingCleanupChoice) {
        switch choice {
        case .off:
            guard self.settings.isOnboardingCleanupPending || self.settings.dictationPromptSelection != .off else { return }
            self.cancelCleanupSetup()
            self.settings.setDictationPromptSelection(.off)
        case .existing:
            guard let existingCleanup, !self.isExistingCleanupInUse else { return }
            self.cancelCleanupSetup()
            self.settings.setDictationPromptSelection(existingCleanup.promptSelection)
        case let .model(id):
            guard id != self.selectedCleanupID else { return }
            self.settings.onboardingCleanupModelID = id
            self.settings.isOnboardingCleanupPending = true
            self.aiSetup.forgetModel()
            self.aiSetup.enableRecommendedForDictation()
        }
        self.resetTryoutValidationForSetupChange()
    }

    /// Leaves a cleanup model that was already in use alone.
    private func cancelCleanupSetup() {
        self.settings.isOnboardingCleanupPending = false
        self.settings.onboardingCleanupModelID = nil
        self.aiSetup.cancel()
    }

    private var permissionsStep: some View {
        self.stepPage(title: "Let FluidVoice listen and type") {
            VStack(spacing: FluidSettingsLayout.groupSpacing) {
                FluidSettingsGroup {
                    self.permissionRow(
                        title: "Microphone",
                        subtitle: "Let FluidVoice hear you while you dictate.",
                        isReady: self.isMicrophoneReady,
                        actionTitle: self.microphoneActionButtonTitle
                    ) {
                        self.handleMicrophoneAction()
                    }

                    self.permissionRow(
                        title: "Typing",
                        subtitle: self.typingAccess == .limited
                            ? "Remove FluidVoice and add it again to type in every app."
                            : "Let FluidVoice notice your shortcut and type in any app.",
                        isReady: self.typingAccess == .allowed,
                        warning: self.typingAccess == .limited ? "Limited" : nil,
                        actionTitle: self.typingActionButtonTitle
                    ) {
                        self.openAccessibilitySettings()
                    }
                }

                // Keeps its space while hidden, so allowing the microphone doesn't move the rows.
                OnboardingMicrophoneSetupPanel(
                    devices: self.orderedOnboardingInputDevices,
                    selectedUID: self.selectedOnboardingInputUID,
                    level: self.onboardingMicrophoneLevel,
                    errorMessage: self.asr.microphonePreviewError,
                    onSelect: { self.selectOnboardingMicrophone(uid: $0) }
                )
                .opacity(self.isMicrophoneReady ? 1 : 0)
                .disabled(!self.isMicrophoneReady)
                .accessibilityHidden(!self.isMicrophoneReady)
            }
        }
    }

    private var playgroundStep: some View {
        self.stepPage(
            title: "Try dictating",
            continueTitle: "Finish setup",
            skip: {
                self.settings.onboardingPlaygroundSkipped = true
                self.finishFlow(outcome: .skipped)
            }
        ) {
            OnboardingTryoutStepView(
                tryout: self.tryout,
                language: self.selectedOnboardingLanguage,
                shortcuts: self.onboardingShortcuts,
                voiceModel: self.tryoutVoiceModel,
                // Another provider can clean up too, for people replaying onboarding.
                cleanupModel: self.cleanupState ?? (self.tryout.cleanup == .notRun ? nil : .ready),
                isRunning: self.asr.isRunning,
                isRecordingShortcut: self.isRecordingPrimaryShortcut,
                shortcutRecordingMessage: self.isRecordingPrimaryShortcut ? self.shortcutRecordingMessage : nil,
                onRetryVoiceModel: self.modelSetup.setUpSelectedModel,
                onRetryCleanup: self.aiSetup.enableRecommendedForDictation,
                onToggleShortcut: self.togglePrimaryShortcutRecording
            )
        }
    }

    private var tryoutVoiceModel: OnboardingModelState {
        switch self.modelSetup.voiceModel {
        case .notStarted, .ready: .ready
        case .preparing: .preparing(status: self.asr.modelPreparationStatusText, fraction: self.asr.downloadProgress)
        case let .failed(message): .failed(message)
        }
    }

    private func finishFlow(outcome: AnalyticsOnboardingOutcome) {
        let origin = self.settings.analyticsOnboardingOrigin
        self.finishOnboardingAtGettingStarted()
        let completesFlow = self.settings.onboardingCompleted
        switch outcome {
        case .skipped:
            AnalyticsService.shared.skipOnboardingTryout(origin: origin, completesFlow: completesFlow)
        case .continued, .completed:
            self.completeCurrentStep(outcome: outcome, origin: origin, completesFlow: completesFlow)
        }
    }

    private var microphoneActionButtonTitle: String {
        switch self.asr.micStatus {
        case .notDetermined:
            return "Allow"
        case .denied, .restricted:
            return "Open Settings"
        default:
            return "Allow"
        }
    }

    private var typingActionButtonTitle: String {
        if self.accessibilitySetupInProgress { return "Show Guide" }
        return self.typingAccess == .limited ? "Fix Access" : "Allow"
    }

    private func isOnboardingRouteReady(_ route: VoiceEngineLanguageRoute) -> Bool {
        self.isRouteSelectedInSettings(route) && self.asr.isAsrReady
    }

    private func cancelOnboardingModelPreparation() {
        if self.asr.hasActiveModelDownload {
            self.asr.cancelModelDownload()
        } else {
            self.asr.cancelModelPreparation()
        }
    }

    private var recommendedSetupStatus: some View {
        VStack(alignment: .leading, spacing: 7) {
            if self.asr.isCancellingModelPreparation || self.asr.isCancellingModelDownload {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .fixedSize()

                    Text("Cancelling...")
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.theme.look.secondaryText)
                }
            } else if self.asr.isDownloadingModel || self.asr.hasActiveModelDownload,
                      self.asr.modelPreparationPhase == .downloading,
                      let progress = self.asr.downloadProgress
            {
                FluidProgressBar(fraction: progress)

                HStack(spacing: 6) {
                    Text(self.asr.modelPreparationStatusText)
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .fixedSize()

                    Text(self.asr.modelPreparationStatusText)
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func onboardingModelTooltip(for route: VoiceEngineLanguageRoute) -> String {
        let model = route.model
        let credit = model.parakeetDescriptor.map { "\n\($0.creditLine)" } ?? ""
        return "\(self.onboardingModelSubtitle(for: model))\n\(model.cardDescription)\(credit)"
    }

    private func onboardingModelSubtitle(for model: SettingsStore.SpeechModel) -> String {
        switch model {
        case .parakeetTDT:
            return "Parakeet v3"
        case .parakeetTDTv2:
            return "Parakeet v2"
        case .fluidParakeetMini, .fluidParakeetPico, .fluidParakeetPro:
            return model.displayName
        case .parakeetRealtime:
            return "Parakeet Flash"
        case .cohereTranscribeSixBit:
            return "Cohere"
        case .cohereV2, .cohereV2Nano:
            return model.displayName
        case .nemotronStreaming:
            return "Nemotron Streaming"
        case .nemotronOffline:
            return "Nemotron Offline"
        case .whisperTiny, .whisperBase, .whisperSmall, .whisperMedium, .whisperLarge:
            return "Whisper"
        default:
            return model.displayName
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        isReady: Bool,
        warning: String? = nil,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        FluidSettingsRow(title: title, description: subtitle) {
            HStack(spacing: 12) {
                if let warning {
                    FluidChip(text: warning, style: .outlined)
                }
                if isReady {
                    Image(systemName: "checkmark")
                        .font(.fluidSystem(size: 14, weight: .medium))
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityLabel("Allowed")
                } else {
                    Button(actionTitle, action: action)
                        .fluidAction(.primary)
                        .accessibilityLabel("\(actionTitle): \(title)")
                }
            }
            .frame(height: 32)
        }
    }

    private func isRouteModelAndLanguageSettingsSelected(_ route: VoiceEngineLanguageRoute) -> Bool {
        guard route.model == self.settings.selectedSpeechModel else {
            return false
        }

        switch route.binding {
        case .automatic, .whisper:
            return true
        case let .appleSpeech(localeIdentifier):
            return self.settings.selectedAppleSpeechLocaleIdentifier == localeIdentifier
        case let .cohere(language):
            return self.settings.selectedCohereLanguage == language
        case let .cohereV2(language):
            return self.settings.selectedCohereV2Language == language
        case let .indic(language, script):
            return self.settings.selectedIndicLanguage == language && self.settings.selectedIndicScript == script
        case let .nemotron(language):
            return self.settings.selectedNemotronLanguage == language
        }
    }

    private func selectOnboardingRoute(_ route: VoiceEngineLanguageRoute) {
        let oldModel = self.settings.selectedSpeechModel
        let oldAppleSpeechLocaleIdentifier = self.settings.selectedAppleSpeechLocaleIdentifier
        let oldCohereLanguage = self.settings.selectedCohereLanguage
        let oldCohereV2Language = self.settings.selectedCohereV2Language
        let oldIndicLanguage = self.settings.selectedIndicLanguage
        let oldIndicScript = self.settings.selectedIndicScript
        let oldNemotronLanguage = self.settings.selectedNemotronLanguage

        self.selectedModelRouteID = route.id
        VoiceEngineLanguageCatalog.apply(route, to: self.settings)

        let languageChanged: Bool
        switch route.binding {
        case .automatic, .whisper:
            languageChanged = false
        case .appleSpeech:
            languageChanged = oldAppleSpeechLocaleIdentifier != self.settings.selectedAppleSpeechLocaleIdentifier
        case .cohere:
            languageChanged = oldCohereLanguage != self.settings.selectedCohereLanguage
        case .cohereV2:
            languageChanged = oldCohereV2Language != self.settings.selectedCohereV2Language
        case .indic:
            languageChanged = oldIndicLanguage != self.settings.selectedIndicLanguage || oldIndicScript != self.settings.selectedIndicScript
        case .nemotron:
            languageChanged = oldNemotronLanguage != self.settings.selectedNemotronLanguage
        }

        if oldModel != self.settings.selectedSpeechModel || languageChanged {
            self.resetTryoutValidationForSetupChange()
            self.asr.resetTranscriptionProvider()
        }
    }

    private func togglePrimaryShortcutRecording() {
        guard !self.asr.isRunning else { return }
        if self.isRecordingPrimaryShortcut {
            self.activeShortcutRecordingTarget = nil
            self.shortcutRecordingMessage = nil
        } else {
            self.shortcutRecordingMessage = nil
            self.activeShortcutRecordingTarget = .primaryDictation(.replace(0))
        }
    }

    private func resetTryoutValidationForSetupChange() {
        self.settings.onboardingPlaygroundValidated = false
        self.settings.onboardingPlaygroundSkipped = false
        self.settings.playgroundUsed = false
        self.asr.finalText = ""
        self.tryout = OnboardingTryout()
    }

    private func handleMicrophoneAction() {
        if self.asr.micStatus == .notDetermined {
            self.asr.requestMicAccess()
        } else {
            self.asr.openSystemSettingsForMic()
        }
    }

    private func goBack() {
        self.activeShortcutRecordingTarget = nil
        self.shortcutRecordingMessage = nil
        self.move(by: -1)
    }

    private func goNext() {
        self.completeCurrentStep(outcome: .continued)
        self.activeShortcutRecordingTarget = nil
        self.shortcutRecordingMessage = nil
        self.move(by: 1)
    }

    private func move(by offset: Int) {
        guard let next = OnboardingStep(rawValue: self.step.rawValue + offset) else { return }
        self.currentStep = next.rawValue
    }

    private func handlePrimaryAction() {
        guard self.canContinue else { return }

        switch self.step {
        case .language:
            if let route = self.selectedOnboardingRoute { self.selectOnboardingRoute(route) }
            self.goNext()
        case .voiceModel:
            if self.isShowingAdvancedModels {
                let action = self.modelChoiceAction
                self.applyModelChoices()
                // Stays here so both downloads can be seen starting.
                guard action == .proceed else { return }
            } else if !self.isVoiceModelSetupRunning {
                self.useRecommendedSetup()
            }
            self.goNext()
        case .playground:
            self.finishFlow(outcome: .completed)
        case .landing, .permissions:
            self.goNext()
        }
    }

    private func completeCurrentStep(
        outcome: AnalyticsOnboardingOutcome,
        origin: AnalyticsOnboardingOrigin? = nil,
        completesFlow: Bool = false
    ) {
        AnalyticsService.shared.recordOnboardingStepCompleted(
            self.step.analyticsStep,
            outcome: outcome,
            origin: origin ?? self.settings.analyticsOnboardingOrigin,
            completesFlow: completesFlow
        )
    }
}

private extension OnboardingStep {
    var analyticsStep: AnalyticsOnboardingStep {
        switch self {
        case .landing: .welcome
        case .permissions: .permissions
        case .language: .language
        case .voiceModel: .voiceModel
        case .playground: .playground
        }
    }
}

private extension OnboardingFlowView {
    var orderedOnboardingInputDevices: [AudioDevice.Device] {
        let devicesByUID = Dictionary(
            self.onboardingInputDevices.map { ($0.uid, $0) },
            uniquingKeysWith: { current, _ in current }
        )
        var ordered = self.settings.microphonePriority.compactMap { devicesByUID[$0.uid] }
        let knownUIDs = Set(ordered.map(\.uid))
        ordered.append(contentsOf: self.onboardingInputDevices.filter { !knownUIDs.contains($0.uid) })
        return ordered
    }

    func isRouteSelectedInSettings(_ route: VoiceEngineLanguageRoute) -> Bool {
        guard route.model == self.settings.selectedSpeechModel else {
            return false
        }

        switch route.binding {
        case .automatic, .whisper:
            return self.settings.onboardingSelectedLanguageID == route.language.id
        case let .appleSpeech(localeIdentifier):
            return self.settings.selectedAppleSpeechLocaleIdentifier == localeIdentifier
        case let .cohere(language):
            return self.settings.selectedCohereLanguage == language
        case let .cohereV2(language):
            return self.settings.selectedCohereV2Language == language
        case let .indic(language, script):
            return self.settings.selectedIndicLanguage == language && self.settings.selectedIndicScript == script
        case let .nemotron(language):
            return self.settings.selectedNemotronLanguage == language
        }
    }

    func refreshOnboardingMicrophoneAuthorization(checkModels: Bool = false) {
        Task { @MainActor in
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
            await AudioStartupGate.shared.waitUntilOpen()
            guard self.isOnboardingFlowVisible else { return }

            self.asr.micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            if self.step == .permissions, self.isMicrophoneReady {
                self.refreshOnboardingMicrophones(startPreview: true)
            }
            if checkModels {
                await self.asr.checkIfModelsExistAsync()
            }
        }
    }

    func refreshOnboardingMicrophones(startPreview: Bool) {
        guard self.isOnboardingFlowVisible else { return }
        self.onboardingMicrophoneRefreshGeneration &+= 1
        let generation = self.onboardingMicrophoneRefreshGeneration
        let suppressedUIDs = self.settings.suppressedMicrophoneUIDs

        Task { @MainActor in
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
            await AudioStartupGate.shared.waitUntilOpen()
            guard generation == self.onboardingMicrophoneRefreshGeneration,
                  self.isOnboardingFlowVisible,
                  self.step == .permissions,
                  self.isMicrophoneReady
            else { return }

            DispatchQueue.global(qos: .userInitiated).async {
                let inputs = AudioDevice.listInputDevicesRefreshingLiveness()
                let defaultInputUID = AudioDevice.getDefaultInputDevice()?.uid
                let usableInputs = inputs.filter { device in
                    suppressedUIDs.contains(device.uid) == false && AudioDevice.isInputDeviceUsable(device)
                }

                DispatchQueue.main.async {
                    guard generation == self.onboardingMicrophoneRefreshGeneration,
                          self.isOnboardingFlowVisible,
                          self.step == .permissions,
                          self.isMicrophoneReady
                    else { return }

                    let selectedInput = self.appServices.microphonePreferenceCoordinator
                        .reconcileMicrophoneSelection(
                            availableInputs: inputs,
                            defaultInputUID: defaultInputUID
                        )
                    self.onboardingInputDevices = usableInputs
                    self.selectedOnboardingInputUID = selectedInput?.uid ?? usableInputs.first?.uid ?? ""

                    if startPreview {
                        self.startOnboardingMicrophonePreviewIfNeeded()
                    }
                }
            }
        }
    }

    func selectOnboardingMicrophone(uid: String) {
        guard let device = self.onboardingInputDevices.first(where: { $0.uid == uid }) else {
            return
        }

        self.settings.recordInputDeviceSelection(device.uid, name: device.name)
        self.selectedOnboardingInputUID = device.uid
        self.onboardingMicrophoneLevel = 0
        self.lastOnboardingMicrophoneLevelUpdate = 0
        self.startOnboardingMicrophonePreviewIfNeeded(forceRestart: true)
    }

    func startOnboardingMicrophonePreviewIfNeeded(forceRestart: Bool = false) {
        guard self.step == .permissions,
              self.isOnboardingFlowVisible,
              self.isMicrophoneReady,
              self.selectedOnboardingInputUID.isEmpty == false
        else { return }
        if forceRestart == false,
           self.previewedOnboardingInputUID == self.selectedOnboardingInputUID,
           self.asr.isMicrophonePreviewActive || self.microphonePreviewTask != nil
        {
            return
        }

        let selectedUID = self.selectedOnboardingInputUID
        self.microphonePreviewGeneration &+= 1
        let generation = self.microphonePreviewGeneration
        self.microphonePreviewTask?.cancel()
        self.previewedOnboardingInputUID = selectedUID
        self.microphonePreviewTask = Task { @MainActor in
            await self.asr.stopMicrophonePreview(retainPreparedCapture: false)
            guard generation == self.microphonePreviewGeneration,
                  Task.isCancelled == false,
                  self.step == .permissions,
                  self.isMicrophoneReady,
                  self.selectedOnboardingInputUID == selectedUID
            else {
                if generation == self.microphonePreviewGeneration {
                    self.microphonePreviewTask = nil
                }
                return
            }

            await self.asr.startMicrophonePreview()
            guard generation == self.microphonePreviewGeneration,
                  Task.isCancelled == false,
                  self.step == .permissions,
                  self.selectedOnboardingInputUID == selectedUID
            else {
                if generation == self.microphonePreviewGeneration {
                    await self.asr.stopMicrophonePreview()
                    self.microphonePreviewTask = nil
                }
                return
            }
            if self.asr.isMicrophonePreviewActive == false {
                self.previewedOnboardingInputUID = nil
            }
            self.microphonePreviewTask = nil
        }
    }

    func stopOnboardingMicrophonePreview() {
        self.microphonePreviewGeneration &+= 1
        let generation = self.microphonePreviewGeneration
        self.microphonePreviewTask?.cancel()
        self.microphonePreviewTask = Task { @MainActor in
            await self.asr.stopMicrophonePreview()
            guard generation == self.microphonePreviewGeneration else { return }
            self.onboardingMicrophoneLevel = 0
            self.lastOnboardingMicrophoneLevelUpdate = 0
            self.previewedOnboardingInputUID = nil
            self.microphonePreviewTask = nil
        }
    }

    func suspendOnboardingMicrophonePreviewForDictation() {
        self.microphonePreviewGeneration &+= 1
        self.microphonePreviewTask?.cancel()
        self.microphonePreviewTask = nil
        self.onboardingMicrophoneLevel = 0
        self.lastOnboardingMicrophoneLevelUpdate = 0
        self.previewedOnboardingInputUID = nil
    }
}

private struct OnboardingMicrophoneSetupPanel: View {
    @Environment(\.theme) private var theme
    let devices: [AudioDevice.Device]
    let selectedUID: String
    let level: CGFloat
    let errorMessage: String?
    let onSelect: (String) -> Void

    var body: some View {
        FluidSettingsGroup {
            FluidSettingsRow(title: "Input") {
                if self.devices.isEmpty {
                    Text("No microphone available")
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .frame(height: 32)
                } else {
                    FluidDropdownPicker(
                        "Input microphone",
                        selectedTitle: self.devices.first(where: { $0.uid == self.selectedUID })?.name ?? "Choose microphone",
                        selection: Binding(
                            get: { self.selectedUID },
                            set: self.onSelect
                        )
                    ) {
                        ForEach(self.devices) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .labelsHidden()
                    .fluidDropdownStyle()
                    .frame(width: 248, alignment: .trailing)
                    .accessibilityHint("Moves the selected microphone to first in FluidVoice priority")
                }
            }

            FluidSettingsRow(title: self.errorMessage?.isEmpty == false ? "Microphone unavailable" : "Input level") {
                self.levelMeter
            }
        }
    }

    private var levelMeter: some View {
        let activeBarCount = min(16, max(0, Int(ceil(self.level * 16))))

        return HStack(spacing: 0) {
            ForEach(0..<16, id: \.self) { index in
                Capsule()
                    .fill(index < activeBarCount ? self.theme.look.data : self.theme.look.quietFill)
                    .frame(width: 5, height: 15)

                if index < 15 {
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: 248)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone input level")
        .accessibilityValue("\(Int((self.level * 100).rounded())) percent")
    }
}
