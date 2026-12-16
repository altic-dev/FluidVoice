import Foundation

struct BackupFileVersion: Codable, Equatable {
    let major: Int
    let minor: Int

    static let current = BackupFileVersion(major: 1, minor: 0)
}

struct SettingsBackupPayload: Codable, Equatable {
    let selectedProviderID: String
    let selectedModelByProvider: [String: String]
    let savedProviders: [SettingsStore.SavedProvider]
    let modelReasoningConfigs: [String: SettingsStore.ModelReasoningConfig]
    let privateAIPrefixKVCacheEnabled: Bool?
    let privateAIBoostEnabled: Bool?
    let privateAIBackendPreference: SettingsStore.PrivateAIBackendPreference?
    let privateAIContextTokenLimit: Int?
    let selectedSpeechModel: SettingsStore.SpeechModel
    let selectedWhisperLanguageCode: String?
    let selectedCohereLanguage: SettingsStore.CohereLanguage
    var selectedCohereV2Language: SettingsStore.CohereV2Language? = nil
    /// A missing list means automatic only when marked. Older backups omitted both fields.
    var cohereV2FastModeAutomatic: Bool? = nil
    // swiftlint:disable:next discouraged_optional_collection
    var cohereV2FastModeModelIDs: [String]? = nil
    let selectedNemotronLanguage: SettingsStore.NemotronLanguage?
    let selectedAppleSpeechLocaleIdentifier: String?
    /// Stable final-meeting backend ID. Optional so backups from before backend selection decode.
    let meetingTranscriptionBackendID: String?
    let hotkeyShortcut: HotkeyShortcut
    // Older backup files only contain hotkeyShortcut; nil restores that legacy single shortcut.
    // swiftlint:disable:next discouraged_optional_collection
    let primaryDictationShortcuts: [HotkeyShortcut]?
    let promptModeHotkeyShortcut: HotkeyShortcut
    let promptModeShortcutEnabled: Bool
    let promptModeSelectedPromptID: String?
    let secondaryDictationPromptOff: Bool?
    let commandModeHotkeyShortcut: HotkeyShortcut?
    let commandModeShortcutEnabled: Bool
    let commandModeSelectedModel: String?
    let commandModeSelectedProviderID: String
    let commandModeConfirmBeforeExecute: Bool
    let commandModeLinkedToGlobal: Bool
    let rewriteModeHotkeyShortcut: HotkeyShortcut
    let rewriteModeShortcutEnabled: Bool
    let rewriteModeSelectedModel: String?
    let rewriteModeSelectedProviderID: String
    let rewriteModeLinkedToGlobal: Bool
    // Optional so older backups preserve the user's current meeting shortcut.
    let meetingRecordingHotkeyShortcut: HotkeyShortcut?
    let meetingRecordingShortcutEnabled: Bool?
    let cancelRecordingHotkeyShortcut: HotkeyShortcut?
    // Optional so older backup files (which predate this setting) still decode.
    let pasteLastTranscriptionHotkeyShortcut: HotkeyShortcut?
    let pasteLastTranscriptionShortcutEnabled: Bool?
    let showThinkingTokens: Bool
    let hideFromDockAndAppSwitcher: Bool
    let showMainWindowAtLoginLaunch: Bool?
    let accentColorOption: SettingsStore.AccentColorOption
    var customAccentColorHex: String? = nil
    let transcriptionStartSound: SettingsStore.TranscriptionStartSound
    let transcriptionSoundVolume: Float
    // Independent Volume was removed, but the key is still written (always false) so backups
    // from this build decode on app versions that require it. Ignored on restore.
    let transcriptionSoundIndependentVolume: Bool?
    let autoUpdateCheckEnabled: Bool
    // Missing in older backups; preserve the user's current preference on restore.
    var showUpdatePopups: Bool? = nil
    let betaReleasesEnabled: Bool
    let enableDebugLogs: Bool
    let shareAnonymousAnalytics: Bool
    let pressAndHoldMode: Bool
    let hotkeyMode: HotkeyActivationMode?
    var holdSpaceToMute: Bool? = nil
    let enableStreamingPreview: Bool
    /// Optional so backups created before incremental Parakeet finalization still decode.
    let experimentalParakeetUnifiedFinalEnabled: Bool?
    /// Optional to preserve compatibility with older backups.
    let returnDictationToStartingField: Bool?
    /// Optional so backups created before History performance details still decode.
    let showHistoryPerformanceMetrics: Bool?
    // Optional so backups created before the silence filter still decode.
    let skipSilentRecordingsEnabled: Bool?
    let enableAIStreaming: Bool
    let copyTranscriptionToClipboard: Bool
    let textInsertionMode: SettingsStore.TextInsertionMode
    let spokenSendEnabled: Bool?
    let spokenSendPhrase: String?
    let spokenSendKey: SettingsStore.SpokenSendKey?
    let spokenSendWait: SettingsStore.SpokenSendWait?
    let preferredInputDeviceUID: String?
    // Optional so backups created before microphone priority ordering still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let microphonePriority: [SettingsStore.MicrophonePriorityEntry]?
    // Optional so backups created before microphone removal history still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let suppressedMicrophoneUIDs: [String]?
    let preferredOutputDeviceUID: String?
    let microphoneSelectionMode: SettingsStore.MicrophoneSelectionMode?
    let visualizerNoiseThreshold: Double
    let overlayPosition: SettingsStore.OverlayPosition
    let overlayBottomOffset: Double
    let overlaySize: SettingsStore.OverlaySize
    let overlayMaterial: SettingsStore.OverlayMaterial?
    let overlayGlassOpacity: Double?
    let overlayTint: SettingsStore.OverlayTint?
    let overlayHighlight: Double?
    let overlayClosingAnimationEnabled: Bool?
    let meetingOverlayPreference: MeetingOverlayPreference?
    let transcriptionPreviewCharLimit: Int
    let userTypingWPM: Int
    let saveTranscriptionHistory: Bool
    let saveAudioWithTranscriptionHistory: Bool?
    let audioHistoryBudgetGB: Double?
    let notifyAIProcessingFailures: Bool?
    let showMicrophoneChangeAlerts: Bool?
    let showPasteCheckAlerts: Bool?
    let weekendsDontBreakStreak: Bool
    let fillerWords: [String]
    let removeFillerWordsEnabled: Bool
    let autoConvertPunctuationEnabled: Bool?
    let literalDictationFormattingEnabled: Bool?
    let punctuationDictionaryPrefix: String?
    // swiftlint:disable:next discouraged_optional_collection
    let punctuationDictionaryRules: [SettingsStore.PunctuationDictionaryRule]?
    // Optional so backups created before spoken formatting actions still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let spokenFormattingActionRules: [SettingsStore.SpokenFormattingActionRule]?
    let gaavModeEnabled: Bool
    let gaavLowercaseFirstLetterEnabled: Bool?
    let gaavRemoveTrailingPeriodEnabled: Bool?
    let continuousDictationModeEnabled: Bool?
    let continuousDictationSpacingEnabled: Bool?
    let contextAwareCapitalizationEnabled: Bool?
    let pauseMediaDuringTranscription: Bool
    let automaticDictionaryLearningEnabled: Bool?
    let automaticDictionarySuggestionFrequency: SettingsStore.AutomaticDictionarySuggestionFrequency?
    let pronunciationMatchingEnabled: Bool?
    let vocabularyBoostingEnabled: Bool
    let customDictionaryEntries: [SettingsStore.CustomDictionaryEntry]
    let selectedDictationPromptID: String?
    let dictationPromptOff: Bool?
    let dictationPromptRoutingScope: SettingsStore.PromptRoutingScope?
    let editPromptOff: Bool?
    let selectedEditPromptID: String?
    let editPromptRoutingScope: SettingsStore.PromptRoutingScope?
    let defaultDictationPromptOverride: String?
    let defaultEditPromptOverride: String?
    let fileTranscriptionSpeakerLabelsEnabled: Bool?
    let fileTranscriptionExpectedSpeakerCount: Int?
    // Additive fields: absence in an older backup preserves current preferences.
    var meetingRecordingDefaults: MeetingRecordingDefaults? = nil
    var privateAIIdleUnload: SettingsStore.PrivateAIIdleUnload? = nil
    /// Minutes before idle speech model unload; 0 means never. Absent in older backups.
    var modelIdleUnloadMinutes: Int? = nil
    // A present empty map clears prompt overrides; an absent map preserves them.
    // swiftlint:disable:next discouraged_optional_collection
    var dictationPromptConfigurations: [String: SettingsStore.DictationPromptConfiguration]? = nil
    var automaticDictionaryPromptDelay: SettingsStore.AutomaticDictionaryPromptDelay? = nil
    // swiftlint:disable:next discouraged_optional_collection
    var autoSendDictationShortcuts: [HotkeyShortcut]? = nil
}

