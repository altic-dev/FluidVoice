import Foundation

extension OnboardingAISetupController {
    static let live: OnboardingAISetupController = .init(dependencies: Dependencies(
        recommend: {
            let models = await OnboardingAISetupController.availableModels()
            let chosenID = SettingsStore.shared.onboardingCleanupModelID
            guard let model = models.first(where: { $0.id == chosenID }) ?? models.first else { throw PrivateAIUnavailableError() }
            DebugLogger.shared.info("Setup model=\(model.id) installed=\(model.installed)", source: "OnboardingAI")
            return model
        },
        choices: { await OnboardingAISetupController.availableModels() },
        prepare: { model, report in
            DebugLogger.shared.info("Transfer starting model=\(model.id)", source: "OnboardingAI")
            guard let registered = PrivateAIModelRegistry.model(id: model.id) else { throw PrivateAIUnavailableError() }
            _ = try await PrivateAIIntegrationService.prepareModel(registered) { progress in
                let progress = progress.withFallbackExpectedBytes(model.byteCount)
                await report(Progress(
                    fraction: progress.fractionCompleted,
                    status: PrivateAIModelDownloadProgressText.statusText(for: progress),
                    bytes: PrivateAIModelDownloadProgressText.byteText(for: progress)
                ))
            }
            DebugLogger.shared.info("Transfer complete model=\(model.id)", source: "OnboardingAI")
        },
        load: { model in
            guard let registered = PrivateAIModelRegistry.model(id: model.id) else { throw PrivateAIUnavailableError() }
            let status = try await PrivateAIIntegrationService.shared.loadModel(registered)
            guard status.state == .ready else {
                throw SetupError(message: status.message ?? "The model could not be prepared. Please try again.")
            }
        },
        readPendingDownload: {
            let pending = UserDefaults.standard.bool(forKey: "OnboardingFIPendingDownload")
            DebugLogger.shared.info("Recovery check pending=\(pending)", source: "OnboardingAI")
            return pending
        },
        writePendingDownload: {
            UserDefaults.standard.set($0, forKey: "OnboardingFIPendingDownload")
            UserDefaults.standard.synchronize()
            DebugLogger.shared.info("Persisted pending=\($0)", source: "OnboardingAI")
        }
    ))

    private static func availableModels() async -> [Model] {
        guard PrivateFeatures.privateAIProvider, CPUArchitecture.isAppleSilicon else { return [] }
        let hardware = await PrivateAIMacHardware.current()
        let recommendedID = PrivateAIModelRegistry.recommendedModelID(for: .dictation, on: hardware)
        let languageID = SettingsStore.shared.onboardingSelectedLanguageID
        let runnable = PrivateAIModelRegistry.modelIDs(for: .dictation)
            .compactMap(PrivateAIModelRegistry.model(id:))
            .filter { $0.isEnabled && hardware.memoryBytes >= UInt64(max(0, $0.recommendedMemoryGB ?? 8)) * 1024 * 1024 * 1024 }
        let listed = CleanupModelPickerContent(
            languageID: languageID,
            languageName: VoiceEngineLanguageCatalog.displayName(forLanguageID: languageID),
            models: runnable,
            recommendedModelID: recommendedID
        ).listed
        let ordered = listed.filter { $0.id == recommendedID } + listed.filter { $0.id != recommendedID }
        let files = await PrivateAISettingsController.readModelFiles(ordered)
        return ordered.compactMap { model in
            let installed = files[model.id]?.installed == true
            guard installed || model.canDownload else { return nil }
            return Model(id: model.id, name: model.displayName, byteCount: model.artifact.byteCount, installed: installed)
        }
    }

    func enableRecommendedForDictation() {
        self.enableRecommended { model in
            guard let registered = PrivateAIModelRegistry.model(id: model.id) else { throw PrivateAIUnavailableError() }
            SettingsStore.shared.useForDictationCleanup(registered)
        }
    }

    private struct SetupError: LocalizedError {
        let message: String
        var errorDescription: String? {
            self.message
        }
    }
}

extension SettingsStore {
    /// Makes a downloaded Fluid Intelligence model the one that cleans up dictation.
    func useForDictationCleanup(_ model: PrivateAIRegisteredModel) {
        let providerKey = DictationAIPostProcessingGate.providerKey(for: PrivateAIProviderFeature.shared.providerID)
        let fingerprint = PrivateAIProviderFeature.verificationFingerprint(for: model.id)
        self.availableModelsByProvider[providerKey] = PrivateAIModelRegistry.modelIDs()
        self.selectedModelByProvider[providerKey] = model.id
        self.verifiedProviderFingerprints[providerKey] = fingerprint
        self.verifiedPrivateAIModelFingerprints[model.id] = fingerprint

        // Smart dictation selects FI independently of the global Edit/Command provider.
        self.setDictationPromptSelection(.privateAI)
        self.isOnboardingCleanupPending = false
        UserDefaults.standard.set(model.id, forKey: PrivateAIIntegrationService.selectedModelDefaultsKey)
    }
}
