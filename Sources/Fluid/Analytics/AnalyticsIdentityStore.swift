import Foundation

nonisolated enum AnalyticsReport: String, Identifiable {
    case daily
    case detailed

    var id: Self {
        self
    }

    var store: AnalyticsIdentityStore {
        self == .daily ? .daily : .shared
    }

    var databaseName: String {
        self == .daily ? "active-days.sqlite3" : "analytics-v2.sqlite3"
    }
}

/// Each report has its own choice, ID and pending cleanup, including across restarts.
final nonisolated class AnalyticsIdentityStore: @unchecked Sendable {
    static let shared = AnalyticsIdentityStore()
    static let daily = AnalyticsIdentityStore(report: .daily)

    let report: AnalyticsReport
    private let enabledKey: String
    private let idKey: String
    private let purgeKey: String

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var currentID: String?
    private var pendingPurge: Bool

    private static let firstOpenKey = "AnalyticsFirstOpenAt"

    init(defaults: UserDefaults = .standard, report: AnalyticsReport = .detailed) {
        self.defaults = defaults
        self.report = report
        let legacyKey = "ShareAnonymousAnalytics"
        self.enabledKey = report == .daily ? "ShareDailyUsage" : legacyKey
        self.idKey = report == .daily ? "DailyUsageInstallID" : "AnalyticsAnonymousInstallID"
        self.purgeKey = report == .daily ? "DailyUsagePurgePending" : "AnalyticsPurgePending"
        // Snapshot the old choice once, before either switch can change independently.
        if report == .daily, defaults.object(forKey: self.enabledKey) == nil {
            defaults.set(defaults.object(forKey: legacyKey) == nil || defaults.bool(forKey: legacyKey), forKey: self.enabledKey)
        }
        let enabled = defaults.object(forKey: self.enabledKey) == nil || defaults.bool(forKey: self.enabledKey)
        self.pendingPurge = !enabled || defaults.bool(forKey: self.purgeKey)
        if enabled {
            if let existing = defaults.string(forKey: self.idKey), !existing.isEmpty {
                self.currentID = existing
            } else {
                self.currentID = self.newInstallID()
            }
        } else {
            defaults.removeObject(forKey: self.idKey)
        }
    }

    private func newInstallID() -> String {
        let id = UUID().uuidString
        self.defaults.set(id, forKey: self.idKey)
        return id
    }

    /// A fresh ID on re-enable also invalidates detached work from the previous session.
    var installID: String? {
        self.lock.withLock { self.currentID }
    }

    var needsPurge: Bool {
        self.lock.withLock { self.pendingPurge }
    }

    func setEnabled(_ enabled: Bool) {
        self.lock.withLock {
            guard enabled != (self.currentID != nil) else { return }
            // Persist cleanup before a rapid off/on or quit can leave old reports behind.
            if !enabled || self.pendingPurge {
                self.pendingPurge = true
                self.defaults.set(true, forKey: self.purgeKey)
            }
            self.defaults.set(enabled, forKey: self.enabledKey)
            if enabled {
                self.currentID = self.newInstallID()
            } else {
                self.currentID = nil
                self.defaults.removeObject(forKey: self.idKey)
            }
        }
    }

    func didPurge(for id: String?) {
        let isCurrent = self.lock.withLock {
            guard self.currentID == id else { return false }
            self.pendingPurge = false
            return true
        }
        guard isCurrent else { return }
        // Saving makes SwiftUI wait for the main thread, which may itself be waiting for the lock.
        if Thread.isMainThread {
            self.clearSavedPurge()
        } else {
            DispatchQueue.main.async { self.clearSavedPurge() }
        }
    }

    private func clearSavedPurge() {
        guard !self.needsPurge else { return }
        self.defaults.removeObject(forKey: self.purgeKey)
    }

    /// Returns whether this is the first recorded launch.
    @discardableResult
    func ensureFirstOpenRecorded() -> Bool {
        if self.defaults.object(forKey: Self.firstOpenKey) == nil {
            self.defaults.set(Date().timeIntervalSince1970, forKey: Self.firstOpenKey)
            return true
        }
        return false
    }

    var firstOpenAt: Date? {
        let timestamp = self.defaults.double(forKey: Self.firstOpenKey)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
}
