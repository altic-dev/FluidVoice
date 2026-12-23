import Combine
@testable import FluidVoice_Debug
import XCTest

@MainActor
final class PrivateAIProviderPromptFormatTests: XCTestCase {
    func testProviderTaskDefaultKeepsDictationAndHidesOtherModes() {
        let provider = TaskDefaultPrivateAIProvider()

        XCTAssertEqual(provider.modelIDs(for: .dictation), ["dictation-model"])
        XCTAssertEqual(provider.modelIDs(for: .edit), [])
        XCTAssertEqual(provider.modelIDs(for: .command), [])
    }

    func testTaskFilteringDoesNotChangeRemoteProviderDefaults() {
        let repository = ModelRepository.shared

        XCTAssertEqual(
            repository.defaultModels(for: "openai", task: .edit),
            repository.defaultModels(for: "openai")
        )
        XCTAssertEqual(
            repository.defaultModels(for: "anthropic", task: .command),
            repository.defaultModels(for: "anthropic")
        )
    }

    func testEligibleTaskModelPreservesAValidNonFirstSelection() {
        let models = ["edit-model-a", "edit-model-b"]

        XCTAssertEqual(
            ModelRepository.eligibleModel(preferred: "edit-model-b", from: models),
            "edit-model-b"
        )
        XCTAssertEqual(
            ModelRepository.eligibleModel(preferred: "dictation-only", from: models),
            "edit-model-a"
        )
    }

    func testModelScopedVerificationIsIndependentFromProviderSelection() {
        self.withRestoredFingerprints { settings in
            settings.verifiedProviderFingerprints = ["private": "model-a-fingerprint"]
            settings.verifiedPrivateAIModelFingerprints = [:]

            XCTAssertFalse(
                PrivateAIProviderPromptFormat.hasStoredVerification(
                    for: "model-b",
                    providerKey: "private",
                    expectedFingerprint: "model-b-fingerprint",
                    settings: settings
                )
            )

            settings.verifiedPrivateAIModelFingerprints = ["model-b": "model-b-fingerprint"]

            XCTAssertTrue(
                PrivateAIProviderPromptFormat.hasStoredVerification(
                    for: "model-b",
                    providerKey: "private",
                    expectedFingerprint: "model-b-fingerprint",
                    settings: settings
                )
            )
            XCTAssertFalse(
                PrivateAIProviderPromptFormat.hasStoredVerification(
                    for: "model-b",
                    providerKey: "private",
                    expectedFingerprint: "stale-fingerprint",
                    settings: settings
                )
            )
        }
    }

    func testLegacyProviderFingerprintRemainsValid() {
        self.withRestoredFingerprints { settings in
            settings.verifiedPrivateAIModelFingerprints = [:]
            settings.verifiedProviderFingerprints = ["private": "legacy-fingerprint"]

            XCTAssertTrue(
                PrivateAIProviderPromptFormat.hasStoredVerification(
                    for: "model-a",
                    providerKey: "private",
                    expectedFingerprint: "legacy-fingerprint",
                    settings: settings
                )
            )
        }
    }

    func testOverlaySnapshotMatchesRoutingAndDoesNotChangeSettings() async {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        let profile = SettingsStore.DictationPromptProfile(id: "snapshot-profile", name: "Work", prompt: "Clean up")
        settings.dictationPromptProfiles = [profile]
        settings.appPromptBindings = [.init(mode: .dictate, appBundleID: "snapshot.editor", appName: "Editor", promptID: profile.id)]
        settings.selectedProviderID = "openai"
        settings.selectedModelByProvider = ["openai": "test-model"]
        settings.dictationPromptConfigurations = [:]
        settings.setDictationPromptConfiguration(.init(providerID: "openai", modelName: "profile-model"), for: .profile(profile.id))
        let selections: [SettingsStore.DictationPromptSelection] = [.off, .default, .privateAI, .profile(profile.id)]
        for selection in selections {
            for scope in [SettingsStore.PromptRoutingScope.allApps, .selectedAppsOnly] {
                settings.dictationPromptRoutingScope = scope
                settings.setDictationPromptSelection(selection, for: .primary)
                settings.setDictationPromptSelection(.off, for: .secondary)
                for app in ["snapshot.editor", "snapshot.other"] {
                    let selectedBefore = settings.selectedDictationPromptID
                    let configurationBefore = settings.dictationPromptConfigurations
                    let input = DictationOverlayPresentationInput(settings: settings, appBundleID: app)
                    let expected = settings.dictationOverlayLabel(for: .primary, appBundleID: app)
                    let result = await Task.detached { input.resolve() }.value
                    XCTAssertEqual(result.primary.label, expected, "\(selection), \(scope), \(app)")
                    XCTAssertEqual(result.secondary.label, "Basic")
                    XCTAssertEqual(result.primary.hasAppOverride, settings.isAppDictationPromptBindingActive(for: .primary, appBundleID: app))
                    XCTAssertEqual(settings.selectedDictationPromptID, selectedBefore)
                    XCTAssertEqual(settings.dictationPromptConfigurations, configurationBefore)
                }
            }
        }
    }

