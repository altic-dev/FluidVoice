import AppKit
import Combine
import SwiftUI

@MainActor
final class VoiceEngineSettingsViewModel: ObservableObject {
    let settings: SettingsStore
    private let appServices: AppServices
    private var cancellables = Set<AnyCancellable>()
    let installations = SpeechModelInstallationSnapshot.shared

    var asr: ASRService {
        self.appServices.asr
    }

    var areSpeechModelActionsBlocked: Bool {
        Self.actionsBlocked(asr: self.asr, installations: self.installations)
    }

    static func actionsBlocked(asr: ASRService, installations: SpeechModelInstallationSnapshot, allowPreparation: Bool = false) -> Bool {
        !installations.canUseModelActions
            || asr.isRunningOrStarting
            || asr.deletingModelID != nil
            || asr.activeExclusiveActivity != nil
            || asr.downloadingModelId != nil
            || asr.hasActiveModelDownload
            || (!allowPreparation && asr.hasActiveModelPreparation)
            || asr.isCancellingModelPreparation
            || (!asr.isAsrReady && (asr.isDownloadingModel || (!allowPreparation && asr.isLoadingModel)))
    }

    private var lastInstallationRefresh: Date?
    @Published var modelSortOption: ModelSortOption = .provider
    @Published var providerFilter: SpeechProviderFilter = .all
    @Published var englishOnlyFilter: Bool = false
    @Published var installedOnlyFilter: Bool = false
    @Published var showSpeechFilters: Bool = false

    @Published var selectedSpeechProvider: SettingsStore.SpeechModel.Provider
    @Published var previewSpeechModel: SettingsStore.SpeechModel
    @Published var showAdvancedSpeechInfo: Bool = false

    var downloadingModel: SettingsStore.SpeechModel? {
        guard let modelID = self.asr.downloadingModelId else { return nil }
        return SettingsStore.SpeechModel.allCases.first { $0.id == modelID }
    }

    /// The step a model download is on. Files arrive first; then the model is set up for this
    /// Mac, which can take a minute the first time. Either step has a percent when the model reports one.
    enum DownloadStep: Equatable {
        case starting
        case downloading(percent: Int?)
        case settingUp(percent: Int?)
        case cancelling
    }

    var downloadStep: DownloadStep {
        if self.isCancellingModelDownload { return .cancelling }
        switch self.asr.modelPreparationPhase {
        case .downloading:
            return .downloading(percent: self.asr.downloadProgress.map { Int(($0 * 100).rounded()) })
        case .optimizing, .loading:
            return .settingUp(percent: self.asr.setupProgress.map { Int(($0 * 100).rounded()) })
        case .preparingDownload, nil:
            return .starting
        }
    }

    var isCancellingModelDownload: Bool {
        self.asr.isCancellingModelDownload
    }

    /// The selected model is downloading, loading or cancelling and can't transcribe yet.
    var isPreparingSelectedModel: Bool {
        (self.asr.isDownloadingModel || self.asr.isLoadingModel || self.asr.isCancellingModelPreparation) && !self.asr.isAsrReady
    }

