import Foundation

actor PrivateAIIntegrationService {
    static let shared = PrivateAIIntegrationService()
    private nonisolated let dictationProviderOverride: (any PrivateAIIntegrationProviding)?

    static var selectedModelDefaultsKey: String {
        PrivateAIProviderFeature.shared.selectedModelDefaultsKey
    }

    static var localModelPathDefaultsKey: String {
        PrivateAIProviderFeature.shared.localModelPathDefaultsKey
    }

    struct RuntimeConfiguration: Equatable {
        let selectedProviderID: String
        let providerKey: String
        let baseURL: String
        let model: String
        let apiKey: String
        let localModelPath: String?
        let usesStablePromptPrefixKVCache: Bool
        let usesFluid1Boost: Bool
        let contextTokenLimit: Int
    }

    struct AppContext: Equatable {
        let appName: String
        let bundleID: String
        let windowTitle: String
        let appVersion: String?
        /// Raw text for models trained to read it; others ignore both.
        var textBeforeCursor: String? = nil
        // Absence means no screen context was read.
        // swiftlint:disable:next discouraged_optional_collection
        var screenText: [String]? = nil
        /// The text an Edit Mode instruction applies to, when any was selected.
        var selectedText: String? = nil
        // The front window, for Edit Mode models that read it.
        // swiftlint:disable:next discouraged_optional_collection
        var windowLines: [EditModeWindowLine]? = nil
        /// Signs what Edit Mode writes.
        var userDisplayName: String? = nil
        /// The Fluid Intelligence style for this dictation, from the app's cleanup mode; nil is the normal style.
        var dictationStyle: String? = nil
    }

    struct EnhancementResult: Equatable {
        let outputText: String
        let backendKind: String?
        let latencyMilliseconds: Int?
        let tokensPerSecond: Double?

        init(
            outputText: String,
            backendKind: String?,
            latencyMilliseconds: Int?,
            tokensPerSecond: Double? = nil
        ) {
            self.outputText = outputText
            self.backendKind = backendKind
            self.latencyMilliseconds = latencyMilliseconds
            self.tokensPerSecond = tokensPerSecond
        }
    }

    struct LoadedModelState: Equatable {
        let modelID: String
        let state: PrivateAIRuntimeState
        let message: String?
    }

    private init() {
        self.dictationProviderOverride = nil
    }

    #if DEBUG
    init(testingProvider: any PrivateAIIntegrationProviding) {
        self.dictationProviderOverride = testingProvider
    }
    #endif

    /// Called only inside the meeting residency scope, after other models are suspended.
    static func summarizeMeeting(
        _ transcript: String,
        style: String,
        instructions: String = "",
        thinking: Bool = true
    ) async throws -> String {
        guard await MeetingModelResidencyCoordinator.shared.phase == .summary else {
            throw MeetingModelResidencyError.staleGrant
        }
        do {
            let output = try await provider.summarizeMeeting(transcript, style: style, instructions: instructions, thinking: thinking)
            await Task { await self.provider.unloadCachedRuntime(reason: "meeting summary complete") }.value
            return output
        } catch {
            await Task { await self.provider.unloadCachedRuntime(reason: "meeting summary ended") }.value
            throw error
        }
    }

    private nonisolated static var provider: any PrivateAIIntegrationProviding {
        PrivateAIProviderFeature.shared.isAvailable
            ? PrivateAIProviderRegistry.integration
            : UnavailableAIIntegrationShim.shared
    }

    private nonisolated var dictationProvider: any PrivateAIIntegrationProviding {
        self.dictationProviderOverride ?? Self.provider
    }

    nonisolated static var configuredModelID: String {
        provider.configuredModelID
    }

    nonisolated static var selectedModel: PrivateAIRegisteredModel {
        provider.selectedModel
    }

    nonisolated static var configuredLocalModelPath: String? {
        provider.configuredLocalModelPath
    }

    nonisolated static var modelDirectoryURL: URL {
        provider.modelDirectoryURL
    }

    /// The local model Edit Mode runs on. Dictation's model choice never changes it.
    nonisolated static var editModel: PrivateAIRegisteredModel? {
        PrivateAIModelRegistry.modelIDs(for: .edit).first.flatMap { PrivateAIModelRegistry.model(id: $0) }
    }

    nonisolated static func expectedLocalModelURL(for model: PrivateAIRegisteredModel) -> URL {
        self.provider.expectedLocalModelURL(for: model)
    }

    nonisolated static func localModelPath(for model: PrivateAIRegisteredModel) -> String? {
        self.provider.localModelPath(for: model)
    }

    // Installation checks walk the model directory. SwiftUI bodies ask several
    // times per frame, so serve a briefly cached answer instead of hitting disk.
    private nonisolated static let installedModelCacheLock = NSLock()
    private nonisolated(unsafe) static var installedModelCache: [String: (installed: Bool, checkedAt: TimeInterval)] = [:]
    private nonisolated static let installedModelCacheLifetime: TimeInterval = 2

    nonisolated static func isModelInstalled(_ model: PrivateAIRegisteredModel, useCache: Bool = true) -> Bool {
        // Event-driven presentation refreshes must see removals even when an
        // older, concurrent check populated the short-lived runtime cache.
        if !useCache { return self.provider.isModelInstalled(model) }
        return self.cachedInstallCheck(model.id) { self.provider.isModelInstalled(model) }
    }

    /// One answer about the installed files per key, kept for `installedModelCacheLifetime` and cleared with
    /// `invalidateInstalledModelCache` when a model is installed, updated or removed.
    private nonisolated static func cachedInstallCheck(_ key: String, check: () -> Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        self.installedModelCacheLock.lock()
        let cached = self.installedModelCache[key]
        self.installedModelCacheLock.unlock()
        if let cached, now - cached.checkedAt < self.installedModelCacheLifetime {
            return cached.installed
        }

        let answer = check()
        self.installedModelCacheLock.lock()
        self.installedModelCache[key] = (answer, now)
        self.installedModelCacheLock.unlock()
        return answer
    }

    nonisolated static let installedModelsDidChangeNotification = Notification.Name("PrivateAIInstalledModelsDidChange")

    nonisolated static func invalidateInstalledModelCache() {
        self.installedModelCacheLock.lock()
        self.installedModelCache.removeAll()
        self.installedModelCacheLock.unlock()
        NotificationCenter.default.post(name: self.installedModelsDidChangeNotification, object: nil)
    }

    nonisolated static func canRemoveInstalledModel(_ model: PrivateAIRegisteredModel) -> Bool {
        guard let targetURLs = try? self.validatedModelURLs(self.provider.installedModelURLs(for: model)) else {
            return false
        }
        return !targetURLs.isEmpty
    }

    nonisolated static func hasInactiveInstalledModel(keeping model: PrivateAIRegisteredModel) -> Bool {
        !self.provider.inactiveInstalledModelURLs(keeping: model).isEmpty
    }

    nonisolated static func removeInstalledModel(_ model: PrivateAIRegisteredModel) throws {
        defer { self.invalidateInstalledModelCache() }
        let requestedURLs = self.provider.installedModelURLs(for: model)
        guard !requestedURLs.isEmpty else { return }
        let targetURLs = try self.validatedModelURLs(requestedURLs)
        try self.removeModelFiles(at: targetURLs)
    }

    nonisolated static func removeInactiveInstalledModels(keeping model: PrivateAIRegisteredModel) throws {
        defer { self.invalidateInstalledModelCache() }
        let requestedURLs = self.provider.inactiveInstalledModelURLs(keeping: model)
        guard !requestedURLs.isEmpty else { return }
        let targetURLs = try self.validatedModelURLs(requestedURLs)
        try self.removeModelFiles(at: targetURLs)
    }

    private nonisolated static func validatedModelURLs(_ urls: [URL]) throws -> [URL] {
        guard !urls.isEmpty else { return [] }
        let modelDirectoryURL = self.modelDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let modelDirectoryPath = modelDirectoryURL.path
        // Preserve provider order: model files precede their installation receipt.
        var seen = Set<URL>()
        let targetURLs = urls.map { $0.resolvingSymlinksInPath().standardizedFileURL }
            .filter { seen.insert($0).inserted }
        guard targetURLs.allSatisfy({ $0.path.hasPrefix(modelDirectoryPath + "/") }) else {
            throw PrivateAIModelRemovalError(message: "A model file is not in FluidVoice's model folder.")
        }
        return targetURLs
    }

    private nonisolated static func removeModelFiles(at targetURLs: [URL]) throws {
        let modelDirectoryURL = self.modelDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let fileManager = FileManager.default
        for targetURL in targetURLs where fileManager.fileExists(atPath: targetURL.path) {
            try fileManager.removeItem(at: targetURL)
        }

        let parentDirectories = Set(targetURLs.map { $0.deletingLastPathComponent() })
            .filter { $0 != modelDirectoryURL }
            .sorted { $0.path.count > $1.path.count }
        for directoryURL in parentDirectories {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: directoryURL.path),
                  contents.isEmpty
            else { continue }
            try? fileManager.removeItem(at: directoryURL)
        }
    }

    func unloadAndRemoveInstalledModel(_ model: PrivateAIRegisteredModel, reason: String) async throws {
        if await MeetingModelResidencyCoordinator.shared.isExclusive {
            await MeetingModelResidencyCoordinator.shared.vetoRestoration(owner: "fluid")
            throw MeetingModelResidencyError.busy
        }
        try await Self.modelActivity(modelID: model.id) {
            await Self.provider.unloadCachedRuntime(reason: reason)
            try Self.removeInstalledModel(model)
        }
    }

    nonisolated static func prepareModel(
        _ model: PrivateAIRegisteredModel,
        progressHandler: PrivateAIModelDownloadProgressHandler? = nil
    ) async throws -> URL {
        defer { self.invalidateInstalledModelCache() }
        return try await self.modelActivity(modelID: model.id) { try await self.provider.prepareModel(model, progressHandler: progressHandler) }
    }

    nonisolated static func modelUpdateStatus(
        _ model: PrivateAIRegisteredModel
    ) async -> PrivateAIModelUpdateStatus {
        await self.provider.modelUpdateStatus(model)
    }

    nonisolated static func updateModel(
        _ model: PrivateAIRegisteredModel,
        progressHandler: PrivateAIModelDownloadProgressHandler? = nil
    ) async throws -> PrivateAIModelUpdateToken {
        // Installation, verification and commit/rollback are one transaction. Do not let a
        // meeting snapshot the temporary runtime between those settings-controller callbacks.
        let admission = try await MeetingModelResidencyCoordinator.shared.beginOperation(owner: "fluid", modelID: model.id)
        do {
            let token = try await Self.modelActivity(modelID: model.id) { try await self.provider.updateModel(model, progressHandler: progressHandler) }
            await MainActor.run { Self.updateAdmissions[token.id] = admission }
            return token
        } catch {
            await MeetingModelResidencyCoordinator.shared.endOperation(admission)
            throw error
        }
    }

    @MainActor private static var updateAdmissions: [UUID: UUID] = [:]

    nonisolated static func commitModelUpdate(_ token: PrivateAIModelUpdateToken) async {
        defer { self.invalidateInstalledModelCache() }
        guard let admission = await MainActor.run(body: { Self.updateAdmissions.removeValue(forKey: token.id) }) else { return }
        await self.provider.commitModelUpdate(token)
        await MeetingModelResidencyCoordinator.shared.endOperation(admission)
    }

    nonisolated static func rollbackModelUpdate(_ token: PrivateAIModelUpdateToken) async {
        defer { self.invalidateInstalledModelCache() }
        guard let admission = await MainActor.run(body: { Self.updateAdmissions.removeValue(forKey: token.id) }) else { return }
        await self.provider.rollbackModelUpdate(token)
        await MeetingModelResidencyCoordinator.shared.endOperation(admission)
    }

    nonisolated static var isLocalRuntimeConfigured: Bool {
        provider.isLocalRuntimeConfigured
    }

    nonisolated static func shouldHandleDictation(model: String) -> Bool {
        self.provider.shouldHandleDictation(model: model)
    }

    nonisolated static func readsDictationContext(model: String) -> Bool {
        self.provider.readsDictationContext(model: model)
    }

    /// Whether the selected on-device model's installed copy writes emails; Email apps follow Everything else
    /// when it doesn't. The answer reads the model folder, so it shares the installed-model cache.
    nonisolated static var selectedModelWritesEmail: Bool {
        let model = self.selectedModel.id
        return self.cachedInstallCheck("email:\(model)") { self.provider.writesEmail(model: model) }
    }

    /// Whether the selected model's current release brings email writing; an update installs it.
    nonisolated static var selectedModelOffersEmail: Bool {
        self.provider.offersEmail(model: self.selectedModel.id)
    }

    func status(for runtime: RuntimeConfiguration) async -> PrivateAIStatus {
        do { return try await Self.modelActivity { await Self.provider.status(for: runtime) } } catch { return PrivateAIStatus(state: .failed, message: error.localizedDescription) }
    }

    @MainActor
    static func meetingResidencyParticipant() -> MeetingModelParticipant {
        MeetingModelParticipant(
            owner: "fluid",
            snapshot: { try await Self.provider.residencySnapshot() },
            suspend: {
                await Self.idleUnloader.suspendForMeeting()
                await Self.provider.unloadCachedRuntime(reason: "meeting processing")
                await Self.postRuntimeDidChange()
            },
            restore: { model in
                try await Self.modelActivity(modelID: model.id) {
                    try await Self.provider.restoreResidency(model)
                }
            },
            finish: { await Self.idleUnloader.resumeAfterMeeting() }
        )
    }

    private nonisolated static func modelActivity<T: Sendable>(
        modelID: String? = nil, _ work: () async throws -> T
    ) async throws -> T {
        try await MeetingModelResidencyCoordinator.ordinary(owner: "fluid", modelID: modelID ?? self.configuredModelID) {
            try await Self.idleUnloader.tracking(work)
        }
    }

    func loadedModelState() async -> LoadedModelState? {
        await Self.provider.loadedModelState()
    }

    /// Experimental: gives the model's memory back after a quiet period. The
    /// next dictation reloads it while the user is still speaking.
    nonisolated static let idleUnloader = PrivateAIIdleUnloader(
        delay: { await MainActor.run { SettingsStore.shared.privateAIIdleUnloadDelay } },
        isBusy: { await MainActor.run { AppServices.shared.asr.isRunningOrStarting } },
        unload: { await PrivateAIIntegrationService.shared.unloadCachedRuntime(reason: "idle") },
        activityEnded: { await PrivateAIIntegrationService.postRuntimeDidChange() }
    )

    /// Posted whenever the model may have entered or left memory, so Settings can show
    /// "Active" for exactly as long as the model is loaded.
    nonisolated static let runtimeDidChangeNotification = Notification.Name("PrivateAIRuntimeDidChange")

    nonisolated static func postRuntimeDidChange() async {
        await MainActor.run {
            NotificationCenter.default.post(name: Self.runtimeDidChangeNotification, object: nil)
        }
    }

    func loadModel(_ model: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
        try await Self.modelActivity(modelID: model.id) {
            let status = try await Self.provider.loadModel(model)
            if status.state == .ready { await self.removeInactiveInstalledModels(keeping: model) }
            return status
        }
    }

    func verifyModel(_ model: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
        try await Self.modelActivity(modelID: model.id) { try await Self.provider.verifyModel(model) }
    }

    func removeInactiveInstalledModels(keeping model: PrivateAIRegisteredModel) async {
        do {
            try Self.removeInactiveInstalledModels(keeping: model)
        } catch {
            await MainActor.run {
                DebugLogger.shared.warning(
                    "Could not remove inactive Fluid Intelligence backend: \(Self.errorMessage(for: error))",
                    source: "PrivateAIProvider"
                )
            }
        }
    }

    private nonisolated static func errorMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription
        {
            return description
        }
        return String(describing: error)
    }

    func prewarmDictation() async {
        guard !Task.isCancelled else { return }
        _ = await DictationGPUCoordinator.shared.runSpeculativeIfGPUIdle {
            _ = try? await Self.modelActivity { await Self.provider.prewarmDictation() }
        }
    }

    func prepareDictationForStop() async {
        guard !Task.isCancelled else { return }
        _ = await DictationGPUCoordinator.shared.runSpeculativeIfGPUIdle {
            _ = try? await Self.modelActivity { await Self.provider.prepareDictationForStop() }
        }
    }

    /// Pins an already-loaded local model's Metal residency set without running GPU compute,
    /// so it is safe to run concurrently while GPU-backed ASR (e.g. Cohere Metal) finishes.
    func holdDictationResidency() async {
        guard !Task.isCancelled else { return }
        _ = try? await Self.modelActivity { await Self.provider.holdDictationResidency() }
    }

    func prewarmDictationPartial(_ partialText: String) async {
        guard !Task.isCancelled else { return }
        _ = await DictationGPUCoordinator.shared.runSpeculativeIfGPUIdle {
            _ = try? await Self.modelActivity { await Self.provider.prewarmDictationPartial(partialText) }
        }
    }

    func prewarmEdit() async {
        guard !Task.isCancelled, let model = Self.editModel else { return }
        _ = try? await Self.modelActivity(modelID: model.id) { await Self.provider.prewarmEdit() }
    }

    func unloadCachedRuntime(reason: String = "manual") async {
        let token: UUID
        do {
            guard let admitted = try await MeetingModelResidencyCoordinator.shared.vetoOrBeginOperation(
                owner: "fluid", modelID: Self.configuredModelID, vetoDuringMeeting: reason != "idle"
            ) else { return }
            token = admitted
        } catch { return }
        await Self.provider.unloadCachedRuntime(reason: reason)
        await MeetingModelResidencyCoordinator.shared.endOperation(token)
        await Self.postRuntimeDidChange()
    }

    func shutdownForTermination() async {
        await MeetingModelResidencyCoordinator.shared.beginTermination()
        await Self.provider.shutdownForTermination()
    }

    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime: RuntimeConfiguration,
        context: AppContext
    ) async throws -> EnhancementResult {
        let budget = try Self.validatedDictationBudget(inputText, contextTokenLimit: runtime.contextTokenLimit)
        let result = try await DictationGPUCoordinator.shared.withExclusiveFinalLLM {
            try await Self.modelActivity {
                try await self.dictationProvider.enhanceDictation(
                    inputText,
                    runtime: runtime,
                    context: context,
                    maxOutputTokens: budget.maxOutputTokens
                )
            }
        }
        try Self.rejectRepetitionLoop(input: inputText, output: result.outputText)
        return result
    }

    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime: RuntimeConfiguration,
        context: AppContext,
        streamHandler: PrivateAIStreamHandler?
    ) async throws -> EnhancementResult {
        let budget = try Self.validatedDictationBudget(inputText, contextTokenLimit: runtime.contextTokenLimit)
        let result = try await DictationGPUCoordinator.shared.withExclusiveFinalLLM {
            try await Self.modelActivity {
                try await self.dictationProvider.enhanceDictation(
                    inputText,
                    runtime: runtime,
                    context: context,
                    maxOutputTokens: budget.maxOutputTokens,
                    streamHandler: streamHandler
                )
            }
        }
        try Self.rejectRepetitionLoop(input: inputText, output: result.outputText)
        return result
    }

    /// Main-actor entry point that acquires `MeetingModelResidencyCoordinator` admission
    /// synchronously before leaving the main actor, avoiding a main-run-loop round-trip
    /// behind pending UI updates before local inference can start.
    @MainActor
    func enhanceDictationFromMainActor(
        _ inputText: String,
        runtime: RuntimeConfiguration,
        context: AppContext,
        streamHandler: PrivateAIStreamHandler?
    ) async throws -> EnhancementResult {
        let budget = try Self.validatedDictationBudget(inputText, contextTokenLimit: runtime.contextTokenLimit)
        let token = try MeetingModelResidencyCoordinator.shared.beginOperation(
            owner: "fluid",
            modelID: Self.configuredModelID
        )
        defer { MeetingModelResidencyCoordinator.shared.endOperation(token) }
        return try await Self.runTrackedDictation(
            provider: self.dictationProvider,
            inputText: inputText,
            runtime: runtime,
            context: context,
            maxOutputTokens: budget.maxOutputTokens,
            streamHandler: streamHandler
        )
    }

    @concurrent
    private static func runTrackedDictation(
        provider: any PrivateAIIntegrationProviding,
        inputText: String,
        runtime: RuntimeConfiguration,
        context: AppContext,
        maxOutputTokens: Int,
        streamHandler: PrivateAIStreamHandler?
    ) async throws -> EnhancementResult {
        let result = try await DictationGPUCoordinator.shared.withExclusiveFinalLLM {
            try await self.idleUnloader.tracking {
                try await provider.enhanceDictation(
                    inputText,
                    runtime: runtime,
                    context: context,
                    maxOutputTokens: maxOutputTokens,
                    streamHandler: streamHandler
                )
            }
        }
        try Self.rejectRepetitionLoop(input: inputText, output: result.outputText)
        return result
    }

    static let repetitionLoopMinimumRuns = 10

    /// The model can loop on one phrase until it hits the output cap, and the rest of the dictation is lost.
    /// Throwing makes the caller type the raw transcript. A run that the input also has is legitimate speech.
    nonisolated static func rejectRepetitionLoop(input: String, output: String) throws {
        let limit = Self.repetitionLoopMinimumRuns
        for loop in Self.repeatedPhrases(in: output, minimumRuns: limit)
            where Self.longestRun(of: loop.phrase, in: input) < limit
        {
            throw AIProcessingError.degenerateAIOutput
        }
    }

    /// Every phrase of 1 to 4 words that repeats back to back at least `minimumRuns` times, with its run count.
    nonisolated static func repeatedPhrases(in text: String, minimumRuns: Int) -> [(phrase: [String], runs: Int)] {
        let words = Self.loopWords(in: text)
        var loops: [(phrase: [String], runs: Int)] = []
        for size in 1...4 where words.count > size {
            var streak = 0
            for index in size...words.count {
                if index < words.count, words[index] == words[index - size] {
                    streak += 1
                    continue
                }
                let runs = streak / size + 1
                if runs >= minimumRuns {
                    loops.append((Array(words[(index - size)..<index]), runs))
                }
                streak = 0
            }
        }
        return loops
    }

    /// The most times `phrase`, in any rotation, repeats back to back in `text`.
    nonisolated static func longestRun(of phrase: [String], in text: String) -> Int {
        let words = Self.loopWords(in: text)
        let size = phrase.count
        guard size > 0, words.count >= size else { return 0 }
        var longest = 0
        for shift in 0..<size {
            let rotation = Array(phrase[shift...] + phrase[..<shift])
            var runs = 0
            var index = 0
            while index + size <= words.count {
                if Array(words[index..<index + size]) == rotation {
                    runs += 1
                    longest = max(longest, runs)
                    index += size
                } else {
                    runs = 0
                    index += 1
                }
            }
        }
        return longest
    }

    private nonisolated static func loopWords(in text: String) -> [String] {
        text.split { $0.isWhitespace }
            .map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    private nonisolated static func validatedDictationBudget(
        _ inputText: String,
        contextTokenLimit: Int
    ) throws -> SettingsStore.PrivateAIDictationTokenBudget {
        let budget = SettingsStore.privateAIDictationTokenBudget(
            forInputText: inputText,
            contextTokenLimit: contextTokenLimit
        )
        guard budget.hasSufficientHeadroom else {
            throw AIProcessingError.dictationExceedsAIContextWindow
        }
        return budget
    }

    func rewrite(
        _ inputText: String,
        systemPrompt: String,
        runtime: RuntimeConfiguration,
        context: AppContext
    ) async throws -> EnhancementResult {
        try await Self.modelActivity(modelID: runtime.model) {
            try await Self.provider.rewrite(
                inputText,
                systemPrompt: systemPrompt,
                runtime: runtime,
                context: context
            )
        }
    }
}