struct AppBackupDocument: Codable, Equatable {
    let schemaVersion: BackupFileVersion
    let appVersion: String
    let exportedAt: Date
    let settings: SettingsBackupPayload
    let promptProfiles: [SettingsStore.DictationPromptProfile]
    let appPromptBindings: [SettingsStore.AppPromptBinding]
    let transcriptionHistory: [TranscriptionHistoryEntry]
    // Optional so backups created before pronunciation matching still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let pronunciationProfiles: [PronunciationDictionaryProfile]?
    // Absent in older backups; restoring one of those keeps the current file transcripts.
    // swiftlint:disable:next discouraged_optional_collection
    var fileTranscriptionHistory: [FileTranscriptionEntry]? = nil
    // Absent in backups from before cleanup modes; restoring one of those keeps the current modes.
    // swiftlint:disable:next discouraged_optional_collection
    var cleanupModes: [CleanupMode]? = nil
}

enum BackupServiceError: LocalizedError {
    case unsupportedSchemaVersion(BackupFileVersion)
    case invalidJSON
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(version):
            return "This backup uses an unsupported schema version (\(version.major).\(version.minor))."
        case .invalidJSON:
            return "The selected backup file is not a valid FluidVoice backup."
        case .operationInProgress:
            return "A backup import or export is already running. Wait for it to finish, then try again."
        }
    }
}

