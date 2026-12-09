import SwiftUI

struct ProviderDefaultButton: View {
    @Environment(\.theme) private var theme
    let isCurrent: Bool
    let isEnabled: Bool
    var usesFlatStyle = false
    let action: () -> Void

    var body: some View {
        if self.usesFlatStyle && self.isCurrent {
            Text("Default")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
                .help("Used by your main dictation shortcut. App-specific cleanup styles can override it.")
        } else if self.usesFlatStyle {
            self.defaultButton.fluidAction()
        } else {
            self.defaultButton.fluidGlassAction()
        }
    }

    private var defaultButton: some View {
        Button(action: self.action) {
            HStack(spacing: 6) {
                if self.isCurrent { Image(systemName: "checkmark.circle.fill") }
                Text(self.isCurrent ? "Current default" : "Set as default")
            }
        }
        .disabled(self.isCurrent || !self.isEnabled)
        .help(
            self.isCurrent ? "Used by your main dictation shortcut. App-specific cleanup styles can override it."
                : "Use this provider for your main dictation shortcut. Choose a model and complete setup first; verification is optional."
        )
    }
}

/// Grouping preserves caller layout and accessibility order on every supported macOS.
struct FluidGlassControlGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        self.content()
    }
}

extension View {
    func fluidGlassMenuAction() -> some View {
        self.menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(FluidActionStyle())
            .fixedSize(horizontal: true, vertical: false)
    }

    func fluidGlassAction(prominent: Bool = false, circular: Bool = false, tone: Color? = nil, spacious: Bool = false, quiet: Bool = false) -> some View {
        self.buttonStyle(FluidActionStyle(
            role: prominent ? .primary : .secondary,
            size: spacious ? .large : .regular,
            circular: circular,
            quiet: quiet && !prominent,
            tone: tone
        ))
        .fixedSize(horizontal: true, vertical: false)
    }
}

extension AppTheme.Metrics {
    /// Shared showcase geometry, separate from compact form rows.
    enum Showcase {
        static let pageMaxWidth: CGFloat = 1080
        static let sideCardMaxWidth: CGFloat = 240
        static let cardHeight: CGFloat = 320
        static let cardMaxWidth: CGFloat = 320
        static let cardRadius: CGFloat = 24
        static let stageHeight: CGFloat = 350
        static let metricWidth: CGFloat = 128
        static let compactMetricWidth: CGFloat = 112
    }
}
