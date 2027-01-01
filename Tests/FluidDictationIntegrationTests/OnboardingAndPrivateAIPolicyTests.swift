@testable import FluidVoice_Debug
import Foundation
import XCTest

final class OnboardingAndPrivateAIPolicyTests: XCTestCase {
    private enum SimulatedError: Error { case simulated }

    @MainActor
    private final class OnboardingHarness {
        typealias Controller = OnboardingAISetupController
        var modelID = "fluid-1.1-ripple"
        var modelName = "Ripple"
        var installed = false
        var failRecommendation = false
        var failDownload = false
        var failLoad = false
        var pauseDownload = false
        var pauseLoad = false
        var readCount = 0
        var downloads = 0
        var loads = 0
        var commits = 0
        var downloadContinuation: CheckedContinuation<Void, Never>?
        var loadContinuation: CheckedContinuation<Void, Never>?
        var progressCallback: (@Sendable (Controller.Progress) async -> Void)?
        var lastID: String?
        var pendingDownload = false

        func controller() -> Controller {
            Controller(dependencies: .init(
                recommend: {
                    self.readCount += 1
                    if self.failRecommendation { throw SimulatedError.simulated }
                    return .init(id: self.modelID, name: self.modelName, byteCount: 100, installed: self.installed)
                },
                prepare: { model, progress in
                    self.downloads += 1
                    self.lastID = model.id
                    self.progressCallback = progress
                    await progress(.init(fraction: 0.5, status: "Downloading", bytes: "50 of 100"))
                    if self.pauseDownload {
                        await withCheckedContinuation { self.downloadContinuation = $0 }
                    }
                    if self.failDownload { throw SimulatedError.simulated }
                },
                load: { model in
                    self.loads += 1
                    self.lastID = model.id
                    if self.pauseLoad {
                        await withCheckedContinuation { self.loadContinuation = $0 }
                    }
                    if self.failLoad { throw SimulatedError.simulated }
                },
                readPendingDownload: { self.pendingDownload },
                writePendingDownload: { self.pendingDownload = $0 }
            ))
        }
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<10_000 {
            if predicate() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for controller")
    }

    @MainActor
    func testOnboardingAISetupControllerLifecycle() async {
        for (id, name) in [("fluid-1.1-ripple", "Ripple"), ("fluid-1.1-splash", "Splash")] {
            let harness = OnboardingHarness()
            harness.modelID = id
            harness.modelName = name
            let setup = harness.controller()
            setup.refresh()
            await self.waitUntil { setup.phase == .offered }
            XCTAssertEqual(setup.model?.id, id)
            XCTAssertEqual(setup.model?.name, name)
            XCTAssertEqual(harness.downloads, 0)
            XCTAssertEqual(harness.loads, 0)
            XCTAssertEqual(harness.commits, 0)
            setup.enable { model in
                XCTAssertEqual(model.id, id)
                harness.commits += 1
            }
            await self.waitUntil { setup.phase == .ready }
            XCTAssertEqual(harness.lastID, id)
            XCTAssertEqual(harness.downloads, 1)
            XCTAssertEqual(harness.loads, 1)
            XCTAssertEqual(harness.commits, 1)
        }

        let restarted = OnboardingHarness()
        restarted.pendingDownload = true
        restarted.failDownload = true
        let firstProcess = restarted.controller()
        firstProcess.resumePendingDownload()
        await self.waitUntil { firstProcess.errorMessage != nil }
        XCTAssertTrue(restarted.pendingDownload)
        XCTAssertEqual(restarted.loads, 0)
        XCTAssertEqual(restarted.commits, 0)
        restarted.failDownload = false
        let nextProcess = restarted.controller()
        nextProcess.resumePendingDownload()
        await self.waitUntil { !restarted.pendingDownload }
        XCTAssertEqual(restarted.downloads, 2)
        XCTAssertEqual(restarted.loads, 0)
        XCTAssertEqual(restarted.commits, 0)
        firstProcess.cancel()

        let cancelled = OnboardingHarness()
        cancelled.pendingDownload = true
        cancelled.controller().cancel()
        cancelled.controller().resumePendingDownload()
        XCTAssertFalse(cancelled.pendingDownload)
        XCTAssertEqual(cancelled.downloads, 0)

        let saved = OnboardingHarness()
        saved.installed = true
        saved.pendingDownload = true
        let savedController = saved.controller()
        savedController.resumePendingDownload()
        await self.waitUntil { !saved.pendingDownload }
        XCTAssertEqual(saved.downloads, 0)
        XCTAssertEqual(saved.loads, 0)
        XCTAssertEqual(saved.commits, 0)

        let fresh = OnboardingHarness()
        let controller = fresh.controller()
        controller.refresh()
        controller.refresh()
        await self.waitUntil { controller.phase == .offered }
        XCTAssertEqual(fresh.readCount, 1)
        controller.enable { _ in fresh.commits += 1 }
        controller.enable { _ in XCTFail("Duplicate action") }
        await self.waitUntil { controller.phase == .ready }
        XCTAssertEqual(fresh.downloads, 1)
        XCTAssertEqual(fresh.loads, 1)
        XCTAssertEqual(fresh.commits, 1)
        await fresh.progressCallback?(.init(fraction: 0.1, status: "stale", bytes: nil))
        XCTAssertEqual(controller.phase, .ready)
        XCTAssertNil(controller.progress)
        controller.cancel()
        controller.refresh()
        XCTAssertEqual(controller.phase, .ready)
        XCTAssertEqual(fresh.readCount, 1)
        XCTAssertEqual(fresh.loads, 1)
        XCTAssertEqual(fresh.commits, 1)
    }

