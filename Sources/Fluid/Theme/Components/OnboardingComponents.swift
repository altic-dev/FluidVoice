import AppKit
import SwiftUI

/// Where someone is in onboarding, counted from 1.
struct OnboardingProgress: Equatable {
    let step: Int
    let total: Int
}

/// One onboarding page: progress at the top, content fitted to the space, and the navigation buttons.
struct OnboardingPage<Content: View, Footer: View>: View {
    let progress: OnboardingProgress
    var contentWidth: CGFloat = 560
    var heightAnimation: Animation?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            OnboardingProgressHeader(progress: self.progress)
                .padding(.top, 28)

            OnboardingFittedContent(width: self.contentWidth, heightAnimation: self.heightAnimation) {
                self.content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 24)
            }

            self.footer()
                .padding(.horizontal, 40)
                .padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fluidCanvas()
    }
}

private struct OnboardingProgressHeader: View {
    @Environment(\.theme) private var theme
    let progress: OnboardingProgress

    var body: some View {
        VStack(spacing: 10) {
            Text("Step \(self.progress.step) of \(self.progress.total)")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)

            HStack(spacing: 6) {
                ForEach(1...self.progress.total, id: \.self) { step in
                    Capsule()
                        .fill(step <= self.progress.step ? self.theme.look.data : self.theme.look.divider)
                        .frame(width: 40, height: 4)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(self.progress.step) of \(self.progress.total)")
    }
}

struct OnboardingAppIcon: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: self.size, height: self.size)
            .accessibilityHidden(true)
    }
}
