import CryptoKit
import Foundation

/// Versioned, length-framed key/value encoding so arbitrary string fields cannot collide on
/// delimiters (`asr=a@b,lang=c` vs `asr=a,lang=b@c`). Values stay human-readable; no hashing.
/// Strings are canonicalized to precomposed form because Swift `==` treats canonically
/// equivalent Unicode as equal while raw UTF8 lengths differ.
nonisolated enum MeetingConfigFingerprintEncoding {
    static let version = 1

    static func encode(_ pairs: [(key: String, value: String)]) -> String {
        let framed = pairs.map { pair in
            let key = pair.key.precomposedStringWithCanonicalMapping
            let value = pair.value.precomposedStringWithCanonicalMapping
            return "\(key.utf8.count):\(key)=\(value.utf8.count):\(value)"
        }
        return (["v\(Self.version)"] + framed).joined(separator: ";")
    }
}

/// Immutable value snapshot of meeting post-processing ASR configuration. The pipeline builds it
/// once per attempt and the meeting preparation owner constructs a fixed provider from it, so an
/// active run never follows later dictation-setting changes.
nonisolated struct MeetingFinalProcessingConfiguration: Equatable {
    static let defaultASRModel = "fluid-parakeet-pro"
    static let defaultLanguageCode = "en"
    /// One shared immutable version keeps frozen requests and saved attempts consistent.
    static let defaultPipelineVersion = MeetingProcessingPipeline.pipelineVersion

    let asrModel: String
    /// Frozen custom entry when the attempt runs on a custom GGUF model, so resolving and building
    /// the provider never read live settings.
    let customSpeechModel: CustomSpeechModel?
    let languageCode: String
    let vocabularyBoostingEnabled: Bool
    let pronunciationMatchingEnabled: Bool
    let customDictionaryRewritingEnabled: Bool
    let customDictionaryEntries: [SettingsStore.CustomDictionaryEntry]
    private let dictionaryFingerprint: String
    let experimentalUnifiedFinalEnabled: Bool
    let diarizationFingerprint: String
    let pipelineVersion: Int

    init(
        asrModel: String? = nil,
        preferredASRModel: SettingsStore.SpeechModel? = nil,
        customSpeechModel: CustomSpeechModel? = nil,
        languageCode: String = Self.defaultLanguageCode,
        vocabularyBoostingEnabled: Bool = false,
        pronunciationMatchingEnabled: Bool = false,
        customDictionaryRewritingEnabled: Bool = false,
        customDictionaryEntries: [SettingsStore.CustomDictionaryEntry] = [],
        experimentalUnifiedFinalEnabled: Bool = false,
        diarizationFingerprint: String = MeetingProcessingCheckpoint.currentDiarizationFingerprint,
        pipelineVersion: Int = Self.defaultPipelineVersion
    ) {
        if let asrModel {
            self.asrModel = asrModel
            self.customSpeechModel = customSpeechModel
        } else if let customSpeechModel, MeetingProviderOptions.isMeetingCapable(customSpeechModel, languageCode: languageCode) {
            self.asrModel = MeetingProviderOptions.customASRModelPrefix + customSpeechModel.id.uuidString
            self.customSpeechModel = customSpeechModel
        } else {
            self.asrModel = MeetingProviderOptions.preferredModel(for: languageCode, selected: preferredASRModel).rawValue
            self.customSpeechModel = nil
        }
        self.languageCode = languageCode
        self.vocabularyBoostingEnabled = vocabularyBoostingEnabled
        self.pronunciationMatchingEnabled = pronunciationMatchingEnabled
        self.customDictionaryRewritingEnabled = customDictionaryRewritingEnabled
        self.customDictionaryEntries = customDictionaryRewritingEnabled ? customDictionaryEntries : []
        // Resume identity must change with rule content without persisting private dictionary text.
        let dictionaryIdentity = MeetingConfigFingerprintEncoding.encode(self.customDictionaryEntries.flatMap { entry in
            [("id", entry.id.uuidString), ("replacement", entry.replacement)]
                + entry.triggers.map { ("trigger", $0) }
                + (entry.caseSensitive ? [("caseSensitive", "true")] : [])
        })
        self.dictionaryFingerprint = SHA256.hash(data: Data(dictionaryIdentity.utf8)).map { String(format: "%02x", $0) }.joined()
        self.experimentalUnifiedFinalEnabled = experimentalUnifiedFinalEnabled
        self.diarizationFingerprint = diarizationFingerprint
        self.pipelineVersion = pipelineVersion
    }

    /// Identity of this inert configuration snapshot only. It does not by itself prove the runtime
    /// enforced these options; resumability may rely on it only once processing fully applies them.
    var identityFingerprint: String {
        MeetingConfigFingerprintEncoding.encode([
            // A file restored into the same custom entry may hold different weights. Built-in
            // models keep their exact previous fingerprint so saved checkpoints still resume.
            ("asr", self.customSpeechModel.map { "\(self.asrModel)@\($0.byteCount)" } ?? self.asrModel),
            ("lang", self.languageCode),
            ("vocabBoost", String(self.vocabularyBoostingEnabled)),
            ("pronunciationMatch", String(self.pronunciationMatchingEnabled)),
            ("dictionaryRewrite", String(self.customDictionaryRewritingEnabled)),
            ("dictionaryRules", self.dictionaryFingerprint),
            ("unifiedFinal", String(self.experimentalUnifiedFinalEnabled)),
            ("diarizer", self.diarizationFingerprint),
            ("pipeline", String(self.pipelineVersion)),
        ])
    }
}