    @MainActor
    func testOnboardingAISetupControllerPrefetchCancellationAndRetries() async {
        let prefetched = OnboardingHarness()
        prefetched.pauseDownload = true
        let prefetchedController = prefetched.controller()
        prefetchedController.prefetch()
        prefetchedController.prefetch()
        await self.waitUntil { prefetched.downloadContinuation != nil }
        XCTAssertEqual(prefetchedController.phase, .downloading)
        XCTAssertTrue(prefetchedController.canEnable)
        prefetchedController.enable { _ in prefetched.commits += 1 }
        XCTAssertFalse(prefetchedController.canEnable)
        prefetchedController.enable { _ in XCTFail("Duplicate activation") }
        prefetched.downloadContinuation?.resume()
        await self.waitUntil { prefetchedController.phase == .ready }
        XCTAssertEqual(prefetched.downloads, 1)
        XCTAssertEqual(prefetched.loads, 1)
        XCTAssertEqual(prefetched.commits, 1)

        let prefetchedCached = OnboardingHarness()
        prefetchedCached.installed = true
        let prefetchedCachedController = prefetchedCached.controller()
        prefetchedCachedController.prefetch()
        await self.waitUntil { prefetchedCachedController.phase == .offered }
        XCTAssertEqual(prefetchedCached.readCount, 1)
        XCTAssertEqual(prefetchedCached.downloads, 0)
        XCTAssertEqual(prefetchedCached.loads, 0)

        let cancelledPrefetch = OnboardingHarness()
        cancelledPrefetch.pauseDownload = true
        let cancelledPrefetchController = cancelledPrefetch.controller()
        cancelledPrefetchController.prefetch()
        await self.waitUntil { cancelledPrefetch.downloadContinuation != nil }
        cancelledPrefetchController.enable { _ in XCTFail("Cancelled activation") }
        cancelledPrefetchController.cancel()
        XCTAssertEqual(cancelledPrefetchController.phase, .cancelling)
        XCTAssertNil(cancelledPrefetchController.progress)
        cancelledPrefetch.downloadContinuation?.resume()
        await self.waitUntil { cancelledPrefetchController.phase == .offered }
        cancelledPrefetch.pauseDownload = false
        cancelledPrefetchController.enable { _ in cancelledPrefetch.commits += 1 }
        await self.waitUntil { cancelledPrefetchController.phase == .ready }
        XCTAssertEqual(cancelledPrefetch.downloads, 2)
        XCTAssertEqual(cancelledPrefetch.loads, 1)
        XCTAssertEqual(cancelledPrefetch.commits, 1)

        let deferred = OnboardingHarness()
        deferred.pauseDownload = true
        var deferredController: OnboardingAISetupController? = deferred.controller()
        weak let retainedDownload = deferredController
        deferredController?.prefetch()
        await self.waitUntil { deferred.downloadContinuation != nil }
        deferredController = nil
        XCTAssertNotNil(retainedDownload, "Download survives onboarding dismissal")
        deferred.downloadContinuation?.resume()
        deferred.progressCallback = nil
        await self.waitUntil { retainedDownload == nil }
        XCTAssertEqual(deferred.downloads, 1)
        XCTAssertEqual(deferred.loads, 0)
        XCTAssertEqual(deferred.commits, 0)

        let cached = OnboardingHarness()
        cached.installed = true
        let cachedController = cached.controller()
        cachedController.refresh()
        await self.waitUntil { cachedController.phase == .offered }
        cachedController.enable { _ in cached.commits += 1 }
        await self.waitUntil { cachedController.phase == .ready }
        XCTAssertEqual(cached.downloads, 0)
        XCTAssertEqual(cached.loads, 1)
        XCTAssertEqual(cached.commits, 1)

        for cancelDuringLoad in [false, true] {
            let harness = OnboardingHarness()
            harness.pauseDownload = !cancelDuringLoad
            harness.pauseLoad = cancelDuringLoad
            let operation = harness.controller()
            operation.refresh()
            await self.waitUntil { operation.phase == .offered }
            operation.enable { _ in harness.commits += 1 }
            await self.waitUntil { cancelDuringLoad ? harness.loadContinuation != nil : harness.downloadContinuation != nil }
            operation.cancel()
            operation.cancel()
            XCTAssertEqual(operation.phase, .cancelling)
            XCTAssertNil(operation.progress)
            operation.enable { _ in XCTFail("Cannot overlap cancelled work") }
            await harness.progressCallback?(.init(fraction: 0.9, status: "late", bytes: nil))
            XCTAssertNil(operation.progress)
            harness.downloadContinuation?.resume()
            harness.loadContinuation?.resume()
            await self.waitUntil { operation.phase == .offered }
            XCTAssertEqual(harness.commits, 0)
            XCTAssertNil(operation.errorMessage)
            XCTAssertEqual(harness.loads, cancelDuringLoad ? 1 : 0)
            let oldProgress = harness.progressCallback
            harness.pauseDownload = false
            harness.pauseLoad = false
            operation.enable { _ in harness.commits += 1 }
            await self.waitUntil { operation.phase == .ready }
            await oldProgress?(.init(fraction: 0.2, status: "old operation", bytes: nil))
            XCTAssertNil(operation.progress)
            XCTAssertEqual(harness.commits, 1)
        }

        for downloadFailure in [true, false] {
            let harness = OnboardingHarness()
            harness.failDownload = downloadFailure
            harness.failLoad = !downloadFailure
            let operation = harness.controller()
            operation.refresh()
            await self.waitUntil { operation.phase == .offered }
            operation.enable { _ in harness.commits += 1 }
            await self.waitUntil { operation.errorMessage != nil }
            XCTAssertEqual(operation.phase, .offered)
            XCTAssertEqual(harness.commits, 0)
            XCTAssertNil(operation.progress)
            harness.failDownload = false
            harness.failLoad = false
            operation.enable { _ in harness.commits += 1 }
            await self.waitUntil { operation.phase == .ready }
            XCTAssertEqual(harness.commits, 1)
        }

        let unavailable = OnboardingHarness()
        unavailable.failRecommendation = true
        let missing = unavailable.controller()
        missing.refresh()
        await self.waitUntil { missing.phase == .unavailable }
        XCTAssertEqual(unavailable.downloads, 0)
        XCTAssertEqual(unavailable.commits, 0)
        unavailable.failRecommendation = false
        missing.refresh()
        await self.waitUntil { missing.phase == .offered }
        missing.enable { _ in throw SimulatedError.simulated }
        await self.waitUntil { missing.errorMessage != nil }
        XCTAssertEqual(missing.phase, .offered)
        XCTAssertEqual(unavailable.commits, 0)
    }

