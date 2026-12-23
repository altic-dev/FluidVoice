import AppKit
import SwiftUI

/// Decorative snow behind a page, shown only in season.
struct FluidSnowfall: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var season = SnowfallSeason.shared

    var body: some View {
        ZStack {
            if self.settings.snowfallEnabled, !self.reduceMotion, self.season.isActive {
                SnowfallLayers(color: NSColor(self.theme.look.snow))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: self.settings.snowfallEnabled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SnowfallLayers: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context _: Context) -> SnowfallLayerView {
        SnowfallLayerView(color: self.color)
    }

    func updateNSView(_ view: SnowfallLayerView, context _: Context) {
        view.color = self.color
    }
}