    init(settings: SettingsStore, appServices: AppServices) {
        self.settings = settings
        self.appServices = appServices
        self.previewSpeechModel = settings.selectedSpeechModel
        self.selectedSpeechProvider = settings.selectedSpeechModel.provider
        appServices.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.objectWillChange.send()
                }
            }
            .store(in: &self.cancellables)
        self.installations.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.objectWillChange.send() }
            }
            .store(in: &self.cancellables)
    }

    func onAppear() {
        let selectedModel = self.settings.selectedSpeechModel
        if self.previewSpeechModel != selectedModel { self.previewSpeechModel = selectedModel }
        if self.selectedSpeechProvider != selectedModel.provider {
            self.selectedSpeechProvider = selectedModel.provider
        }

        self.refreshInstallationsIfStale()
    }

    /// The catalog applies its own refresh and retry intervals.
    func refreshCatalog() {
        Task {
            let catalog = CompactSpeechModelReleaseCatalog.shared
            let revision = catalog.revision
            await catalog.refreshIfNeeded()
            if catalog.revision != revision { self.installations.refresh() }
        }
    }

    /// A refresh invalidates every model card, so a return visit waits for the page to settle.
    private func refreshInstallationsIfStale() {
        let now = Date()
        guard let lastRefresh = self.lastInstallationRefresh else {
            self.lastInstallationRefresh = now
            self.installations.refresh()
            return
        }
        guard now.timeIntervalSince(lastRefresh) >= 60 else { return }
        self.lastInstallationRefresh = now
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            self.installations.refresh()
        }
    }

    func handleSelectedSpeechModelChange(_ newValue: SettingsStore.SpeechModel) {
        self.previewSpeechModel = newValue
        self.setSelectedSpeechProvider(newValue.provider)
    }

    var filteredSpeechModels: [SettingsStore.SpeechModel] {
        var models = SettingsStore.SpeechModel.availableModels

        switch self.providerFilter {
        case .all:
            break
        case .nvidia:
            models = models.filter { $0.provider == .nvidia }
        case .apple:
            models = models.filter { $0.provider == .apple }
        case .cohere:
            models = models.filter { $0.provider == .cohere }
        case .openai:
            models = models.filter { $0.provider == .openai }
        case .qwen:
            models = models.filter { $0.provider == .qwen }
        }

        if self.englishOnlyFilter {
            models = models.filter { model in
                let label = model.languageSupport.lowercased()
                let title = model.humanReadableName.lowercased()
                return label.contains("english only") || title.contains("english")
            }
        }

        if self.installedOnlyFilter {
            models = models.filter { self.isSpeechModelInstalled($0) }
        }

        switch self.modelSortOption {
        case .provider:
            models.sort { $0.brandName.localizedCaseInsensitiveCompare($1.brandName) == .orderedAscending }
        case .accuracy:
            models.sort { $0.accuracyPercent > $1.accuracyPercent }
        case .speed:
            models.sort { $0.speedPercent > $1.speedPercent }
        }

        return models
    }

    func activateSpeechModel(_ model: SettingsStore.SpeechModel) {
        guard !self.areSpeechModelActionsBlocked else { return }
        self.selectAndPrepare(model)
    }

    private func selectAndPrepare(_ model: SettingsStore.SpeechModel) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            self.settings.selectedSpeechModel = model
            self.previewSpeechModel = model
            self.setSelectedSpeechProvider(model.provider)
        }
        self.prepareSelectedSpeechModel()
    }

    /// Model details edit only the provider’s language, independently of onboarding.
    func activateSpeechModel(_ model: SettingsStore.SpeechModel, language: VoiceEngineLanguageRoute.LanguageBinding) {
        guard !self.areSpeechModelActionsBlocked else { return }
        VoiceEngineLanguageCatalog.apply(language, to: self.settings)
        if model != self.settings.selectedSpeechModel {
            self.activateSpeechModel(model)
        } else if !self.asr.isAsrReady {
            self.prepareSelectedSpeechModel()
        } else if case .appleSpeech = language {
            self.prepareSelectedSpeechModel()
        }
    }

    func availableFastMode(for model: SettingsStore.SpeechModel) -> CohereV2SpeechModelCatalog.Descriptor? {
        guard let metal = model.cohereV2Descriptor?.metal, CohereV2SpeechModelCatalog.fastModeIsSupported,
              metal.hasPinnedArchive || self.installations.value.result.fastModeInstalledIDs.contains(model.id)
        else { return nil }
        return metal
    }

    func fastModeOffer(for model: SettingsStore.SpeechModel, onLaunch: Bool = false) -> CohereFastModeOffer? {
        guard !Self.actionsBlocked(asr: self.asr, installations: self.installations, allowPreparation: onLaunch) else { return nil }
        return .make(
            model: model,
            selection: self.settings.selectedSpeechModel,
            saved: self.settings.cohereV2FastModePreference(for: model),
            supported: CohereV2SpeechModelCatalog.fastModeIsSupported,
            installed: self.installations.value.result,
            onLaunch: onLaunch
        )
    }

    func activateFastMode(_ offer: CohereFastModeOffer, language: VoiceEngineLanguageRoute.LanguageBinding? = nil, fromLaunch: Bool = false) {
        Task {
            let model = offer.model
            do {
                if fromLaunch {
                    guard self.fastModeOffer(for: model, onLaunch: true) == offer else { return }
                    AppNavigationRouter.shared.request(.speechModel)
                    try await self.asr.waitForCurrentModelPreparation()
                    _ = await self.installations.waitForInstalledModel(model.id)
                }
                guard self.fastModeOffer(for: model) == offer else { return }
                try await self.asr.downloadModel(model, fastModeSetup: offer.bytes == nil ? .useInstalled : .download, progressHandler: nil)
            } catch is CancellationError {
                return
            } catch {
                self.asr.errorTitle = "Couldn’t activate Fast mode"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
                return
            }
            // The ordinary "installed" flag can still be false for a saved opt-out.
            // Wait for the post-download scan and check the actual Metal files.
            _ = await self.installations.waitForInstalledModel(model.id)
            guard !Task.isCancelled, self.settings.selectedSpeechModel == offer.selection,
                  self.settings.cohereV2FastModePreference(for: model) == offer.saved,
                  !self.areSpeechModelActionsBlocked,
                  self.installations.value.result.fastModeInstalledIDs.contains(model.id)
            else { return }
            self.saveFastMode(true, for: model)
            if let language { VoiceEngineLanguageCatalog.apply(language, to: self.settings) }
            if model == offer.selection {
                self.prepareSelectedSpeechModel()
            } else {
                self.selectAndPrepare(model)
            }
        }
    }

    func turnOffFastMode(for model: SettingsStore.SpeechModel) {
        guard !self.areSpeechModelActionsBlocked, self.installations.usesFastMode(for: model) else { return }
        let reload = model == self.settings.selectedSpeechModel && self.isSpeechModelInstalled(model)
        self.saveFastMode(false, for: model)
        if reload { self.prepareSelectedSpeechModel() }
    }

    private func saveFastMode(_ enabled: Bool, for model: SettingsStore.SpeechModel) {
        self.settings.setCohereV2FastMode(enabled, for: model, defaultIDs: Set(
            SettingsStore.SpeechModel.allCases.filter { self.installations.usesFastMode(for: $0) }.map(\.id)
        ))
        self.installations.refresh()
    }

    /// Downloads first so dictation never points at missing files, then switches only if
    /// the user hasn't picked another model in the meantime.
    func downloadAndActivateSpeechModel(_ model: SettingsStore.SpeechModel, language: VoiceEngineLanguageRoute.LanguageBinding) {
        guard !self.areSpeechModelActionsBlocked else { return }
        let modelInUse = self.settings.selectedSpeechModel
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.asr.downloadModel(model, updateWeights: false, progressHandler: nil)
            } catch is CancellationError {
                DebugLogger.shared.info("Model download cancelled: \(model.displayName)", source: "VoiceEngineVM")
                return
            } catch {
                DebugLogger.shared.error("Failed to download model \(model.displayName): \(error)", source: "VoiceEngineVM")
                self.asr.errorTitle = "Model Download Failed"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
                return
            }
            guard await self.installations.waitForInstalledModel(model.id),
                  self.settings.selectedSpeechModel == modelInUse
            else { return }
            self.activateSpeechModel(model, language: language)
        }
    }

    private func prepareSelectedSpeechModel() {
        let model = self.settings.selectedSpeechModel
        self.asr.resetTranscriptionProvider()
        Task {
            do {
                try await self.asr.ensureAsrReady(source: .settings)
            } catch is CancellationError {
                DebugLogger.shared.info("Model activation cancelled: \(model.displayName)", source: "AISettingsView")
            } catch {
                DebugLogger.shared.error("Failed to prepare model after activation: \(error)", source: "AISettingsView")
                self.asr.errorTitle = "Model Activation Failed"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    /// The analyzer provider binds its locale during preparation, so a new locale needs a
    /// provider reset. Preparation downloads the locale's model when it isn't installed.
    func selectAppleSpeechLocale(_ localeIdentifier: String) {
        guard !self.areSpeechModelActionsBlocked,
              localeIdentifier != self.settings.selectedAppleSpeechLocaleIdentifier
        else { return }
        self.settings.selectedAppleSpeechLocaleIdentifier = localeIdentifier
        self.asr.resetTranscriptionProvider()
        Task {
            do {
                try await self.asr.ensureAsrReady(source: .settings)
            } catch is CancellationError {
                DebugLogger.shared.info("Apple Speech locale change cancelled: \(localeIdentifier)", source: "AISettingsView")
            } catch {
                DebugLogger.shared.error("Failed to prepare Apple Speech locale \(localeIdentifier): \(error)", source: "AISettingsView")
                self.asr.errorTitle = "Language Change Failed"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    /// Selects only one TinyASR pack and reloads an active provider.
    func selectTinyASRPack(_ packID: String) {
        guard !self.areSpeechModelActionsBlocked else { return }
        let previous = self.settings.selectedTinyASRPackIDs
        self.settings.selectTinyASRPack(id: packID)
        guard self.settings.selectedTinyASRPackIDs != previous else { return }
        self.reloadTinyASRIfActive()
    }

    /// Adds or removes a TinyASR pack from the multi-pack selection, reloading
    /// an active provider so its downloads and routing follow the selection.
    func toggleTinyASRPack(_ packID: String) {
        guard !self.areSpeechModelActionsBlocked else { return }
        let previous = self.settings.selectedTinyASRPackIDs
        self.settings.toggleTinyASRPack(id: packID)
        guard self.settings.selectedTinyASRPackIDs != previous else { return }
        self.reloadTinyASRIfActive()
    }

    /// Enables all 38 TinyASR packs for download and spoken-language auto-routing.
    func selectAllTinyASRPacks() {
        guard !self.areSpeechModelActionsBlocked else { return }
        let previous = self.settings.selectedTinyASRPackIDs
        self.settings.selectAllTinyASRPacks()
        guard self.settings.selectedTinyASRPackIDs != previous else { return }
        self.reloadTinyASRIfActive()
    }

    private func reloadTinyASRIfActive() {
        self.installations.refresh()
        guard self.settings.selectedSpeechModel == .tinyASR else { return }
        self.asr.resetTranscriptionProvider()
        Task {
            do {
                try await self.asr.ensureAsrReady(source: .settings)
            } catch is CancellationError {
                DebugLogger.shared.info("TinyASR pack change cancelled", source: "AISettingsView")
            } catch {
                DebugLogger.shared.error("Failed to prepare TinyASR packs after change: \(error)", source: "AISettingsView")
                self.asr.errorTitle = "Language Pack Change Failed"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    /// Whether every selected TinyASR pack (and `tinylid` when routing across
    /// several packs) is already on disk.
    func areTinyASRPacksInstalled(_ packIDs: [String]) -> Bool {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return false
        }
        return TinyASRProvider.artifactsExist(
            packIDs: packIDs,
            modelsRoot: caches.appendingPathComponent("TinyASRModels", isDirectory: true)
        )
    }

    /// Applies the TinyASR pack selection (and optional pinned language) chosen in
    /// the model picker. A language outside the selected packs adds its pack
    /// (`VoiceEngineLanguageCatalog.apply`), downloads missing packs if needed,
    /// and reloads an already active provider when the selection changed.
    func applyTinyASRPacks(_ packIDs: [String], language: VoiceEngineLanguageRoute.LanguageBinding) {
        guard !self.areSpeechModelActionsBlocked else { return }
        let wasActive = self.settings.selectedSpeechModel == .tinyASR
        let original = Set(self.settings.selectedTinyASRPackIDs)
        self.settings.setTinyASRPackIDs(packIDs)
        VoiceEngineLanguageCatalog.apply(language, to: self.settings)
        let effective = self.settings.selectedTinyASRPackIDs
        let selectionChanged = original != Set(effective)
        self.installations.refresh()
        guard self.areTinyASRPacksInstalled(effective) else {
            if wasActive {
                self.downloadAndReloadActiveTinyASRPacks(packIDs: effective)
            } else {
                self.downloadAndActivateSpeechModel(.tinyASR, language: language)
            }
            return
        }
        if wasActive, selectionChanged {
            self.prepareSelectedSpeechModel()
        } else {
            self.activateSpeechModel(.tinyASR, language: language)
        }
    }

    /// Downloads newly selected TinyASR packs for the already active model, then
    /// reloads the provider so the next dictation routes over them.
    private func downloadAndReloadActiveTinyASRPacks(packIDs: [String]) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.asr.downloadModel(.tinyASR, progressHandler: nil)
            } catch is CancellationError {
                DebugLogger.shared.info("TinyASR pack download cancelled", source: "AISettingsView")
                return
            } catch {
                DebugLogger.shared.error("Failed to download TinyASR packs: \(error)", source: "AISettingsView")
                self.asr.errorTitle = "Model Download Failed"
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
                return
            }
            guard self.settings.selectedSpeechModel == .tinyASR,
                  Set(self.settings.selectedTinyASRPackIDs) == Set(packIDs)
            else { return }
            self.prepareSelectedSpeechModel()
        }
    }

    func downloadSpeechModel(_ model: SettingsStore.SpeechModel, updateWeights: Bool = false) {
        guard !self.areSpeechModelActionsBlocked else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.asr.downloadModel(model, updateWeights: updateWeights, progressHandler: nil)
                DebugLogger.shared.info("Model download completed: \(model.displayName)", source: "VoiceEngineVM")
            } catch is CancellationError {
                DebugLogger.shared.info("Model download cancelled: \(model.displayName)", source: "VoiceEngineVM")
            } catch {
                DebugLogger.shared.error("Failed to download model \(model.displayName): \(error)", source: "VoiceEngineVM")
                if let failure = error as? ParakeetArchiveDownloader.DownloadError, case .replacementCleanupFailed = failure {
                    self.asr.errorTitle = "Model Updated"
                } else {
                    self.asr.errorTitle = updateWeights ? "Model Update Failed" : "Model Download Failed"
                }
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    func cancelSpeechModelDownload() {
        guard self.downloadingModel != nil, !self.isCancellingModelDownload else { return }
        self.asr.cancelModelDownload()
    }

    func cancelActiveModelPreparation() {
        self.asr.cancelModelPreparation()
    }

    func deleteSpeechModel(_ model: SettingsStore.SpeechModel) {
        guard !self.areSpeechModelActionsBlocked else { return }
        Task {
            await self.deleteModels(model)
        }
    }

    func isActiveSpeechModel(_ model: SettingsStore.SpeechModel) -> Bool {
        self.settings.selectedSpeechModel == model
    }

    func isSpeechModelInstalled(_ model: SettingsStore.SpeechModel) -> Bool {
        self.installations.isInstalled(modelID: model.id)
    }

    func isSpeechModelUpdateAvailable(_ model: SettingsStore.SpeechModel) -> Bool {
        self.installations.updateAvailableIDs.contains(model.id)
    }

    func speechModelDownloadSize(_ model: SettingsStore.SpeechModel) -> String {
        self.installations.downloadSize(for: model)
    }

    var modelDescriptionText: String {
        let model = self.settings.selectedSpeechModel
        switch model {
        case .appleSpeech:
            return "Apple Speech (Legacy) uses built-in macOS speech recognition. No model download required, works on Intel and Apple Silicon."
        case .appleSpeechAnalyzer:
            return "Apple Speech uses advanced on-device recognition with fast, accurate transcription. Requires macOS 26+."
        case .parakeetTDT:
            return "Parakeet TDT v3 uses CoreML and Neural Engine for fastest transcription (25 languages) on Apple Silicon."
        case .parakeetTDTv2:
            return "Parakeet TDT v2 is an English-only model optimized for accuracy and consistency on Apple Silicon."
        case .fluidParakeetMini, .fluidParakeetPico, .fluidParakeetPro:
            return "\(model.cardDescription) Requires Apple silicon."
        case .parakeetRealtime:
            return "Parakeet Flash uses FluidAudio's true streaming EOU pipeline for low-latency English dictation. Best when you want words to appear live as you speak."
        case .qwen3Asr:
            return "Qwen3 ASR is a multilingual FluidAudio model with strong quality, but higher memory usage. Requires macOS 15+."
        case .qwen3Asr17B:
            return "On-device dictation for Apple Silicon. Automatically detects 30 languages and produces text after you stop recording."
        case .cohereTranscribeSixBit:
            return "Cohere Transcribe downloads a CoreML pipeline from Hugging Face and caches it locally. Select the language manually before dictation. Best on Apple Silicon with 8GB+ RAM."
        case .cohereV2, .cohereV2Nano:
            return "\(model.cardDescription) Supports 14 languages with automatic or manual language selection."
        case .nemotronOffline:
            return "Nemotron 3.5 Multilingual is slower but more accurate. Supports around 40 languages with auto or manual language selection. Best on Apple Silicon with 8GB+ RAM."
        case .nemotronStreaming, .nemotronStreaming320:
            return "Nemotron Speech 3.5 Streaming Capable uses NVIDIA's streaming CoreML pipeline. Supports around 40 languages with auto or manual language selection."
        case .tinyASR:
            return "TinyASR by Telegram is a lightweight INT4 model downloaded as language packs (a ~35 MB bundle of languages each). "
                + "Pick any of 38 packs covering 75 languages — one pack, several, or all of them. "
                + "With several packs downloaded, TinyASR detects the spoken language and routes between them automatically; one pack switches inside itself. "
                + "Punctuation, capitalization, and Intel + Apple Silicon support are built in."
        default:
            return "Whisper models support 99 languages and work on any Mac."
        }
    }

    func downloadModels() async {
        do {
            try await self.asr.ensureAsrReady(source: .settings)
        } catch is CancellationError {
            DebugLogger.shared.info("Model download cancelled", source: "AISettingsView")
        } catch {
            DebugLogger.shared.error("Failed to download models: \(error)", source: "AISettingsView")
            self.asr.errorTitle = "Model Download Failed"
            self.asr.errorMessage = error.localizedDescription
            self.asr.showError = true
        }
    }

    func deleteModels(_ model: SettingsStore.SpeechModel? = nil) async {
        let target = model ?? self.settings.selectedSpeechModel
        do {
            try await self.asr.clearModelCache(for: target)
        } catch {
            DebugLogger.shared.error("Failed to delete model \(target.displayName): \(error)", source: "AISettingsView")
            self.asr.errorTitle = "Model Deletion Failed"
            self.asr.errorMessage = error.localizedDescription
            self.asr.showError = true
        }
        // Inactive-model deletion must refresh its card without switching the active model.
        self.objectWillChange.send()
    }

    func setSelectedSpeechProvider(_ provider: SettingsStore.SpeechModel.Provider) {
        self.selectedSpeechProvider = provider
    }

    func openExternalModelSource(for model: SettingsStore.SpeechModel) {
        guard let url = model.externalCoreMLSpec?.sourceURL else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Capture what the user will approve, including the active model and the download size.
struct CohereFastModeOffer: Equatable, Identifiable {
    let model: SettingsStore.SpeechModel
    let selection: SettingsStore.SpeechModel
    let saved: Bool?
    let bytes: Int64?

    var id: String {
        self.model.id
    }

    var action: String {
        self.bytes == nil ? "Activate" : "Download & Activate"
    }

    var benefit: String {
        "\(self.model.humanReadableName) can transcribe up to \(CohereFastModeCopy.speedup) faster."
    }

    var downloadSize: String {
        self.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Already on this Mac"
    }

    static func make(
        model: SettingsStore.SpeechModel,
        selection: SettingsStore.SpeechModel,
        saved: Bool?,
        supported: Bool,
        installed: SpeechModelInstallationSnapshot.ScanResult,
        onLaunch: Bool
    ) -> Self? {
        guard supported, let metal = model.cohereV2Descriptor?.metal else { return nil }
        let local = installed.fastModeInstalledIDs.contains(model.id)
        guard local || metal.hasPinnedArchive else { return nil }
        if onLaunch {
            guard selection == model, saved == nil, installed.cohereCoreMLInstalledIDs.contains(model.id) else { return nil }
        }
        return Self(model: model, selection: selection, saved: saved, bytes: local ? nil : metal.expectedDownloadBytes)
    }
}
