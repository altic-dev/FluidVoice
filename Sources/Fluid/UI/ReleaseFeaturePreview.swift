import SwiftUI

/// Static product illustrations: no live user data, model loading, or recording work.
struct ReleaseFeaturePreview: View {
    let kind: ReleaseHighlightsContent.Preview
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            switch self.kind {
            case .cohere: self.cohere
            case .cleanupStyles: self.cleanupStyles
            case .meeting: self.meeting
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(self.theme.look.surface)
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(self.theme.look.edge, lineWidth: 1)
        }
        .foregroundStyle(self.theme.look.text)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var cohere: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Speech & AI", systemImage: "waveform")
                .font(.fluidSystem(size: 11, weight: .semibold))
            self.row("Cohere v2", detail: "14 languages", symbol: "sparkles")
            self.row("Cohere v2 Nano", detail: "Compact & fast", symbol: "bolt")
            self.row("Language", detail: "Auto-detect", symbol: "globe")
        }
    }

    private var cleanupStyles: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Cleanup Styles", systemImage: "slider.horizontal.3")
                .font(.fluidSystem(size: 11, weight: .semibold))
            self.row("Mail", detail: "Email", symbol: "envelope")
            self.row("Chat", detail: "Casual", symbol: "bubble.left")
            self.row("Docs", detail: "Organized", symbol: "doc.text")
        }
    }

    private var meeting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("FluidMeet", systemImage: "person.2.wave.2")
                .font(.fluidSystem(size: 11, weight: .semibold))
            self.row("Apple Calendar", detail: "Auto-named", symbol: "calendar")
            self.row("Notes", detail: "On each meeting", symbol: "note.text")
            self.row("Speaker samples", detail: "Tap to hear", symbol: "waveform.circle")
        }
    }

    private func row(_ name: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(self.theme.look.tileGlyph)
                .frame(width: 23, height: 23)
                .background(self.theme.look.quietFill, in: RoundedRectangle(cornerRadius: 6))
            Text(name).font(.fluidSystem(size: 10, weight: .medium))
            Spacer(minLength: 0)
            Text(detail)
                .font(.fluidSystem(size: 8))
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }
}
