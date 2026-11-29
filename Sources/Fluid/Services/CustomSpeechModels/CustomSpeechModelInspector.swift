import Foundation
import TranscribeCpp

/// What a GGUF speech model declares about itself, read once at import.
nonisolated struct CustomSpeechModelInspection: Equatable, Sendable {
    let architecture: String
    let languageCodes: [String]
    let supportsLanguageDetection: Bool
    let timestampGranularity: CustomSpeechModelTimestampGranularity
    var maxAudioMilliseconds: Int64 = 0
}

nonisolated enum CustomSpeechModelInspector {
    /// Loads the model through transcribe.cpp to read its declared capabilities. This loads the
    /// weights once, so callers run it off the main actor.
    static func inspect(_ url: URL) throws -> CustomSpeechModelInspection {
        try Transcribe.initBackends()
        let model = try Model(path: url.path)
        let capabilities = model.capabilities
        return CustomSpeechModelInspection(
            architecture: model.arch,
            languageCodes: capabilities.languages,
            supportsLanguageDetection: capabilities.supportsLanguageDetect,
            timestampGranularity: Self.granularity(capabilities.maxTimestampKind),
            maxAudioMilliseconds: capabilities.maxAudioMs
        )
    }

    static func granularity(_ kind: TimestampKind) -> CustomSpeechModelTimestampGranularity {
        switch kind {
        case .none: return .none
        // `.auto` resolves to the family's robust default, which is segment-level for Whisper.
        case .auto, .segment: return .segment
        case .word: return .word
        case .token: return .token
        }
    }
}
