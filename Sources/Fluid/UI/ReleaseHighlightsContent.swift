import Foundation

/// Edit this definition for each release. The renderer and acknowledgement logic stay unchanged.
struct ReleaseHighlightsContent {
    enum Destination { case meetings, dashboard, aiProviders, voiceEngine, cleanupStyles }
    enum Preview { case cohere, cleanupStyles, meeting }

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
    let officialSiteNotice: String
    let features: [Feature]

    static func current(hasPrivateAI: Bool) -> Self {
        let cohere = Feature(
            id: "cohere-v2",
            preview: .cohere,
            eyebrow: "NEW SPEECH MODELS",
            title: "Cohere v2 & Nano",
            detail: "Dictate in 14 languages on your Mac. It detects the language as you speak.",
            action: "Explore Speech & AI",
            destination: .voiceEngine
        )
        let cleanupStyles = Feature(
            id: "cleanup-styles",
            preview: .cleanupStyles,
            eyebrow: "CLEANUP STYLES",
            title: "Cleanup that fits each app",
            detail: hasPrivateAI
                ? "Set the cleanup and tone for your Work, Personal and Email apps and websites. Splash and Ripple can write emails."
                : "Give each dictation shortcut its own cleanup style, and send right after you dictate.",
            action: "Set up styles",
            destination: .cleanupStyles
        )
        let fluidMeet = Feature(
            id: "fluidmeet",
            preview: .meeting,
            eyebrow: "FLUIDMEET",
            title: "Names, notes and voices",
            detail: "Meetings get their names from Apple Calendar or the transcript. Take notes, and hear a speaker before naming them.",
            action: "Open FluidMeet",
            destination: .meetings
        )
        return Self(
            release: "1.6.14",
            title: "A fresh look. Smarter dictation.",
            subtitle: "Every screen is redesigned. Here’s what else is new.",
            officialSiteNotice: "**Help people find the real FluidVoice.** A site impersonating FluidVoice is appearing above us in search results, making it harder for people to find us. "
                + "Our official websites are [fluidvoice.com](https://fluidvoice.com) and [altic.dev/fluid](https://altic.dev/fluid). "
                + "If FluidVoice has helped you, please visit [fluidvoice.com](https://fluidvoice.com) and explore. Bookmark and share it to help others find the real app. Thank you for supporting us.",
            features: [cohere, cleanupStyles, fluidMeet]
        )
    }
}