    func testOverlaySnapshotKeepsManualChoiceAndUpdatesAfterAppSwitch() {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        let session = DictationAppSession.shared
        let previousApp = session.appID
        defer {
            restore()
            session.activate(previousApp ?? "snapshot.finished")
        }
        settings.selectedProviderID = "openai"
        settings.selectedModelByProvider = ["openai": "test-model"]
        settings.dictationPromptConfigurations = [:]
        settings.appPromptBindings = []
        settings.dictationPromptRoutingScope = .allApps
        settings.setDictationPromptSelection(.default, for: .primary)
        session.activate("snapshot.editor")
        session.select(.off, slot: .primary, appID: "snapshot.editor")
        let input = DictationOverlayPresentationInput(settings: settings, appBundleID: session.appID)
        XCTAssertEqual(input.primary.unavailable.resolve(verifiedModelID: nil, modelName: { $0 }).label, "Basic")
        session.activate("snapshot.other")
        let next = DictationOverlayPresentationInput(settings: settings, appBundleID: session.appID)
        XCTAssertEqual(
            next.primary.unavailable.resolve(verifiedModelID: nil, modelName: { $0 }).label,
            "\(SettingsStore.DictationModeLabels.external) · test-model"
        )
        XCTAssertEqual(settings.dictationPromptSelection(for: .primary), .default)
    }

    func testOverlayAvailabilityFallbackAndModelName() {
        let smart = DictationOverlayPresentationInput.Candidate(
            name: "Smart", builtInLabel: "Smart", hasAppOverride: false, usesSelectedPrivateModel: true, modelID: ""
        )
        let fallback = DictationOverlayPresentationInput.Candidate(
            name: "Default", builtInLabel: "Default", hasAppOverride: false, usesSelectedPrivateModel: false, modelID: ""
        )
        let choices = DictationOverlayPresentationInput.Choices(available: smart, unavailable: fallback)
        XCTAssertEqual(choices.resolve(verifiedModelID: "mini", modelName: { $0.isEmpty ? "" : "Fluid-1 Mini" }).label, "Smart · Mini")
        XCTAssertEqual(choices.resolve(verifiedModelID: "mini", modelName: { $0.isEmpty ? "" : "Fluid-1 Mini" }).shortLabel, "Smart")
        XCTAssertEqual(choices.resolve(verifiedModelID: nil, modelName: { $0 }).label, "Basic")
        XCTAssertEqual(choices.resolve(verifiedModelID: nil, modelName: { $0 }).shortLabel, "Basic")
        XCTAssertEqual(smart.resolve(verifiedModelID: nil, modelName: { $0 }).label, "Basic")
    }

    func testStoppedOverlaySelectorKeepsCapturedChoiceUntilNextRecording() {
        let captured = DictationOverlayPresentation(label: "Smart · Mini", builtInLabel: "Smart", hasAppOverride: false, shortLabel: "Smart")
        let changed = DictationOverlayPresentation(label: "Work · Other model", builtInLabel: nil, hasAppOverride: true, shortLabel: "Work")
        XCTAssertEqual(changed.selectorLabel(stoppedLabel: captured.label), "Smart · Mini")
        XCTAssertEqual(changed.selectorLabel(stoppedLabel: nil), "Work", "Clearing the stopped snapshot must reveal the next recording's choice")
        XCTAssertEqual(changed.label, "Work · Other model")
        XCTAssertTrue(changed.hasAppOverride)
        XCTAssertEqual(DictationOverlayPresentation.pending.selectorLabel(stoppedLabel: nil), "Dictation")
    }

    func testWarmupRequestRespectsOffExternalPrivateAndAppOverrides() {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        let profile = SettingsStore.DictationPromptProfile(id: "warmup-profile", name: "Work", prompt: "Clean up")
        settings.dictationPromptProfiles = [profile]
        settings.appPromptBindings = []
        settings.dictationPromptRoutingScope = .allApps
        settings.selectedProviderID = "openai"
        settings.dictationPromptConfigurations = [:]
        settings.setDictationPromptConfiguration(.init(providerID: "openai", modelName: "external-model"), for: .default)
        // On-device cleanup follows each app's mode, so these apps' mode must clean up.
        settings.setCleanupLevel(.balanced, forMode: "everything-else")
        func request(_ slot: SettingsStore.DictationShortcutSlot = .primary, app: String = "warmup.editor") -> PrivateAIProviderPromptFormat.VerificationInput? {
            DictationProviderRoute.privateAIWarmupVerification(settings: settings, slot: slot, appBundleID: app)
        }
        settings.setDictationPromptSelection(.off, for: .primary)
        XCTAssertNil(request())
        settings.setDictationPromptSelection(.default, for: .primary)
        XCTAssertNil(request())
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        XCTAssertNotNil(request())
        settings.setDictationPromptSelection(.off, for: .secondary)
        XCTAssertNil(request(.secondary))

        settings.setDictationPromptConfiguration(.init(providerID: "openai", modelName: "external-model"), for: .profile(profile.id))
        settings.appPromptBindings = [.init(mode: .dictate, appBundleID: "warmup.editor", appName: "Editor", promptID: profile.id)]
        XCTAssertNil(request(), "An external app rule must not warm a private model")
        XCTAssertNotNil(request(app: "warmup.other"))
        settings.setDictationPromptConfiguration(.init(providerID: PrivateAIProviderFeature.shared.providerID, modelName: "private-model"), for: .profile(profile.id))
        XCTAssertNotNil(request(), "A profile using the private provider still needs warmup")
        settings.dictationPromptRoutingScope = .selectedAppsOnly
        XCTAssertNotNil(request(app: "warmup.other"), "The primary built-in style still needs warmup outside the list")
        XCTAssertEqual(settings.selectedDictationPromptID, PrivateAIProviderPromptFormat.promptSelectionID)
        settings.setDictationPromptSelection(.profile(profile.id), for: .primary)
        XCTAssertNil(request(app: "warmup.other"), "A custom style must remain limited to listed apps")
    }

