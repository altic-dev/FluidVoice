import SwiftUI

/// Shared presentation only: callers retain dismissal guards and all settings ownership.
struct FluidManagementSheet<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let subtitle: String
    let symbol: String
    var dismissDisabled = false
    var height: CGFloat = 650
    var usesFlatStyle = false
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if self.usesFlatStyle {
                HStack {
                    Text(self.title).fluidText(.detailTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    self.doneButton.fluidAction()
                }
                .padding(28)
                FluidHairline()
            } else {
                HStack(spacing: 16) {
                    Image(systemName: self.symbol)
                        .font(.fluidSystem(size: 24, weight: .medium))
                        .foregroundStyle(FluidBrandColors.blue)
                        .frame(width: 52, height: 52)
                        .background(FluidBrandColors.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(self.title).font(self.theme.typography.title)
                        Text(self.subtitle).font(self.theme.typography.body).foregroundStyle(self.theme.palette.secondaryText)
                    }
                    Spacer()
                    self.doneButton.fluidGlassAction()
                }
                .padding(28)
                Divider()
            }
            FluidScrollView {
                VStack(alignment: .leading, spacing: 20, content: self.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(28)
            }
        }
        .frame(width: 720, height: self.height)
        .background(self.usesFlatStyle ? self.theme.look.sheet : self.theme.palette.windowBackground)
        .tint(self.usesFlatStyle ? self.theme.look.text : FluidBrandColors.blue)
        .appTheme(self.theme)
    }

    private var doneButton: some View {
        Button("Done", action: self.close)
            .keyboardShortcut(.cancelAction)
            .disabled(self.dismissDisabled)
    }
}

/// A titled card of free-form rows, drawn like `FluidSettingsGroup` so the two sit side by side.
struct FluidManagementGroup<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FluidSettingsLayout.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            FluidGroupHeader(title: self.title)
            VStack(alignment: .leading, spacing: 16, content: self.content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(FluidSettingsLayout.rowInset)
                .fluidLit(self.theme.look.card, in: shape)
        }
    }
}

struct FluidManagementRow<Control: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var detail: String = ""
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 5) {
                Text(self.title).font(self.theme.typography.bodyStrong)
                if !self.detail.isEmpty {
                    Text(self.detail).font(self.theme.typography.caption).foregroundStyle(self.theme.palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            self.control()
        }
    }
}