    @MainActor
    func testTurningCleanupOffWhileItDownloadsNeverEnablesIt() async {
        let harness = OnboardingHarness()
        harness.pauseDownload = true
        let controller = harness.controller()
        controller.enableRecommended { _ in harness.commits += 1 }
        await self.waitUntil { harness.downloadContinuation != nil }
        controller.cancel()
        harness.downloadContinuation?.resume()
        await self.waitUntil { controller.phase == .offered }
        XCTAssertEqual(harness.commits, 0)
        XCTAssertFalse(harness.pendingDownload, "It isn't downloaded again later")

        harness.pauseDownload = false
        controller.enableRecommended { _ in harness.commits += 1 }
        await self.waitUntil { controller.phase == .ready }
        XCTAssertEqual(harness.commits, 1, "It can be turned back on")
    }

    @MainActor
    func testPickingAnotherCleanupModelSetsUpOnlyThatOne() async {
        let harness = OnboardingHarness()
        let controller = harness.controller()
        controller.enableRecommended { _ in harness.commits += 1 }
        await self.waitUntil { controller.phase == .ready }

        harness.modelID = "fluid-1.1-splash"
        harness.pauseDownload = true
        controller.forgetModel()
        controller.enableRecommended { model in
            XCTAssertEqual(model.id, "fluid-1.1-splash")
            harness.commits += 1
        }
        await self.waitUntil { harness.downloadContinuation != nil }
        XCTAssertEqual(harness.commits, 1)
        controller.forgetModel()
        XCTAssertEqual(controller.phase, .downloading, "A running download is kept until it's cancelled")
        harness.downloadContinuation?.resume()
        await self.waitUntil { controller.phase == .ready }
        XCTAssertEqual(harness.commits, 2)
        XCTAssertEqual(harness.lastID, "fluid-1.1-splash")
    }

