import AppKit
@testable import FluidVoice_Debug
import Foundation
import XCTest

final class DictationShortcutAndAccessibilityTests: XCTestCase {
    // MARK: - DictationShortcutRouting

    private typealias Routing = DictationShortcutRouting<String, String>

    private func makeRouting(main: [String], mainStyle: String = "smart", styles: [(String, String)] = []) -> Routing {
        Routing(
            mainKeys: main,
            mainStyle: mainStyle,
            styleKeys: styles.map { (style: $0.0, key: $0.1) },
            keyCanMoveToStyle: { !$0.hasPrefix("mouse") }
        )
    }

    private func styleSummary(_ routing: Routing) -> [String] {
        routing.styleKeys.map { "\($0.style)=\($0.key)" }
    }

    func testDictationShortcutRoutingMovesAndBlockers() {
        var single = self.makeRouting(main: ["ralt"], styles: [("smart", "fn")])
        XCTAssertTrue(single.move(single.packages[0], to: "off"))
        XCTAssertEqual(single.mainKeys, ["ralt"])
        XCTAssertEqual(single.mainStyle, "off")
        XCTAssertEqual(self.styleSummary(single), ["smart=fn"])

        var extra = self.makeRouting(main: ["ralt", "f5"])
        XCTAssertTrue(extra.move(extra.packages[1], to: "email"))
        XCTAssertEqual(extra.mainKeys, ["ralt"])
        XCTAssertEqual(extra.mainStyle, "smart")
        XCTAssertEqual(self.styleSummary(extra), ["email=f5"])

        var back = self.makeRouting(main: ["ralt"], styles: [("email", "f5")])
        XCTAssertTrue(back.move(back.packages[1], to: "smart"))
        XCTAssertEqual(back.mainKeys, ["ralt", "f5"])
        XCTAssertTrue(back.styleKeys.isEmpty)

        var swap = self.makeRouting(main: ["ralt"], styles: [("email", "f5"), ("notes", "f6")])
        XCTAssertTrue(swap.move(swap.packages[1], to: "slack"))
        XCTAssertEqual(self.styleSummary(swap), ["slack=f5", "notes=f6"])

        var plain = self.makeRouting(main: ["ralt", "f5"], styles: [("smart", "fn")])
        XCTAssertTrue(plain.move(plain.packages[2], to: "off"))
        XCTAssertEqual(self.styleSummary(plain), ["off=fn"])
        XCTAssertEqual(plain.mainKeys, ["ralt", "f5"])

        let busy = self.makeRouting(main: ["ralt", "f5", "mouse4"], styles: [("email", "fn")])
        XCTAssertEqual(busy.blocker(moving: busy.packages[1], to: "email"), .taken(by: "fn"))
        XCTAssertNil(busy.blocker(moving: busy.packages[1], to: "off"))
        XCTAssertEqual(busy.blocker(moving: busy.packages[2], to: "notes"), .mainKeysOnly)
        XCTAssertNil(busy.blocker(moving: busy.packages[2], to: "smart"))
        XCTAssertNil(busy.blocker(moving: busy.packages[3], to: "off"))
        XCTAssertNil(busy.blocker(moving: busy.packages[3], to: "smart"))
        var unchanged = busy
        XCTAssertFalse(unchanged.move(busy.packages[1], to: "email"))
        XCTAssertEqual(unchanged.mainKeys, busy.mainKeys)
        XCTAssertEqual(self.styleSummary(unchanged), self.styleSummary(busy))

        var same = self.makeRouting(main: ["ralt", "f5"])
        XCTAssertFalse(same.move(same.packages[0], to: "smart"))
        let stale = same.packages[1]
        same.mainKeys = ["ralt"]
        XCTAssertFalse(same.move(stale, to: "email"))
        XCTAssertTrue(same.styleKeys.isEmpty)
    }

    // MARK: - ShortcutKeycaps

    func testShortcutKeycapsFormatting() {
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌘ + Left ⌥ + Left ⌃ + M"), ["⌃", "⌥", "⌘", "M"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌘ + S"), ["⌘", "S"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "⇧ + ⌘ + K"), ["⇧", "⌘", "K"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Right ⌥ + Left ⌘ + K"), ["Right ⌥", "⌘", "K"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Right ⌥"), ["Right ⌥"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "fn"), ["fn"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "`"), ["Backtick"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Escape"), ["esc"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌘ + Space"), ["⌘", "space"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌥ + Mouse 4"), ["⌥", "Mouse 4"])
        XCTAssertEqual(ShortcutKeycaps.caps(for: ""), [])

        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌘ + S", preservingModifierSides: true), ["Left ⌘", "S"])
        XCTAssertEqual(
            ShortcutKeycaps.caps(for: "Right ⌥ + Left ⌃ + Space", preservingModifierSides: true),
            ["Left ⌃", "Right ⌥", "space"]
        )
        XCTAssertEqual(ShortcutKeycaps.caps(for: "Left ⌘ + /", preservingModifierSides: true), ["Left ⌘", "/"])
        XCTAssertEqual(
            ShortcutKeycaps.caps(for: "Left ⌥ + Left Click", preservingModifierSides: true),
            ["Left ⌥", "Left Click"]
        )
    }

