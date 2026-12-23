import Combine
import Foundation

/// The one source for whether it is snow season. Views observe `shared.isActive` instead of checking dates.
@MainActor
final class SnowfallSeason: ObservableObject {
    static let shared = SnowfallSeason()

    @Published private(set) var isActive: Bool

    private var subscription: AnyCancellable?

    init(now: @escaping () -> Date = Date.init, notificationCenter: NotificationCenter = .default) {
        self.isActive = Self.contains(now())
        self.subscription = Publishers.MergeMany(
            [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
                .map { notificationCenter.publisher(for: $0) }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            let isActive = Self.contains(now())
            guard let self, self.isActive != isActive else { return }
            self.isActive = isActive
        }
    }

    static func contains(_ date: Date, timeZone: TimeZone = .current) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.month, .day], from: date)
        guard let month = day.month, let dayOfMonth = day.day else { return false }
        return (month == 12 && dayOfMonth >= 15) || (month == 1 && dayOfMonth < 15)
    }
}
