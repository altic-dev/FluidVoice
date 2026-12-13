import AppKit
import Combine
import Foundation

/// Event-driven and memory-only. Watching while the overlay is hidden catches A → B → A.
final class DictationAppSession: @unchecked Sendable {
    static let shared = DictationAppSession()
    private let lock = NSLock()
    private var state = ForegroundAppOverride<SettingsStore.DictationPromptSelection>()
    /// The site in the browser's front tab, read while the user speaks, for the app it was read in.
    private var website: (appID: String, host: String)?
    private var websiteRead = 0
    /// Its own reader, so a browser that stops answering here never blocks FluidMeet's reads, or the reverse.
    @MainActor private static let tabReader = AXBrowserTabReader()
    private var observer: NSObjectProtocol?
    private var mainWindowObserver: NSObjectProtocol?
    var appID: String? {
        self.lock.withLock { self.state.appID }
    }

    @MainActor
    func start() {
        guard self.observer == nil else { return }
        self.activate(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        self.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let appID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { self?.activate(appID) }
        }
        self.mainWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let window = notification.object as? NSWindow, !(window is NSPanel) else { return }
            MainActor.assumeIsolated { self?.activate(Bundle.main.bundleIdentifier, isMainWindow: true) }
        }
    }

    @MainActor
    func activate(_ appID: String?, isMainWindow: Bool? = nil) {
        // Our nonactivating overlay/popover must not end the target app's visit.
        let mainWindowFocused = isMainWindow ?? (NSApp.keyWindow != nil && !(NSApp.keyWindow is NSPanel))
        if appID == Bundle.main.bundleIdentifier, !mainWindowFocused { return }
        let changed = self.lock.withLock {
            let changed = self.state.activate(appID)
            if changed { self.website = nil }
            return changed
        }
        if changed { SettingsStore.shared.objectWillChange.send() }
    }

    /// Starts reading the site in a browser's front tab when dictation starts, so the site's mode is known by the
    /// time it stops and the stop never waits on Accessibility. A newer read, an app switch or a failed read leaves
    /// no site, and the browser's own mode applies.
    @MainActor
    func readWebsite(appID: String, processID: pid_t) {
        let read = self.lock.withLock { () -> Int in
            self.website = nil
            self.websiteRead += 1
            return self.websiteRead
        }
        guard WebBrowsers.contains(appID) else { return }
        Task { @MainActor in
            let host = await Self.tabReader.frontmostTabURL(bundleIdentifier: appID, processID: processID)?.host
            self.lock.withLock {
                guard self.websiteRead == read, self.state.appID == appID, let host, !host.isEmpty else { return }
                self.website = (appID, host)
            }
        }
    }

    /// The site read for this app's front tab, if the dictation is in that browser.
    func website(for appID: String?) -> String? {
        guard let appID else { return nil }
        return self.lock.withLock {
            guard let website = self.website, website.appID.caseInsensitiveCompare(appID) == .orderedSame else { return nil }
            return website.host
        }
    }

    /// Tests and previews set the site directly.
    func setWebsiteForTesting(_ host: String?, appID: String) {
        self.lock.withLock {
            _ = self.state.activate(appID)
            self.website = host.map { (appID, $0) }
        }
    }

    @MainActor
    func select(_ selection: SettingsStore.DictationPromptSelection, slot: SettingsStore.DictationShortcutSlot, appID: String?) {
        guard let appID else { return }
        self.lock.withLock { self.state.select(selection, slot: slot.rawValue, appID: appID) }
        SettingsStore.shared.objectWillChange.send()
    }

    func choice(for slot: SettingsStore.DictationShortcutSlot, appID: String?) -> SettingsStore.DictationPromptSelection? {
        self.lock.withLock { self.state.choice(slot: slot.rawValue, appID: appID) }
    }
}