    @MainActor
    func testForgettingAModelIgnoresItsUnfinishedCheck() async {
        let harness = OnboardingHarness()
        let controller = harness.controller()
        controller.refresh()
        controller.forgetModel()
        harness.modelID = "fluid-1.1-splash"
        controller.enableRecommended { _ in harness.commits += 1 }
        await self.waitUntil { controller.phase == .ready }
        XCTAssertEqual(controller.model?.id, "fluid-1.1-splash")
        XCTAssertEqual(harness.commits, 1)
        XCTAssertEqual(harness.downloads, 1)
    }

    @MainActor
    func testStoredCleanupStepResumesOnTheLastStep() {
        let settings = SettingsStore.shared
        let saved = settings.onboardingCurrentStep
        defer { settings.onboardingCurrentStep = saved }
        settings.onboardingCurrentStep = 5
        XCTAssertEqual(OnboardingStep(rawValue: settings.onboardingCurrentStep), OnboardingStep.allCases.last)
    }

    @MainActor
    func testExistingCleanupKeepsAnotherProviderButNotOnboardingModels() {
        let settings = SettingsStore.shared
        let saved = (settings.selectedProviderID, settings.selectedModelByProvider, settings.verifiedProviderFingerprints, settings.dictationPromptSelection)
        defer {
            settings.selectedProviderID = saved.0
            settings.selectedModelByProvider = saved.1
            settings.verifiedProviderFingerprints = saved.2
            settings.setDictationPromptSelection(saved.3)
        }
        settings.selectedProviderID = "ollama"
        settings.selectedModelByProvider["ollama"] = "test-model"
        settings.verifiedProviderFingerprints["ollama"] = DictationAIPostProcessingGate.providerFingerprint(
            baseURL: ModelRepository.shared.defaultBaseURL(for: "ollama"),
            apiKey: settings.providerAPIKeys["ollama"] ?? ""
        )
        settings.setDictationPromptSelection(.default)
        XCTAssertEqual(OnboardingExistingCleanup.current(in: settings)?.promptSelection, .default)

        settings.setDictationPromptSelection(.off)
        XCTAssertNil(OnboardingExistingCleanup.current(in: settings))
        XCTAssertFalse(DictationAIPostProcessingGate.isConfigured(for: .primary), "None stops text from reaching the provider")

        settings.setDictationPromptSelection(.default)
        settings.verifiedProviderFingerprints["ollama"] = nil
        XCTAssertNil(OnboardingExistingCleanup.current(in: settings), "An unverified provider isn't cleaning anything up")
    }