/// Languages a finished meeting can be transcribed in again: Parakeet's set plus those of
/// installed custom models that return word timings. Which engine runs is decided per attempt.
enum MeetingRetranscriptionLanguage {
    static func canonicalCode(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MeetingLanguageSupport.selectableLanguageIDs(customModels: MeetingLanguageSupport.availableCustomModels)
            .contains(code)
        else { return nil }
        return code
    }

    static var choices: [VoiceEngineLanguage] {
        MeetingLanguageSupport.selectableLanguages(customModels: MeetingLanguageSupport.availableCustomModels)
    }

    /// Works for any saved language, including one whose custom model was removed.
    static func displayName(for languageCode: String) -> String {
        VoiceEngineLanguageCatalog.displayName(forLanguageID: languageCode)
    }

    /// Explicit redo can refresh saved replacements in the same language. Recovery suggestions
    /// still distinguish a failed language change from an ordinary retry.
    static func canRetranscribe(selection: String, currentLanguageCode: String, allowsSameLanguage: Bool = false) -> Bool {
        guard let code = canonicalCode(selection) else { return false }
        return allowsSameLanguage || code != currentLanguageCode
    }

    /// The language an empty meeting should try again. Use the latest attempt that recorded a
    /// language, pending or failed. A later recovery attempt with no language must not hide that
    /// request, and an older failure must not replace a newer one.
    static func failedAttemptLanguage(for session: MeetingSession) -> String? {
        guard session.transcriptSegments.isEmpty,
              let language = session.processingAttempts.last(where: { $0.languageCode != nil })?.languageCode,
              canRetranscribe(selection: language, currentLanguageCode: session.languageCode)
        else { return nil }
        return Self.canonicalCode(language)
    }
}

/// Inert value snapshot of live-caption ASR configuration. Live captions do no diarization.
nonisolated struct MeetingLiveCaptionsConfiguration: Equatable {
    static let defaultModelRepositoryID = "FluidInference/parakeet-realtime-eou-120m-coreml"
    static let defaultModelVariant = "160ms"
    /// Branch selected by the current loader; source pins no resolved HF commit, so this is the
    /// loader default, not a revision pin.
    static let defaultModelRevision = "main"
    static let defaultChunkSizeMilliseconds = 160
    static let defaultLanguageCode = "en"

    let modelRepositoryID: String
    let modelVariant: String
    let modelRevision: String
    let chunkSizeMilliseconds: Int
    let languageCode: String

    init(
        modelRepositoryID: String = Self.defaultModelRepositoryID,
        modelVariant: String = Self.defaultModelVariant,
        modelRevision: String = Self.defaultModelRevision,
        chunkSizeMilliseconds: Int = Self.defaultChunkSizeMilliseconds,
        languageCode: String = Self.defaultLanguageCode
    ) {
        self.modelRepositoryID = modelRepositoryID
        self.modelVariant = modelVariant
        self.modelRevision = modelRevision
        self.chunkSizeMilliseconds = chunkSizeMilliseconds
        self.languageCode = languageCode
    }

    var identityFingerprint: String {
        MeetingConfigFingerprintEncoding.encode([
            ("modelRepo", self.modelRepositoryID),
            ("modelVariant", self.modelVariant),
            ("revision", self.modelRevision),
            ("revisionState", "unresolved"),
            ("chunkMs", String(self.chunkSizeMilliseconds)),
            ("lang", self.languageCode),
            ("diarizer", "none"),
        ])
    }
}
