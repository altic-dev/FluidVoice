import AppKit
@testable import FluidVoice_Debug
import XCTest

/// "Hide from Dock & App Switcher" must not cost a reopened window its focus. Leaving the regular
/// policy while frontmost makes macOS activate the previous app, which can then keep focus.
@MainActor
final class DockVisibilityTests: XCTestCase {
    private let showInDockKey = "ShowInDock"
    private var savedShowInDock: Any?
    private var savedPolicy = NSApplication.ActivationPolicy.regular

    override func setUp() async throws {
        self.savedShowInDock = UserDefaults.standard.object(forKey: self.showInDockKey)
        self.savedPolicy = NSApp.activationPolicy()
        // Written directly because the SettingsStore setter also changes the policy after a delay.
        UserDefaults.standard.set(false, forKey: self.showInDockKey)
        // LaunchServices does this to a hidden app before asking it to reopen.
        NSApp.setActivationPolicy(.regular)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(self.savedShowInDock, forKey: self.showInDockKey)
        NSApp.setActivationPolicy(self.savedPolicy)
    }

    func testReopenedAppHidesFromDockOnlyAfterLosingFocus() {
        let delegate = AppDelegate()

        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)

        delegate.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }

    /// The test host's own AppDelegate observes these closes, registered when the host launched.
    func testClosingLastMainWindowHidesReopenedAppFromDock() throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["FLUIDVOICE_MIC_PHASE1"] != nil || environment["FLUIDVOICE_VPIO_ACOUSTIC"] == "1" {
            throw XCTSkip("The hardware probe launch does not register the window close observer")
        }
        let hostWindows = NSApp.windows.filter { $0.isVisible && MainWindowIdentity.matches($0) }
        hostWindows.forEach { $0.orderOut(nil) }
        defer { hostWindows.forEach { $0.orderFront(nil) } }
        let first = self.makeMainWindow()
        let last = self.makeMainWindow()

        first.close()
        XCTAssertEqual(NSApp.activationPolicy(), .regular)

        last.close()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }

    private func makeMainWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "FluidVoice"
        window.orderBack(nil)
        return window
    }
}
