import SwiftUI

struct AnalyticsPrivacyView: View {
    @Environment(\.theme) private var theme
    @Environment(\.fluidPopupClose) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What we collect")
                        .font(.fluidSystem(size: 18, weight: .semibold))
                    Text("Turn off both switches to stop all analytics reports to PostHog.")
                        .font(.fluidSystem(size: 12))
                        .foregroundStyle(self.theme.look.secondaryText)
                }

                Spacer()

                Button("Done") { self.dismiss() }
                    .fluidAction()
            }

            FluidHairline().opacity(0.4)

            self.contactInfoView

            FluidHairline().opacity(0.4)

            FluidScrollView {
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
                }
                .padding(.vertical, 6)
            }
        }
        .padding(16)
        .frame(width: 520, alignment: .topLeading)
        .frame(minHeight: 0, idealHeight: 520, maxHeight: .infinity, alignment: .topLeading)
    }

    private var contactInfoView: some View {
        Text(self.contactInfoText)
            .font(.fluidSystem(size: 13))
            .foregroundStyle(.primary)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(self.theme.look.sheet)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(self.theme.look.edge.opacity(0.6), lineWidth: 1)
            )
    }

    private var contactInfoText: AttributedString {
        var text = AttributedString(
            "Questions? Email alticdev@gmail.com or ask on GitHub."
        )

        if let emailRange = text.range(of: "alticdev@gmail.com") {
            text[emailRange].link = URL(string: "mailto:alticdev@gmail.com")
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