private struct PrivateAIModelRemovalError: LocalizedError {
    let message: String

    var errorDescription: String? {
        self.message
    }
}

private struct UnavailableAIIntegrationShim: PrivateAIIntegrationProviding {
    static let shared = UnavailableAIIntegrationShim()

    var configuredModelID: String {
        PrivateAIModelRegistry.defaultModelID
    }

    var selectedModel: PrivateAIRegisteredModel {
        PrivateAIModelRegistry.defaultModel
    }

    var configuredLocalModelPath: String? {
        nil
    }

    var modelDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("FluidVoice", isDirectory: true)
            .appendingPathComponent(PrivateAIProviderFeature.shared.modelDirectoryName, isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("FluidVoice", isDirectory: true)
            .appendingPathComponent(PrivateAIProviderFeature.shared.modelDirectoryName, isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    var isLocalRuntimeConfigured: Bool {
        false
    }

    func expectedLocalModelURL(for model: PrivateAIRegisteredModel) -> URL {
        PrivateAIModelRegistry.localModelURL(for: model, directoryURL: self.modelDirectoryURL)
    }

    func localModelPath(for _: PrivateAIRegisteredModel) -> String? {
        nil
    }

    func isModelInstalled(_: PrivateAIRegisteredModel) -> Bool {
        false
    }

    func prepareModel(
        _: PrivateAIRegisteredModel,
        progressHandler _: PrivateAIModelDownloadProgressHandler?
    ) async throws -> URL {
        throw PrivateAIUnavailableError()
    }

    func shouldHandleDictation(model _: String) -> Bool {
        false
    }

    func status(for _: PrivateAIIntegrationService.RuntimeConfiguration) async -> PrivateAIStatus {
        PrivateAIStatus(
            state: .unavailable,
            message: PrivateAIUnavailableError().errorDescription
        )
    }

    func loadedModelState() async -> PrivateAIIntegrationService.LoadedModelState? {
        nil
    }

    func loadModel(_: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
        throw PrivateAIUnavailableError()
    }

    func unloadCachedRuntime(reason _: String) async {}

    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime _: PrivateAIIntegrationService.RuntimeConfiguration,
        context _: PrivateAIIntegrationService.AppContext,
        maxOutputTokens _: Int
    ) async throws -> PrivateAIIntegrationService.EnhancementResult {
        PrivateAIIntegrationService.EnhancementResult(
            outputText: inputText,
            backendKind: nil,
            latencyMilliseconds: nil
        )
    }
}

/// Accept the current provider bridge's name without changing existing callers or stored settings.
extension PrivateAIIntegrationService.RuntimeConfiguration {
    var usesBoost: Bool {
        self.usesFluid1Boost
    }

    init(
        selectedProviderID: String,
        providerKey: String,
        baseURL: String,
        model: String,
        apiKey: String,
        localModelPath: String?,
        usesStablePromptPrefixKVCache: Bool,
        usesBoost: Bool,
        contextTokenLimit: Int
    ) {
        self.init(
            selectedProviderID: selectedProviderID,
            providerKey: providerKey,
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            localModelPath: localModelPath,
            usesStablePromptPrefixKVCache: usesStablePromptPrefixKVCache,
            usesFluid1Boost: usesBoost,
            contextTokenLimit: contextTokenLimit
        )
    }
}