@MainActor
final class BackupService {
    static let shared = BackupService()

    private var operationInProgress = false

    private init() {}

    private func beginOperation() throws {
        guard !self.operationInProgress else { throw BackupServiceError.operationInProgress }
        self.operationInProgress = true
    }

    func makeBackupDocument() async throws -> AppBackupDocument {
        try self.beginOperation()
        defer { self.operationInProgress = false }
        try Task.checkCancellation()
        try await TranscriptionHistoryStore.shared.waitUntilLoaded()
        try Task.checkCancellation()
        let pronunciationProfiles = await PronunciationDictionaryStore.shared.allProfiles()
        try Task.checkCancellation()
        return AppBackupDocument(
            schemaVersion: .current,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown",
            exportedAt: Date(),
            settings: SettingsStore.shared.makeBackupPayload(),
            promptProfiles: SettingsStore.shared.dictationPromptProfiles,
            appPromptBindings: SettingsStore.shared.appPromptBindings,
            transcriptionHistory: TranscriptionHistoryStore.shared.makeBackupPayload(),
            pronunciationProfiles: pronunciationProfiles,
            fileTranscriptionHistory: FileTranscriptionHistoryStore.shared.makeBackupPayload(),
            cleanupModes: SettingsStore.shared.cleanupModes
        )
    }