    func testAdvancedActionCoversBothPicks() {
        typealias Action = OnboardingModelChoiceAction
        typealias Status = OnboardingModelChoiceStatus
        let preparing = Status.settingUp(.preparing(status: "", fraction: 0.5))
        let failed = Status.settingUp(.failed(""))
        let available = Status.available(label: "")
        let cases: [(voice: Status, cleanup: Status?, expected: Action)] = [
            (.needsDownload(bytes: 100), .needsDownload(bytes: 50), .download(count: 2, bytes: 150)),
            (.needsDownload(bytes: 100), .needsDownload(bytes: nil), .download(count: 2, bytes: nil)),
            (.needsDownload(bytes: 100), .notNeeded, .download(count: 1, bytes: 100)),
            (.needsDownload(bytes: 100), nil, .download(count: 1, bytes: 100)),
            (available, .needsDownload(bytes: 50), .download(count: 1, bytes: 50)),
            (preparing, .needsDownload(bytes: 50), .download(count: 1, bytes: 50)),
            (preparing, preparing, .proceed),
            (available, available, .proceed),
            (.settingUp(.ready), .notNeeded, .proceed),
            (preparing, failed, .proceed),
            (failed, .settingUp(.ready), .wait),
            (.cancelling, preparing, .wait),
            (.settingUp(.ready), .cancelling, .wait),
            (.checking, .needsDownload(bytes: 50), .wait),
            (.needsDownload(bytes: 100), .checking, .wait),
        ]
        for (voice, cleanup, expected) in cases {
            XCTAssertEqual(Action(voice: voice, cleanup: cleanup), expected, "\(voice), \(String(describing: cleanup))")
        }
    }

    @MainActor
    func testModelSetupEnablesCleanupOnlyAfterTheVoiceModelIsReady() async {
        var pending = false
        let setup = OnboardingModelSetup(setPending: { pending = $0 })
        var continuation: CheckedContinuation<Void, Never>?
        var preparations = 0
        var cleanups = 0
        let start = {
            setup.start(
                prepareVoiceModel: {
                    preparations += 1
                    await withCheckedContinuation { continuation = $0 }
                },
                enableCleanup: { cleanups += 1 }
            )
        }
        start()
        start()
        await self.waitUntil { continuation != nil }
        XCTAssertEqual(setup.voiceModel, .preparing)
        XCTAssertEqual(preparations, 1, "A second start joins the running setup")
        XCTAssertEqual(cleanups, 0)
        XCTAssertTrue(pending, "Quitting now continues setup at the next launch")
        continuation?.resume()
        await self.waitUntil { setup.voiceModel == .ready }
        XCTAssertEqual(cleanups, 1)
        XCTAssertFalse(pending)
    }

