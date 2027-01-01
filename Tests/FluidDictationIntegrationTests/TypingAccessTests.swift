@testable import FluidVoice_Debug
import XCTest

final class TypingAccessTests: XCTestCase {
    func testPaneFollowsMacOSVersion() {
        let expected: [(Int, Int, TypingAccessPane)] = [
            (15, 6, .accessibility), (26, 5, .accessibility),
            (27, 0, .deviceControl), (27, 2, .deviceControl),
            (27, 3, .protectionOverride), (27, 4, .protectionOverride), (28, 0, .protectionOverride),
        ]
        for (major, minor, pane) in expected {
            let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            XCTAssertEqual(TypingAccessPane(version: version), pane, "\(major).\(minor)")
        }
    }

    func testTrustWithoutKeyEventsIsLimitedOnlyWithProtectionOverride() {
        XCTAssertEqual(TypingAccess(isTrusted: true, canPostEvents: false, pane: .protectionOverride), .limited)
        XCTAssertEqual(TypingAccess(isTrusted: true, canPostEvents: false, pane: .accessibility), .allowed)
        XCTAssertEqual(TypingAccess(isTrusted: true, canPostEvents: true, pane: .protectionOverride), .allowed)
        XCTAssertEqual(TypingAccess(isTrusted: false, canPostEvents: true, pane: .protectionOverride), .needed)
    }

    func testLimitedAccessGuideRemovesTheAppBeforeAddingItAgain() {
        let pane = TypingAccessPane.protectionOverride
        guard case let .steps(add) = pane.guide(for: .needed, appName: "App").method,
              case let .steps(fix) = pane.guide(for: .limited, appName: "App").method
        else { return XCTFail("Expected steps") }
        XCTAssertEqual(fix.count, add.count + 1)
        XCTAssertEqual(Array(fix.dropFirst()), add)
        guard case .dragIntoList = TypingAccessPane.accessibility.guide(for: .needed, appName: "App").method
        else { return XCTFail("Expected the drag guide") }
    }

    func testGuideStaysOnScreenAndClearOfSettingsWhenThereIsRoom() {
        let visible = NSRect(x: 0, y: 0, width: 1500, height: 900)
        let size = NSSize(width: 300, height: 320)
        let left = NSRect(x: 100, y: 100, width: 740, height: 700)
        let right = NSRect(x: 740, y: 100, width: 740, height: 700)
        XCTAssertFalse(PermissionGuidePlacement.beside.frame(size: size, settings: left, visible: visible).intersects(left))
        XCTAssertFalse(PermissionGuidePlacement.beside.frame(size: size, settings: right, visible: visible).intersects(right))
        XCTAssertFalse(PermissionGuidePlacement.below.frame(size: NSSize(width: 560, height: 80), settings: left, visible: visible).intersects(left))

        let settingsFrames = [nil, left, right, NSRect(x: -300, y: -200, width: 740, height: 700), visible]
        for settings in settingsFrames {
            for placement in [PermissionGuidePlacement.below, .beside] {
                XCTAssertTrue(visible.contains(placement.frame(size: size, settings: settings, visible: visible)))
            }
        }
    }
}
