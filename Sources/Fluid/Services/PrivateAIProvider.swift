import Foundation

typealias PrivateAIStreamHandler = @Sendable (String) -> Void

struct PrivateAIModelArtifact: Codable, Hashable {
    var identifier: String
    var filename: String
    var downloadURL: URL?
    var sha256: String?
    var byteCount: Int64?
    var version: String?
}

struct PrivateAIModelDownloadProgress: Equatable {
    var bytesWritten: Int64
    var totalBytesWritten: Int64
    var totalBytesExpected: Int64?

    init(bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpected: Int64?) {
        self.bytesWritten = bytesWritten
        self.totalBytesWritten = totalBytesWritten
        self.totalBytesExpected = totalBytesExpected
    }

    init(initialExpectedBytes: Int64?) {
        self.init(
            bytesWritten: 0,
            totalBytesWritten: 0,
            totalBytesExpected: initialExpectedBytes.flatMap { $0 > 0 ? $0 : nil }
        )
    }

    var hasWrittenBytes: Bool {
        self.totalBytesWritten > 0
    }

    var fractionCompleted: Double? {
        guard self.hasWrittenBytes else { return nil }
        guard let totalBytesExpected, totalBytesExpected > 0 else { return nil }
        return min(1, max(0, Double(self.totalBytesWritten) / Double(totalBytesExpected)))
    }

    /// All expected bytes have been written. The download itself is done; the
    /// provider is now validating (SHA-256) and moving the file into place.
    var isComplete: Bool {
        guard let totalBytesExpected, totalBytesExpected > 0 else { return false }
        return self.totalBytesWritten >= totalBytesExpected
    }

    func withFallbackExpectedBytes(_ byteCount: Int64?) -> PrivateAIModelDownloadProgress {
        guard self.totalBytesExpected == nil,
              let byteCount,
              byteCount > 0
        else {
            return self
        }

        return PrivateAIModelDownloadProgress(
            bytesWritten: self.bytesWritten,
            totalBytesWritten: self.totalBytesWritten,
            totalBytesExpected: byteCount
        )
    }
}

enum PrivateAIModelDownloadProgressText {
    static func buttonTitle(for progress: PrivateAIModelDownloadProgress?) -> String {
        if progress?.isComplete == true { return "Verifying" }
        guard let fraction = progress?.fractionCompleted else { return "Downloading" }
        return "Downloading \(Int(fraction * 100))%"
    }

    static func statusText(for progress: PrivateAIModelDownloadProgress?) -> String {
        guard let progress else {
            return "Starting download. This can take a few minutes."
        }
        if progress.isComplete {
            return "Verifying download. This can take a moment."
        }
        guard progress.hasWrittenBytes else {
            return "Downloading. This can take a few minutes."
        }
        guard let fraction = progress.fractionCompleted else {
            return "Downloading. This can take a few minutes."
        }
        return "Downloading \(Int(fraction * 100))%. This can take a few minutes."
    }

    static func byteText(for progress: PrivateAIModelDownloadProgress?) -> String? {
        guard let progress else { return nil }

        if progress.isComplete {
            return "\(Self.byteCountText(progress.totalBytesWritten)) downloaded"
        }

        guard progress.hasWrittenBytes else {
            guard let expected = progress.totalBytesExpected, expected > 0 else { return nil }
            return "\(Self.byteCountText(expected)) download"
        }

        let written = Self.byteCountText(progress.totalBytesWritten)
        guard let expected = progress.totalBytesExpected, expected > 0 else {
            return "\(written) downloaded"
        }

        return "\(written) of \(Self.byteCountText(expected))"
    }

    static func detailText(for progress: PrivateAIModelDownloadProgress?) -> String {
        guard let progress else { return "Starting download..." }
        if progress.isComplete {
            return "Verifying download..."
        }
        guard let byteText = Self.byteText(for: progress) else { return "Downloading..." }
        guard progress.hasWrittenBytes else { return byteText }
        guard let fraction = progress.fractionCompleted else { return byteText }
        return "\(byteText) (\(Int(fraction * 100))%)"
    }

