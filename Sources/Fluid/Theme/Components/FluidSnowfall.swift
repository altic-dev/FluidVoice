import AppKit
import Combine
import SwiftUI

enum SnowfallSeason {
    static func contains(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.month, .day], from: date)
        guard let month = day.month, let dayOfMonth = day.day else { return false }
        return (month == 12 && dayOfMonth >= 15) || (month == 1 && dayOfMonth < 15)
    }
}

/// Decorative snow behind a page, shown only in season.
struct FluidSnowfall: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var settings = SettingsStore.shared
    @State private var now = Date()

    private static let dayChanges = Publishers.MergeMany(
        [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
            .map { NotificationCenter.default.publisher(for: $0) }
    )
    .receive(on: DispatchQueue.main)

    var body: some View {
        ZStack {
            if self.settings.snowfallEnabled, !self.reduceMotion, SnowfallSeason.contains(self.now) {
                SnowfallLayers(color: NSColor(self.theme.look.snow))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: self.settings.snowfallEnabled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Cached pages miss day changes while they are out of the window.
        .onAppear { self.now = Date() }
        .onReceive(Self.dayChanges) { _ in self.now = Date() }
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
