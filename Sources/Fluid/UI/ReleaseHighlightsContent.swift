import Foundation

enum CohereFastModeCopy {
    static let speedup = "5×"
}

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
        let dictation = Feature(
            id: "dictation",
            preview: .cleanupStyles,
            eyebrow: "DICTATION",
            title: "Less waiting",
            detail: hasPrivateAI
                ? "Text appears sooner after you release the shortcut, even with Fluid Intelligence cleanup on."
                : "Text appears sooner after you release the shortcut, even with AI cleanup on.",
            action: "Explore cleanup styles",
            destination: .cleanupStyles
        )
        let cohere = Feature(
            id: "cohere-v2",
            preview: .cohere,
            eyebrow: "FAST MODE",
            title: "Up to \(CohereFastModeCopy.speedup) faster",
            detail: "Speed up transcription with Cohere v2 or Nano on supported Macs. Fast mode uses more battery.",
            action: "Explore Speech & AI",
            destination: .voiceEngine
        )
        let fluidMeet = Feature(
            id: "fluidmeet",
            preview: .meeting,
            eyebrow: "FLUIDMEET",
            title: "Less background activity",
            detail: "Meeting detection does less work while idle. Recordings now show the right audio source.",
            action: "Open FluidMeet",
            destination: .meetings
        )
        return Self(
            release: "1.6.15",
            title: "From your voice to your app, faster",
            subtitle: "Pasting is more reliable in browsers and desktop apps.",
            officialSiteNotice: "**Help people find the real FluidVoice.** A site impersonating FluidVoice is appearing above us in search results, making it harder for people to find us. "
                + "Our official websites are [fluidvoice.com](https://fluidvoice.com) and [altic.dev/fluid](https://altic.dev/fluid). "
                + "If FluidVoice has helped you, please visit [fluidvoice.com](https://fluidvoice.com) and explore. Bookmark and share it to help others find the real app. Thank you for supporting us.",
            features: [dictation, cohere, fluidMeet]
        )
    }
}
