import SwiftUI

extension View {
    /// Slides `page` over this one inside the same pop-up, instead of opening a second pop-up.
    /// This view stays alive underneath, so its drafts and scroll position survive the trip.
    func fluidSubpage<Page: View>(isPresented: Bool, @ViewBuilder page: @escaping () -> Page) -> some View {
        self.modifier(FluidSubpageModifier(isPresented: isPresented, page: page))
    }
}

private struct FluidSubpageModifier<Page: View>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPresented: Bool
    let page: () -> Page

    func body(content: Content) -> some View {
        ZStack {
            content
                .opacity(self.isPresented ? 0 : 1)
                // Also keeps the hidden page's keyboard shortcuts, such as Escape, from firing.
                .disabled(self.isPresented)
                .accessibilityHidden(self.isPresented)
            if self.isPresented {
                self.page()
                    .transition(self.reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(self.reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.3), value: self.isPresented)
    }
}

/// A subpage's title with the way back in front of it. Escape goes back too.
struct FluidSubpageHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    let backTitle: String
    var isBackDisabled = false
    let back: () -> Void

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            Button("Back to \(self.backTitle)", systemImage: "chevron.left", action: self.back)
                .labelStyle(.iconOnly)
                .fluidAction(size: .icon)
                .keyboardShortcut(.cancelAction)
                .disabled(self.isBackDisabled)
                .help("Back to \(self.backTitle)")
            Text(self.title)
                .fluidText(.detailTitle)
                .foregroundStyle(self.theme.look.text)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// Asks before a destructive action in the spot where its button was, instead of in an alert.
struct FluidInlineConfirmation: View {
    @Environment(\.theme) private var theme
    let message: String
    let confirmTitle: String
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            Text(self.message)
                .fluidText(.body)
                .foregroundStyle(self.theme.look.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Button(self.confirmTitle, role: .destructive, action: self.confirm).fluidAction(.destructive)
                // Where the first button was, so a double-click doesn't confirm.
                Button("Cancel", action: self.cancel).fluidAction()
            }
            .fixedSize()
        }
    }
}
