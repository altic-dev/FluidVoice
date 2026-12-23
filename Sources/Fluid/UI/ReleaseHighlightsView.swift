import SwiftUI

struct ReleaseHighlightsView: View {
    let canExplore: Bool
    let showsIllustrations: Bool
    let version: String
    let content: ReleaseHighlightsContent
    let onClose: (ReleaseHighlightsContent.Destination?) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("FLUIDVOICE \(self.version)")
                        .font(self.theme.typography.captionStrong)
                        .tracking(2)
                        .foregroundStyle(self.theme.look.secondaryText)
                    Text(self.content.title)
                        .font(.fluidSystem(size: 30, weight: .semibold))
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(self.content.subtitle)
                        .font(self.theme.typography.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                }
                Spacer()
                FluidCloseButton(title: "Close what’s new") { self.onClose(nil) }
                    .help("Close (Esc)")
            }
            ViewThatFits(in: .vertical) {
                self.details.fixedSize(horizontal: false, vertical: true)
                ScrollView { self.details }
            }
        }
        .padding(self.theme.metrics.spacing.xl)
        .frame(idealWidth: AppTheme.Look.releaseHighlightsWidth, maxWidth: AppTheme.Look.releaseHighlightsWidth)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.lg) {
                ForEach(self.content.features) { feature in
                    self.feature(feature)
                }
            }
            FluidHairline()
            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.lg) {
                ForEach(self.content.notes) { note in
                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                        Text(note.title)
                            .fluidText(.rowTitle)
                            .foregroundStyle(self.theme.look.text)
                        Text(note.detail)
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.theme.look.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            FluidHairline()
            self.mobileBeta
        }
        .frame(maxWidth: .infinity)
    }

    private var mobileBeta: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                Text("Get early access to FluidVoice on your phone")
                    .fluidText(.groupTitle)
                    .foregroundStyle(self.theme.look.text)
                Text("Use on-device dictation anywhere you type.")
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            FluidGlassControlGroup {
                if let url = ReleaseHighlightsContent.iPhoneBetaURL {
                    Link(destination: url) { Label("iPhone beta", systemImage: "arrow.up.right") }
                        .fluidAction()
                }
                if let url = ReleaseHighlightsContent.androidBetaURL {
                    Link(destination: url) { Label("Android beta", systemImage: "arrow.up.right") }
                        .fluidAction()
                }
            }
        }
    }

    private func feature(_ feature: ReleaseHighlightsContent.Feature) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if self.showsIllustrations {
                ReleaseFeaturePreview(kind: feature.preview)
                    .frame(height: AppTheme.Look.releaseIllustrationHeight)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: self.theme.metrics.corners.md))
                    .accessibilityHidden(true)
                    .padding(.bottom, self.theme.metrics.spacing.xl)
            }
            Text(feature.eyebrow)
                .font(.fluidSystem(size: 9, weight: .semibold))
                .tracking(1)
                .foregroundStyle(self.theme.look.secondaryText)
                .padding(.bottom, 8)
            Text(feature.title)
                .font(.fluidSystem(size: 17, weight: .semibold))
                .foregroundStyle(self.theme.look.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 10)
            Text(feature.detail)
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.theme.look.secondaryText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 68, alignment: .topLeading)
            FluidGlassControlGroup {
                Button(feature.action, systemImage: "arrow.up.right") { self.onClose(feature.destination) }
                    .fluidAction()
                    .disabled(!self.canExplore)
            }
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