    private static func byteCountText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

typealias PrivateAIModelDownloadProgressHandler = @Sendable (PrivateAIModelDownloadProgress) async -> Void

enum PrivateAIModelUpdateState: String, Codable, Equatable {
    case unavailable
    case notInstalled
    case current
    case updateAvailable
}

struct PrivateAIModelUpdateStatus: Codable, Equatable {
    var state: PrivateAIModelUpdateState
    var installedVersion: String?
    var availableVersion: String?
}

struct PrivateAIModelUpdateToken: Hashable {
    let id: UUID
}

struct PrivateAIRegisteredModel: Codable, Hashable, Identifiable {
    var id: String {
        self.artifact.identifier
    }

    var displayName: String
    var detail: String
    var isEnabled: Bool
    var parameterCount: String
    var recommendedMemoryGB: Int?
    var artifact: PrivateAIModelArtifact
    var presentation: PrivateAIModelPresentation?
    /// Language codes the model is trained for, from the model registry; empty when it lists none.
    var supportedLanguageIDs: [String] = []

    var canDownload: Bool {
        self.artifact.downloadURL != nil && self.artifact.sha256?.isEmpty == false
    }
}

enum PrivateAIModelTask: String, Codable, Hashable {
    case meetingSummary
    case dictation
    case edit
    case command
}

enum PrivateAIRuntimeState: String, Codable, Hashable {
    case unavailable
    case missingModel
    case configured
    case loading
    case ready
    case failed
}

struct PrivateAIStatus: Codable, Equatable {
    var state: PrivateAIRuntimeState
    var message: String?
}

struct PrivateAIUnavailableError: LocalizedError {
    var errorDescription: String? {
        "Private AI provider is not available in this build."
    }
}

protocol PrivateAIProviderFeatureProviding: Sendable {
    var isAvailable: Bool { get }
    var providerID: String { get }
    var providerName: String { get }
    var promptSelectionID: String { get }
    var defaultModelID: String { get }
    var selectedModelDefaultsKey: String { get }
    var localModelPathDefaultsKey: String { get }
    var prefixCacheDefaultsKey: String { get }
    var boostDefaultsKey: String { get }
    var modelDirectoryName: String { get }

    func selectedModelDefaultsKey(for task: PrivateAIModelTask) -> String
    func modelIDs() -> [String]
    func modelIDs(for task: PrivateAIModelTask) -> [String]
    func model(id: String) -> PrivateAIRegisteredModel?
    func canonicalModelID(for value: String) -> String?
    func isKnownModelID(_ value: String) -> Bool
    func matches(model: String) -> Bool
    func localModelURL(for model: PrivateAIRegisteredModel, directoryURL: URL) -> URL
    func recommendedModelID(for task: PrivateAIModelTask, on hardware: PrivateAIMacHardware) -> String?
}

/// Optional catalog advice keeps older providers compatible.
extension PrivateAIProviderFeatureProviding {
    func recommendedModelID(for _: PrivateAIModelTask, on _: PrivateAIMacHardware) -> String? {
        nil
    }

    func selectedModelDefaultsKey(for _: PrivateAIModelTask) -> String {
        self.selectedModelDefaultsKey
    }

    func modelIDs(for task: PrivateAIModelTask) -> [String] {
        task == .dictation ? self.modelIDs() : []
    }

    func matches(model: String) -> Bool {
        guard self.isAvailable else { return false }

        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if self.isKnownModelID(normalized) {
            return true
        }

        let normalizedProviderID = self.providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !normalizedProviderID.isEmpty && normalized == normalizedProviderID
    }

    func localModelURL(for model: PrivateAIRegisteredModel, directoryURL: URL) -> URL {
        directoryURL.appendingPathComponent(model.artifact.filename)
    }
}

protocol PrivateAIIntegrationProviding: Sendable {
    var configuredModelID: String { get }
    var selectedModel: PrivateAIRegisteredModel { get }
    var configuredLocalModelPath: String? { get }
    var modelDirectoryURL: URL { get }
    var isLocalRuntimeConfigured: Bool { get }

