import AppKit
import Combine
import Foundation
import UserNotifications

/// Keep the pending upgrade across interrupted launches. A terminal decision precedes delivery.
struct YearReviewCampaign {
    let defaults: UserDefaults
    let year: Int
    var key: String {
        "yearReview.invitation.\(self.year)"
    }

    private let versionKey = "yearReview.latestVersion"

    func prepare(version: String, build: String, fresh: Bool, available: Bool) -> Bool {
        guard !version.isEmpty else { return false }
        let current = ReleaseHighlightsPolicy.updateID(version: version, build: build)
        let previous = self.defaults.string(forKey: self.versionKey)
            ?? self.defaults.stringArray(forKey: ReleaseHighlightsPolicy.seenKey)?.last
        let order = previous?.compare(current, options: .numeric)
        guard order != .orderedDescending else { return false }
        self.defaults.set(current, forKey: self.versionKey)
        guard available else { return false }
        if fresh {
            self.finish()
            return false
        }
        if let decision = self.defaults.string(forKey: self.key) { return decision == "pending" }
        // A returning installation may predate the release-highlights ledger. Its first
        // launch with this feature is the upgrade, even without a previous version string.
        if let previous {
            guard previous.first?.isNumber == true, previous != version, order == .orderedAscending else { return false }
        }
        self.defaults.set("pending", forKey: self.key)
        return true
    }

    @discardableResult func finish() -> Bool {
        let pending = self.defaults.string(forKey: self.key) == "pending"
        self.defaults.set("finished", forKey: self.key)
        return pending
    }
}

struct YearReviewRequest: Equatable {
    let year: Int
    let source: AnalyticsReviewSource
}

@MainActor
final class YearReviewInvitation: ObservableObject {
    static let shared = YearReviewInvitation()
    @Published private(set) var permissionYear: Int?
    @Published var bannerYear: Int?
    @Published var request: YearReviewRequest?
    private var observations = Set<AnyCancellable>()
    private var availability: AnyCancellable?
    private var delivery: Task<Void, Never>?

    private init() {}

    func prepare(fresh: Bool) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        self.availability = StatsSnapshotStore.shared.$snapshot
            .compactMap { $0?.yearReview.map { Calendar.current.startOfDay(for: $0.period.now) } }
            .removeDuplicates()
            .sink { _ in AnalyticsService.shared.recordReview(.available) }

        let period = ReviewPeriod(now: Date(), calendar: .current)
        let campaign = YearReviewCampaign(defaults: .standard, year: period.year)
        let shouldOffer = campaign.prepare(
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
            fresh: fresh,
            available: period.isAvailable
        )

        // macOS can retain a delivered notification while the app is closed.
        let previous = YearReviewCampaign(defaults: .standard, year: period.year - 1)
        if previous.defaults.string(forKey: previous.key) != nil {
            NotificationService.removeYearReview(identifier: previous.key)
        }
        guard campaign.defaults.string(forKey: campaign.key) != nil else { return }
        guard period.isAvailable else {
            self.consume(year: period.year)
            return
        }

        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    if ReviewPeriod.currentYear != period.year { self?.consume(year: period.year) }
                }.store(in: &self.observations)
        }
        if shouldOffer {
            // Authorized users get the system notification even on a menu-bar-only launch.
            // Only a permission prompt needs to wait for a free, active app window.
            self.delivery = Task {
                let permission = await NotificationService.permission()
                guard !Task.isCancelled else { return }
                if permission == .undetermined {
                    self.permissionYear = period.year
                } else {
                    await self.offer(year: period.year, permission: permission)
                }
            }
        }
        TranscriptionHistoryStore.shared.loadedEntriesPublisher
            .first(where: \.isEmpty).sink { [weak self] _ in self?.consume(year: period.year) }
            .store(in: &self.observations)
    }

    func requestPermissionIfNeeded(year: Int) {
        guard self.permissionYear == year else { return }
        self.permissionYear = nil
        // The system dialog can deactivate the window and cancel its SwiftUI task.
        self.delivery = Task { await self.offer(year: year, permission: .undetermined) }
    }

    private func offer(year: Int, permission: NotificationService.Permission) async {
        // The initial empty array is not authoritative until disk history finishes loading.
        for await _ in TranscriptionHistoryStore.shared.loadedEntriesPublisher.values {
            break
        }
        guard !Task.isCancelled else { return }
        let stats = StatsSnapshotStore.shared
        let owner = UUID()
        stats.activate(owner)
        defer { stats.deactivate(owner) }
        for await snapshot in stats.$snapshot.values {
            guard !stats.isUpdating, let snapshot else { continue }
            guard !Task.isCancelled else { return }
            guard snapshot.yearReview?.period.year == year, ReviewPeriod.currentYear == year else {
                self.consume(year: year)
                return
            }
            let permitted = permission == .undetermined ? await NotificationService.requestPermission(options: [.alert]) : permission == .granted
            guard !Task.isCancelled, ReviewPeriod.currentYear == year else { return }
            let campaign = YearReviewCampaign(defaults: .standard, year: year)
            guard campaign.finish() else { return }
            let content = NotificationService.yearReviewContent(year: year)
            let delivered = permitted ? await NotificationService.send(content, identifier: campaign.key) : false
            if Task.isCancelled || ReviewPeriod.currentYear != year {
                NotificationService.removeYearReview(identifier: campaign.key)
            } else if !delivered {
                self.bannerYear = year
            }
            return
        }
    }

    func consume(year: Int) {
        self.delivery?.cancel()
        self.observations.removeAll()
        let campaign = YearReviewCampaign(defaults: .standard, year: year)
        campaign.finish()
        self.permissionYear = nil
        self.bannerYear = nil
        self.request = nil
        NotificationService.removeYearReview(identifier: campaign.key)
    }
}
