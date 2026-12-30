import SwiftUI

struct FluidShimmerText: View {
    let text: String
    var font: Font?
    var baseColor: Color?
    var duration: TimeInterval = 2.0

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let resolvedFont = self.font ?? self.theme.typography.bodySmallStrong
        let peakColor = self.theme.palette.primaryText
        let resolvedBase = self.baseColor ?? peakColor.opacity(0.64)

        if self.reduceMotion {
            Text(self.text)
                .font(resolvedFont)
                .foregroundStyle(peakColor)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let cycle = max(self.duration, 0.1)
                let phase = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycle) / cycle
                let center = CGFloat(-0.2 + phase * 1.4)
                let leading = max(0, min(1, center - 0.22))
                let middle = max(0, min(1, center))
                let trailing = max(0, min(1, center + 0.22))

                Text(self.text)
                    .font(resolvedFont)
                    .foregroundStyle(
                        LinearGradient(
                            stops: [
                                .init(color: resolvedBase, location: 0),
                                .init(color: resolvedBase, location: leading),
                                .init(color: peakColor, location: middle),
                                .init(color: resolvedBase, location: trailing),
                                .init(color: resolvedBase, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
            .accessibilityLabel(Text(self.text))
        }
    }
}
