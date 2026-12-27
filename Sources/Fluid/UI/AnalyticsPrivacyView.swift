import SwiftUI

struct AnalyticsPrivacyView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            self.sectionTitle("Daily usage")
            self.bullet("One ping tells us you used FluidVoice today.")

            self.sectionTitle("Detailed analytics")
            self.bullet("Which version of FluidVoice you use and what it runs on.")
            self.bullet("How often you use each feature and model.")
            self.bullet("Year in Review plays, where you stopped and which slides you opened to share.")
            self.bullet("Setup progress, model downloads and text insertion speed.")
            self.bullet("Beta versions also share performance stats and macOS version.")

            self.sectionTitle("Never included in analytics")
            self.bullet("Audio, transcripts, prompts, AI responses or commands.")
            self.bullet("App names, file paths or anything you type, select or copy.")

            FluidHairline()

            Text(self.contactInfoText)
                .font(.fluidSystem(size: 13))
                .foregroundStyle(self.theme.look.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var contactInfoText: AttributedString {
        var text = AttributedString(
            "Reports go to PostHog. Questions? Email reachus@fluidvoice.com or ask on GitHub."
        )

        if let emailRange = text.range(of: "reachus@fluidvoice.com") {
            text[emailRange].link = URL(string: "mailto:reachus@fluidvoice.com")
            text[emailRange].foregroundColor = self.theme.look.text
            text[emailRange].underlineStyle = .single
        }

        if let githubRange = text.range(of: "GitHub") {
            text[githubRange].link = URL(string: "https://github.com/altic-dev/FluidVoice")
            text[githubRange].foregroundColor = self.theme.look.text
            text[githubRange].underlineStyle = .single
        }

        return text
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.fluidSystem(size: 12, weight: .semibold))
            .foregroundStyle(self.theme.look.text)
            .padding(.top, 4)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•")
                .foregroundStyle(self.theme.look.secondaryText)
            Text(text)
                .font(.fluidSystem(size: 13))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }
}