    @MainActor
    func testModelSetupCanBeRetriedAfterFailureAndCancellation() async {
        var pending = false
        let setup = OnboardingModelSetup(setPending: { pending = $0 })
        var cleanups = 0
        setup.start(prepareVoiceModel: { throw SimulatedError.simulated }, enableCleanup: { cleanups += 1 })
        await self.waitUntil { if case .failed = setup.voiceModel { true } else { false } }
        XCTAssertTrue(pending, "A failed download is tried again at the next launch")
        await Task.yield()

        setup.start(prepareVoiceModel: { try await Task.sleep(for: .seconds(60)) }, enableCleanup: { cleanups += 1 })
        XCTAssertEqual(setup.voiceModel, .preparing)
        setup.cancel()
        await self.waitUntil { setup.voiceModel == .notStarted }
        XCTAssertFalse(pending, "A cancelled download isn't started again later")
        XCTAssertEqual(cleanups, 0)
        await Task.yield()

        setup.start(prepareVoiceModel: {}, enableCleanup: { cleanups += 1 })
        await self.waitUntil { setup.voiceModel == .ready }
        XCTAssertEqual(cleanups, 1)
    }

    @MainActor
    func testEnableRecommendedCleanupFromAnyStartingState() async {
        for installed in [false, true] {
            for refreshFirst in [false, true] {
                for joinsRefresh in [false, true] {
                    let harness = OnboardingHarness()
                    harness.installed = installed
                    let controller = harness.controller()
                    if refreshFirst {
                        controller.refresh()
                        if !joinsRefresh { await self.waitUntil { controller.phase == .offered } }
                    }
                    controller.enableRecommended { _ in harness.commits += 1 }
                    await self.waitUntil { controller.phase == .ready }
                    XCTAssertEqual(harness.commits, 1)
                    XCTAssertEqual(harness.loads, 1)
                    XCTAssertEqual(harness.downloads, installed ? 0 : 1)
                }
            }
        }

        let failed = OnboardingHarness()
        failed.failDownload = true
        let controller = failed.controller()
        controller.enableRecommended { _ in failed.commits += 1 }
        await self.waitUntil { controller.errorMessage != nil }
        XCTAssertEqual(failed.commits, 0)
        XCTAssertFalse(controller.activationRequested)

        failed.failDownload = false
        controller.resumePendingDownload()
        await self.waitUntil { controller.phase == .ready }
        XCTAssertEqual(failed.commits, 1, "A retried download still turns cleanup on")
    }

    func testOnboardingDictationOutputPolicyMatrix() {
        for active in [false, true] {
            for dictation in [false, true] {
                for target: Int32? in [nil, 100, 200] {
                    let actual = OnboardingDictationOutputPolicy.usesSandbox(
                        onboardingPracticeActive: active,
                        isDictation: dictation,
                        targetProcessID: target,
                        fluidVoiceProcessID: 100
                    )
                    XCTAssertEqual(actual, active && dictation && target != 200)
                }
            }
        }
    }

