@testable import FluidVoice_Debug
import Foundation
import os
import XCTest

@MainActor
final class PrivateAISettingsControllerTests: XCTestCase {
    private enum SimulatedError: Error {
        case expected
    }

    @MainActor
    private final class StubHost: PrivateAISettingsHost {
        var isTestingConnection = false
        var selectedProviderID = "external"
        var availableModelsByProvider = ["external": ["external-model"]]
        var selectedModelByProvider = ["external": "external-model"]
        var availableModels = ["external-model"]
        var selectedModel = "external-model"
        var persistedAvailableModelsByProvider = ["external": ["external-model"]]
        var persistedSelectedModelByProvider = ["external": "external-model"]
        var privateAIBackendPreference: SettingsStore.PrivateAIBackendPreference = .auto
        var privateAIPrefixKVCacheEnabled = false
        var privateAIBoostEnabled = false
        var privateAIContextTokenLimit = 1024

        var verificationCount = 0
        var resetCount = 0
        var verified = true
        var verificationMessage = "test failure"
        var smartSelectionCount = 0
        var smartSelected = false

        var routesDictationThroughPrivateAI: Bool {
            self.smartSelected
        }

        func turnOffPrivateAIDictationSlots() {
            self.smartSelected = false
        }

        func selectPrivateAIPromptIfAvailable() {
            guard self.verified else { return }
            self.smartSelectionCount += 1
            self.smartSelected = true
        }

        func providerKey(for providerID: String) -> String {
            providerID
        }

        func refreshProviderItems() {}

        func connectionErrorMessage(for _: String) -> String {
            self.verificationMessage
        }

        func resetVerification(for _: String) {
            self.resetCount += 1
        }

        func updateConnectionStatus(_: AIConnectionStatus, for _: String) {}

        func verifyPrivateAIProvider(model _: PrivateAIRegisteredModel) async -> Bool {
            self.verificationCount += 1
            return self.verified
        }

        func verifiedPrivateAIModelID() -> String? {
            "mini"
        }

        func verifiedPrivateAIModelID(for modelID: String) -> String? {
            modelID == self.verifiedPrivateAIModelID() ? modelID : nil
        }
    }

    @MainActor
    private final class StubService {
        private let installedState = OSAllocatedUnfairLock(initialState: false)
        var installed: Bool {
            get { self.installedState.withLock { $0 } }
            set { self.installedState.withLock { $0 = newValue } }
        }

        var configuredModelID = "mini"
        var defaultsWrites = 0
        var downloads = 0
        var loads = 0
        var commits = 0
        var rollbacks = 0
        var removals = 0
        var failDownload = false
        var failVerification = false
        var failRemoval = false
        var suspendRead = false
        var suspendLoad = false
        var suspendRemoval = false
        var readContinuation: CheckedContinuation<PrivateAIIntegrationService.LoadedModelState?, Never>?
        var loadContinuation: CheckedContinuation<PrivateAIStatus, Never>?
        var removalContinuation: CheckedContinuation<Void, Never>?
        var removedIDs: [String] = []
        var verifiedIDs: [String] = []
        var lastProgress: PrivateAIModelDownloadProgressHandler?
        let notificationCenter = NotificationCenter()

        static func model(id: String, canDownload: Bool = true) -> PrivateAIRegisteredModel {
            PrivateAIRegisteredModel(
                displayName: id,
                detail: "",
                isEnabled: true,
                parameterCount: "",
                recommendedMemoryGB: nil,
                artifact: PrivateAIModelArtifact(
                    identifier: id,
                    filename: "\(id).bin",
                    downloadURL: canDownload ? URL(string: "https://example.invalid/\(id)") : nil,
                    sha256: canDownload ? "deadbeef" : nil,
                    byteCount: 10,
                    version: nil
                )
            )
        }

        func registeredModel(id: String) -> PrivateAIRegisteredModel? {
            ["mini", "pico"].contains(id) ? Self.model(id: id) : nil
        }

