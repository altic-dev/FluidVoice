import SwiftUI

/// Where the dictation overlay shows, as two pictures of a screen: the notch at the top, or a panel near the bottom.
struct OverlayPositionPicker: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            self.option(.top, title: "Notch")
            self.option(.bottom, title: "Panel")
        }
        .fixedSize()
    }

    private static let cardWidth: CGFloat = 112

    private func option(_ position: SettingsStore.OverlayPosition, title: String) -> some View {
        let isSelected = self.settings.overlayPosition == position
        let look = self.theme.look
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            self.settings.overlayPosition = position
        } label: {
            VStack(spacing: self.theme.metrics.spacing.xs) {
                OverlayPositionThumbnail(
                    position: position,
                    size: self.settings.overlaySize,
                    appearance: self.settings.bottomOverlayAppearance
                )
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(look.edge, lineWidth: 1))
                    .padding(3)
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(self.theme.palette.accent, lineWidth: 2)
                            .opacity(isSelected ? 1 : 0)
                    }
                Text(title)
                    .fluidText(.label)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? look.text : look.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: Self.cardWidth)
        .accessibilityLabel(position == .top ? "Notch, top of screen" : "Panel, bottom of screen")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A small screen: a backdrop, a menu bar, and the overlay where it would appear.
private struct OverlayPositionThumbnail: View {
    @Environment(\.theme) private var theme
    let position: SettingsStore.OverlayPosition
    let size: SettingsStore.OverlaySize
    let appearance: BottomOverlayAppearance

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack(alignment: .top) {
                self.backdrop
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: height * 0.07)
                if self.position == .top {
                    self.notch(width: width, height: height)
                } else {
                    self.panel(width: width)
                        .frame(width: width, height: height * 0.86, alignment: .bottom)
                }
            }
        }
    }

    /// Theme surfaces with a soft wash of the accent, so the overlay reads as the subject.
    private var backdrop: some View {
        let look = self.theme.look
        return ZStack {
            LinearGradient(colors: [look.sheet, look.sidebar], startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [self.theme.palette.accent.opacity(0.35), .clear],
                center: .bottomTrailing,
                startRadius: 0,
                endRadius: 110
            )
            RadialGradient(
                colors: [look.text.opacity(0.08), .clear],
                center: .topLeading,
                startRadius: 0,
                endRadius: 90
            )
        }
    }

    private func notch(width: CGFloat, height: CGFloat) -> some View {
        let notchHeight = height * 0.13
        return HStack {
            Image(systemName: "waveform")
                .font(.fluidSystem(size: notchHeight * 0.5, weight: .semibold))
            Spacer(minLength: 0)
            OverlayPositionBars(count: 6, height: notchHeight * 0.45)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, notchHeight * 0.45)
        .frame(width: width * 0.42, height: notchHeight)
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: notchHeight * 0.45, bottomTrailingRadius: notchHeight * 0.45, style: .continuous)
                .fill(Color.black)
        )
    }

    /// The real overlay at the chosen size, scaled to fit. Smaller sizes take up less of the screen.
    private func panel(width: CGFloat) -> some View {
        let share: CGFloat = switch self.size {
        case .pill: 0.5
        case .small: 0.7
        case .medium: 0.86
        case .large: 0.92
        }
        let scale = width * share / BottomOverlayView.LayoutConstants.get(for: self.size).containerWidth
        return OverlayAppearanceSample(size: self.size, appearance: self.appearance)
            .fixedSize()
            .scaleEffect(scale, anchor: .bottom)
    }
}

/// A still waveform: quiet in the middle, louder at the end, like someone just started speaking.
private struct OverlayPositionBars: View {
    let count: Int
    let height: CGFloat

    var body: some View {
        HStack(spacing: self.height * 0.14) {
            ForEach(0..<self.count, id: \.self) { index in
                let progress = Double(index) / Double(max(1, self.count - 1))
                let level = 0.35 + 0.65 * abs(sin(progress * 5.2 + 0.4)) * (0.4 + 0.6 * progress)
                Capsule()
                    .frame(width: max(1.5, self.height * 0.16), height: self.height * level)
            }
        }
        .frame(height: self.height)
    }
}
