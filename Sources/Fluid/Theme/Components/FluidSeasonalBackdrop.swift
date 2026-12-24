import AppKit
import SwiftUI

/// Decorative snow or sunlight behind a page, shown only in season.
struct FluidSeasonalBackdrop: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var season = SeasonalTheme.shared

    var body: some View {
        ZStack {
            if self.settings.seasonalThemeEnabled, !self.reduceMotion {
                switch self.season.current {
                case .snow:
                    SeasonalParticles(style: .snow, color: NSColor(self.theme.look.snow))
                        .transition(.opacity)
                case .summer:
                    ZStack {
                        Sunlight(color: NSColor(self.theme.look.sun))
                        SeasonalParticles(style: .sunMotes, color: NSColor(self.theme.look.sun))
                    }
                    .transition(.opacity)
                case nil:
                    EmptyView()
                }
            }
        }
        .animation(.easeOut(duration: 0.3), value: self.settings.seasonalThemeEnabled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SeasonalParticles: NSViewRepresentable {
    let style: SeasonalParticlesView.Style
    let color: NSColor

    func makeNSView(context _: Context) -> SeasonalParticlesView {
        SeasonalParticlesView(style: self.style, color: self.color)
    }

    func updateNSView(_ view: SeasonalParticlesView, context _: Context) {
        view.color = self.color
    }
}

private struct Sunlight: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context _: Context) -> SunlightLayerView {
        SunlightLayerView(color: self.color)
    }

    func updateNSView(_ view: SunlightLayerView, context _: Context) {
        view.color = self.color
    }
}