    func expectedLocalModelURL(for model: PrivateAIRegisteredModel) -> URL
    func localModelPath(for model: PrivateAIRegisteredModel) -> String?
    func isModelInstalled(_ model: PrivateAIRegisteredModel) -> Bool
    func installedModelURLs(for model: PrivateAIRegisteredModel) -> [URL]
    func inactiveInstalledModelURLs(keeping model: PrivateAIRegisteredModel) -> [URL]
    func prepareModel(
        _ model: PrivateAIRegisteredModel,
        progressHandler: PrivateAIModelDownloadProgressHandler?
    ) async throws -> URL
    func modelUpdateStatus(_ model: PrivateAIRegisteredModel) async -> PrivateAIModelUpdateStatus
    func updateModel(
        _ model: PrivateAIRegisteredModel,
        progressHandler: PrivateAIModelDownloadProgressHandler?
    ) async throws -> PrivateAIModelUpdateToken
    func commitModelUpdate(_ token: PrivateAIModelUpdateToken) async
    func rollbackModelUpdate(_ token: PrivateAIModelUpdateToken) async
    func shouldHandleDictation(model: String) -> Bool
    /// True when the model was trained to read the text before the cursor
    /// and on screen, so dictation only captures them for that model.
    func readsDictationContext(model: String) -> Bool
    /// Formatting controls can work without reading the cursor or screen.
    func offersCleanupStyles(model: String) -> Bool
    /// Whether the model's installed copy writes a dictation up as an email (greeting, paragraphs, sign-off).
    func writesEmail(model: String) -> Bool
    /// Whether the model's current release brings email writing, installed or not.
    func offersEmail(model: String) -> Bool
    func status(for runtime: PrivateAIIntegrationService.RuntimeConfiguration) async -> PrivateAIStatus
    func loadedModelState() async -> PrivateAIIntegrationService.LoadedModelState?
    func residencySnapshot() async throws -> MeetingResidentModel?
    func restoreResidency(_ model: MeetingResidentModel) async throws
    func loadModel(_ model: PrivateAIRegisteredModel) async throws -> PrivateAIStatus
    func verifyModel(_ model: PrivateAIRegisteredModel) async throws -> PrivateAIStatus
    func prewarmDictation() async
    /// Wakes an already-loaded local model's GPU state asynchronously when dictation stops.
    func prepareDictationForStop() async
    /// Pins an already-loaded local model's Metal residency set without running GPU compute.
    func holdDictationResidency() async
    /// Feeds growing ASR partials so long dictations prefill incrementally while speaking.
    func prewarmDictationPartial(_ partialText: String) async
    func unloadCachedRuntime(reason: String) async
    func shutdownForTermination() async
    /// Loads the Edit Mode model ahead of its first request.
    func prewarmEdit() async
    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime: PrivateAIIntegrationService.RuntimeConfiguration,
        context: PrivateAIIntegrationService.AppContext,
        maxOutputTokens: Int
    ) async throws -> PrivateAIIntegrationService.EnhancementResult
    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime: PrivateAIIntegrationService.RuntimeConfiguration,
        context: PrivateAIIntegrationService.AppContext,
        maxOutputTokens: Int,
        streamHandler: PrivateAIStreamHandler?
    ) async throws -> PrivateAIIntegrationService.EnhancementResult
    func summarizeMeeting(_ transcript: String, style: String) async throws -> String
    /// `instructions` replaces the built-in guidance for a custom summary; `thinking` lets the
    /// model reason before it answers.
    func summarizeMeeting(_ transcript: String, style: String, instructions: String, thinking: Bool) async throws -> String
    func rewrite(
        _ inputText: String,
        systemPrompt: String,
        runtime: PrivateAIIntegrationService.RuntimeConfiguration,
        context: PrivateAIIntegrationService.AppContext
    ) async throws -> PrivateAIIntegrationService.EnhancementResult
}

extension PrivateAIIntegrationProviding {
    func summarizeMeeting(_: String, style _: String) async throws -> String {
        throw PrivateAIUnavailableError()
    }

    /// A provider that predates these arguments still summarizes the built-in types.
    func summarizeMeeting(_ transcript: String, style: String, instructions _: String, thinking _: Bool) async throws -> String {
        try await self.summarizeMeeting(transcript, style: style)
    }

    func residencySnapshot() async throws -> MeetingResidentModel? {
        // An older private bridge must not silently lose a loaded model on restoration.
        if let loaded = await self.loadedModelState(), loaded.state == .ready {
            throw MeetingModelResidencyError.unsupportedProvider
        }
        return nil
    }

    func restoreResidency(_: MeetingResidentModel) async throws {}

    func offersCleanupStyles(model: String) -> Bool {
        self.readsDictationContext(model: model)
    }

    func readsDictationContext(model _: String) -> Bool {
        false
    }

    func writesEmail(model _: String) -> Bool {
        false
    }

    func offersEmail(model _: String) -> Bool {
        false
    }