    func testPrimaryOnDeviceCleanupPreservesListedAppRulesAndSecondaryShortcut() {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        let profile = SettingsStore.DictationPromptProfile(id: "activation-work", name: "Work", prompt: "Clean up")
        settings.dictationPromptProfiles = [profile]
        settings.dictationPromptRoutingScope = .selectedAppsOnly
        settings.setCleanupLevel(.balanced, forMode: "everything-else")
        settings.setDictationPromptSelection(.default, for: .secondary)
        settings.setDictationPromptSelection(.off, for: .primary)
        settings.appPromptBindings = []
        func selection(_ app: String?, slot: SettingsStore.DictationShortcutSlot = .primary, verified: Bool = true) -> SettingsStore.DictationPromptSelection {
            settings.resolvedDictationPromptSelection(for: slot, appBundleID: app, privateAIAvailable: verified)
        }
        let other = "activation.other"
        XCTAssertEqual(selection(other), .off)
        settings.setDictationPromptSelection(.privateAI)
        XCTAssertEqual(selection(nil), .privateAI)
        XCTAssertEqual(selection(other), .privateAI)
        XCTAssertEqual(selection(other, slot: .secondary), .off)

        let rules: [SettingsStore.AppPromptBinding] = [
            .init(mode: .dictate, appBundleID: "activation.work", appName: "Work", promptID: profile.id),
            .init(mode: .dictate, appBundleID: "activation.default", appName: "Editor", promptID: nil),
        ]
        settings.appPromptBindings = rules
        settings.setDictationPromptSelection(.privateAI)
        XCTAssertEqual(selection(nil), .privateAI)
        let route = DictationProviderRoute.resolve(settings: settings, selection: selection(other), appBundleID: other, verifiedPrivateModelID: "test-splash")
        XCTAssertTrue(route.usesPrivateAI)
        XCTAssertEqual(route.model, "test-splash")
        XCTAssertEqual(selection("activation.work"), .profile(profile.id))
        XCTAssertEqual(selection("activation.default"), .default)
        XCTAssertEqual(selection(other, verified: false), .off)
        XCTAssertEqual(selection(other, slot: .secondary), .off)
        XCTAssertEqual(settings.dictationPromptRoutingScope, .selectedAppsOnly)
        XCTAssertEqual(settings.appPromptBindings, rules)

        settings.setCleanupLevel(.none, forMode: "everything-else")
        XCTAssertEqual(selection(other), .off)
        XCTAssertTrue(settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: other, privateAIAvailable: true))
        XCTAssertEqual(selection("activation.work"), .profile(profile.id))
        settings.setDictationPromptSelection(.default)
        XCTAssertEqual(selection(other), .off)
    }

    func testOverlayWorkerCoalescesChangesRejectsStaleResultAndNeverRunsOnMain() async {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        settings.setDictationPromptSelection(.off, for: .primary)
        let first = DictationOverlayPresentationInput(settings: settings, appBundleID: nil)
        settings.setDictationPromptSelection(.default, for: .primary)
        let latest = DictationOverlayPresentationInput(settings: settings, appBundleID: nil)
        let entered = expectation(description: "worker entered")
        let finished = expectation(description: "latest value published")
        let gate = OverlayPresentationTestGate()
        let store = DictationOverlayPresentationStore { input in
            XCTAssertFalse(Thread.isMainThread)
            if input == first {
                entered.fulfill()
                await gate.wait()
            }
            let label = input == first ? "stale" : "latest"
            let value = DictationOverlayPresentation(label: label, builtInLabel: nil, hasAppOverride: false)
            return DictationOverlayPresentations(primary: value, secondary: value)
        }
        var published: [String] = []
        let subscription = store.$value.sink { value in
            published.append(value.primary.label)
            if value.primary.label == "latest" { finished.fulfill() }
        }
        store.update(first)
        await fulfillment(of: [entered], timeout: 2)
        for _ in 0..<20 {
            store.update(latest)
        }
        await gate.release()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertFalse(published.contains("stale"))
        XCTAssertEqual(published.filter { $0 == "latest" }.count, 1)
        XCTAssertEqual(settings.selectedDictationPromptID, nil)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testOverlayPresentationStoreRechecksInstallationOnlyWhenForced() async {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        settings.setDictationPromptSelection(.off, for: .primary)
        let first = DictationOverlayPresentationInput(settings: settings, appBundleID: "com.apple.TextEdit")
        settings.setDictationPromptSelection(.default, for: .primary)
        let second = DictationOverlayPresentationInput(settings: settings, appBundleID: "com.apple.Notes")
        XCTAssertNotEqual(first, second)

        let recheckFlags = OverlayPresentationRecheckRecorder()
        let firstDone = expectation(description: "non-forced update resolved")
        let forcedDone = expectation(description: "forced update resolved")
        let store = DictationOverlayPresentationStore(resolveWithRecheck: { input, recheck in
            await recheckFlags.record(recheck)
            let label = input == first ? "first-\(recheck)" : "second-\(recheck)"
            let value = DictationOverlayPresentation(label: label, builtInLabel: nil, hasAppOverride: false)
            return DictationOverlayPresentations(primary: value, secondary: value)
        })
        let subscription = store.$value.sink { value in
            if value.primary.label == "first-false" { firstDone.fulfill() }
            if value.primary.label == "second-true" { forcedDone.fulfill() }
        }

        store.update(first, force: false)
        await fulfillment(of: [firstDone], timeout: 2)
        store.update(second, force: true)
        await fulfillment(of: [forcedDone], timeout: 2)

        let recorded = await recheckFlags.values()
        XCTAssertEqual(recorded, [false, true])
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testOverlayPresentationStorePreservesForcedRecheckWhenSupersededByNonForcedUpdate() async {
        let settings = SettingsStore.shared
        let restore = self.saveOverlaySettings(settings)
        defer { restore() }
        settings.setDictationPromptSelection(.off, for: .primary)
        let first = DictationOverlayPresentationInput(settings: settings, appBundleID: "com.apple.TextEdit")
        settings.setDictationPromptSelection(.default, for: .primary)
        let second = DictationOverlayPresentationInput(settings: settings, appBundleID: "com.apple.Notes")
        XCTAssertNotEqual(first, second)

        let recheckFlags = OverlayPresentationRecheckRecorder()
        let firstStarted = AsyncStream<Void>.makeStream()
        let releaseFirst = AsyncStream<Void>.makeStream()
        let secondDone = expectation(description: "superseding non-forced update resolved with preserved recheck")

        let store = DictationOverlayPresentationStore(resolveWithRecheck: { input, recheck in
            await recheckFlags.record(recheck)
            if input == first {
                firstStarted.continuation.yield()
                for await _ in releaseFirst.stream { break }
            }
            let label = input == first ? "first-\(recheck)" : "second-\(recheck)"
            let value = DictationOverlayPresentation(label: label, builtInLabel: nil, hasAppOverride: false)
            return DictationOverlayPresentations(primary: value, secondary: value)
        })
        let subscription = store.$value.sink { value in
            if value.primary.label == "second-true" { secondDone.fulfill() }
        }

        store.update(first, force: true)
        for await _ in firstStarted.stream { break }
        store.update(second, force: false)
        releaseFirst.continuation.yield()
        releaseFirst.continuation.finish()
        await fulfillment(of: [secondDone], timeout: 2)

        let recorded = await recheckFlags.values()
        XCTAssertEqual(recorded, [true, true])
        withExtendedLifetime(subscription) {}
    }

    private func saveOverlaySettings(_ settings: SettingsStore) -> () -> Void {
        let profiles = settings.dictationPromptProfiles
        let bindings = settings.appPromptBindings
        let primary = settings.selectedDictationPromptID
        let secondary = settings.promptModeSelectedPromptID
        let primaryOff = settings.isDictationPromptOff
        let secondaryOff = settings.isSecondaryDictationPromptOff
        let scope = settings.dictationPromptRoutingScope
        let configurations = settings.dictationPromptConfigurations
        let provider = settings.selectedProviderID
        let models = settings.selectedModelByProvider
        let cleanupModes = UserDefaults.standard.data(forKey: SettingsStore.cleanupModesKey)
        return {
            UserDefaults.standard.set(cleanupModes, forKey: SettingsStore.cleanupModesKey)
            settings.dictationPromptProfiles = profiles
            settings.appPromptBindings = bindings
            settings.selectedDictationPromptID = primary
            settings.promptModeSelectedPromptID = secondary
            settings.isDictationPromptOff = primaryOff
            settings.isSecondaryDictationPromptOff = secondaryOff
            settings.dictationPromptRoutingScope = scope
            settings.dictationPromptConfigurations = configurations
            settings.selectedProviderID = provider
            settings.selectedModelByProvider = models
        }
    }

    private func withRestoredFingerprints(_ body: (SettingsStore) -> Void) {
        let settings = SettingsStore.shared
        let providerFingerprints = settings.verifiedProviderFingerprints
        let modelFingerprints = settings.verifiedPrivateAIModelFingerprints
        defer {
            settings.verifiedProviderFingerprints = providerFingerprints
            settings.verifiedPrivateAIModelFingerprints = modelFingerprints
        }
        body(settings)
    }
}

private struct TaskDefaultPrivateAIProvider: PrivateAIProviderFeatureProviding {
    let isAvailable = true
    let providerID = "private-test"
    let providerName = "Private Test"
    let promptSelectionID = "private-test"
    let defaultModelID = "dictation-model"
    let selectedModelDefaultsKey = "private-test-model"
    let localModelPathDefaultsKey = "private-test-path"
    let prefixCacheDefaultsKey = "private-test-cache"
    let boostDefaultsKey = "private-test-boost"
    let modelDirectoryName = "PrivateTest"

    func modelIDs() -> [String] { ["dictation-model"] }
    func model(id _: String) -> PrivateAIRegisteredModel? { nil }
    func canonicalModelID(for _: String) -> String? { nil }
    func isKnownModelID(_: String) -> Bool { false }
}

private actor OverlayPresentationTestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        guard !self.released else { return }
        await withCheckedContinuation { self.continuation = $0 }
    }

    func release() {
        self.released = true
        self.continuation?.resume()
        self.continuation = nil
    }
}