        func makeDependencies() -> PrivateAISettingsController.Dependencies {
            let installedState = self.installedState
            return PrivateAISettingsController.Dependencies(
                providerID: { "fi" },
                defaultModel: { Self.model(id: "mini") },
                model: { [weak self] id in self?.registeredModel(id: id) },
                modelIDs: { ["mini", "pico"] },
                canonicalModelID: { [weak self] id in self?.registeredModel(id: id)?.id },
                configuredModelID: { [weak self] in self?.configuredModelID ?? "mini" },
                runtimeDidChangeNotification: Notification.Name("TestPrivateAIRuntimeDidChange.\(UUID().uuidString)"),
                notificationCenter: self.notificationCenter,
                isModelInstalled: { _ in installedState.withLock { $0 } },
                canRemoveInstalledModel: { _ in installedState.withLock { $0 } },
                modelUpdateStatus: { _ in PrivateAIModelUpdateStatus(state: .current) },
                prepareModel: { [weak self] _, progressHandler in
                    guard let self else { throw SimulatedError.expected }
                    self.downloads += 1
                    self.lastProgress = progressHandler
                    if self.failDownload { throw SimulatedError.expected }
                    await progressHandler?(PrivateAIModelDownloadProgress(initialExpectedBytes: 10))
                    return URL(fileURLWithPath: "/tmp/test-not-used")
                },
                updateModel: { [weak self] _, progressHandler in
                    guard let self else { throw SimulatedError.expected }
                    self.downloads += 1
                    self.lastProgress = progressHandler
                    if self.failDownload { throw SimulatedError.expected }
                    await progressHandler?(PrivateAIModelDownloadProgress(initialExpectedBytes: 10))
                    return PrivateAIModelUpdateToken(id: UUID())
                },
                commitModelUpdate: { [weak self] _ in self?.commits += 1 },
                rollbackModelUpdate: { [weak self] _ in self?.rollbacks += 1 },
                loadedModelState: { [weak self] in
                    guard let self else { return nil }
                    if self.suspendRead {
                        return await withCheckedContinuation { self.readContinuation = $0 }
                    }
                    return nil
                },
                loadModel: { [weak self] _ in
                    guard let self else { throw SimulatedError.expected }
                    self.loads += 1
                    if self.suspendLoad {
                        return await withCheckedContinuation { self.loadContinuation = $0 }
                    }
                    return PrivateAIStatus(state: .ready, message: nil)
                },
                unloadCachedRuntime: { _ in },
                unloadAndRemoveInstalledModel: { [weak self] model, _ in
                    guard let self else { throw SimulatedError.expected }
                    if self.failRemoval { throw SimulatedError.expected }
                    if self.suspendRemoval {
                        await withCheckedContinuation { self.removalContinuation = $0 }
                    }
                    self.removals += 1
                    self.removedIDs.append(model.id)
                },
                verifyModel: { [weak self] model in
                    guard let self else { throw SimulatedError.expected }
                    self.verifiedIDs.append(model.id)
                    if self.failVerification { throw SimulatedError.expected }
                    self.loads += 1
                    if self.suspendLoad {
                        return await withCheckedContinuation { self.loadContinuation = $0 }
                    }
                    return PrivateAIStatus(state: .ready, message: nil)
                },
                setDefaultString: { [weak self] _, _ in self?.defaultsWrites += 1 },
                removeDefault: { [weak self] _ in self?.defaultsWrites += 1 }
            )
        }
    }

    private func makeFixture() -> (StubHost, StubService, PrivateAISettingsController) {
        let host = StubHost()
        let service = StubService()
        let controller = PrivateAISettingsController(viewModel: host, dependencies: service.makeDependencies())
        return (host, service, controller)
    }

    private func eventually(
        _ predicate: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Controlled task did not reach expected state", file: file, line: line)
    }

