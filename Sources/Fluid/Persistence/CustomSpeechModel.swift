import Foundation

/// The finest timestamp a custom model returns, read from the GGUF file at import.
nonisolated enum CustomSpeechModelTimestampGranularity: String, Codable, Sendable {
    case none, segment, word, token
}

/// A user-added GGUF speech model run by the bundled transcribe.cpp. Capabilities are read from
/// the file once at import, so selection and meeting routing never need to load the model.
nonisolated struct CustomSpeechModel: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var displayName: String
    /// File name inside `CustomSpeechModelLibrary.defaultDirectory`.
    let fileName: String
    /// Hugging Face file URL when the model was downloaded; nil for local imports.
    let sourceURL: URL?
    /// License reported by Hugging Face, shown as information only.
    let license: String?
    let architecture: String
    /// Declared language codes; empty means the model is language-agnostic.
    let languageCodes: [String]
    let supportsLanguageDetection: Bool
    let timestampGranularity: CustomSpeechModelTimestampGranularity
    let byteCount: Int64
    /// Longest audio one run accepts; nil or 0 means no limit. Optional so entries saved before
    /// this field existed still decode.
    var maxAudioMilliseconds: Int64? = nil

    /// Word-level timings are what meeting speaker attribution needs.
    var providesWordTimings: Bool {
        self.timestampGranularity == .word || self.timestampGranularity == .token
    }

    func supportsLanguage(_ code: String) -> Bool {
        self.languageCodes.isEmpty || self.languageCodes.contains(code)
    }

    /// Language passed to a run: the caller's choice, else the only declared language, else autodetect.
    func runLanguage(requested: String?) -> String? {
        if let requested { return requested }
        return self.languageCodes.count == 1 ? self.languageCodes[0] : nil
    }
}
