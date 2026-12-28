import AppKit
import ApplicationServices
@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class PasteRecoveryPolicyTests: XCTestCase {
    private let element = AXUIElementCreateApplication(getpid())

    private func snapshot(
        _ value: String? = "",
        count: Int? = 0,
        caret: CFRange? = CFRange(location: 0, length: 0),
        element: AXUIElement? = nil
    ) -> PasteVerifier.Snapshot {
        .init(element: element ?? self.element, pid: getpid(), role: "AXTextArea", value: value, characterCount: count, caret: caret)
    }

    private func verify(
        _ before: PasteVerifier.Snapshot,
        _ after: [PasteVerifier.Snapshot?],
        text: String = "hello"
    ) async -> (PasteVerifier.Verdict, [TimeInterval]) {
        var index = 0
        var waits: [TimeInterval] = []
        let result = await PasteVerifier.verify(
            before: before,
            pastedText: text,
            capture: {
                defer { index += 1 }
                return after[min(index, after.count - 1)]
            },
            wait: { delay in waits.append(delay); return true }
        )
        return (result, waits)
    }

    func testVerifierLateInsertionMissesPartialSignalsAndSelectionReplacements() async throws {
        let retainedEvidence = UInt(bitPattern: Unmanaged.passRetained(PasteRecoveryEvidence { _ in }).toOpaque())
        try await Task.detached {
            let pointer = try XCTUnwrap(UnsafeRawPointer(bitPattern: retainedEvidence))
            Unmanaged<PasteRecoveryEvidence>.fromOpaque(pointer).release()
        }.value

        let before = self.snapshot()
        let inserted = self.snapshot("hello", count: 5, caret: CFRange(location: 5, length: 0))
        let late = await self.verify(before, [before, before, inserted])
        XCTAssertEqual(late.0, .confirmed(method: "value"))
        XCTAssertEqual(late.1.reduce(0, +), 2, "A late paste must get the full grace window")

        let miss = await self.verify(before, [before, before, before])
        XCTAssertEqual(miss.0, .notLanded(reason: "value_count_caret_unchanged"))
        XCTAssertEqual(miss.1.count, 3)
        XCTAssertEqual(miss.1.reduce(0, +), 2)

        let noCount = self.snapshot(count: nil)
        let result1 = await self.verify(noCount, [noCount]).0
        XCTAssertEqual(result1, .notLanded(reason: "value_count_caret_unchanged"))
        let noValue = self.snapshot(nil)
        let result2 = await self.verify(noValue, [noValue]).0
        XCTAssertEqual(result2, .notLanded(reason: "value_count_caret_unchanged"))
        let noCaret = self.snapshot(caret: nil)
        if case .unknown = await self.verify(noCaret, [noCaret]).0 {} else {
            XCTFail("Incomplete evidence must not warn")
        }

        let changed = self.snapshot("other", count: 5, caret: CFRange(location: 2, length: 0))
        let selected = self.snapshot("xxxxx", count: 5, caret: CFRange(location: 0, length: 5))
        if case .unknown = await self.verify(selected, [changed]).0 {} else {
            XCTFail("Other changes must stand down")
        }

        let moved = self.snapshot(element: AXUIElementCreateSystemWide())
        let result3 = await self.verify(before, [moved]).0
        XCTAssertEqual(result3, .unknown(reason: "focus_moved"))
        let result4 = await self.verify(before, [nil]).0
        XCTAssertEqual(result4, .unknown(reason: "after_unreadable"))
        let cancelled = await PasteVerifier.verify(
            before: before,
            pastedText: "hello",
            capture: {
                XCTFail("Cancelled verification must not read AX")
                return nil
            },
            wait: { _ in false }
        )
        XCTAssertEqual(cancelled, .unknown(reason: "cancelled"))

        let emojiBefore = self.snapshot(nil)
        let emojiAfter = self.snapshot(nil, count: 2, caret: CFRange(location: 2, length: 0))
        let result5 = await self.verify(emojiBefore, [emojiAfter], text: "😀").0
        XCTAssertEqual(result5, .confirmed(method: "count"))
        let replacementAfter = self.snapshot(nil, count: 5, caret: CFRange(location: 5, length: 0))
        let replacementBefore = self.snapshot(nil, count: 5, caret: CFRange(location: 0, length: 5))
        let result6 = await self.verify(replacementBefore, [replacementAfter]).0
        XCTAssertEqual(result6, .confirmed(method: "caret"))

        let longerSelection = self.snapshot("xxxxxx", count: 6, caret: CFRange(location: 0, length: 6))
        let blockedReplacement = await self.verify(longerSelection, [longerSelection])
        XCTAssertEqual(blockedReplacement.0, .notLanded(reason: "value_count_caret_unchanged"))
        XCTAssertEqual(blockedReplacement.1.count, 3)
        XCTAssertEqual(blockedReplacement.1.reduce(0, +), 2)

        let countOnlySelection = self.snapshot(nil, count: 6, caret: CFRange(location: 0, length: 6))
        let blockedCountOnly = await self.verify(countOnlySelection, [countOnlySelection])
        XCTAssertEqual(blockedCountOnly.0, .notLanded(reason: "value_count_caret_unchanged"))
        let shorterReplacement = await self.verify(countOnlySelection, [replacementAfter])
        XCTAssertEqual(shorterReplacement.0, .confirmed(method: "count"))

        let selectedEmoji = self.snapshot(nil, count: 3, caret: CFRange(location: 0, length: 3))
        let blockedEmoji = await self.verify(selectedEmoji, [selectedEmoji], text: "😀")
        XCTAssertEqual(blockedEmoji.0, .notLanded(reason: "value_count_caret_unchanged"))
        let shorterEmoji = await self.verify(selectedEmoji, [emojiAfter], text: "😀")
        XCTAssertEqual(shorterEmoji.0, .confirmed(method: "count"))

        let newlineAfter = self.snapshot(nil, count: 6, caret: nil)
        let newlineInsertion = await self.verify(emojiBefore, [newlineAfter])
        XCTAssertEqual(newlineInsertion.0, .confirmed(method: "count"))
        let equalLengthWithNewline = await self.verify(replacementBefore, [newlineAfter])
        XCTAssertEqual(equalLengthWithNewline.0, .confirmed(method: "count"))
        let longerSelectionWithNewline = self.snapshot(nil, count: 8, caret: CFRange(location: 0, length: 8))
        let shorterWithNewline = await self.verify(longerSelectionWithNewline, [newlineAfter])
        XCTAssertEqual(shorterWithNewline.0, .confirmed(method: "count"))

        let container = PasteVerifier.Snapshot(
            element: self.element,
            pid: getpid(),
            role: "AXGroup",
            value: "",
            characterCount: 0,
            caret: CFRange(location: 0, length: 0)
        )
        if case .unknown = await self.verify(container, [container]).0 {} else {
            XCTFail("A container is not evidence of an unchanged editor")
        }
        let recovered = await self.verify(before, [nil, before, inserted])
        XCTAssertEqual(recovered.0, .confirmed(method: "value"))
    }

    func testTargetSearchRecoveryEvidenceAndDeferredInbox() {
        let graph = [0: [1, 2], 1: [0], 2: [3]]
        func find(_ roots: [Int], focused: Set<Int>, limit: Int = 64, proceed: Bool = true) -> Int? {
            PasteVerificationTargetSearch.find(
                roots: roots,
                isText: { $0 == 1 || $0 == 3 },
                isFocused: { focused.contains($0) },
                children: { graph[$0] ?? [] },
                maxNodes: limit,
                shouldContinue: { proceed }
            )
        }
        XCTAssertEqual(find([0], focused: [3]), 3)
        XCTAssertNil(find([0], focused: []))
        XCTAssertEqual(find([1], focused: []), 1)
        XCTAssertNil(find([0], focused: [3], limit: 2))
        XCTAssertNil(find([0], focused: [3], proceed: false))
        XCTAssertNil(find([], focused: [3]))
        XCTAssertFalse(PasteVerifier.isTextRole("AXGroup"))
        XCTAssertFalse(PasteVerifier.isTextRole("AXSecureTextField"))

        var recoveries: [PasteRecoveryEvidence.Recovery] = []
        let evidence = PasteRecoveryEvidence { recoveries.append($0) }
        evidence.verified(.unknown(reason: "baseline_unavailable"))
        XCTAssertTrue(recoveries.isEmpty)
        evidence.clipboardTimedOut()
        evidence.clipboardTimedOut()
        XCTAssertEqual(recoveries, [.unverified])

        let confirmed = PasteRecoveryEvidence { recoveries.append($0) }
        confirmed.clipboardTimedOut()
        confirmed.verified(.confirmed(method: "value"))
        confirmed.verified(.unknown(reason: "duplicate_stale_result"))
        XCTAssertEqual(recoveries, [.unverified])

        let reversed = PasteRecoveryEvidence { recoveries.append($0) }
        reversed.clipboardTimedOut()
        reversed.verified(.unknown(reason: "focus_moved"))
        XCTAssertEqual(recoveries, [.unverified, .unverified])

        let definite = PasteRecoveryEvidence { recoveries.append($0) }
        definite.verified(.notLanded(reason: "unchanged"))
        XCTAssertEqual(recoveries.last, .notLanded)

        let inbox = PasteRecoveryInbox()
        inbox.submit(id: 1, transcript: "earlier miss", unverified: true, now: 0, alertsEnabled: true)
        XCTAssertEqual(inbox.disposition(now: 1, isBusy: true, alertsEnabled: true), .waitingForIdle)
        XCTAssertNil(inbox.take(now: 1, isBusy: true, alertsEnabled: true))
        XCTAssertEqual(inbox.disposition(now: 2, isBusy: false, alertsEnabled: true), .ready)
        let deferred = inbox.take(now: 2, isBusy: false, alertsEnabled: true)
        XCTAssertEqual(deferred?.transcript, "earlier miss")
        XCTAssertEqual(deferred?.unverified, true)

        inbox.submit(id: 1, transcript: "duplicate", unverified: false, now: 3, alertsEnabled: true)
        XCTAssertNil(inbox.take(now: 3, isBusy: false, alertsEnabled: true))
        inbox.submit(id: 3, transcript: "newer miss", unverified: false, now: 4, alertsEnabled: true)
        inbox.submit(id: 2, transcript: "stale late result", unverified: true, now: 5, alertsEnabled: true)
        XCTAssertEqual(inbox.take(now: 6, isBusy: false, alertsEnabled: true)?.transcript, "newer miss")
        inbox.submit(id: 4, transcript: "expired", unverified: true, now: 0, alertsEnabled: true)
        inbox.expire(now: PasteRecoveryInbox.lifetime)
        XCTAssertNil(inbox.take(now: 31, isBusy: false, alertsEnabled: true))
        inbox.submit(id: 5, transcript: "opted out", unverified: true, now: 32, alertsEnabled: false)
        XCTAssertNil(inbox.take(now: 33, isBusy: false, alertsEnabled: true))
        inbox.submit(id: 6, transcript: "opted out later", unverified: true, now: 34, alertsEnabled: true)
        XCTAssertNil(inbox.take(now: 35, isBusy: false, alertsEnabled: false))
        XCTAssertNil(inbox.take(now: 36, isBusy: false, alertsEnabled: true))

        let sequence = PasteRecoverySequence()
        let firstID = sequence.nextID()
        XCTAssertGreaterThan(sequence.nextID(), firstID)
    }
}