    @MainActor
    func testPrivateAIHardwareRecommendationsAndConcurrency() async {
        typealias Policy = PrivateAIHardwareRecommendation
        let gib: UInt64 = 1024 * 1024 * 1024
        let cases: [(String, Int?, UInt64, Policy.Model)] = [
            ("Apple M1", 8, 8, .pico), ("Apple M1", 8, 16, .pico),
            ("Apple M1 Pro", 16, 32, .splash), ("Apple M1 Max", 24, 32, .splash),
            ("Apple M2", 10, 24, .pico), ("Apple M2 Pro", 19, 32, .splash),
            ("Apple M2 Max", 30, 32, .splash), ("Apple M3", 10, 24, .pico),
            ("Apple M3 Pro", 18, 36, .splash), ("Apple M3 Max", 30, 36, .splash),
            ("Apple M3 Max", 40, 48, .splash), ("Apple M3 Max", nil, 128, .splash),
            ("Apple M3 Max", 99, 128, .splash), ("Apple M4", 10, 32, .pico),
            ("Apple M4 Pro", 20, 64, .splash), ("Apple M4 Max", 32, 36, .splash),
            ("Apple M4 Max", 40, 128, .splash), ("Apple M5", 10, 32, .pico),
            ("Apple M5 Pro", 20, 64, .splash), ("Apple M5 Max", 32, 36, .splash),
            ("Apple M5 Max", 40, 128, .splash), ("Apple M1 Ultra", 48, 64, .splash),
            ("Apple M2 Ultra", 60, 64, .splash), ("Apple M3 Ultra", 60, 96, .splash),
            ("Apple M5 Max", 40, 8, .pico), ("Apple M5 Max", 40, 16, .splash), ("Apple M5 Max", 40, 24, .splash),
            ("Apple M3 Pro", 18, 18, .splash),
            ("Apple M1 Pro", 16, 16, .splash), ("Apple M2 Pro", 19, 16, .splash),
            ("Apple M4 Pro", 20, 18, .splash), ("Apple M4", 10, 16, .pico),
            ("Intel Core i9", nil, 64, .pico), ("Apple M99 Max", 40, 128, .pico),
            ("", nil, 0, .pico), ("  APPLE   M1 MAX  ", nil, 32, .splash),
        ]
        for (chip, cores, ram, expected) in cases {
            let hardware = Policy.Hardware(chip: chip, memoryBytes: ram * gib, gpuCoreCount: cores)
            XCTAssertEqual(Policy.recommend(for: hardware).model, expected, "Unexpected recommendation: \(chip), \(ram) GB")
        }
        let belowBoundary = Policy.Hardware(chip: "Apple M1 Max", memoryBytes: 16 * gib - 1, gpuCoreCount: nil)
        XCTAssertEqual(Policy.recommend(for: belowBoundary).reason, .insufficientMemory)
        let unknown = Policy.Hardware(chip: "unknown", memoryBytes: 128 * gib, gpuCoreCount: nil)
        XCTAssertEqual(Policy.recommend(for: unknown).reason, .unknownHardware)
        XCTAssertNil(Policy.recommend(for: unknown).bandwidthGBps)

        let hardware = await Policy.currentHardware()
        let expected = Policy.recommend(for: hardware)
        await withTaskGroup(of: Policy.Recommendation.self) { group in
            for _ in 0..<32 {
                group.addTask { await Policy.current() }
            }
            for await result in group {
                XCTAssertEqual(result, expected)
            }
        }
    }