    func verifyModel(_ model: PrivateAIRegisteredModel) async throws -> PrivateAIStatus {
        try await self.loadModel(model)
    }

    func installedModelURLs(for model: PrivateAIRegisteredModel) -> [URL] {
        guard let path = self.localModelPath(for: model) else { return [] }
        return [URL(fileURLWithPath: path)]
    }

    func inactiveInstalledModelURLs(keeping _: PrivateAIRegisteredModel) -> [URL] {
        []
    }

    func prepareModel(_ model: PrivateAIRegisteredModel) async throws -> URL {
        try await self.prepareModel(model, progressHandler: nil)
    }

    func modelUpdateStatus(_: PrivateAIRegisteredModel) async -> PrivateAIModelUpdateStatus {
        PrivateAIModelUpdateStatus(state: .unavailable)
    }

    func updateModel(
        _: PrivateAIRegisteredModel,
        progressHandler _: PrivateAIModelDownloadProgressHandler?
    ) async throws -> PrivateAIModelUpdateToken {
        throw PrivateAIUnavailableError()
    }

    func commitModelUpdate(_: PrivateAIModelUpdateToken) async {}
    func rollbackModelUpdate(_: PrivateAIModelUpdateToken) async {}

    /// Best-effort, no-op by default. Backends that support prefix priming
    /// (the local FluidIntelligence bridge) override this to load and prime the
    /// dictation runtime ahead of the first request.
    func prewarmDictation() async {}

    func prepareDictationForStop() async {}

    func holdDictationResidency() async {}

    func prewarmDictationPartial(_: String) async {}

    func shutdownForTermination() async {
        await self.unloadCachedRuntime(reason: "termination")
    }

    func prewarmEdit() async {}

    nonisolated func enhanceDictation(
        _ inputText: String,
        runtime: PrivateAIIntegrationService.RuntimeConfiguration,
        context: PrivateAIIntegrationService.AppContext,
        maxOutputTokens: Int,
        streamHandler _: PrivateAIStreamHandler?
    ) async throws -> PrivateAIIntegrationService.EnhancementResult {
        try await self.enhanceDictation(
            inputText,
            runtime: runtime,
            context: context,
            maxOutputTokens: maxOutputTokens
        )
    }

    func rewrite(
        _: String,
        systemPrompt _: String,
        runtime _: PrivateAIIntegrationService.RuntimeConfiguration,
        context _: PrivateAIIntegrationService.AppContext
    ) async throws -> PrivateAIIntegrationService.EnhancementResult {
        throw PrivateAIUnavailableError()
    }
}

enum PrivateAIProviderRegistry {
    nonisolated(unsafe) static var feature: any PrivateAIProviderFeatureProviding = UnavailablePrivateAIProviderFeature()
    nonisolated(unsafe) static var integration: any PrivateAIIntegrationProviding = UnavailablePrivateAIIntegrationProvider()
}

private enum PrivateAIProviderBootstrap {
    static let installOnce: Void = {
        #if PRIVATE_AI_PROVIDER
        PrivateAIProviderBridge.install()
        #endif
    }()

    static func installIfAvailable() {
        _ = self.installOnce
    }
}

enum PrivateAIProviderFeature {
    nonisolated static var shared: any PrivateAIProviderFeatureProviding {
        PrivateAIProviderBootstrap.installIfAvailable()
        return PrivateAIProviderRegistry.feature
    }

    nonisolated static var displayName: String {
        let name = self.shared.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Private AI Provider" : name
    }

    nonisolated static func verificationFingerprint(for modelID: String) -> String {
        self.verificationFingerprint(
            for: modelID,
            backendPreference: UserDefaults.standard.string(forKey: SettingsStore.privateAIBackendPreferenceDefaultsKey)
        )
    }

    nonisolated static func verificationFingerprint(for modelID: String, backendPreference: String?) -> String {
        let backendPreference = backendPreference?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBackendPreference: String
        if let backendPreference,
           !backendPreference.isEmpty,
           let preference = SettingsStore.PrivateAIBackendPreference(rawValue: backendPreference)
        {
            normalizedBackendPreference = preference == .auto
                ? SettingsStore.PrivateAIBackendPreference.systemDefault.rawValue
                : preference.rawValue
        } else {
            // Keep fingerprint in sync with SettingsStore.privateAIBackendPreference default.
            normalizedBackendPreference = SettingsStore.PrivateAIBackendPreference.systemDefault.rawValue
        }
        return "private-ai-provider|\(modelID)|backend:\(normalizedBackendPreference)"
    }
}

