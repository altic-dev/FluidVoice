import SwiftUI

/// A row wraps between shortcuts, keeping the keys in each chord together.
struct OnboardingShortcutKeycaps: View {
    let shortcuts: [String]
    let isPressed: Bool
    let isListening: Bool

    @Environment(\.theme) private var theme

    /// The onboarding backdrop stays dark when the main window uses the light theme.
    private let look = AppTheme.Look.dark

    var body: some View {
        let spacing = self.theme.metrics.spacing
        let groups = self.shortcuts.map { ShortcutKeycaps.caps(for: $0, preservingModifierSides: true) }

        if groups.isEmpty {
            Text("No shortcut set")
                .font(self.theme.typography.bodySmallStrong)
                .foregroundStyle(self.look.secondaryText)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing.md) { self.shortcutGroups(groups) }
                FlowLayout(spacing: spacing.sm) { self.shortcutGroups(groups) }
                    .id(self.shortcuts)
            }
            .offset(y: self.isPressed ? spacing.xs : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Dictation shortcut")
            .accessibilityValue(self.shortcuts.joined(separator: " or "))
        }
    }

    private func shortcutGroups(_ groups: [[String]]) -> some View {
        ForEach(groups.indices, id: \.self) { index in
            HStack(spacing: self.theme.metrics.spacing.xs) {
                if index > 0 {
                    Text("or")
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.look.secondaryText)
                }
                ForEach(groups[index].indices, id: \.self) { key in
                    self.keycap(groups[index][key])
                }
            }
            .fixedSize()
        }
    }

    private func keycap(_ text: String) -> some View {
        let spacing = self.theme.metrics.spacing
        let shape = RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm)

        return Text(text)
            .font(self.theme.typography.bodySmallStrong)
            .foregroundStyle(self.look.text)
            .padding(.horizontal, spacing.xs)
            .frame(minWidth: spacing.xxl, minHeight: spacing.xxl + spacing.sm)
            .background(self.isListening ? self.look.selection : self.look.highlightFill, in: shape)
            .overlay(shape.strokeBorder(self.isListening ? self.look.highlight : self.look.edge))
    }
}
