import Combine
import Foundation

/// The one source for which seasonal theme is showing. Views observe `shared.current` instead of checking dates.
@MainActor
final class SeasonalTheme: ObservableObject {
    enum Kind {
        case snow
        case summer
    }

    static let shared = SeasonalTheme()

    /// Nil out of season.
    @Published private(set) var current: Kind?

    private var subscription: AnyCancellable?

    init(
        now: @escaping () -> Date = Date.init,
        timeZone: @escaping () -> TimeZone = { .current },
        notificationCenter: NotificationCenter = .default
    ) {
        self.current = Self.kind(on: now(), in: timeZone())
        self.subscription = Publishers.MergeMany(
            [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
                .map { notificationCenter.publisher(for: $0) }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            let current = Self.kind(on: now(), in: timeZone())
            guard let self, self.current != current else { return }
            self.current = current
        }
    }

    static func kind(on date: Date, in timeZone: TimeZone) -> Kind? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.month, .day], from: date)
        guard let month = day.month, let dayOfMonth = day.day,
              (month == 12 && dayOfMonth >= 15) || (month == 1 && dayOfMonth < 15)
        else { return nil }
        return SouthernTimeZones.contains(timeZone) ? .summer : .snow
    }
}
