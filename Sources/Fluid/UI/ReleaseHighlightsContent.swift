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

    struct Note: Identifiable {
        let title: String
        let detail: String
        var id: String { self.title }
    }

    let release: String
    let title: String
    let subtitle: String
    static let iPhoneBetaURL = URL(string: "https://fluidvoice.com/ios/download")
    static let androidBetaURL = URL(string: "https://fluidvoice.com/android")
    let features: [Feature]
    let notes: [Note]

    static func current(hasPrivateAI: Bool) -> Self {
        let cleanup = Feature(
            id: "cleanup",
            preview: .cleanupStyles,
            eyebrow: hasPrivateAI ? "EXPERIMENTAL" : "DICTATION",
            title: hasPrivateAI ? "On-device cleanup" : "Cleanup styles",
            detail: hasPrivateAI
                ? "Clean up dictation in 16 languages. You keep your current model until you switch."
                : "Choose how much to tidy up your dictation in each app.",
            action: hasPrivateAI ? "Choose cleanup model" : "Explore cleanup styles",
            destination: hasPrivateAI ? .cleanupModel : .cleanupStyles
        )
        let speech = Feature(
            id: "speech-models",
            preview: .speechModels,
            eyebrow: "SPEECH & AI",
            title: "Cohere v2 memory fix",
            detail: "Repeated dictation in Core ML mode no longer causes memory use to keep climbing.",
            action: "See speech models",
            destination: .voiceEngine
        )
        let fluidMeet = Feature(
            id: "fluidmeet",
            preview: .meeting,
            eyebrow: "FLUIDMEET",
            title: "Clearer speaker labels",
            detail: "See your next meeting and keep the last words of each turn with the right speaker.",
            action: "Open FluidMeet",
            destination: .meetings
        )
        return Self(
            release: "1.6.16",
            title: hasPrivateAI ? "Meet Splash 1.2" : "Find your speech model",
            subtitle: hasPrivateAI
                ? "Compare speech and cleanup models in Speech & AI."
                : "Browse speech models and choose how your dictation is formatted.",
            features: [cleanup, speech, fluidMeet],
            notes: [
                Note(title: "Your year out loud", detail: "Open Stats to see and share your dictation highlights."),
                Note(title: "“Send it” in Discord", detail: "If you click or type after choosing a chat, FluidVoice skips Send."),
                Note(title: "Analytics controls", detail: "Turning off analytics now stops daily usage reports too."),
            ]
        )
    }
}
