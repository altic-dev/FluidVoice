import Combine
@testable import FluidVoice_Debug
import Foundation
import os
import SwiftUI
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

    // MARK: - Installed Model Cache & Picker Refresh (#1704)

    private struct StubAvailableFeature: PrivateAIProviderFeatureProviding {
        let isAvailable = true
        let providerID = "fi-test"
        let providerName = "FI Test"
        let promptSelectionID = "fi-test"
        let defaultModelID = "fluid-1.1-ripple"
        let selectedModelDefaultsKey = "fi-test-selected-model"
        let localModelPathDefaultsKey = "fi-test-local-path"
        let prefixCacheDefaultsKey = "fi-test-prefix-cache"
        let boostDefaultsKey = "fi-test-boost"
        let modelDirectoryName = "FITest"

        func modelIDs() -> [String] { ["fluid-1.1-ripple"] }
        func model(id: String) -> PrivateAIRegisteredModel? {
            id == "fluid-1.1-ripple" ? StubService.model(id: id) : nil
        }

        func canonicalModelID(for value: String) -> String? {
            value == "fluid-1.1-ripple" ? value : nil
        }

        func isKnownModelID(_ value: String) -> Bool {
            value == "fluid-1.1-ripple"
        }
    }

    private final class LatchingInstallProvider: PrivateAIIntegrationProviding, @unchecked Sendable {
        private struct State {
            var installed: Bool
            var latchNextCheck = false
            var entered: DispatchSemaphore?
            var release: DispatchSemaphore?
        }

        private let state: OSAllocatedUnfairLock<State>
        let configuredModelID = "fluid-1.1-ripple"
        let selectedModel = StubService.model(id: "fluid-1.1-ripple")
        let configuredLocalModelPath: String? = nil
        let modelDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("FluidVoiceCacheRaceTest", isDirectory: true)
        let isLocalRuntimeConfigured = true

        init(installed: Bool) {
            self.state = OSAllocatedUnfairLock(initialState: State(installed: installed))
        }

        var installed: Bool {
            get { self.state.withLock { $0.installed } }
            set { self.state.withLock { $0.installed = newValue } }
        }

        func armNextCheckLatch() -> (entered: DispatchSemaphore, release: DispatchSemaphore) {
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            self.state.withLock { state in
                state.latchNextCheck = true
                state.entered = entered
                state.release = release
            }
            return (entered, release)
        }

        func expectedLocalModelURL(for model: PrivateAIRegisteredModel) -> URL {
            self.modelDirectoryURL.appendingPathComponent(model.artifact.filename)
        }

        func localModelPath(for _: PrivateAIRegisteredModel) -> String? { nil }

        func isModelInstalled(_: PrivateAIRegisteredModel) -> Bool {
            let snapshot: (Bool, DispatchSemaphore?, DispatchSemaphore?) = self.state.withLock { state in
                if state.latchNextCheck {
                    state.latchNextCheck = false
                    let entered = state.entered
                    let release = state.release
                    state.entered = nil
                    state.release = nil
                    return (state.installed, entered, release)
                }
                return (state.installed, nil, nil)
            }
            if let entered = snapshot.1, let release = snapshot.2 {
                entered.signal()
                _ = release.wait(timeout: .now() + .seconds(5))
            }
            return snapshot.0
        }

        func prepareModel(_: PrivateAIRegisteredModel, progressHandler _: PrivateAIModelDownloadProgressHandler?) async throws -> URL {
            throw PrivateAIUnavailableError()
        }

        func shouldHandleDictation(model _: String) -> Bool { true }
        func status(for _: PrivateAIIntegrationService.RuntimeConfiguration) async -> PrivateAIStatus {
            PrivateAIStatus(state: .ready, message: nil)
        }

        func loadedModelState() async -> PrivateAIIntegrationService.LoadedModelState? { nil }
        func loadModel(_: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
            PrivateAIStatus(state: .ready, message: nil)
        }

        func unloadCachedRuntime(reason _: String) async {}

        nonisolated func enhanceDictation(
            _ inputText: String,
            runtime _: PrivateAIIntegrationService.RuntimeConfiguration,
            context _: PrivateAIIntegrationService.AppContext,
            maxOutputTokens _: Int
        ) async throws -> PrivateAIIntegrationService.EnhancementResult {
            PrivateAIIntegrationService.EnhancementResult(outputText: inputText, backendKind: nil, latencyMilliseconds: nil)
        }
    }

    private func withStubRegistryProvider(
        installed: Bool,
        body: (LatchingInstallProvider, PrivateAIRegisteredModel) async throws -> Void
    ) async rethrows {
        _ = PrivateAIProviderFeature.shared
        let savedFeature = PrivateAIProviderRegistry.feature
        let savedIntegration = PrivateAIProviderRegistry.integration
        let provider = LatchingInstallProvider(installed: installed)
        PrivateAIProviderRegistry.feature = StubAvailableFeature()
        PrivateAIProviderRegistry.integration = provider
        PrivateAIIntegrationService.invalidateInstalledModelCache()
        defer {
            PrivateAIProviderRegistry.feature = savedFeature
            PrivateAIProviderRegistry.integration = savedIntegration
            PrivateAIIntegrationService.invalidateInstalledModelCache()
        }
        try await body(provider, StubService.model(id: "fluid-1.1-ripple"))
    }

    func testStaleInFlightInstallCheckCannotPoisonCacheAfterInvalidation() async {
        await self.withStubRegistryProvider(installed: false) { provider, ripple in
            // 1. Install race: in-flight `false` check finishes after installation + invalidation.
            let installLatch = provider.armNextCheckLatch()
            let installCheckDone = expectation(description: "in-flight install check finished")
            let installResult = OSAllocatedUnfairLock<Bool?>(initialState: nil)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = PrivateAIIntegrationService.isModelInstalled(ripple, useCache: true)
                installResult.withLock { $0 = result }
                installCheckDone.fulfill()
            }

            XCTAssertEqual(installLatch.entered.wait(timeout: .now() + .seconds(5)), .success)
            provider.installed = true
            PrivateAIIntegrationService.invalidateInstalledModelCache()
            installLatch.release.signal()
            await self.fulfillment(of: [installCheckDone], timeout: 5)
            XCTAssertEqual(installResult.withLock { $0 }, false)
            XCTAssertTrue(
                PrivateAIIntegrationService.isModelInstalled(ripple, useCache: true),
                "Stale in-flight false check must not poison cache after invalidation"
            )

            // 2. Removal race: in-flight `true` check finishes after removal + invalidation.
            PrivateAIIntegrationService.invalidateInstalledModelCache()
            let removalLatch = provider.armNextCheckLatch()
            let removalCheckDone = expectation(description: "in-flight removal check finished")
            let removalResult = OSAllocatedUnfairLock<Bool?>(initialState: nil)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = PrivateAIIntegrationService.isModelInstalled(ripple, useCache: true)
                removalResult.withLock { $0 = result }
                removalCheckDone.fulfill()
            }

            XCTAssertEqual(removalLatch.entered.wait(timeout: .now() + .seconds(5)), .success)
            provider.installed = false
            PrivateAIIntegrationService.invalidateInstalledModelCache()
            removalLatch.release.signal()
            await self.fulfillment(of: [removalCheckDone], timeout: 5)
            XCTAssertEqual(removalResult.withLock { $0 }, true)
            XCTAssertFalse(
                PrivateAIIntegrationService.isModelInstalled(ripple, useCache: true),
                "Stale in-flight true check must not poison cache after removal invalidation"
            )
        }
    }

    func testReadModelFilesBypassesStaleInstalledModelCache() async {
        await self.withStubRegistryProvider(installed: false) { provider, ripple in
            // Warm cache with `false`, then install without invalidating cache.
            XCTAssertFalse(PrivateAIIntegrationService.isModelInstalled(ripple, useCache: true))
            provider.installed = true

            let files = await PrivateAISettingsController.readModelFiles([ripple])
            XCTAssertEqual(
                files[ripple.id]?.installed,
                true,
                "readModelFiles must bypass the short-lived cache so UI refreshes see real disk state"
            )
        }
    }

    func testControllerNotifiesObserversWhenInstalledModelsChangeNotificationFires() async {
        let (_, service, controller) = self.makeFixture()
        let beforeIdentity = CleanupModelPicker<EmptyView>.ReadIdentity(
            selectedID: controller.privateAISelectedModelID,
            busy: controller.isBusy,
            revision: controller.modelFilesRevision
        )
        var changeCount = 0
        let cancellable = controller.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { withExtendedLifetime(cancellable) {} }

        service.notificationCenter.post(name: PrivateAIIntegrationService.installedModelsDidChangeNotification, object: nil)
        await self.eventually { changeCount > 0 && controller.modelFilesRevision > beforeIdentity.revision }
        let afterIdentity = CleanupModelPicker<EmptyView>.ReadIdentity(
            selectedID: controller.privateAISelectedModelID,
            busy: controller.isBusy,
            revision: controller.modelFilesRevision
        )
        XCTAssertGreaterThan(changeCount, 0)
        XCTAssertEqual(beforeIdentity.selectedID, afterIdentity.selectedID)
        XCTAssertEqual(beforeIdentity.busy, afterIdentity.busy)
        XCTAssertNotEqual(beforeIdentity, afterIdentity)
    }

    func testFastSameModelActivationAdvancesReadIdentityEvenWhenSelectedIDAndBusyEndUnchanged() async {
        let (host, service, controller) = self.makeFixture()
        let model = StubService.model(id: "mini")
        XCTAssertEqual(controller.privateAISelectedModelID, model.id)
        XCTAssertFalse(controller.isBusy)
        XCTAssertFalse(controller.isActive(model, installed: false))

        let beforeIdentity = CleanupModelPicker<EmptyView>.ReadIdentity(
            selectedID: controller.privateAISelectedModelID,
            busy: controller.isBusy,
            revision: controller.modelFilesRevision
        )

        var readyCalls = 0
        controller.previewModel(model.id)
        controller.usePreviewModel(isInstalled: false) { readyCalls += 1 }
        await self.eventually { !controller.isBusy && readyCalls == 1 }
        XCTAssertEqual(service.downloads, 1)

        let afterIdentity = CleanupModelPicker<EmptyView>.ReadIdentity(
            selectedID: controller.privateAISelectedModelID,
            busy: controller.isBusy,
            revision: controller.modelFilesRevision
        )
        XCTAssertEqual(afterIdentity.selectedID, beforeIdentity.selectedID)
        XCTAssertEqual(afterIdentity.busy, beforeIdentity.busy)
        XCTAssertNotEqual(
            afterIdentity,
            beforeIdentity,
            "ReadIdentity must advance after a fast same-model activation even if SwiftUI coalesces busy false->true->false"
        )
        XCTAssertTrue(host.routesDictationThroughPrivateAI)
        XCTAssertTrue(controller.isActive(model, installed: true))
    }
}
