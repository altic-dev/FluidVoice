import SwiftUI

/// A menu inside a `fluidPopover`: actions stacked on the pop-up card, split into groups by
/// `FluidMenuDivider`.
struct FluidMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            self.content()
        }
        .padding(6)
        .frame(minWidth: 240)
    }
}

/// One action in a `FluidMenu`, with the shared row hover and press. It closes its pop-up first,
/// so the action can open a sheet or another pop-up straight away; an item that opens a next step inside the
/// same pop-up keeps it open.
struct FluidMenuItem: View {
    let title: String
    let systemImage: String
    var closesMenu = true
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dismissFluidPopover) private var dismissPopover

    var body: some View {
        Button {
            if self.closesMenu { self.dismissPopover() }
            self.action()
        } label: {
            // A fixed icon column, as in the sidebar, so every title starts at the same edge.
            HStack(spacing: 8) {
                Image(systemName: self.systemImage)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(self.title)
            }
            .font(self.theme.typography.body)
            .foregroundStyle(self.isEnabled ? self.theme.look.text : self.theme.look.tertiaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.sm)
    }
}

/// The line between groups of actions in a `FluidMenu`.
struct FluidMenuDivider: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Rectangle()
            .fill(self.theme.look.divider)
            .frame(height: 1)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}