@MainActor
final class CleanupModesTests: XCTestCase {
    private var savedDomain: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        self.savedDomain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        UserDefaults.standard.removeObject(forKey: SettingsStore.cleanupModesKey)
        UserDefaults.standard.removeObject(forKey: SettingsStore.cleanupModeSeededAppsKey)
        UserDefaults.standard.removeObject(forKey: SettingsStore.cleanupModeSeededWebsitesKey)
        UserDefaults.standard.removeObject(forKey: SettingsStore.legacyFluidIntelligenceStyleKey)
    }

    override func tearDown() {
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.setPersistentDomain(self.savedDomain, forName: id)
        }
        super.tearDown()
    }

    /// The same file FluidDecode keeps for every app, so the Mac matches the iPhone case for case.
    func testStylesPassTheSharedCases() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("DictationStyleCases.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertGreaterThan(lines.count, 20)
        for line in lines {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let options = try XCTUnwrap(json["options"] as? [String: String])
            let style = try XCTUnwrap(options["style"].flatMap(DictationTextStyle.init(rawValue:)))
            let input = try XCTUnwrap(json["input"] as? String)
            let expected = try XCTUnwrap(json["expected"] as? String)
            XCTAssertEqual(style.apply(to: input), expected, "\(style.rawValue): \(input)")
            XCTAssertEqual(style.apply(to: expected), expected, "not idempotent: \(input)")
        }
    }

    /// Fluid Intelligence parses its own style names; a drift would quietly send no style.
    func testLevelsSendTheStylesFluidIntelligenceReads() {
        XCTAssertEqual(CleanupLevel.prose.fluidIntelligenceStyle, "fewer lists")
        XCTAssertEqual(CleanupLevel.structured.fluidIntelligenceStyle, "more lists and paragraphs")
        XCTAssertNil(CleanupLevel.balanced.fluidIntelligenceStyle)
        XCTAssertNil(CleanupLevel.none.fluidIntelligenceStyle)
        XCTAssertEqual(CleanupLevel.allCases, [.none, .prose, .balanced, .structured])
        XCTAssertEqual(CleanupLevel.allCases.filter { !$0.needsStyleModel }, [.none, .balanced])
    }

    func testEmailCapabilityIsOnlyReadForAnActiveEmailMode() {
        let settings = SettingsStore.shared
        let app = "com.example.editor"
        var checks = 0
        func capability() -> Bool {
            checks += 1
            return false
        }

        settings.setCleanupLevel(.balanced, forMode: "everything-else")
        XCTAssertTrue(settings.cleansUp(forApp: app, writesEmail: capability()))
        XCTAssertEqual(checks, 0)

        settings.moveApp(.init(bundleID: app, name: "Editor"), toMode: "email")
        settings.setCleanupLevel(.balanced, forMode: "email")
        XCTAssertEqual(settings.cleanupMode(forApp: app, writesEmail: capability()).kind, .everythingElse)
        XCTAssertEqual(checks, 1)
        settings.setCleanupLevel(.none, forMode: "email")
        XCTAssertFalse(settings.cleansUp(forApp: app, writesEmail: capability()))
        XCTAssertEqual(checks, 1)
    }

    /// Email apps get the email format when the model writes emails, and follow Everything else when it doesn't.
    /// No cleanup on the Email tab holds with any model.
    func testEmailAppsWriteEmailsOrFollowEverythingElse() {
        let settings = SettingsStore.shared
        let mail = "com.example.mail"
        settings.moveApp(.init(bundleID: mail, name: "Mail"), toMode: "email")
        settings.setCleanupLevel(.balanced, forMode: "email")
        settings.setDictationTextStyle(.veryCasual, forMode: "email")
        settings.setCleanupLevel(.prose, forMode: "everything-else")
        settings.setDictationTextStyle(.casual, forMode: "everything-else")

        let email = settings.cleanupMode(forApp: mail, writesEmail: true)
        XCTAssertEqual(email.kind, .email)
        XCTAssertEqual(email.fluidIntelligenceStyle, "email")
        XCTAssertEqual(email.textStyle, .formal, "an email is always formal")

        let fallback = settings.cleanupMode(forApp: mail, writesEmail: false)
        XCTAssertEqual(fallback.kind, .everythingElse)
        XCTAssertEqual(fallback.fluidIntelligenceStyle, "fewer lists")
        XCTAssertEqual(fallback.textStyle, .casual)
        XCTAssertEqual(settings.listingMode(forApp: mail).kind, .email, "the app stays listed on the Email tab")

        settings.setCleanupLevel(.none, forMode: "email")
        XCTAssertEqual(settings.cleanupMode(forApp: mail, writesEmail: false).kind, .email)
        XCTAssertFalse(settings.cleansUp(forApp: mail, writesEmail: true))

        settings.setCleanupLevel(.balanced, forMode: "email")
        for id in ["work", "personal", "everything-else"] {
            settings.setCleanupLevel(.none, forMode: id)
        }
        XCTAssertTrue(settings.cleansUp(forApp: nil, writesEmail: true))
        XCTAssertFalse(settings.cleansUp(forApp: nil, writesEmail: false), "an email mode the model can't run is not in use")
    }

    func testWebsitesNormalizeAndMatchSubdomains() {
        XCTAssertEqual(CleanupMode.normalizedWebsite("https://www.Mail.Google.com/mail/u/0"), "mail.google.com")
        XCTAssertEqual(CleanupMode.normalizedWebsite("  linear.app "), "linear.app")
        XCTAssertNil(CleanupMode.normalizedWebsite("gmail"))
        XCTAssertNil(CleanupMode.normalizedWebsite("hello world"))
        XCTAssertTrue(CleanupMode.host("mail.google.com", belongsTo: "google.com"))
        XCTAssertTrue(CleanupMode.host("www.notion.so", belongsTo: "notion.so"))
        XCTAssertFalse(CleanupMode.host("notgoogle.com", belongsTo: "google.com"))
    }

    /// A browser's front-tab site decides its mode; without one, the browser follows its own mode.
    func testBrowserTabSiteDecidesTheMode() {
        let settings = SettingsStore.shared
        let browser = "com.example.browser"
        defer { DictationAppSession.shared.setWebsiteForTesting(nil, appID: browser) }
        XCTAssertEqual(settings.moveWebsite("https://mail.google.com/mail/u/0", toMode: "email"), "mail.google.com")
        settings.moveWebsite("app.slack.com", toMode: "work")
        settings.setCleanupLevel(.balanced, forMode: "email")

        DictationAppSession.shared.setWebsiteForTesting("mail.google.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .email)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: false).kind, .everythingElse)
        XCTAssertEqual(
            settings.cleanupMode(forApp: "com.example.other", writesEmail: true).kind,
            .everythingElse,
            "a site read in one app never decides another app"
        )

        DictationAppSession.shared.setWebsiteForTesting("app.slack.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .work)
        XCTAssertEqual(settings.listingMode(forApp: browser).kind, .everythingElse, "listing ignores the tab")

        DictationAppSession.shared.setWebsiteForTesting(nil, appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .everythingElse)
    }

    /// A subdomain listed in its own mode beats its parent domain, whichever mode comes first.
    func testTheMostSpecificSiteDecidesTheMode() {
        let settings = SettingsStore.shared
        let saved = settings.cleanupModes
        let browser = "com.example.browser"
        defer {
            DictationAppSession.shared.setWebsiteForTesting(nil, appID: browser)
            settings.cleanupModes = saved
        }
        settings.moveWebsite("github.com", toMode: "work")
        settings.moveWebsite("gist.github.com", toMode: "personal")

        DictationAppSession.shared.setWebsiteForTesting("gist.github.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .personal)
        DictationAppSession.shared.setWebsiteForTesting("api.gist.github.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .personal)
        DictationAppSession.shared.setWebsiteForTesting("github.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .work, "the parent keeps its own mode")

        settings.moveWebsite("github.com", toMode: "personal")
        settings.moveWebsite("gist.github.com", toMode: "work")
        DictationAppSession.shared.setWebsiteForTesting("gist.github.com", appID: browser)
        XCTAssertEqual(settings.cleanupMode(forApp: browser, writesEmail: true).kind, .work)
    }

    func testOneSiteOneModeAndOldModesLoad() throws {
        let settings = SettingsStore.shared
        settings.moveWebsite("linear.app", toMode: "work")
        settings.moveWebsite("linear.app", toMode: "personal")
        XCTAssertEqual(settings.cleanupModes.filter { $0.websites.contains("linear.app") }.map(\.id), ["personal"])
        XCTAssertNil(settings.moveWebsite("not a site", toMode: "work"))
        settings.moveWebsite("example.com", toMode: "everything-else")
        XCTAssertFalse(settings.cleanupModes.contains { $0.websites.contains("example.com") }, "Everything else lists nothing")

        let saved = try JSONEncoder().encode(settings.cleanupModes)
        var objects = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [[String: Any]])
        for index in objects.indices {
            objects[index].removeValue(forKey: "websites")
        }
        let old = try JSONSerialization.data(withJSONObject: objects)
        let loaded = try JSONDecoder().decode([CleanupMode].self, from: old)
        XCTAssertEqual(loaded.map(\.id), settings.cleanupModes.map(\.id))
        XCTAssertTrue(loaded.allSatisfy(\.websites.isEmpty))
    }

    /// A browser is never placed whole: adding one does nothing and one saved earlier drops out, so its sites decide.
    func testBrowsersArePlacedBySiteNeverWhole() {
        XCTAssertTrue(WebBrowsers.contains("com.apple.Safari"))
        XCTAssertTrue(WebBrowsers.contains("company.thebrowser.dia"))
        XCTAssertFalse(WebBrowsers.contains("com.tinyspeck.slackmacgap"))

        let settings = SettingsStore.shared
        settings.moveApp(CleanupMode.App(bundleID: "com.apple.Safari", name: "Safari"), toMode: "email")
        XCTAssertFalse(settings.cleanupModes.contains { $0.apps.contains { $0.bundleID == "com.apple.safari" } })

        var saved = CleanupMode.builtIn(.email, level: .balanced)
        saved.apps = [
            CleanupMode.App(bundleID: "com.apple.mail", name: "Mail"),
            CleanupMode.App(bundleID: "com.apple.safari", name: "Safari"),
        ]
        let repaired = CleanupMode.repaired([saved], level: .balanced)
        XCTAssertEqual(repaired.first { $0.kind == .email }?.apps.map(\.bundleID), ["com.apple.mail"])
    }

    func testDefaultWebsitesOfferedOnce() {
        let settings = SettingsStore.shared
        UserDefaults.standard.removeObject(forKey: SettingsStore.cleanupModeSeededWebsitesKey)
        settings.addDefaultWebsites()
        XCTAssertTrue(settings.cleanupModes.first { $0.id == "email" }?.websites.contains("mail.google.com") == true)
        settings.removeWebsiteFromCleanupModes("mail.google.com")
        settings.addDefaultWebsites()
        XCTAssertFalse(settings.cleanupModes.contains { $0.websites.contains("mail.google.com") }, "a removed default stays removed")
    }

    /// Splash and Ripple's current releases bring email writing; it only counts once the update installs it.
    func testEmailComesWithTheLatestSplashAndRippleReleases() throws {
        guard PrivateAIProviderFeature.shared.isAvailable else { throw XCTSkip("Needs Fluid Intelligence") }
        let provider = PrivateAIProviderRegistry.integration
        for id in ["fluid-1.1-splash", "fluid-1.1-ripple"] {
            XCTAssertTrue(provider.offersEmail(model: id), id)
        }
        XCTAssertFalse(provider.offersEmail(model: "fluid-1-pico-96k-dflash"))
        XCTAssertFalse(provider.writesEmail(model: "fluid-1-pico-96k-dflash"))
    }

    func testEmailSignOffUsesTheNameOrDropsTheLine() {
        let email = "Hi Sam,\n\nWe ship Monday.\n\nBest,\n[Name]"
        XCTAssertEqual(EmailSignOff.fill(email, name: "Barathwaj"), "Hi Sam,\n\nWe ship Monday.\n\nBest,\nBarathwaj")
        XCTAssertEqual(EmailSignOff.fill(email, name: "  "), "Hi Sam,\n\nWe ship Monday.\n\nBest,")
        XCTAssertEqual(EmailSignOff.fill("No sign-off here.", name: "Barathwaj"), "No sign-off here.")
    }

    /// Hovering an example shows what cleanup took out and added against the sentence as said; list dashes and numbers
    /// are layout, so they are never marked.
    func testExampleMarksWhatCleanupAddedAndRemoved() {
        let filler = CleanupChange.pieces(
            said: "um so we should, we should ship it on friday, you know",
            written: "So we should ship it on Friday."
        )
        XCTAssertEqual(filler.filter { $0.kind == .removed }.map(\.text), ["um", "we should", "you know"])
        XCTAssertEqual(filler.filter { $0.kind == .added }.map(\.text), ["S", "F", "."])

        let list = CleanupChange.pieces(
            said: "quick update, the build is green, the notes are done and we ship monday",
            written: "Quick update:\n- the build is green\n- the notes are done\n- we ship Monday"
        )
        XCTAssertEqual(list.filter { $0.kind == .removed }.map(\.text), ["and"])
        XCTAssertEqual(list.filter { $0.kind == .added }.map(\.text), ["Q", ":", "M"])

        let numbered = CleanupChange.pieces(said: "first book the hotel", written: "1. Book the hotel")
        XCTAssertFalse(numbered.contains { $0.kind == .added && $0.text.contains("1.") })

        let unchanged = CleanupChange.pieces(said: "trip update the hotel is booked", written: "trip update the hotel is booked")
        XCTAssertEqual(unchanged, [CleanupChange.Piece(text: "trip update the hotel is booked", kind: .same)])
    }

    func testStartupSeedsCleanupBeforeTheModelIsReady() {
        let settings = SettingsStore.shared
        let appID = "com.example.cleanup-startup"
        settings.setPromptRoutingScope(.allApps, for: .dictate)
        settings.setDictationPromptSelection(.off, for: .primary)
        settings.addInstalledDefaultApps(installed: [])
        settings.addDefaultWebsites()
        XCTAssertTrue(settings.cleanupModes.allSatisfy { $0.level == .balanced })
        XCTAssertEqual(settings.dictationPromptSelection(for: .primary), .off)

        settings.setDictationPromptSelection(.privateAI, for: .primary)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: appID, privateAIAvailable: true), .privateAI)

        settings.setCleanupLevel(.none, forMode: "everything-else")
        settings.addInstalledDefaultApps(installed: [])
        settings.addDefaultWebsites()
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: appID, privateAIAvailable: true), .off)
    }

    func testStartupKeepsTheMigratedCleanupLevelWhileTheModelIsUnavailable() {
        let settings = SettingsStore.shared
        UserDefaults.standard.set("fewer lists", forKey: SettingsStore.legacyFluidIntelligenceStyleKey)
        settings.addDefaultWebsites()
        XCTAssertTrue(settings.cleanupModes.allSatisfy { $0.level == .prose })
    }

    func testAppFollowsItsModeAndOthersFollowEverythingElse() {
        let settings = SettingsStore.shared
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        settings.moveApp(.init(bundleID: "com.example.Chat", name: "Chat"), toMode: "personal")
        settings.setCleanupLevel(.none, forMode: "personal")
        settings.setCleanupLevel(.balanced, forMode: "everything-else")

        XCTAssertEqual(settings.cleanupMode(forApp: "com.example.chat").kind, .personal)
        XCTAssertEqual(settings.cleanupMode(forApp: "com.example.other").kind, .everythingElse)
        XCTAssertEqual(settings.cleanupMode(forApp: nil).kind, .everythingElse)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: "com.example.chat", privateAIAvailable: true), .off)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: "com.example.other", privateAIAvailable: true), .privateAI)
        // A mode never turns cleanup on when the dictation key itself is off.
        settings.setCleanupLevel(.balanced, forMode: "personal")
        settings.setDictationPromptSelection(.off, for: .primary)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: "com.example.chat", privateAIAvailable: true), .off)
    }

    /// The tone and email format belong to Cleanup Styles: your own prompt or cleanup turned off never gets them.
    func testOnlyCleanupStylesDictationsGetTheTone() {
        let settings = SettingsStore.shared
        let profiles = settings.dictationPromptProfiles
        defer {
            settings.dictationPromptProfiles = profiles
            settings.setDictationPromptSelection(.privateAI, for: .primary)
        }
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        settings.moveApp(.init(bundleID: "com.example.Chat", name: "Chat"), toMode: "personal")
        settings.setCleanupLevel(.balanced, forMode: "everything-else")
        XCTAssertTrue(settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: "com.example.other", privateAIAvailable: true))
        settings.setCleanupLevel(.none, forMode: "personal")
        XCTAssertTrue(
            settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: "com.example.chat", privateAIAvailable: true),
            "a tab set to No cleanup still sets the tone"
        )

        let ownPrompt = SettingsStore.DictationPromptProfile(id: "own-prompt", name: "Keep code", prompt: "Keep code as said")
        settings.dictationPromptProfiles = profiles + [ownPrompt]
        settings.setDictationPromptSelection(.profile(ownPrompt.id), for: .primary)
        XCTAssertFalse(settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: "com.example.other", privateAIAvailable: true))
        XCTAssertFalse(settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: "com.example.chat", privateAIAvailable: true))

        settings.setDictationPromptSelection(.off, for: .primary)
        XCTAssertFalse(settings.dictationFollowsCleanupStyles(for: .primary, appBundleID: "com.example.other", privateAIAvailable: true))
    }

    /// Asked without an app (Speech & AI, Deactivate, warm-up), cleanup is in use when any mode uses it.
    func testCleanupCountsAsInUseWhenAnyModeUsesIt() {
        let settings = SettingsStore.shared
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        settings.moveApp(.init(bundleID: "com.example.slack", name: "Slack"), toMode: "work")
        settings.setCleanupLevel(.balanced, forMode: "work")
        for id in ["personal", "email", "everything-else"] {
            settings.setCleanupLevel(.none, forMode: id)
        }

        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: nil, privateAIAvailable: true), .privateAI)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: "com.example.slack", privateAIAvailable: true), .privateAI)
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: "com.example.other", privateAIAvailable: true), .off)

        settings.setCleanupLevel(.none, forMode: "work")
        XCTAssertEqual(settings.resolvedDictationPromptSelection(for: .primary, appBundleID: nil, privateAIAvailable: true), .off)
    }

    func testAnAppLivesInOneModeOnly() {
        let settings = SettingsStore.shared
        let app = CleanupMode.App(bundleID: "com.example.chat", name: "Chat")
        settings.moveApp(app, toMode: "work")
        settings.moveApp(app, toMode: "personal")
        XCTAssertEqual(settings.cleanupModes.filter { $0.apps.contains(app) }.map(\.kind), [.personal])

        settings.moveApp(app, toMode: "everything-else")
        XCTAssertTrue(settings.cleanupModes.allSatisfy { !$0.apps.contains(app) })
        XCTAssertEqual(settings.cleanupMode(forApp: app.bundleID).kind, .everythingElse)
    }

    /// An app with its own AI provider style and an app in a mode are the same claim; the newest one wins.
    func testAppRulesAndModesNeverClaimTheSameApp() {
        let settings = SettingsStore.shared
        let app = CleanupMode.App(bundleID: "com.example.chat", name: "Chat")
        settings.moveApp(app, toMode: "work")
        settings.upsertAppPromptBinding(for: .dictate, appBundleID: app.bundleID, appName: app.name, promptID: nil)
        XCTAssertEqual(settings.cleanupMode(forApp: app.bundleID).kind, .everythingElse)

        settings.moveApp(app, toMode: "work")
        XCTAssertNil(settings.appPromptBinding(for: .dictate, appBundleID: app.bundleID))
        XCTAssertEqual(settings.cleanupMode(forApp: app.bundleID).kind, .work)
    }

    func testOwnModesNeedAFreeNameAndReturnTheirAppsWhenDeleted() throws {
        let settings = SettingsStore.shared
        XCTAssertNil(settings.addCleanupMode(named: "work"))
        XCTAssertNil(settings.addCleanupMode(named: "   "))
        let docs = try XCTUnwrap(settings.addCleanupMode(named: "Docs"))
        XCTAssertFalse(settings.renameCleanupMode(docs.id, to: "Personal"))
        XCTAssertFalse(settings.renameCleanupMode("work", to: "Jobs"))
        settings.moveApp(.init(bundleID: "com.example.pages", name: "Pages"), toMode: docs.id)
        XCTAssertEqual(settings.cleanupMode(forApp: "com.example.pages").id, docs.id)

        settings.deleteCleanupMode("work")
        XCTAssertTrue(settings.cleanupModes.contains { $0.kind == .work })
        settings.deleteCleanupMode(docs.id)
        XCTAssertEqual(settings.cleanupMode(forApp: "com.example.pages").kind, .everythingElse)
    }

    /// Defaults are offered once: a removed app stays removed, one installed later still joins.
    func testDefaultAppsAreOfferedOnceEach() {
        let settings = SettingsStore.shared
        settings.addInstalledDefaultApps(installed: ["com.apple.mobilesms"])
        XCTAssertEqual(settings.cleanupMode(forApp: "com.apple.mobilesms").kind, .personal)

        settings.removeAppFromCleanupModes("com.apple.mobilesms")
        settings.addInstalledDefaultApps(installed: ["com.apple.mobilesms", "com.apple.mail"])
        XCTAssertEqual(settings.cleanupMode(forApp: "com.apple.mobilesms").kind, .everythingElse)
        XCTAssertEqual(settings.listingMode(forApp: "com.apple.mail").kind, .email)
    }

    /// Editing a mode changes that mode only: never the dictation key, never another mode.
    func testEditingAModeChangesNothingElse() {
        let settings = SettingsStore.shared
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        let before = settings.cleanupModes
        settings.setCleanupLevel(.none, forMode: "email")
        settings.setDictationTextStyle(.veryCasual, forMode: "email")
        XCTAssertEqual(settings.dictationPromptSelection(for: .primary, privateAIAvailable: true), .privateAI)
        let after = settings.cleanupModes
        XCTAssertEqual(after.filter { $0.id != "email" }, before.filter { $0.id != "email" })
        XCTAssertEqual(after.first { $0.id == "email" }?.level, CleanupLevel.none)
        XCTAssertEqual(after.first { $0.id == "email" }?.style, .veryCasual)
    }

    /// The stop snapshot freezes the app's mode, so a change mid-dictation applies from the next one.
    func testStopSnapshotKeepsTheModeFromStop() {
        let settings = SettingsStore.shared
        settings.setDictationPromptSelection(.privateAI, for: .primary)
        settings.moveApp(.init(bundleID: "com.example.chat", name: "Chat"), toMode: "personal")
        settings.setCleanupLevel(.prose, forMode: "personal")
        settings.setDictationTextStyle(.veryCasual, forMode: "personal")
        let snapshot = DictationStopSnapshot.capture(
            target: nil,
            appInfo: (name: "Chat", bundleId: "com.example.chat", windowTitle: ""),
            slot: .primary,
            precedingText: "",
            privateAIAvailable: true
        )
        settings.setCleanupLevel(.balanced, forMode: "personal")
        settings.setDictationTextStyle(.formal, forMode: "personal")
        XCTAssertEqual(snapshot.cleanupMode?.level, .prose)
        XCTAssertEqual(snapshot.cleanupMode?.textStyle, .veryCasual)
    }
}

private actor OverlayPresentationRecheckRecorder {
    private var flags: [Bool] = []

    func record(_ flag: Bool) {
        self.flags.append(flag)
    }

    func values() -> [Bool] {
        self.flags
    }
}
