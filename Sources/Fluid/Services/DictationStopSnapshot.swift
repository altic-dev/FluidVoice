import AppKit

/// One immutable decision for a normal dictation, made before awaiting ASR finalization.
struct DictationStopSnapshot {
    /// Command/Edit can reuse the running capture without changing its original field or formatting context.
    static func captureStartingContext(reusingCapture: Bool, capture: () -> Void) {
        guard !reusingCapture else { return }
        capture()
    }

    private(set) var target: TypingService.RecordingTargetContext?
    private(set) var appInfo: (name: String, bundleId: String, windowTitle: String)
    let route: DictationProviderRoute
    let overlayLabel: String
    let usesAI: Bool
    let systemPrompt: String
    let hasCustomPrompt: Bool
    private(set) var precedingText: String
    /// True when the preceding text must be read from the field focused at
    /// stop rather than reused from recording start.
    let readsContextFromFocusedField: Bool
    /// Read at recording start for a context-trained model; nil otherwise.
    var typingContext: DictationTypingContext?
    /// The app's cleanup mode at stop, so a settings change mid-dictation applies from the next one. nil when
    /// your own prompt, an AI provider's style or cleanup turned off decides this dictation instead.
    let cleanupMode: CleanupMode?

    /// What Fluid Intelligence reads for this dictation; nil is its normal style.
    var fluidIntelligenceStyle: String? {
        self.cleanupMode?.fluidIntelligenceStyle
    }

    /// Fills the fields that need WindowServer or Accessibility round-trips.
    /// Called after the microphone has stopped so they never delay it.
    mutating func completeContext(windowTitle: String?, precedingText: String?) {
        if let windowTitle { self.appInfo.windowTitle = windowTitle }
        if let precedingText { self.precedingText = precedingText }
    }

    /// Attaches the owning window resolved for the pinned stop-boundary element
    /// alongside stop-time window title and preceding text. Never replaces the
    /// stop-boundary element, PID, or bundle identifier.
    mutating func completeWindowAndContext(
        window: AXUIElement?,
        windowTitle: String?,
        precedingText: String?
    ) {
        if let window, let existing = self.target, existing.window == nil, existing.element != nil {
            self.target = TypingService.RecordingTargetContext(
                id: existing.id,
                pid: existing.pid,
                bundleIdentifier: existing.bundleIdentifier,
                window: window,
                element: existing.element
            )
        }
        self.completeContext(windowTitle: windowTitle, precedingText: precedingText)
    }

    var focusTarget: TypingService.CapturedFocusTarget? {
        guard let target, let element = target.element else { return nil }
        return .init(pid: target.pid, window: target.window, element: element)
    }

    /// When the destination was chosen: at recording start if the starting field is reused,
    /// which includes stopping while FluidVoice's overlay has focus, otherwise at the stop request.
    func destinationChosenAt(recordingStartedAt: TimeInterval, stopRequestedAt: TimeInterval) -> TimeInterval {
        self.readsContextFromFocusedField ? stopRequestedAt : recordingStartedAt
    }

    nonisolated static func selectTarget(
        current: TypingService.RecordingTargetContext?,
        original: TypingService.RecordingTargetContext?,
        returnToStartingField: Bool,
        ownOverlayFocused: Bool
    ) -> TypingService.RecordingTargetContext? {
        returnToStartingField || ownOverlayFocused ? original : current
    }

    /// A prompt picked in the overlay during this dictation is stored under
    /// the app that was frontmost at the time. It must win even when the text
    /// is delivered to the field the recording started in.
    @MainActor
    static func promptResolutionAppID(slot: SettingsStore.DictationShortcutSlot, targetBundleID: String) -> String {
        let session = DictationAppSession.shared
        guard let visitedAppID = session.appID, session.choice(for: slot, appID: visitedAppID) != nil else {
            return targetBundleID
        }
        return visitedAppID
    }

    @MainActor
    static func capture(
        target: TypingService.RecordingTargetContext?,
        appInfo: (name: String, bundleId: String, windowTitle: String),
        slot: SettingsStore.DictationShortcutSlot,
        precedingText: String,
        readsContextFromFocusedField: Bool = false,
        privateAIAvailable: Bool? = nil
    ) -> Self {
        let settings = SettingsStore.shared
        let promptAppID = Self.promptResolutionAppID(slot: slot, targetBundleID: appInfo.bundleId)
        // Share verification only within this synchronous stop. An external or disabled
        // selection should not have to look up the installed on-device model.
        lazy var verifiedID = PrivateAIProviderPromptFormat.verifiedModelID(settings: settings)
        let selectsPrivateAI = settings.dictationPromptSelection(for: slot, privateAIAvailable: true) == .privateAI
        let available = selectsPrivateAI && verifiedID != nil
        let selection = settings.resolvedDictationPromptSelection(for: slot, appBundleID: promptAppID, privateAIAvailable: available)
        let route = DictationProviderRoute.resolve(
            settings: settings, selection: selection, appBundleID: promptAppID, verifiedPrivateModelID: verifiedID
        )
        let label = promptAppID == appInfo.bundleId
            ? settings.dictationOverlayLabel(for: slot, appBundleID: appInfo.bundleId, route: route, privateAIAvailable: available)
            : settings.dictationOverlayLabel(for: slot, appBundleID: appInfo.bundleId)
        let customPrompt = settings.resolvedDictationPromptProfile(for: slot, appBundleID: promptAppID, privateAIAvailable: available)
            .flatMap { settings.shortcutOverrideSystemPrompt(for: $0) }
        let followsCleanupStyles = settings.dictationFollowsCleanupStyles(
            for: slot,
            appBundleID: promptAppID,
            privateAIAvailable: privateAIAvailable ?? available
        )
        let cleanupMode = followsCleanupStyles ? settings.cleanupMode(forApp: promptAppID) : nil
        return Self(
            target: target,
            appInfo: appInfo,
            route: route,
            overlayLabel: label,
            usesAI: target != nil && DictationAIPostProcessingGate.isProviderConfigured(
                route: route, settings: settings, privateAIAvailable: verifiedID != nil
            ),
            systemPrompt: customPrompt ?? settings.effectiveDictationSystemPrompt(for: slot, appBundleID: promptAppID, privateAIAvailable: available),
            hasCustomPrompt: customPrompt != nil,
            precedingText: precedingText,
            readsContextFromFocusedField: readsContextFromFocusedField,
            cleanupMode: cleanupMode
        )
    }

    @MainActor
    func prepareDelivery(_ text: String, keepBackup: Bool, isOutputValid: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard let target else { return false }
        return await PasteDeliveryCoordinator.shared.prepareForDelivery(text, preserveTranscriptOnClipboard: keepBackup, isOutputValid: isOutputValid) {
            await TypingService.prepareTargetForDelivery(target, isOutputValid: isOutputValid).isReady
        }
    }
}
