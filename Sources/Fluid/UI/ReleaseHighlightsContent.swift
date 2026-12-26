import Foundation

enum CohereFastModeCopy {
    static let speedup = "5×"
}

/// Edit this definition for each release. The renderer and acknowledgement logic stay unchanged.
struct ReleaseHighlightsContent {
    enum Destination { case meetings, dashboard, aiProviders, voiceEngine, cleanupModel, cleanupStyles }
    enum Preview { case speechModels, indic, cleanupStyles, meeting }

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
        var id: String {
            self.title
        }
    }

    let release: String
    let title: String
    let subtitle: String
    let features: [Feature]
    let notes: [Note]

    static func current(hasPrivateAI: Bool, supportsIndic: Bool = CPUArchitecture.isAppleSilicon) -> Self {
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
            preview: supportsIndic ? .indic : .speechModels,
            eyebrow: "SPEECH & AI",
            title: supportsIndic ? "Live Indic dictation" : "Compare speech models",
            detail: supportsIndic
                ? "See words as you speak in 26 Indian languages. Choose Native, Mixed or Roman."
                : "Compare speed, accuracy and supported languages before you download.",
            action: "See speech models",
            destination: .voiceEngine
        )
        let fluidMeet = Feature(
            id: "fluidmeet",
            preview: .meeting,
            eyebrow: "FLUIDMEET",
            title: "Pause and resume",
            detail: "Pause recording for a break, then resume without starting a new meeting.",
            action: "Open FluidMeet",
            destination: .meetings
        )
        return Self(
            release: "1.6.16",
            title: hasPrivateAI ? "Meet Splash 1.2" : "Find your speech model",
            subtitle: hasPrivateAI
                ? "Choose your cleanup model in Speech & AI."
                : "Browse speech models and choose how your dictation is formatted.",
            features: [cleanup, speech, fluidMeet],
            notes: [
                Note(title: "Your year out loud", detail: "See your 2026 highlights in Stats through January 14 if eligible."),
            ]
        )
    }
}
