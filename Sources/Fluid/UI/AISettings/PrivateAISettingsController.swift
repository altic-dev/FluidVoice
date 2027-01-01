import AppKit
import Combine

enum PrivateAIModelLoadState: Equatable {
    static let missingModelMessage = "Model file is not installed."

    case idle
    case downloadRequired(modelID: String)
    case downloading(modelID: String, progress: PrivateAIModelDownloadProgress?)
    case loading(modelID: String)
    case loaded(modelID: String, latencyMilliseconds: Int?)
    case failed(modelID: String, message: String)

    func needsDownload(_ modelID: String) -> Bool {
        if case let .downloadRequired(id) = self { return id == modelID }
        return false
    }

    static func failure(modelID: String, message: String) -> Self {
        // Verification crosses the provider bridge as text. Match only its known missing-file errors.
        if message.hasPrefix("Missing local model: ") || message == self.missingModelMessage {
            return .downloadRequired(modelID: modelID)
        }
        return .failed(modelID: modelID, message: message)
    }

    func isLoading(_ modelID: String) -> Bool {
        if case .loading(modelID) = self { return true }
        return false
    }

    func isDownloading(_ modelID: String) -> Bool {
        if case .downloading(modelID, _) = self { return true }
        return false
    }

    func isLoaded(_ modelID: String) -> Bool {
        if case .loaded(modelID, _) = self { return true }
        return false
    }

    func latencyMilliseconds(for modelID: String) -> Int? {
        if case let .loaded(loadedModelID, latencyMilliseconds) = self, loadedModelID == modelID {
            return latencyMilliseconds
        }
        return nil
    }

    func failureMessage(for modelID: String) -> String? {
        if case let .failed(failedModelID, message) = self, failedModelID == modelID {
            return message
        }
        return nil
    }

    func downloadProgress(for modelID: String) -> PrivateAIModelDownloadProgress? {
        if case let .downloading(downloadingModelID, progress) = self, downloadingModelID == modelID {
            return progress
        }
        return nil
    }
}

struct PrivateAIModelFiles: Equatable {
    let installed: Bool
    let removable: Bool
}

@MainActor
protocol PrivateAISettingsHost: AnyObject {
    var isTestingConnection: Bool { get }
    var routesDictationThroughPrivateAI: Bool { get }
    var selectedProviderID: String { get }
    var availableModelsByProvider: [String: [String]] { get set }
    var selectedModelByProvider: [String: String] { get set }
    var availableModels: [String] { get set }
    var selectedModel: String { get set }
    var persistedAvailableModelsByProvider: [String: [String]] { get set }
    var persistedSelectedModelByProvider: [String: String] { get set }
    var privateAIBackendPreference: SettingsStore.PrivateAIBackendPreference { get set }
    var privateAIPrefixKVCacheEnabled: Bool { get set }
    var privateAIBoostEnabled: Bool { get set }
    var privateAIContextTokenLimit: Int { get set }

    func selectPrivateAIPromptIfAvailable()
    func turnOffPrivateAIDictationSlots()
    func providerKey(for providerID: String) -> String
    func refreshProviderItems()
    func connectionErrorMessage(for providerID: String) -> String
    func resetVerification(for providerID: String)
    func updateConnectionStatus(_ status: AIConnectionStatus, for providerID: String)
    func verifyPrivateAIProvider(model: PrivateAIRegisteredModel) async -> Bool
    func verifiedPrivateAIModelID() -> String?
    func verifiedPrivateAIModelID(for modelID: String) -> String?
}

extension AIEnhancementSettingsViewModel: PrivateAISettingsHost {
    var persistedAvailableModelsByProvider: [String: [String]] {
        get { self.settings.availableModelsByProvider }
        set { self.settings.availableModelsByProvider = newValue }
    }

    var persistedSelectedModelByProvider: [String: String] {
        get { self.settings.selectedModelByProvider }
        set { self.settings.selectedModelByProvider = newValue }
    }

    var privateAIBackendPreference: SettingsStore.PrivateAIBackendPreference {
        get { self.settings.privateAIBackendPreference }
        set { self.settings.privateAIBackendPreference = newValue }
    }

