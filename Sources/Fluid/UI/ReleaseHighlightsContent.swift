import Foundation

enum CohereFastModeCopy {
    static let speedup = "5×"
}

/// Edit this definition for each release. The renderer and acknowledgement logic stay unchanged.
struct ReleaseHighlightsContent {
    enum Destination { case meetings, dashboard, aiProviders, voiceEngine, cleanupModel, cleanupStyles }
    enum Preview { case speechModels, cleanupStyles, meeting }

    struct Feature: Identifiable {
        let id: String
        let preview: Preview
        let eyebrow: String
        let title: String
        let detail: String
        let action: String
        let destination: Destination
    }

    let release: String
    let title: String
    let subtitle: String
    static let iPhoneBetaURL = URL(string: "https://fluidvoice.com/ios/download")
    static let androidBetaURL = URL(string: "https://fluidvoice.com/android")
    let features: [Feature]

    static func current(hasPrivateAI: Bool) -> Self {
        let cleanup = Feature(
            id: "cleanup",
            preview: .cleanupStyles,
            eyebrow: hasPrivateAI ? "EXPERIMENTAL" : "DICTATION",
            title: hasPrivateAI ? "On-device cleanup" : "Cleanup styles",
            detail: hasPrivateAI
                ? "Clean up text in 16 languages. Your current model stays selected until you switch."
                : "Choose how much to tidy up your dictation in each app.",
            action: hasPrivateAI ? "Choose cleanup model" : "Explore cleanup styles",
            destination: hasPrivateAI ? .cleanupModel : .cleanupStyles
        )
        let speech = Feature(
            id: "speech-models",
            preview: .speechModels,
            eyebrow: "SPEECH & AI",
            title: "Compare speech models",
            detail: "Compare speed, accuracy and language support before you download a model.",
            action: "See speech models",
            destination: .voiceEngine
        )
        let fluidMeet = Feature(
            id: "fluidmeet",
            preview: .meeting,
            eyebrow: "FLUIDMEET",
            title: "Clearer speaker labels",
            detail: "When speakers change, the last words of a turn stay with the person who said them.",
            action: "Open FluidMeet",
            destination: .meetings
        )
        return Self(
            release: "1.6.16",
            title: hasPrivateAI ? "Meet Splash 1.2" : "Find your speech model",
            subtitle: hasPrivateAI
                ? "Try the new cleanup model in Speech & AI."
                : "Browse speech models and choose how your dictation is formatted.",
            features: [cleanup, speech, fluidMeet]
        )
    }
}
