import Foundation

/// Built-in library of Granola-compatible structured meeting note templates.
///
/// Section structures mirror Granola's exported `raw/templates.json` so summaries produced by
/// FluidVoice match Granola's scannable `### Heading` + crisp nested bullet + `### Next Steps` format.
nonisolated struct MeetingSummaryTemplate: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var granolaTemplateID: String?
    var title: String
    var description: String
    var sections: [String]
    var guidance: String

    static let defaultAuto = Self(
        id: "default",
        granolaTemplateID: "d457fe5c-5a69-4489-871a-c6a160828e5b",
        title: "Default / Auto",
        description: "Detailed topic summaries with crisp nested bullets and decisive next steps.",
        sections: [],
        guidance: "Organize the body into concise, descriptive `### <Topic Heading>` sections inferred from the conversation (typically 2 to 5 topic sections), using crisp nested bullets (`- ` and `  - `)."
    )

    static let oneOnOne = Self(
        id: "one_on_one",
        granolaTemplateID: "73d51b00-c2e0-4e2d-b787-369709ad7586",
        title: "1-on-1",
        description: "Concise, actionable 1:1 notes covering priorities, wins, blockers, feedback, and milestones.",
        sections: [
            "Top of Mind",
            "Updates & Wins",
            "Challenges & Blockers",
            "Mutual Feedback",
            "Next Milestone",
        ],
        guidance: "Focus on immediate priorities, progress, challenges, and personal feedback. Omit any section that was not discussed."
    )

    static let clientDiscovery = Self(
        id: "client_discovery",
        granolaTemplateID: "9858a0f9-d74f-4b92-9fb4-35b2a1345820",
        title: "Client Discovery",
        description: "Capture prospective client background, pain points, budget, timeline, and follow-up.",
        sections: [
            "Their Background",
            "Pain Points & Needs",
            "Questions & Concerns",
            "Budget & Timeline",
        ],
        guidance: "Pull out specific figures, technical constraints, and direct quotes from the client. Emphasize what the client said."
    )

    static let accountManagement = Self(
        id: "account_management",
        granolaTemplateID: "7494d82a-3129-4192-8b9c-1f22a79a0733",
        title: "Account Management",
        description: "Track client satisfaction, evolving needs, roadmap expansion, and retention risks.",
        sections: [
            "Current Product Use & Satisfaction",
            "Additional Needs & Pain Points",
            "Future Roadmap",
        ],
        guidance: "Highlight adoption patterns, expansion opportunities, support blockers, and any risks to client satisfaction or timeline."
    )

    static let allHands = Self(
        id: "all_hands",
        granolaTemplateID: "d11c7a03-ffcd-424a-9477-d4cec0aed82d",
        title: "All Hands",
        description: "Company-wide overview, strategic direction, team updates, and key announcements.",
        sections: [
            "Business Overview",
            "Strategic Direction",
            "Team Updates",
            "Key Announcements & Impact",
        ],
        guidance: "Capture metrics, strategic priorities, notable announcements, and cross-team updates concisely."
    )

    static let standup = Self(
        id: "standup",
        granolaTemplateID: "5d84c35b-5566-4a8a-b1ed-6e2648378c4a",
        title: "Standup",
        description: "Short, to-the-point daily standup notes per participant with blockers and sidebar items.",
        sections: [
            "Announcements",
            "Updates",
            "Sidebar",
        ],
        guidance: "Keep notes short and scannable. Under Updates, group bullets by participant with recent progress, current focus, and blockers."
    )

    static let technicalReview = Self(
        id: "technical_review",
        granolaTemplateID: nil,
        title: "Technical Review",
        description: "Architecture decisions, implementation trade-offs, risks, and engineering follow-ups.",
        sections: [
            "Architecture & Approach",
            "Trade-Offs & Decisions",
            "Risks & Open Questions",
            "Implementation Plan",
        ],
        guidance: "Preserve exact technical terms, file formats, APIs, performance numbers, and clear distinctions between agreed decisions and open questions."
    )

    static let builtIn: [MeetingSummaryTemplate] = [
        .defaultAuto,
        .oneOnOne,
        .clientDiscovery,
        .accountManagement,
        .allHands,
        .standup,
        .technicalReview,
    ]

    static func resolve(_ id: String?) -> MeetingSummaryTemplate {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return .defaultAuto
        }
        return Self.builtIn.first { $0.id == id || $0.granolaTemplateID == id } ?? .defaultAuto
    }
}
