import SwiftUI

/// One provider is always the default, so its switch turns off only when another one turns on.
struct ProviderDefaultSwitch: View {
    let isCurrent: Bool
    let isEnabled: Bool
    var isLabelHidden = false
    let action: () -> Void

    var body: some View {
        Toggle("Use as default", isOn: Binding(get: { self.isCurrent }, set: { if $0 { self.action() } }))
            .fluidSwitch()
            .labelsVisibility(self.isLabelHidden ? .hidden : .automatic)
            .fluidText(.label)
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
