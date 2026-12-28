import SwiftUI

/// The inside of a settings pop-up: title, Done and a scrolling page. As a subpage, set `backTitle`
/// to show a way back instead of Done. Callers keep the dismissal
/// guards and own the settings.
struct FluidManagementSheet<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    var backTitle: String?
    var dismissDisabled = false
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let backTitle {
                    FluidSubpageHeader(title: self.title, backTitle: backTitle, isBackDisabled: self.dismissDisabled, back: self.close)
                    Spacer()
                } else {
                    Text(self.title).fluidText(.detailTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: self.close)
                        .fluidAction()
                        .keyboardShortcut(.cancelAction)
                        .disabled(self.dismissDisabled)
                }
            }
            .padding(28)
            FluidHairline()
            FluidScrollView {
                VStack(alignment: .leading, spacing: 20, content: self.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(28)
            }
        }
        .tint(self.theme.look.text)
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
