import SwiftUI

/// One model in onboarding's Advanced lists. Clicking it picks it; nothing downloads yet.
struct OnboardingModelRow: View {
    struct Ratings {
        /// Nil when a model hasn't been rated.
        let speed: Int?
        let accuracy: Int?
    }

    static let speedWidth: CGFloat = 48
    static let accuracyWidth: CGFloat = 64
    static let checkmarkWidth: CGFloat = 16

    @Environment(\.theme) private var theme
    let title: String
    let detail: String
    var logo: FluidModelLogo.Mark?
    var ratings: Ratings?
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: self.onSelect) {
            HStack(spacing: 12) {
                if let logo { FluidModelLogo(mark: logo) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(self.title)
                        .fluidText(.rowTitle)
                        .foregroundStyle(self.theme.look.text)
                    Text(self.detail)
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let ratings {
                    self.rating(ratings.speed, width: Self.speedWidth)
                    self.rating(ratings.accuracy, width: Self.accuracyWidth)
                }
                Image(systemName: "checkmark")
                    .font(.fluidSystem(size: 13, weight: .medium))
                    .foregroundStyle(self.theme.look.text)
                    .opacity(self.isSelected ? 1 : 0)
                    .frame(width: Self.checkmarkWidth)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, FluidSettingsLayout.rowInset)
            .frame(height: 56)
        }
        .fluidSelectableRow(isSelected: self.isSelected)
        .focusable(false)
        .accessibilityAddTraits(self.isSelected ? .isSelected : [])
    }

    private func rating(_ value: Int?, width: CGFloat) -> some View {
        Text(value.map(String.init) ?? "–")
            .fluidText(.value)
            .fluidMonospacedDigit()
            .foregroundStyle(self.theme.look.secondaryText)
            .frame(width: width, alignment: .trailing)
    }
}

/// A list of models with the picked one's download below it.
struct OnboardingModelColumn<Rows: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let purpose: String
    let systemImage: String
    var showsRatings = false
    /// Nil while the picked model isn't known yet.
    let pickedName: String?
    let status: OnboardingModelChoiceStatus
    let isLocked: Bool
    let onRetry: () -> Void
    let onCancel: () -> Void
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        FluidSettingsGroup(separated: false) {
            self.header
            FluidHairline()
            FluidScrollView {
                VStack(spacing: 0) { self.rows() }
                    .disabled(self.isLocked)
                    .opacity(self.status.isWorking ? 0.5 : 1)
            }
            FluidHairline()
            self.picked
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: self.systemImage)
                .font(.fluidSystem(size: 14, weight: .medium))
                .foregroundStyle(self.theme.look.canvas)
                .frame(width: 28, height: 28)
                .background(self.theme.look.text, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(self.title)
                    .fluidText(.itemTitle)
                    .foregroundStyle(self.theme.look.text)
                    .accessibilityAddTraits(.isHeader)
                Text(self.purpose)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if self.showsRatings {
                Group {
                    Text("Speed").frame(width: OnboardingModelRow.speedWidth, alignment: .trailing)
                    Text("Accuracy").frame(width: OnboardingModelRow.accuracyWidth, alignment: .trailing)
                }
                .help("Out of 100, for comparing models. Not measured accuracy.")
                Color.clear.frame(width: OnboardingModelRow.checkmarkWidth, height: 1)
            }
        }
        .fluidText(.label)
        .foregroundStyle(self.theme.look.tertiaryText)
        .padding(.horizontal, FluidSettingsLayout.rowInset)
        .frame(height: 64)
        .background(self.theme.look.surface)
    }

    /// Keeps one height in every state, so the list doesn't move.
    private var picked: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(self.pickedName ?? " ")
                    .fluidText(.rowTitle)
                    .foregroundStyle(self.theme.look.text)
                self.statusLine
                Group {
                    if case let .settingUp(.preparing(_, fraction)) = self.status {
                        FluidProgressBar(fraction: fraction, height: 4)
                    } else {
                        Color.clear
                    }
                }
                .frame(height: 4)
                .padding(.top, 4)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            switch self.status {
            case .settingUp(.preparing):
                Button("Cancel", action: self.onCancel)
                    .fluidAction()
                    .focusable(false)
                    .accessibilityLabel("Cancel \(self.title.lowercased()) download")
            case .settingUp(.failed):
                Button("Try again", action: self.onRetry)
                    .fluidAction()
                    .focusable(false)
            case .checking, .notNeeded, .needsDownload, .available, .cancelling, .settingUp(.ready):
                EmptyView()
            }
        }
        .padding(.horizontal, FluidSettingsLayout.rowInset)
        .frame(height: 68)
    }

    @ViewBuilder
    private var statusLine: some View {
        if case let .settingUp(.failed(message)) = self.status {
            FluidWarningLabel(message).help(message)
        } else {
            Text(self.status.text)
                .fluidText(.label)
                .fluidMonospacedDigit()
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }
}