    var privateAIPrefixKVCacheEnabled: Bool {
        get { self.settings.privateAIPrefixKVCacheEnabled }
        set { self.settings.privateAIPrefixKVCacheEnabled = newValue }
    }

    var privateAIBoostEnabled: Bool {
        get { self.settings.privateAIBoostEnabled }
        set { self.settings.privateAIBoostEnabled = newValue }
    }

    var privateAIContextTokenLimit: Int {
        get { self.settings.privateAIContextTokenLimit }
        set { self.settings.privateAIContextTokenLimit = newValue }
    }

    func verifiedPrivateAIModelID() -> String? {
        PrivateAIProviderPromptFormat.verifiedModelID(settings: self.settings)
    }

    func verifiedPrivateAIModelID(for modelID: String) -> String? {
        PrivateAIProviderPromptFormat.verifiedModelID(for: modelID, settings: self.settings)
    }
}

/// Retained FI settings state and actions, shared by the existing page and its controls.
/// The runtime and persistence behavior remains in the existing services and provider view model.
@MainActor
final class PrivateAISettingsController: ObservableObject {
    struct Dependencies {
        var providerID: @MainActor () -> String
        var defaultModel: @MainActor () -> PrivateAIRegisteredModel
        var model: @MainActor (String) -> PrivateAIRegisteredModel?
        var modelIDs: @MainActor () -> [String]
        var canonicalModelID: @MainActor (String) -> String?
        var configuredModelID: @MainActor () -> String
        var runtimeDidChangeNotification: Notification.Name
        var installedModelsDidChangeNotification: Notification.Name = PrivateAIIntegrationService.installedModelsDidChangeNotification
        var notificationCenter: NotificationCenter
        var isModelInstalled: @Sendable (PrivateAIRegisteredModel) -> Bool
        var canRemoveInstalledModel: @Sendable (PrivateAIRegisteredModel) -> Bool
        var modelUpdateStatus: @MainActor (PrivateAIRegisteredModel) async -> PrivateAIModelUpdateStatus
        var prepareModel: @MainActor (PrivateAIRegisteredModel, PrivateAIModelDownloadProgressHandler?) async throws -> URL
        var updateModel: @MainActor (PrivateAIRegisteredModel, PrivateAIModelDownloadProgressHandler?) async throws -> PrivateAIModelUpdateToken
        var commitModelUpdate: @MainActor (PrivateAIModelUpdateToken) async -> Void
        var rollbackModelUpdate: @MainActor (PrivateAIModelUpdateToken) async -> Void
        var loadedModelState: @MainActor () async -> PrivateAIIntegrationService.LoadedModelState?
        var loadModel: @MainActor (PrivateAIRegisteredModel) async throws -> PrivateAIStatus
        var unloadCachedRuntime: @MainActor (String) async -> Void
        var unloadAndRemoveInstalledModel: @MainActor (PrivateAIRegisteredModel, String) async throws -> Void
        var verifyModel: @MainActor (PrivateAIRegisteredModel) async throws -> PrivateAIStatus
        var setDefaultString: @MainActor (String, String) -> Void
        var removeDefault: @MainActor (String) -> Void

        static var live: Self {
            Self(
                providerID: { PrivateAIProviderFeature.shared.providerID },
                defaultModel: { PrivateAIModelRegistry.defaultModel },
                model: { PrivateAIModelRegistry.model(id: $0) },
                modelIDs: { PrivateAIModelRegistry.modelIDs() },
                canonicalModelID: { PrivateAIModelRegistry.canonicalModelID(for: $0) },
                configuredModelID: { PrivateAIIntegrationService.configuredModelID },
                runtimeDidChangeNotification: PrivateAIIntegrationService.runtimeDidChangeNotification,
                installedModelsDidChangeNotification: PrivateAIIntegrationService.installedModelsDidChangeNotification,
                notificationCenter: .default,
                isModelInstalled: { PrivateAIIntegrationService.isModelInstalled($0) },
                canRemoveInstalledModel: { PrivateAIIntegrationService.canRemoveInstalledModel($0) },
                modelUpdateStatus: { await PrivateAIIntegrationService.modelUpdateStatus($0) },
                prepareModel: { try await PrivateAIIntegrationService.prepareModel($0, progressHandler: $1) },
                updateModel: { try await PrivateAIIntegrationService.updateModel($0, progressHandler: $1) },
                commitModelUpdate: { await PrivateAIIntegrationService.commitModelUpdate($0) },
                rollbackModelUpdate: { await PrivateAIIntegrationService.rollbackModelUpdate($0) },
                loadedModelState: { await PrivateAIIntegrationService.shared.loadedModelState() },
                loadModel: { try await PrivateAIIntegrationService.shared.loadModel($0) },
                unloadCachedRuntime: { await PrivateAIIntegrationService.shared.unloadCachedRuntime(reason: $0) },
                unloadAndRemoveInstalledModel: { try await PrivateAIIntegrationService.shared.unloadAndRemoveInstalledModel($0, reason: $1) },
                verifyModel: { try await PrivateAIIntegrationService.shared.verifyModel($0) },
                setDefaultString: { UserDefaults.standard.set($0, forKey: $1) },
                removeDefault: { UserDefaults.standard.removeObject(forKey: $0) }
            )
        }
    }

