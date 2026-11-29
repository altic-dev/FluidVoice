import Foundation

/// The `fluidmeet` skill text. Shared with the `fluidvoice` tool so `fluidvoice skill` prints exactly
/// what the app's buttons install, for coding agents the app has no button for.
nonisolated enum FluidServeSkill {
    static let name = "fluidmeet"
    static let marker = "<!-- Installed by FluidVoice. Remove it in FluidVoice: FluidMeet settings > Integrations. -->"
    /// Markers written by earlier builds. A file carrying one is still ours, just out of date.
    static let earlierMarkers = ["<!-- Installed by FluidVoice. Remove it in FluidVoice: Settings > Experimental > Fluid Server. -->"]

    static func isOurs(_ text: String) -> Bool {
        ([self.marker] + self.earlierMarkers).contains { text.contains($0) }
    }

    /// The path as one shell word. Single quotes keep spaces, `$`, backticks and double quotes
    /// literal, so an oddly named app folder cannot change what a pasted command runs.
    static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A short message to paste into any coding agent. The agent runs the command and files the
    /// skill wherever it keeps skills or rules, so FluidVoice does not need to know that agent's layout.
    static func agentInstructions(toolPath: String) -> String {
        """
        Add a skill so you can read my FluidVoice meetings.

        Run this command. It prints a skill file:

        \(self.shellQuoted(toolPath)) skill

        Save the output as a skill named "\(self.name)" (a SKILL.md file in your skills folder). \
        If you do not use skill files, add the output to your rules or instructions file instead. \
        Then confirm where you saved it.
        """
    }

    static let publishedMarker = "<!-- Published by FluidVoice for the skills CLI. -->"
    static let installCommand = "npx skills add altic-dev/FluidVoice --skill fluidmeet -g -a claude-code codex -y"

    static func document(toolPath: String, bundle: Bundle? = .main) -> String? {
        guard let url = bundle?.url(forResource: "SKILL", withExtension: "md", subdirectory: self.name),
              let template = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }

        var document = template.replacingOccurrences(of: self.publishedMarker, with: self.marker)
        guard let start = document.range(of: "<!-- fluidvoice-cli:start -->"),
              let end = document.range(of: "<!-- fluidvoice-cli:end -->", range: start.upperBound..<document.endIndex)
        else { return nil }

        document.replaceSubrange(start.lowerBound..<end.upperBound, with: """
        Call the bundled helper by its full path:

        ```bash
        \(self.shellQuoted(toolPath)) meet list
        ```
        """)
        return document
    }
}