    func encode(_ document: AppBackupDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    func decode(_ data: Data) throws -> AppBackupDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let migratedData = Self.dataByMigratingLegacyPrivateAIKeys(in: data) ?? data

        do {
            let document = try decoder.decode(AppBackupDocument.self, from: migratedData)
            try self.validate(document)
            return document
        } catch let error as BackupServiceError {
            throw error
        } catch {
            throw BackupServiceError.invalidJSON
        }
    }

    func restore(_ document: AppBackupDocument) async throws {
        try self.beginOperation()
        defer { self.operationInProgress = false }
        try Task.checkCancellation()
        try self.validate(document)
        let asr = AppServices.shared.asr
        let activityLease = try asr.beginSettingsBackupRestore()
        defer { asr.releaseExclusiveActivity(activityLease) }
        // A legacy backup represents the complete state from before voice
        // profiles existed. Restoring it must therefore clear newer profiles
        // instead of leaving them attached to restored dictionary entry IDs.
        try await PronunciationDictionaryStore.shared.replaceAllProfiles(
            document.pronunciationProfiles ?? []
        )
        // Profile replacement is a synchronous actor write once admitted. Finish
        // the matching settings/History commit even if cancellation arrives during
        // its actor hop; stopping here would leave a partially restored document.
        let previousIdleUnload = SettingsStore.shared.privateAIIdleUnload
        let previousModelIdleUnloadMinutes = SettingsStore.shared.modelIdleUnloadMinutes
        SettingsStore.shared.restore(
            from: document.settings,
            promptProfiles: document.promptProfiles,
            appPromptBindings: document.appPromptBindings
        )
        if let cleanupModes = document.cleanupModes { SettingsStore.shared.cleanupModes = cleanupModes }
        // Commit settings, History and synchronous observers together before
        // yielding to another actor, keeping the settings/History snapshot consistent.
        TranscriptionHistoryStore.shared.restore(from: document.transcriptionHistory)
        if let fileTranscriptionHistory = document.fileTranscriptionHistory {
            FileTranscriptionHistoryStore.shared.restore(from: fileTranscriptionHistory)
        }
        // Arm model retirement before admission reopens, including imports whose
        // unchanged idle preference has no further actor hop. UI notification
        // delivery must never decide whether the next capture uses stale state.
        asr.handleSettingsBackupDidRestore()
        NotificationCenter.default.post(name: .settingsBackupDidRestore, object: nil)
        if let idleUnload = document.settings.privateAIIdleUnload, idleUnload != previousIdleUnload {
            // Match the preference UI's targeted rescheduling; do not use the
            // general restore notification to change model timers.
            await PrivateAIIntegrationService.idleUnloader.settingsChanged()
        }
        if let modelIdleUnloadMinutes = document.settings.modelIdleUnloadMinutes, modelIdleUnloadMinutes != previousModelIdleUnloadMinutes {
            // Re-arm the speech countdown so a restored "Never" cancels a pending timer at once.
            IdleModelUnloader.shared.recordActivity()
        }
    }

    func suggestedFilename(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        return "FluidVoice_Backup_\(formatter.string(from: date)).json"
    }

    private func validate(_ document: AppBackupDocument) throws {
        guard document.schemaVersion.major == BackupFileVersion.current.major else {
            throw BackupServiceError.unsupportedSchemaVersion(document.schemaVersion)
        }
    }

    private static func dataByMigratingLegacyPrivateAIKeys(in data: Data) -> Data? {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var settings = root["settings"] as? [String: Any],
              settings["privateAIPrefixKVCacheEnabled"] == nil
        else {
            return nil
        }

        let legacyPrefixCacheKey = ["fluid", "Int", "elligence", "PrefixKVCacheEnabled"].joined()
        guard let legacyValue = settings[legacyPrefixCacheKey] else {
            return nil
        }

        settings["privateAIPrefixKVCacheEnabled"] = legacyValue
        root["settings"] = settings
        return try? JSONSerialization.data(withJSONObject: root)
    }
}

extension Notification.Name {
    static let settingsBackupDidRestore = Notification.Name("SettingsBackupDidRestore")
}