    // MARK: - DictationAccessibilityPreparationWorker

    private final class AccessibilityProbe: @unchecked Sendable {
        private let lock = NSLock()
        var trusted = true
        var supported = true
        var result = DictationAccessibilityPreparationWorker.Outcome.enabled
        private(set) var checks = 0
        private(set) var writes = 0

        func isTrusted() -> Bool { self.lock.withLock { self.trusted } }

        func supports(_ request: DictationAccessibilityPreparationWorker.Request) -> Bool {
            self.lock.withLock {
                self.checks += 1
                return self.supported
            }
        }

        func enable(_ request: DictationAccessibilityPreparationWorker.Request) -> DictationAccessibilityPreparationWorker.Outcome {
            self.lock.withLock {
                self.writes += 1
                return self.result
            }
        }

        func worker(capacity: Int = 64) -> DictationAccessibilityPreparationWorker {
            .init(
                capacity: capacity,
                isTrusted: { self.isTrusted() },
                supportsPreparation: { self.supports($0) },
                enable: { self.enable($0) }
            )
        }
    }

    private func makeRequest(
        _ pid: pid_t = 123,
        launchedAt: Date? = Date(timeIntervalSince1970: 1)
    ) -> DictationAccessibilityPreparationWorker.Request {
        .init(pid: pid, launchedAt: launchedAt, bundleURL: URL(fileURLWithPath: "/Applications/Fixture.app"))
    }

    func testAccessibilityPreparationCachingEvictionRetryAndCoalescing() async {
        let probe = AccessibilityProbe()
        let worker = probe.worker()
        let request = self.makeRequest()
        let first = await worker.prepare(request)
        XCTAssertEqual(first, .enabled)
        for _ in 0..<20 {
            _ = await worker.prepare(request)
        }
        XCTAssertEqual(probe.writes, 1)
        XCTAssertEqual(probe.checks, 1)
        _ = await worker.prepare(self.makeRequest(124))
        _ = await worker.prepare(self.makeRequest(123, launchedAt: Date(timeIntervalSince1970: 2)))
        XCTAssertEqual(probe.writes, 3)

        let unsupported = AccessibilityProbe()
        unsupported.supported = false
        let native = unsupported.worker()
        let nativeResult = await native.prepare(request)
        XCTAssertEqual(nativeResult, .unsupported)
        _ = await native.prepare(request)
        XCTAssertEqual(unsupported.writes, 0)
        XCTAssertEqual(unsupported.checks, 1)

        let permission = AccessibilityProbe()
        permission.trusted = false
        let permissionWorker = permission.worker()
        let denied = await permissionWorker.prepare(request)
        XCTAssertEqual(denied, .untrusted)
        XCTAssertEqual(permission.checks, 0)
        XCTAssertEqual(permission.writes, 0)
        permission.trusted = true
        let granted = await permissionWorker.prepare(request)
        XCTAssertEqual(granted, .enabled)
        XCTAssertEqual(permission.writes, 1)

        let failed = AccessibilityProbe()
        failed.result = .failed(-25_212)
        let retryWorker = failed.worker()
        _ = await retryWorker.prepare(request)
        failed.result = .enabled
        let retry = await retryWorker.prepare(request)
        XCTAssertEqual(retry, .enabled)
        XCTAssertEqual(failed.writes, 2)

        let bounded = AccessibilityProbe()
        let small = bounded.worker(capacity: 2)
        _ = await small.prepare(self.makeRequest(1))
        _ = await small.prepare(self.makeRequest(2))
        _ = await small.prepare(self.makeRequest(3))
        _ = await small.prepare(self.makeRequest(1))
        XCTAssertEqual(bounded.writes, 4)
        let invalid = await small.prepare(self.makeRequest(0))
        let own = await small.prepare(self.makeRequest(getpid()))
        XCTAssertEqual(invalid, .stale)
        XCTAssertEqual(own, .stale)
        XCTAssertEqual(bounded.writes, 4)

        let cancelledProbe = AccessibilityProbe()
        let cancelledWorker = cancelledProbe.worker()
        let gate = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await cancelledWorker.prepare(request)
        }
        let cancelled = await gate.value
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(cancelledProbe.writes, 0)

        let rapidProbe = AccessibilityProbe()
        let rapid = rapidProbe.worker()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { _ = await rapid.prepare(request) }
            }
        }
        XCTAssertEqual(rapidProbe.checks, 1)
        XCTAssertEqual(rapidProbe.writes, 1)
    }
}