enum PrivateFeatures {
    static var privateAIProvider: Bool {
        PrivateAIProviderFeature.shared.isAvailable
    }
}

enum PrivateAIModelRegistry {
    nonisolated static let featuredCleanupID = "fluid-1.2-splash"

    nonisolated static var defaultModelID: String {
        PrivateAIProviderFeature.shared.defaultModelID
    }

    nonisolated static var defaultModel: PrivateAIRegisteredModel {
        if let model = model(id: defaultModelID) {
            return model
        }
        return PrivateAIRegisteredModel.unavailable
    }

    nonisolated static func model(id: String) -> PrivateAIRegisteredModel? {
        PrivateAIProviderFeature.shared.model(id: id)
    }

    nonisolated static func canonicalModelID(for value: String) -> String? {
        PrivateAIProviderFeature.shared.canonicalModelID(for: value)
    }

    nonisolated static func modelIDs(includeDisabled _: Bool = false) -> [String] {
        PrivateAIProviderFeature.shared.modelIDs()
    }

    nonisolated static func modelIDs(for task: PrivateAIModelTask) -> [String] {
        PrivateAIProviderFeature.shared.modelIDs(for: task)
    }

    nonisolated static func recommendedModelID(for task: PrivateAIModelTask, on hardware: PrivateAIMacHardware) -> String? {
        PrivateAIProviderFeature.shared.recommendedModelID(for: task, on: hardware)
    }

    nonisolated static func localModelURL(for model: PrivateAIRegisteredModel, directoryURL: URL) -> URL {
        PrivateAIProviderFeature.shared.localModelURL(for: model, directoryURL: directoryURL)
    }
}

extension PrivateAIRegisteredModel {
    static let unavailable = PrivateAIRegisteredModel(
        displayName: "",
        detail: "",
        isEnabled: false,
        parameterCount: "",
        recommendedMemoryGB: nil,
        artifact: PrivateAIModelArtifact(
            identifier: "",
            filename: "",
            downloadURL: nil,
            sha256: nil,
            byteCount: nil,
            version: nil
        )
    )
}

private struct UnavailablePrivateAIProviderFeature: PrivateAIProviderFeatureProviding {
    let isAvailable = false
    let providerID = "__private_ai_provider__"
    let providerName = ""
    let promptSelectionID = "__PRIVATE_AI_PROVIDER__"
    let defaultModelID = ""
    let selectedModelDefaultsKey = "PrivateAIProviderSelectedModelID"
    let localModelPathDefaultsKey = "PrivateAIProviderLocalModelPath"
    let prefixCacheDefaultsKey = "PrivateAIProviderPrefixKVCacheEnabled"
    let boostDefaultsKey = "PrivateAIProviderBoostEnabled"
    let modelDirectoryName = "PrivateAIProvider"

    func modelIDs() -> [String] {
        []
    }

    func model(id _: String) -> PrivateAIRegisteredModel? {
        nil
    }

    func canonicalModelID(for _: String) -> String? {
        nil
    }

    func isKnownModelID(_: String) -> Bool {
        false
    }
}

struct UnavailablePrivateAIIntegrationProvider: PrivateAIIntegrationProviding {
    static let shared = Self()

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

/// Value-only residency evidence. A late completion from a retired runtime cannot mark its
/// replacement loaded, and a configured client is never mistaken for a loaded model.
nonisolated struct PrivateAIConfirmedResidency {
    private(set) var generation = UUID()
    private(set) var isResident = false

    mutating func reset() {
        self.generation = UUID()
        self.isResident = false
    }

    mutating func confirm(generation: UUID) {
        self.observe(isResident: true, generation: generation)
    }

    mutating func observe(isResident: Bool, generation: UUID) {
        guard generation == self.generation else { return }
        self.isResident = isResident
    }
}

/// Optional metadata returned by current private providers; older hosts need not display it.
struct PrivateAIReleaseHighlight: Equatable {
    var id: String
    var eyebrow: String
    var title: String
    var detail: String
    var action: String
    var releaseTitle: String
    var subtitle: String
}

struct PrivateAIBoostOption: Equatable {
    var title: String
    var detail: String
    var help: String
}