    func testPreviewAndExplicitActivationPreserveExternalProvider() {
        let (host, service, controller) = self.makeFixture()

        for _ in 0..<50 {
            controller.previewModel("pico")
            controller.previewModel("mini")
        }
        controller.previewModel("pico")
        controller.previewModel("invalid")

        XCTAssertEqual(controller.previewModelID, "pico")
        XCTAssertEqual(controller.privateAISelectedModelID, "mini")
        XCTAssertEqual(service.defaultsWrites, 0)
        XCTAssertEqual(host.resetCount, 0)
        XCTAssertEqual(service.loads, 0)
        XCTAssertEqual(service.downloads, 0)

        controller.activatePreviewModel()
        XCTAssertEqual(controller.privateAISelectedModelID, "pico")
        XCTAssertEqual(service.defaultsWrites, 2)
        XCTAssertEqual(host.selectedProviderID, "external")
        XCTAssertEqual(host.selectedModel, "external-model")
        XCTAssertEqual(host.persistedSelectedModelByProvider["external"], "external-model")
    }

    func testInactiveCardUpdateReadAndMissingInactiveVerify() async {
        let (host, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()

        let writesBeforeCardRead = service.defaultsWrites
        controller.refreshPrivateAIModelUpdateStatus(StubService.model(id: "mini"))
        await self.eventually { controller.privateAIModelUpdateStatusByID["mini"] != nil }
        XCTAssertEqual(controller.privateAIModelUpdateStatusByID["mini"]?.state, .current)
        XCTAssertEqual(controller.privateAISelectedModelID, "pico")
        XCTAssertEqual(service.defaultsWrites, writesBeforeCardRead)

        let verificationBeforeInactiveAction = host.verificationCount
        controller.verifyPrivateAIConnection(StubService.model(id: "mini"))
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(host.verificationCount, verificationBeforeInactiveAction)
        XCTAssertTrue(controller.privateAILoadState.needsDownload("mini"))
    }

    func testDownloadRejectsDuplicatesRetriesAndIgnoresLateProgress() async {
        let (host, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()

        let pico = StubService.model(id: "pico")
        service.failDownload = true
        controller.downloadPrivateAIModel(pico)
        controller.downloadPrivateAIModel(pico)
        controller.persistPrivateAIModelSelection("mini")
        XCTAssertTrue(controller.isBusy)
        XCTAssertEqual(controller.privateAISelectedModelID, "pico")

        await self.eventually { !controller.isBusy }
        XCTAssertEqual(service.downloads, 1)
        XCTAssertEqual(host.verificationCount, 0)
        XCTAssertNotNil(controller.privateAILoadState.failureMessage(for: "pico"))

        service.failDownload = false
        controller.downloadPrivateAIModel(pico)
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(controller.privateAILoadState.isLoaded("pico"))
        XCTAssertEqual(host.verificationCount, 1)

        await service.lastProgress?(PrivateAIModelDownloadProgress(initialExpectedBytes: 10))
        XCTAssertTrue(controller.privateAILoadState.isLoaded("pico"))
    }

    func testSelectedModelUpdateRollsBackOnVerificationFailureWithDetail() async {
        let (host, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()

        let pico = StubService.model(id: "pico")
        controller.privateAIModelUpdateStatusByID["pico"] = PrivateAIModelUpdateStatus(state: .updateAvailable)
        host.verified = false
        controller.updatePrivateAIModel(pico)
        await self.eventually { !controller.isBusy }

        XCTAssertEqual(service.rollbacks, 1)
        XCTAssertEqual(service.commits, 0)
        let failureMessage = controller.privateAILoadState.failureMessage(for: "pico")
        XCTAssertNotNil(failureMessage)
        XCTAssertEqual(failureMessage?.contains("test failure"), true)
    }

    func testUpcomingInvalidRedundantSelectionAndDeletionGuards() async {
        let (host, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()

        let pico = StubService.model(id: "pico")
        let writesBeforeNoop = service.defaultsWrites
        let previewBeforeUpcoming = controller.previewModelID
        let selectionBeforeUpcoming = controller.privateAISelectedModelID

        for upcoming in PrivateAIUpcomingModel.allCases {
            controller.previewModel(upcoming.id)
            controller.persistPrivateAIModelSelection(upcoming.id)
            XCTAssertNil(service.registeredModel(id: upcoming.id))
            XCTAssertNil(PrivateAIModelRegistry.model(id: upcoming.id))
        }
        XCTAssertEqual(controller.previewModelID, previewBeforeUpcoming)
        XCTAssertEqual(controller.privateAISelectedModelID, selectionBeforeUpcoming)
        XCTAssertEqual(service.defaultsWrites, writesBeforeNoop)

        controller.persistPrivateAIModelSelection("invalid")
        controller.persistPrivateAIModelSelection("pico")
        XCTAssertEqual(service.defaultsWrites, writesBeforeNoop)

        controller.downloadPrivateAIModel(StubService.model(id: "pico", canDownload: false))
        XCTAssertFalse(controller.isBusy)

        controller.deletePrivateAIModel(pico)
        await self.eventually { !controller.isBusy }
        XCTAssertFalse(controller.isBusy)

        service.installed = true
        controller.deletePrivateAIModel(StubService.model(id: "invalid"))
        XCTAssertFalse(controller.isBusy)
        XCTAssertEqual(service.removals, 0)

        let writesBeforeDeletion = service.defaultsWrites
        controller.deletePrivateAIModel(pico)
        controller.deletePrivateAIModel(pico)
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(service.removals, 1)
        XCTAssertEqual(controller.privateAILoadState, .idle)
        XCTAssertEqual(service.defaultsWrites, writesBeforeDeletion)
        XCTAssertEqual(host.selectedProviderID, "external")
    }

    func testLateIdleReadCannotEraseNewerLoadAndLoadStaysOnActivatedModel() async {
        let (_, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()

        let pico = StubService.model(id: "pico")
        service.suspendRead = true
        controller.privateAILoadState = .idle
        controller.refreshPrivateAILoadState()
        await self.eventually { service.readContinuation != nil }

        service.installed = true
        service.suspendLoad = true
        controller.loadPrivateAIModel(pico)
        await self.eventually { service.loadContinuation != nil }

        service.readContinuation?.resume(returning: nil)
        service.readContinuation = nil
        for _ in 0..<20 {
            await Task.yield()
        }
        XCTAssertTrue(controller.privateAILoadState.isLoading("pico"))
        XCTAssertTrue(controller.isBusy)

        controller.previewModel("mini")
        controller.activatePreviewModel()
        XCTAssertEqual(controller.privateAISelectedModelID, "pico")
        XCTAssertEqual(controller.previewModelID, "mini")

        service.loadContinuation?.resume(returning: PrivateAIStatus(state: .ready, message: nil))
        service.loadContinuation = nil
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(controller.privateAILoadState.isLoaded("pico"))
    }

    func testUsePreviewModelActivationSmartRoutingAndManualVerification() async {
        let (host, service, controller) = self.makeFixture()
        controller.previewModel("pico")
        controller.activatePreviewModel()
        controller.previewModel("mini")

        var activations = 0
        host.verified = false
        controller.usePreviewModel(isInstalled: true) { activations += 1 }
        controller.usePreviewModel(isInstalled: true) { activations += 1 }
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(host.smartSelectionCount, 0)

        controller.refreshPrivateAILoadState()
        for _ in 0..<20 {
            await Task.yield()
        }
        XCTAssertNotNil(controller.privateAILoadState.failureMessage(for: "mini"))

        host.verified = true
        controller.usePreviewModel(isInstalled: true) { activations += 1 }
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(activations, 1)
        XCTAssertTrue(controller.privateAILoadState.isLoaded("mini"))
        XCTAssertTrue(host.smartSelected)
        XCTAssertEqual(host.smartSelectionCount, 1)
        XCTAssertEqual(host.selectedProviderID, "external")
        XCTAssertEqual(host.selectedModel, "external-model")

        host.smartSelected = false
        controller.synchronizeSelection()
        XCTAssertFalse(host.smartSelected)

        var completionCount = 0
        var reportedError: String?
        let writesBeforeVerification = service.defaultsWrites
        controller.verifyPrivateAIConnection(StubService.model(id: "mini"), onCompletion: { error in
            completionCount += 1
            reportedError = error
        })
        controller.verifyPrivateAIConnection(StubService.model(id: "mini"), onCompletion: { _ in
            completionCount += 100
        })
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(completionCount, 1)
        XCTAssertNil(reportedError)
        XCTAssertFalse(host.smartSelected)
        XCTAssertEqual(host.smartSelectionCount, 1)

        host.verified = false
        controller.verifyPrivateAIConnection(StubService.model(id: "mini"), onCompletion: { error in
            completionCount += 1
            reportedError = error
        })
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(completionCount, 2)
        XCTAssertEqual(reportedError?.contains("test failure"), true)

        controller.verifyPrivateAIConnection(StubService.model(id: "invalid"), onCompletion: { _ in
            completionCount += 100
        })
        XCTAssertEqual(completionCount, 2)
        XCTAssertEqual(service.defaultsWrites, writesBeforeVerification)

        host.verified = true
        controller.usePreviewModel(isInstalled: true) {}
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(host.smartSelected)
        XCTAssertEqual(host.smartSelectionCount, 2)
    }

    func testMissingModelFilesRecoverViaDownloadRequiredWithoutSilentDownload() async {
        let (host, service, controller) = self.makeFixture()
        service.installed = true

        host.verified = false
        host.verificationMessage = "Missing local model: model.safetensors."
        let resetsBeforeMissing = host.resetCount
        let downloadsBeforeMissing = service.downloads
        let removalsBeforeMissing = service.removals
        var reportedError: String?

        controller.verifyPrivateAIConnection(StubService.model(id: "mini"), onCompletion: { reportedError = $0 })
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(controller.privateAILoadState.needsDownload("mini"))
        XCTAssertFalse(controller.privateAILoadState.needsDownload("pico"))
        XCTAssertNil(controller.privateAILoadState.failureMessage(for: "mini"))
        XCTAssertEqual(reportedError, "Model files are missing. Download again to repair.")
        XCTAssertEqual(host.resetCount, resetsBeforeMissing + 1)
        XCTAssertEqual(service.downloads, downloadsBeforeMissing)
        XCTAssertEqual(service.removals, removalsBeforeMissing)

        host.verificationMessage = PrivateAIModelLoadState.missingModelMessage
        controller.verifyPrivateAIConnection(StubService.model(id: "mini"), onCompletion: { reportedError = $0 })
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(controller.privateAILoadState.needsDownload("mini"))
        XCTAssertEqual(reportedError, "Model files are missing. Download again to repair.")
        XCTAssertEqual(host.resetCount, resetsBeforeMissing + 2)
        XCTAssertEqual(service.downloads, downloadsBeforeMissing)
        XCTAssertEqual(service.removals, removalsBeforeMissing)

        controller.refreshPrivateAILoadState()
        XCTAssertTrue(controller.privateAILoadState.needsDownload("mini"))

        host.verified = true
        controller.usePreviewModel(isInstalled: false) {}
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(controller.privateAILoadState.isLoaded("mini"))
        XCTAssertEqual(service.downloads, downloadsBeforeMissing + 1)

        let diagnostics = [
            "Network connection lost",
            "Not enough disk space",
            "Model checksum mismatch",
            "Failed to load local model: model.safetensors.",
        ]
        for message in diagnostics {
            XCTAssertEqual(
                PrivateAIModelLoadState.failure(modelID: "mini", message: message).failureMessage(for: "mini"),
                message
            )
        }
    }

    func testInactiveModelVerificationUpdateRollbackCommitStaleConfigAndDeletion() async {
        let (host, service, controller) = self.makeFixture()
        service.installed = true
        host.smartSelected = true

        let inactive = StubService.model(id: "pico")
        let selectedBeforeMaintenance = controller.privateAISelectedModelID
        let writesBeforeMaintenance = service.defaultsWrites
        let resetsBeforeMaintenance = host.resetCount
        let verificationBeforeMaintenance = host.verificationCount
        let smartBeforeMaintenance = host.smartSelected
        let selectedModelsBeforeMaintenance = host.selectedModelByProvider

        var completed = false
        controller.verifyPrivateAIConnection(inactive, onCompletion: { error in completed = error == nil })
        await self.eventually { !controller.isBusy }
        XCTAssertTrue(completed)
        XCTAssertEqual(service.verifiedIDs.last, "pico")
        XCTAssertTrue(controller.privateAILoadState.isLoaded("pico"))

        let rollbacks = service.rollbacks
        service.failVerification = true
        controller.privateAIModelUpdateStatusByID["pico"] = PrivateAIModelUpdateStatus(state: .updateAvailable)
        controller.updatePrivateAIModel(inactive)
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(service.rollbacks, rollbacks + 1)
        XCTAssertNotNil(controller.privateAILoadState.failureMessage(for: "pico"))

        service.failVerification = false
        let commits = service.commits
        controller.privateAIModelUpdateStatusByID["pico"] = PrivateAIModelUpdateStatus(state: .updateAvailable)
        controller.updatePrivateAIModel(inactive)
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(service.commits, commits + 1)

        service.suspendLoad = true
        let configuredBeforeStale = service.configuredModelID
        var staleError: String?
        controller.verifyPrivateAIConnection(inactive, onCompletion: { staleError = $0 })
        await self.eventually { service.loadContinuation != nil }
        service.configuredModelID = "changed-elsewhere"
        service.loadContinuation?.resume(returning: PrivateAIStatus(state: .ready, message: nil))
        service.loadContinuation = nil
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(staleError, "Model settings changed. Please try again.")
        service.configuredModelID = configuredBeforeStale
        service.suspendLoad = false

        service.failRemoval = true
        controller.deletePrivateAIModel(inactive)
        await self.eventually { !controller.isBusy }
        XCTAssertNotNil(controller.privateAILoadState.failureMessage(for: "pico"))

        service.failRemoval = false
        let removed = service.removals
        controller.deletePrivateAIModel(inactive)
        controller.deletePrivateAIModel(inactive)
        controller.previewModel("mini")
        controller.activatePreviewModel()
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(service.removals, removed + 1)
        XCTAssertEqual(service.removedIDs.last, "pico")
        XCTAssertEqual(controller.privateAISelectedModelID, selectedBeforeMaintenance)
        XCTAssertEqual(service.defaultsWrites, writesBeforeMaintenance)
        XCTAssertEqual(host.selectedModelByProvider, selectedModelsBeforeMaintenance)
        XCTAssertEqual(host.resetCount, resetsBeforeMaintenance)
        XCTAssertEqual(host.verificationCount, verificationBeforeMaintenance)
        XCTAssertEqual(host.smartSelected, smartBeforeMaintenance)
    }

    func testDeletionDuringConcurrentSelectionSwitchInAnotherWindowPreservesVerification() async {
        let (host, service, controller) = self.makeFixture()
        service.installed = true

        let selectedModelID = controller.privateAISelectedModelID
        let resetsBeforeSwitch = host.resetCount
        service.suspendRemoval = true
        controller.deletePrivateAIModel(StubService.model(id: selectedModelID))
        await self.eventually { service.removalContinuation != nil }

        host.persistedSelectedModelByProvider["fi"] = "pico"
        service.removalContinuation?.resume()
        service.removalContinuation = nil
        await self.eventually { !controller.isBusy }
        XCTAssertEqual(host.resetCount, resetsBeforeSwitch)
    }
}