    @MainActor
    func testPrivateAISettingsSessionCarouselAndUpdateTransactions() async throws {
        XCTAssertNil(PrivateAIModelCarouselNavigation.next(in: [], current: "missing", forward: true))
        XCTAssertEqual(PrivateAIModelCarouselNavigation.next(in: ["mini"], current: "mini", forward: false), "mini")
        XCTAssertEqual(PrivateAIModelCarouselNavigation.next(in: ["pico", "mini"], current: "mini", forward: true), "pico")
        XCTAssertEqual(PrivateAIModelCarouselNavigation.next(in: ["pico", "mini"], current: "pico", forward: false), "mini")
        XCTAssertEqual(PrivateAIModelCarouselNavigation.next(in: ["pico", "mini"], current: "deleted", forward: true), "pico")
        XCTAssertEqual(PrivateAIModelCarouselNavigation.position(of: "pico", in: ["pico", "mini", "full"], current: "mini"), -1)
        XCTAssertEqual(PrivateAIModelCarouselNavigation.position(of: "full", in: ["pico", "mini", "full"], current: "mini"), 1)

        var session = PrivateAISettingsSession(selectedModelID: "mini")
        let initialRevision = session.revision
        for id in ["pico", "mini", "pico"] {
            session.preview(id)
        }
        XCTAssertEqual(session.previewModelID, "pico")
        XCTAssertEqual(session.selectedModelID, "mini")
        XCTAssertEqual(session.revision, initialRevision)
        XCTAssertTrue(session.acceptsRead(initialRevision))
        XCTAssertTrue(session.select(session.previewModelID))
        XCTAssertEqual(session.selectedModelID, "pico")
        XCTAssertFalse(session.acceptsRead(initialRevision))

        let beforeOperation = session.revision
        let first = try XCTUnwrap(session.begin())
        XCTAssertNil(session.begin())
        XCTAssertFalse(session.select("mini"))
        session.preview("mini")
        XCTAssertEqual(session.previewModelID, "mini")
        XCTAssertEqual(session.selectedModelID, "pico")
        XCTAssertFalse(session.acceptsRead(beforeOperation))
        session.finish(UUID())
        XCTAssertTrue(session.isBusy)
        session.finish(first)
        XCTAssertFalse(session.isBusy)
        XCTAssertFalse(session.acceptsRead(beforeOperation))
        let second = try XCTUnwrap(session.begin())
        session.finish(first)
        XCTAssertTrue(session.isBusy)
        session.finish(second)

        var events: [String] = []
        let success = try await PrivateAISettingsUpdateTransaction.run(
            update: { events.append("download"); return 7 },
            verify: { events.append("verify"); return true },
            commit: { XCTAssertEqual($0, 7); events.append("commit") },
            rollback: { _ in events.append("rollback") }
        )
        XCTAssertTrue(success)
        XCTAssertEqual(events, ["download", "verify", "commit"])

        events = []
        let failedVerification = try await PrivateAISettingsUpdateTransaction.run(
            update: { events.append("download"); return 8 },
            verify: { events.append("verify"); return false },
            commit: { _ in events.append("commit") },
            rollback: { XCTAssertEqual($0, 8); events.append("rollback") }
        )
        XCTAssertFalse(failedVerification)
        XCTAssertEqual(events, ["download", "verify", "rollback"])

        events = []
        let failedOperation = try XCTUnwrap(session.begin())
        do {
            defer { session.finish(failedOperation) }
            _ = try await PrivateAISettingsUpdateTransaction.run(
                update: { () async throws -> Int in events.append("download"); throw SimulatedError.simulated },
                verify: { events.append("verify"); return true },
                commit: { _ in events.append("commit") },
                rollback: { _ in events.append("rollback") }
            )
            XCTFail("Download error must propagate")
        } catch SimulatedError.simulated {}
        XCTAssertEqual(events, ["download"])
        XCTAssertFalse(session.isBusy)
        XCTAssertTrue(session.select("mini"))

        events = []
        let cancelled = Task { @MainActor in
            try await PrivateAISettingsUpdateTransaction.run(
                update: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    events.append("download")
                    return 9
                },
                verify: { events.append("verify"); return true },
                commit: { _ in events.append("commit") },
                rollback: { _ in events.append("rollback") }
            )
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {}
        XCTAssertEqual(events, ["download", "rollback"])

        events = []
        let cancelDuringVerification = Task { @MainActor in
            try await PrivateAISettingsUpdateTransaction.run(
                update: { 10 },
                verify: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                },
                commit: { _ in events.append("commit") },
                rollback: { _ in events.append("rollback") }
            )
        }
        do {
            _ = try await cancelDuringVerification.value
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {}
        XCTAssertEqual(events, ["rollback"])

        let rollbackOperation = try XCTUnwrap(session.begin())
        _ = try await PrivateAISettingsUpdateTransaction.run(
            update: { 11 },
            verify: { false },
            commit: { _ in XCTFail("Must not commit") },
            rollback: { _ in
                await Task.yield()
                XCTAssertTrue(session.isBusy)
                XCTAssertNil(session.begin())
                XCTAssertFalse(session.select("pico"))
            }
        )
        session.finish(rollbackOperation)
        XCTAssertFalse(session.isBusy)
    }
}