    let viewModel: any PrivateAISettingsHost
    private let dependencies: Dependencies
    private let notificationCenter: NotificationCenter

    @Published private var session: PrivateAISettingsSession

    var privateAISelectedModelID: String {
        self.session.selectedModelID
    }

    var previewModelID: String {
        self.session.previewModelID
    }

    var isBusy: Bool {
        self.session.isBusy || self.viewModel.isTestingConnection
    }

    @Published var privateAILoadState: PrivateAIModelLoadState = .idle
    @Published private(set) var modelFilesRevision: UInt64 = 0
    private var runtimeObserver: NSObjectProtocol?
    private var installedModelsObserver: NSObjectProtocol?
    @Published var privateAIModelUpdateStatusByID: [String: PrivateAIModelUpdateStatus] = [:]

    init(viewModel: any PrivateAISettingsHost, dependencies: Dependencies = .live) {
        self.viewModel = viewModel
        self.dependencies = dependencies
        self.notificationCenter = dependencies.notificationCenter
        self.session = PrivateAISettingsSession(selectedModelID: dependencies.configuredModelID())
        self.runtimeObserver = dependencies.notificationCenter.addObserver(
            forName: dependencies.runtimeDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPrivateAILoadState() }
        }
        self.installedModelsObserver = dependencies.notificationCenter.addObserver(
            forName: dependencies.installedModelsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.modelFilesRevision &+= 1 }
        }
    }

    deinit {
        if let runtimeObserver { self.notificationCenter.removeObserver(runtimeObserver) }
        if let installedModelsObserver { self.notificationCenter.removeObserver(installedModelsObserver) }
    }

    /// Carousel arrows/dots call this; no defaults, provider, or runtime writes.
    func previewModel(_ modelID: String) {
        guard let model = self.dependencies.model(modelID) else { return }
        self.session.preview(model.id)
    }

    func activatePreviewModel() {
        self.persistPrivateAIModelSelection(self.previewModelID)
    }

    /// Only the explicit Use/Download action enters this path; browsing remains read-only.
    func usePreviewModel(isInstalled: Bool, onReady: @escaping () -> Void) {
        guard !self.isBusy, let model = self.dependencies.model(self.previewModelID) else { return }
        self.persistPrivateAIModelSelection(model.id, loadIfInstalled: false)
        let activateSmartMode = { [weak self] in
            guard let self else { return }
            self.viewModel.selectPrivateAIPromptIfAvailable()
            onReady()
        }
        if isInstalled {
            self.verifyPrivateAIConnection(model, onReady: activateSmartMode)
        } else {
            self.downloadPrivateAIModel(model, onReady: activateSmartMode)
        }
    }

    /// Drives the Deactivate affordance: stays true after the idle unloader frees the runtime,
    /// because dictation would still reload Fluid Intelligence on the next run.
    var routesDictationThroughPrivateAI: Bool {
        self.viewModel.routesDictationThroughPrivateAI
    }

    /// Active = dictation will use this model. Whether it is in memory right now is separate,
    /// because the idle unloader frees it and the next dictation reloads it.
    func isActive(_ model: PrivateAIRegisteredModel, installed: Bool) -> Bool {
        model.id == self.privateAISelectedModelID
            && installed
            && !self.privateAILoadState.needsDownload(model.id)
            && self.viewModel.verifiedPrivateAIModelID(for: model.id) != nil
            && self.routesDictationThroughPrivateAI
    }

    /// Disk checks for each model's files, done off the main thread.
    nonisolated static func readModelFiles(_ models: [PrivateAIRegisteredModel]) async -> [String: PrivateAIModelFiles] {
        await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: models.map { model in
                (model.id, PrivateAIModelFiles(
                    installed: PrivateAIIntegrationService.isModelInstalled(model, useCache: false),
                    removable: PrivateAIIntegrationService.canRemoveInstalledModel(model)
                ))
            })
        }.value
    }

    /// Inverse of `usePreviewModel`: stops routing dictation through Fluid Intelligence
    /// and frees the loaded runtime. The model stays installed and selected.
    func deactivateSelectedModel() {
        guard !self.isBusy else { return }
        self.viewModel.turnOffPrivateAIDictationSlots()
        Task { @MainActor in
            await self.dependencies.unloadCachedRuntime("user deactivated")
            self.refreshPrivateAILoadState()
        }
    }

    func synchronizeSelection() {
        guard !self.isBusy else { return }
        self.session.select(self.dependencies.configuredModelID())
    }

    private func beginOperation(for modelID: String) -> UUID? {
        guard !self.isBusy, modelID == self.privateAISelectedModelID else { return nil }
        return self.session.begin()
    }

    private func finishOperation(_ operation: UUID) {
        guard self.session.operationID == operation else { return }
        self.session.finish(operation)
        self.modelFilesRevision &+= 1
    }

    func refreshPrivateAIProviderModels() {
        guard !self.isBusy else { return }
        let providerID = self.dependencies.providerID()
        let providerKey = self.viewModel.providerKey(for: providerID)
        let models = self.dependencies.modelIDs()
        let selected = self.dependencies.canonicalModelID(self.privateAISelectedModelID) ?? self.dependencies.defaultModel().id

        self.session.select(selected)
        self.viewModel.availableModelsByProvider[providerKey] = models
        self.viewModel.selectedModelByProvider[providerKey] = selected
        self.viewModel.persistedAvailableModelsByProvider = self.viewModel.availableModelsByProvider
        self.viewModel.persistedSelectedModelByProvider = self.viewModel.selectedModelByProvider

        if self.viewModel.selectedProviderID == providerID {
            self.viewModel.availableModels = models
            self.viewModel.selectedModel = selected
        }

        self.refreshPrivateAILoadState()
        self.refreshPrivateAIModelUpdateStatus(self.selectedPrivateAIModel)
        self.viewModel.refreshProviderItems()
    }

    func refreshPrivateAIModelUpdateStatus(_ model: PrivateAIRegisteredModel) {
        guard !self.session.isBusy else { return }
        let revision = self.session.revision
        Task { @MainActor in
            let status = await self.dependencies.modelUpdateStatus(model)
            guard self.session.acceptsRead(revision) else { return }
            self.privateAIModelUpdateStatusByID[model.id] = status
        }
    }

    func downloadPrivateAIModel(_ model: PrivateAIRegisteredModel, onReady: (() -> Void)? = nil) {
        guard let operation = self.beginOperation(for: model.id) else { return }
        guard model.canDownload else {
            self.finishOperation(operation)
            self.privateAILoadState = .failed(modelID: model.id, message: "Download URL is not configured yet.")
            return
        }

        self.privateAILoadState = .downloading(
            modelID: model.id,
            progress: PrivateAIModelDownloadProgress(initialExpectedBytes: model.artifact.byteCount)
        )
        Task { @MainActor in
            defer {
                self.finishOperation(operation)
                self.refreshPrivateAIModelUpdateStatus(model)
            }
            do {
                DebugLogger.shared.info(
                    "Private provider download button pressed model=\(model.id)",
                    source: "AISettingsView"
                )
                _ = try await self.dependencies.prepareModel(model) { progress in
                    await MainActor.run {
                        guard self.session.operationID == operation else { return }
                        self.privateAILoadState = .downloading(
                            modelID: model.id,
                            progress: progress.withFallbackExpectedBytes(model.artifact.byteCount)
                        )
                    }
                }
                guard self.privateAISelectedModelID == model.id else { return }
                self.privateAILoadState = .loading(modelID: model.id)
                let start = ContinuousClock.now
                let verified = await self.viewModel.verifyPrivateAIProvider(model: model)
                let latencyMilliseconds = Self.elapsedMilliseconds(since: start)
                guard self.privateAISelectedModelID == model.id else { return }
                if verified {
                    self.privateAILoadState = .loaded(modelID: model.id, latencyMilliseconds: latencyMilliseconds)
                    onReady?()
                } else {
                    let providerID = self.dependencies.providerID()
                    let message = self.viewModel.connectionErrorMessage(for: providerID).isEmpty
                        ? "Model downloaded, but verification failed."
                        : self.viewModel.connectionErrorMessage(for: providerID)
                    self.recordFailure(modelID: model.id, message: message)
                }
            } catch {
                guard self.privateAISelectedModelID == model.id else { return }
                self.recordFailure(modelID: model.id, message: Self.errorMessage(for: error))
            }
            self.viewModel.refreshProviderItems()
        }
    }

    func updatePrivateAIModel(_ model: PrivateAIRegisteredModel) {
        if model.id != self.privateAISelectedModelID {
            guard self.privateAIModelUpdateStatusByID[model.id]?.state == .updateAvailable else { return }
            self.maintainInactiveModel(model, update: true)
            return
        }
        guard self.privateAIModelUpdateStatusByID[model.id]?.state == .updateAvailable,
              let operation = self.beginOperation(for: model.id)
        else { return }
        let wasPreviouslyVerified = self.viewModel.verifiedPrivateAIModelID() == model.id
        self.privateAILoadState = .downloading(
            modelID: model.id,
            progress: PrivateAIModelDownloadProgress(initialExpectedBytes: model.artifact.byteCount)
        )
        Task { @MainActor in
            defer {
                self.finishOperation(operation)
                self.refreshPrivateAIModelUpdateStatus(model)
                self.viewModel.refreshProviderItems()
            }
            do {
                var verificationStart = ContinuousClock.now
                let verified = try await PrivateAISettingsUpdateTransaction.run(
                    update: {
                        try await self.dependencies.updateModel(model) { progress in
                            await MainActor.run {
                                guard self.session.operationID == operation else { return }
                                self.privateAILoadState = .downloading(
                                    modelID: model.id,
                                    progress: progress.withFallbackExpectedBytes(model.artifact.byteCount)
                                )
                            }
                        }
                    },
                    verify: {
                        self.privateAILoadState = .loading(modelID: model.id)
                        verificationStart = .now
                        return await self.viewModel.verifyPrivateAIProvider(model: model)
                    },
                    commit: { await self.dependencies.commitModelUpdate($0) },
                    rollback: { await self.dependencies.rollbackModelUpdate($0) }
                )
                if verified {
                    self.privateAILoadState = .loaded(
                        modelID: model.id, latencyMilliseconds: Self.elapsedMilliseconds(since: verificationStart)
                    )
                } else {
                    let providerID = self.dependencies.providerID()
                    let detail = self.viewModel.connectionErrorMessage(for: providerID)
                    if wasPreviouslyVerified {
                        self.viewModel.updateConnectionStatus(.success, for: providerID)
                    }
                    self.privateAILoadState = .failed(
                        modelID: model.id,
                        message: "The new model failed verification. The previous model is still active. \(detail)"
                    )
                }
            } catch {
                self.privateAILoadState = .failed(
                    modelID: model.id,
                    message: "Update failed. The previous model is still active. \(Self.errorMessage(for: error))"
                )
            }
        }
    }

    /// Explicit callers can request a result; nil means success, otherwise a user-facing failure.
    func verifyPrivateAIConnection(_ model: PrivateAIRegisteredModel, onReady: (() -> Void)? = nil, onCompletion: ((String?) -> Void)? = nil) {
        if model.id != self.privateAISelectedModelID {
            self.maintainInactiveModel(model, update: false, onCompletion: onCompletion)
            return
        }
        guard let operation = self.beginOperation(for: model.id) else { return }
        self.privateAILoadState = .loading(modelID: model.id)
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            let start = ContinuousClock.now
            let verified = await self.viewModel.verifyPrivateAIProvider(model: model)
            let latencyMilliseconds = Self.elapsedMilliseconds(since: start)
            guard self.privateAISelectedModelID == model.id else { return }
            if verified {
                self.privateAILoadState = .loaded(modelID: model.id, latencyMilliseconds: latencyMilliseconds)
                onReady?()
                onCompletion?(nil)
            } else {
                let providerID = self.dependencies.providerID()
                let message = self.viewModel.connectionErrorMessage(for: providerID).isEmpty
                    ? "Model verification failed."
                    : self.viewModel.connectionErrorMessage(for: providerID)
                self.recordFailure(modelID: model.id, message: message)
                onCompletion?(
                    self.privateAILoadState.needsDownload(model.id)
                        ? "Model files are missing. Download again to repair." : message
                )
            }
            self.viewModel.refreshProviderItems()
        }
    }

    var selectedPrivateAIModel: PrivateAIRegisteredModel {
        self.dependencies.model(self.privateAISelectedModelID) ?? self.dependencies.defaultModel()
    }

    func revealPrivateAIModelFolder() {
        let directoryURL = PrivateAIIntegrationService.modelDirectoryURL
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            NSWorkspace.shared.open(directoryURL)
        } catch {
            DebugLogger.shared.error(
                "Failed to open Private AI Provider models folder: \(error.localizedDescription)",
                source: "AISettingsView"
            )
        }
    }

    func refreshPrivateAILoadState() {
        guard !self.session.isBusy else { return }
        if case .failed = self.privateAILoadState { return }
        if case .downloadRequired = self.privateAILoadState { return }
        let revision = self.session.revision
        Task { @MainActor in
            let loaded = await self.dependencies.loadedModelState()
            guard self.session.acceptsRead(revision) else { return }
            guard let loaded, loaded.state == .ready else {
                self.privateAILoadState = .idle
                return
            }

            self.privateAILoadState = .loaded(modelID: loaded.modelID, latencyMilliseconds: nil)
        }
    }

    func loadPrivateAIModel(_ model: PrivateAIRegisteredModel) {
        guard let operation = self.beginOperation(for: model.id) else { return }
        guard self.dependencies.isModelInstalled(model) else {
            self.finishOperation(operation)
            self.recordFailure(modelID: model.id, message: PrivateAIModelLoadState.missingModelMessage)
            return
        }

        self.privateAILoadState = .loading(modelID: model.id)
        Task { @MainActor in
            defer {
                self.finishOperation(operation)
                self.refreshPrivateAIModelUpdateStatus(model)
            }
            do {
                let start = ContinuousClock.now
                let status = try await self.dependencies.loadModel(model)
                let latencyMilliseconds = Self.elapsedMilliseconds(since: start)
                guard self.privateAISelectedModelID == model.id else { return }
                switch status.state {
                case .ready:
                    self.privateAILoadState = .loaded(modelID: model.id, latencyMilliseconds: latencyMilliseconds)
                default:
                    self.recordFailure(modelID: model.id, message: status.message ?? "Model did not report ready.")
                }
            } catch {
                guard self.privateAISelectedModelID == model.id else { return }
                self.recordFailure(modelID: model.id, message: Self.errorMessage(for: error))
            }
            self.viewModel.refreshProviderItems()
        }
    }

    func resetPrivateAIVerification(for model: PrivateAIRegisteredModel) {
        guard let operation = self.beginOperation(for: model.id) else { return }
        self.viewModel.resetVerification(for: self.dependencies.providerID())
        self.privateAILoadState = .idle
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            await self.dependencies.unloadCachedRuntime("Fluid Intelligence verification reset")
            if self.dependencies.isModelInstalled(model) {
                self.privateAILoadState = .idle
            }
            self.viewModel.refreshProviderItems()
        }
    }

    func deletePrivateAIModel(_ model: PrivateAIRegisteredModel) {
        guard !self.isBusy, self.dependencies.model(model.id) != nil,
              let operation = self.session.begin() else { return }
        self.privateAILoadState = .loading(modelID: model.id)
        let canRemoveInstalledModel = self.dependencies.canRemoveInstalledModel
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            guard await Task.detached(priority: .utility, operation: {
                canRemoveInstalledModel(model)
            }).value else {
                self.privateAILoadState = .idle
                return
            }
            do {
                try await self.dependencies.unloadAndRemoveInstalledModel(model, "settings-delete")
                let providerID = self.dependencies.providerID()
                let key = self.viewModel.providerKey(for: providerID)
                let selected = self.viewModel.persistedSelectedModelByProvider[key] ?? self.dependencies.configuredModelID()
                if self.dependencies.canonicalModelID(selected) == model.id {
                    self.viewModel.resetVerification(for: providerID)
                }
                self.privateAILoadState = .idle
                self.viewModel.refreshProviderItems()
            } catch {
                self.privateAILoadState = .failed(modelID: model.id, message: Self.errorMessage(for: error))
            }
        }
    }

    private struct MaintenanceError: LocalizedError {
        let message: String
        var errorDescription: String? {
            self.message
        }
    }

    /// Inspect or update a downloaded model without publishing it as the active provider.
    /// The regular verification path also changes selection, so it must not be used here.
    private func maintainInactiveModel(_ model: PrivateAIRegisteredModel, update: Bool, onCompletion: ((String?) -> Void)? = nil) {
        guard !self.isBusy, self.dependencies.model(model.id) != nil,
              let operation = self.session.begin() else { return }
        let configuredID = self.dependencies.configuredModelID()
        let backend = self.viewModel.privateAIBackendPreference
        let isModelInstalled = self.dependencies.isModelInstalled
        self.privateAILoadState = .loading(modelID: model.id)
        Task { @MainActor in
            defer {
                self.finishOperation(operation)
                self.refreshPrivateAIModelUpdateStatus(model)
            }
            do {
                guard await Task.detached(priority: .utility, operation: {
                    isModelInstalled(model)
                }).value else {
                    throw MaintenanceError(message: PrivateAIModelLoadState.missingModelMessage)
                }
                let verify = {
                    self.privateAILoadState = .loading(modelID: model.id)
                    let status = try await self.dependencies.verifyModel(model)
                    guard self.dependencies.configuredModelID() == configuredID,
                          self.viewModel.privateAIBackendPreference == backend else { throw CancellationError() }
                    guard status.state == .ready else {
                        throw MaintenanceError(message: status.message ?? "Model verification failed.")
                    }
                    return true
                }
                if update {
                    _ = try await PrivateAISettingsUpdateTransaction.run(
                        update: {
                            try await self.dependencies.updateModel(model) { progress in
                                await MainActor.run {
                                    self.privateAILoadState = .downloading(modelID: model.id, progress: progress.withFallbackExpectedBytes(model.artifact.byteCount))
                                }
                            }
                        },
                        verify: verify,
                        commit: { await self.dependencies.commitModelUpdate($0) },
                        rollback: { await self.dependencies.rollbackModelUpdate($0) }
                    )
                } else {
                    _ = try await verify()
                }
                self.privateAILoadState = .loaded(modelID: model.id, latencyMilliseconds: nil)
                onCompletion?(nil)
            } catch is CancellationError {
                self.privateAILoadState = .idle
                onCompletion?("Model settings changed. Please try again.")
            } catch {
                let message = Self.errorMessage(for: error)
                self.privateAILoadState = .failure(modelID: model.id, message: message)
                onCompletion?(message)
            }
        }
    }

    private func recordFailure(modelID: String, message: String) {
        DebugLogger.shared.error("Model operation failed model=\(modelID): \(message)", source: "AISettingsView")
        self.privateAILoadState = .failure(modelID: modelID, message: message)
        if self.privateAILoadState.needsDownload(modelID) {
            self.viewModel.resetVerification(for: self.dependencies.providerID())
        }
    }

    private static func errorMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription
        {
            return description
        }
        return String(describing: error)
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: ContinuousClock.now)
        return Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    func persistPrivateAIModelSelection(_ value: String, loadIfInstalled: Bool = true) {
        guard let model = self.dependencies.model(value), model.id != self.privateAISelectedModelID else { return }
        let providerID = self.dependencies.providerID()
        let providerKey = self.viewModel.providerKey(for: providerID)
        let models = self.dependencies.modelIDs()

        guard !self.isBusy, self.session.select(model.id) else { return }
        self.dependencies.setDefaultString(model.id, PrivateAIIntegrationService.selectedModelDefaultsKey)
        self.dependencies.removeDefault(PrivateAIIntegrationService.localModelPathDefaultsKey)

        self.viewModel.availableModelsByProvider[providerKey] = models
        self.viewModel.selectedModelByProvider[providerKey] = model.id
        self.viewModel.persistedAvailableModelsByProvider = self.viewModel.availableModelsByProvider
        self.viewModel.persistedSelectedModelByProvider = self.viewModel.selectedModelByProvider

        if self.viewModel.selectedProviderID == providerID {
            self.viewModel.availableModels = models
            self.viewModel.selectedModel = model.id
        }
        self.viewModel.resetVerification(for: providerID)
        self.refreshPrivateAIModelUpdateStatus(model)
        self.viewModel.refreshProviderItems()
        if loadIfInstalled, self.dependencies.isModelInstalled(model) {
            self.loadPrivateAIModel(model)
        } else {
            self.privateAILoadState = .idle
        }
    }

    func setPrivateAIBackendPreference(_ preference: SettingsStore.PrivateAIBackendPreference) {
        guard self.viewModel.privateAIBackendPreference != preference else { return }
        guard let operation = self.beginOperation(for: self.privateAISelectedModelID) else { return }
        let modelID = self.privateAISelectedModelID

        self.viewModel.privateAIBackendPreference = preference
        self.dependencies.removeDefault(PrivateAIIntegrationService.localModelPathDefaultsKey)
        self.privateAILoadState = .idle
        self.viewModel.resetVerification(for: self.dependencies.providerID())

        Task { @MainActor in
            defer { self.finishOperation(operation) }
            await self.dependencies.unloadCachedRuntime(
                "Fluid Intelligence backend changed to \(preference.displayName)"
            )
            guard self.privateAISelectedModelID == modelID else { return }
            let model = self.selectedPrivateAIModel
            if self.dependencies.isModelInstalled(model) {
                self.finishOperation(operation)
                self.verifyPrivateAIConnection(model)
            } else {
                self.privateAILoadState = .idle
                self.viewModel.refreshProviderItems()
            }
        }
    }

    func setPrefixCacheEnabled(_ enabled: Bool) {
        guard self.viewModel.privateAIPrefixKVCacheEnabled != enabled else { return }
        guard let operation = self.beginOperation(for: self.privateAISelectedModelID) else { return }
        self.viewModel.privateAIPrefixKVCacheEnabled = enabled
        self.privateAILoadState = .idle
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            await self.dependencies.unloadCachedRuntime(
                enabled ? "prefix cache enabled" : "prefix cache disabled"
            )
            self.viewModel.refreshProviderItems()
        }
    }

    func setBoostEnabled(_ enabled: Bool) {
        guard self.viewModel.privateAIBoostEnabled != enabled else { return }
        guard let operation = self.beginOperation(for: self.privateAISelectedModelID) else { return }
        self.viewModel.privateAIBoostEnabled = enabled
        self.privateAILoadState = .idle
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            await self.dependencies.unloadCachedRuntime(
                enabled ? "Fluid-1 Boost enabled" : "Fluid-1 Boost disabled"
            )
            self.viewModel.refreshProviderItems()
        }
    }

    func setContextTokenLimit(_ value: Int) {
        let clamped = SettingsStore.clampPrivateAIContextTokenLimit(value)
        guard self.viewModel.privateAIContextTokenLimit != clamped else { return }
        guard let operation = self.beginOperation(for: self.privateAISelectedModelID) else { return }
        self.viewModel.privateAIContextTokenLimit = clamped
        self.privateAILoadState = .idle
        Task { @MainActor in
            defer { self.finishOperation(operation) }
            await self.dependencies.unloadCachedRuntime(
                "Fluid Intelligence context changed"
            )
            self.viewModel.refreshProviderItems()
        }
    }
}
