import AppKit
import Carbon.HIToolbox
@testable import FluidVoice_Debug
import Foundation
import XCTest

final class PasteKeyCodeAndEventTests: XCTestCase {
    @MainActor
    func testPasteCommandEventConstruction() {
        XCTAssertEqual(SystemPasteCommandPoster.pasteEventTapLocation, .cgSessionEventTap)
        let events = SystemPasteCommandPoster.makePasteEvents()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
        let expectedKeyCode = Int64(TypingService.pasteVirtualKeyCode)
        for event in events {
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), expectedKeyCode)
            XCTAssertEqual(
                event.flags,
                [.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICELCMDKEYMASK))],
                "No Control, Option, Shift or Fn may leak into Cmd+V"
            )
            XCTAssertNotEqual(event.flags.rawValue & 0x8, 0, "Flutter must recognize the left Command key")
            XCTAssertTrue(event.flags.isDisjoint(with: [.maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]))
            XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), TypingService.synthesizedEventUserData)
            XCTAssertEqual(
                event.getIntegerValueField(.eventSourceStateID),
                Int64(CGEventSourceStateID.combinedSessionState.rawValue)
            )
        }
    }

    @MainActor
    func testPasteKeyCodeCacheStartupNotificationsConcurrencyAndCleanup() {
        XCTAssertTrue(Thread.isMainThread)
        let name = Notification.Name("FluidVoice.PasteKeyCacheTest.\(UUID().uuidString)")
        var selectedKey: CGKeyCode = 9
        var lookups = 0
        let cache = PasteKeyCodeCache(notificationName: name) {
            XCTAssertTrue(Thread.isMainThread)
            lookups += 1
            return selectedKey
        }
        cache.start()
        cache.start()
        XCTAssertEqual(lookups, 1, "Startup must resolve exactly once")
        for _ in 0..<10_000 {
            XCTAssertEqual(cache.snapshot(), 9)
        }
        XCTAssertEqual(lookups, 1, "Pastes must not query the layout")

        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("FluidVoice.UnrelatedTest.\(UUID().uuidString)"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(lookups, 1, "Unrelated notifications must not refresh the cache")

        func notifyAndWait(for key: CGKeyCode) {
            selectedKey = key
            DistributedNotificationCenter.default().postNotificationName(
                name,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            let deadline = Date().addingTimeInterval(2)
            while cache.snapshot() != key, Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            XCTAssertEqual(cache.snapshot(), key, "Layout-change notification must update the snapshot")
        }

        notifyAndWait(for: 47)
        notifyAndWait(for: 9)
        for key: CGKeyCode in [47, 12, 9, 47, 9] {
            notifyAndWait(for: key)
        }

        let finished = DispatchSemaphore(value: 0)
        let lookupsBeforeReads = lookups
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: 10_000) { _ in
                if cache.snapshot() != 9 {
                    XCTFail("Unexpected cached key during concurrent read")
                }
            }
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success, "Background reads must not wait for main")
        XCTAssertEqual(lookups, lookupsBeforeReads)

        var released: PasteKeyCodeCache? = PasteKeyCodeCache(notificationName: name) { 9 }
        released?.start()
        weak let weakCache = released
        released = nil
        XCTAssertNil(weakCache, "Observer must not retain cache")
    }

    @MainActor
    func testPasteKeyCodeResolverAcrossInstalledLayouts() throws {
        let sources = try XCTUnwrap(TISCreateInputSourceList(nil, true).takeRetainedValue() as? [TISInputSource])
        for (identifier, expected): (String, CGKeyCode) in [
            ("com.apple.keylayout.US", 9),
            ("com.apple.keylayout.Dvorak", 47),
            ("com.apple.keylayout.DVORAK-QWERTYCMD", 9),
            ("com.apple.keylayout.French", 9),
            ("com.apple.keylayout.Russian", 9),
        ] {
            let source = try XCTUnwrap(sources.first(where: { source in
                guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
                return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String == identifier
            }), "Missing test layout: \(identifier)")
            let pointer = try XCTUnwrap(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
            let actual = PasteKeyCodeResolver.resolve(layoutData: data, keyboardType: UInt32(LMGetKbdType()))
            XCTAssertEqual(actual, expected, "\(identifier): expected \(expected), got \(actual)")
        }
        XCTAssertEqual(PasteKeyCodeResolver.resolve(layoutData: nil, keyboardType: 0), 9)
        XCTAssertEqual(PasteKeyCodeResolver.resolve(layoutData: Data(), keyboardType: 0), 9)
    }

    @MainActor
    func testPasteLastRecordingPolicy() {
        struct PolicyCase {
            let name: String
            let trigger: PasteLastRecordingPolicy.Trigger
            let isRecording: Bool
            let isStopInFlight: Bool
            let expected: PasteLastRecordingPolicy.Decision
        }
        let cases: [PolicyCase] = [
            PolicyCase(name: "overlay menu while recording stops and inserts", trigger: .overlayMenu, isRecording: true, isStopInFlight: false, expected: .stopRecordingThenInsert),
            PolicyCase(name: "overlay menu while idle inserts", trigger: .overlayMenu, isRecording: false, isStopInFlight: false, expected: .insert),
            PolicyCase(name: "hotkey while recording is ignored", trigger: .hotkey, isRecording: true, isStopInFlight: false, expected: .skip),
            PolicyCase(name: "hotkey while idle inserts", trigger: .hotkey, isRecording: false, isStopInFlight: false, expected: .insert),
            PolicyCase(name: "overlay menu during in-flight stop is ignored", trigger: .overlayMenu, isRecording: true, isStopInFlight: true, expected: .skip),
            PolicyCase(name: "overlay menu after capture ended before delivery is ignored", trigger: .overlayMenu, isRecording: false, isStopInFlight: true, expected: .skip),
            PolicyCase(name: "hotkey after capture ended before delivery is ignored", trigger: .hotkey, isRecording: false, isStopInFlight: true, expected: .skip),
        ]
        for testCase in cases {
            let decision = PasteLastRecordingPolicy.decision(
                trigger: testCase.trigger,
                isRecording: testCase.isRecording,
                isStopInFlight: testCase.isStopInFlight
            )
            XCTAssertEqual(decision, testCase.expected, testCase.name)
        }
    }
}
