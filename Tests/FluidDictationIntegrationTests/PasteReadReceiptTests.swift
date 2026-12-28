import AppKit
@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class PasteReadReceiptTests: XCTestCase {
    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var state = true

        var value: Bool {
            self.lock.withLock { self.state }
        }

        func clear() {
            self.lock.withLock { self.state = false }
        }
    }

    private func makeBoard() -> NSPasteboard {
        NSPasteboard(name: .init("fluidvoice.read-receipt-tests.\(UUID().uuidString)"))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition(), "Condition did not become true before the bounded deadline")
    }

    func testRecoveryTimeoutEvidence() async {
        for scenario in 0..<4 {
            let board = self.makeBoard()
            defer { board.releaseGlobally() }
            let manager = ReceiptObservingPasteboard(board: board)
            let poster = ReceiptTestPoster()
            let coordinator = PasteDeliveryCoordinator(
                pasteboard: manager,
                commandPoster: poster,
                settlementDelayNanoseconds: 20_000_000,
                readTimeoutNanoseconds: scenario == 1 ? .max : 80_000_000
            )
            let valid = LockedFlag()
            var timeouts = 0
            let result = await coordinator.deliver(
                "recover me",
                preserveTranscriptOnClipboard: false,
                isOutputValid: { valid.value },
                onReadTimeout: { timeouts += 1 }
            )
            XCTAssertEqual(result, .commandPosted)
            switch scenario {
            case 1: XCTAssertEqual(board.string(forType: .string), "recover me")
            case 2: XCTAssertTrue(manager.writeIntentionalText("newer external copy"))
            case 3: valid.clear()
            default: break
            }
            await self.waitUntil { manager.ownershipCheckCount == 1 }
            XCTAssertEqual(
                timeouts,
                scenario == 0 ? 1 : 0,
                "Only an owned, unread, valid delivery reports timeout evidence (scenario \(scenario), callbacks \(timeouts))"
            )
            XCTAssertEqual(poster.count, 1, "Recovery evidence never posts a second paste")
            if scenario == 0 { XCTAssertEqual(board.string(forType: .string), "recover me") }
            if scenario == 2 { XCTAssertEqual(board.string(forType: .string), "newer external copy") }
        }
    }

    func testOwnershipChecksDoNotCreateReceipts() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeTemporaryText("dictation", sessionID: "one"))
        var reads = 0
        XCTAssertTrue(manager.observeTemporaryTextRead(sessionID: "one") { _ in reads += 1 })
        for _ in 0..<10 {
            XCTAssertTrue(manager.isOwned(sessionID: "one", expectedText: "dictation"))
            XCTAssertFalse(manager.isOwned(sessionID: "one", expectedText: "wrong text"))
            _ = board.types
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(reads, 0, "Our own ownership/type checks must not manufacture a read receipt")
        XCTAssertEqual(board.string(forType: .string), "dictation")
        await self.waitUntil { reads == 1 }
        _ = board.string(forType: .string)
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(reads, 1)
    }

    func testReadBeforeObserverIsNotLost() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeTemporaryText("early read", sessionID: "early"))
        XCTAssertEqual(board.string(forType: .string), "early read")
        var reads = 0
        XCTAssertTrue(manager.observeTemporaryTextRead(sessionID: "early") { _ in reads += 1 })
        await self.waitUntil { reads == 1 }
    }

    func testDelayedConsumerGetsDictation() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("previous clipboard"))
        let poster = ReceiptTestPoster()
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: poster)
        let result = await coordinator.deliver("delayed dictation", preserveTranscriptOnClipboard: false)
        XCTAssertEqual(result, .commandPosted)
        let temporaryRevision = board.changeCount
        try? await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(board.changeCount, temporaryRevision, "Must not restore at 500 ms before consumption")
        XCTAssertEqual(board.string(forType: .string), "delayed dictation")
        await self.waitUntil { board.changeCount != temporaryRevision }
        XCTAssertEqual(board.string(forType: .string), "previous clipboard")
        XCTAssertEqual(poster.count, 1)
    }

    func testNormalReadRestoresOriginal() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: ReceiptTestPoster(), settlementDelayNanoseconds: 30_000_000)
        _ = await coordinator.deliver("normal", preserveTranscriptOnClipboard: false)
        let revision = board.changeCount
        XCTAssertEqual(board.string(forType: .string), "normal")
        await self.waitUntil { board.changeCount != revision }
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testTimeoutRetainsTextAndReleasesQueue() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let poster = ReceiptTestPoster()
        let coordinator = PasteDeliveryCoordinator(
            pasteboard: manager,
            commandPoster: poster,
            settlementDelayNanoseconds: 20_000_000,
            readTimeoutNanoseconds: 60_000_000
        )
        _ = await coordinator.deliver("late first", preserveTranscriptOnClipboard: false)
        let revision = board.changeCount
        await self.waitUntil { board.changeCount != revision }
        XCTAssertEqual(board.string(forType: .string), "late first", "Timeout must not expose unrelated clipboard content to a late Cmd+V")
        XCTAssertEqual(board.types?.contains(.init("org.nspasteboard.TransientType")), false)
        _ = await coordinator.deliver("second", preserveTranscriptOnClipboard: false)
        let nextRevision = board.changeCount
        XCTAssertEqual(board.string(forType: .string), "second")
        await self.waitUntil { board.changeCount != nextRevision }
        XCTAssertEqual(board.string(forType: .string), "late first")
        XCTAssertEqual(poster.count, 2)
    }

    func testExternalCopyWinsBeforeAndAfterRead() async {
        for afterRead in [false, true] {
            let board = self.makeBoard()
            defer { board.releaseGlobally() }
            let manager = SystemPasteboardManager(pasteboard: board)
            XCTAssertTrue(manager.writeIntentionalText("original"))
            let coordinator = PasteDeliveryCoordinator(
                pasteboard: manager,
                commandPoster: ReceiptTestPoster(),
                settlementDelayNanoseconds: 30_000_000,
                readTimeoutNanoseconds: 60_000_000
            )
            _ = await coordinator.deliver("dictation", preserveTranscriptOnClipboard: false)
            if afterRead { _ = board.string(forType: .string) }
            board.clearContents()
            XCTAssertTrue(board.setString("new user copy", forType: .string))
            try? await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(board.string(forType: .string), "new user copy")
        }
    }

    func testCancelledTimeoutRestoresOriginal() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: ReceiptTestPoster(), readTimeoutNanoseconds: 40_000_000)
        let valid = LockedFlag()
        _ = await coordinator.deliver("cancelled", preserveTranscriptOnClipboard: false, isOutputValid: { valid.value })
        let revision = board.changeCount
        valid.clear()
        await self.waitUntil { board.changeCount != revision }
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testRepeatedReadsDoNotPostAgain() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let poster = ReceiptTestPoster()
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: poster, settlementDelayNanoseconds: 10_000_000)
        for index in 0..<20 {
            let text = "dictation \(index)"
            _ = await coordinator.deliver(text, preserveTranscriptOnClipboard: false)
            let revision = board.changeCount
            for _ in 0..<3 {
                XCTAssertEqual(board.string(forType: .string), text)
            }
            await self.waitUntil { board.changeCount != revision }
            XCTAssertEqual(board.string(forType: .string), "original")
        }
        XCTAssertEqual(poster.count, 20, "Receipts must never retry or duplicate insertion")
    }

    func testQueuedDeliveryWaitsForReadAndSettlement() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let poster = ReceiptTestPoster()
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: poster, settlementDelayNanoseconds: 20_000_000)
        _ = await coordinator.deliver("first", preserveTranscriptOnClipboard: false)
        var secondResult: TextDeliveryResult?
        let next = Task { @MainActor in
            secondResult = await coordinator.deliver("second", preserveTranscriptOnClipboard: false)
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(poster.count, 1)
        XCTAssertNil(secondResult)
        XCTAssertEqual(board.string(forType: .string), "first")
        await self.waitUntil { secondResult != nil }
        XCTAssertEqual(secondResult, .commandPosted)
        XCTAssertEqual(poster.count, 2)
        let revision = board.changeCount
        XCTAssertEqual(board.string(forType: .string), "second")
        await self.waitUntil { board.changeCount != revision }
        XCTAssertEqual(board.string(forType: .string), "original")
        await next.value
    }

    func testStaleReceiptCannotSettleNewDelivery() async {
        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = ReceiptObservingPasteboard(board: board)
        XCTAssertTrue(manager.base.writeIntentionalText("original"))
        let coordinator = PasteDeliveryCoordinator(
            pasteboard: manager,
            commandPoster: ReceiptTestPoster(),
            settlementDelayNanoseconds: 10_000_000,
            readTimeoutNanoseconds: .max
        )
        _ = await coordinator.deliver("first", preserveTranscriptOnClipboard: false)
        let oldHandler = manager.handlers[0]
        let firstRevision = board.changeCount
        XCTAssertEqual(board.string(forType: .string), "first")
        await self.waitUntil { board.changeCount != firstRevision }
        _ = await coordinator.deliver("second", preserveTranscriptOnClipboard: false)
        let secondRevision = board.changeCount
        oldHandler(ProcessInfo.processInfo.systemUptime)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(board.changeCount, secondRevision, "A stale first receipt must not schedule the next delivery's restoration")
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(board.string(forType: .string), "second")
        await self.waitUntil { board.changeCount != secondRevision }
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testReadReceiptKeepsItsOriginalPipeline() async {
        let recorder = PipelineLogRecorder()
        DebugLogger.setTestLogObserver { message, level, _, pipelineID in
            guard level == .info else { return }
            recorder.record(message: message, pipelineID: pipelineID)
        }
        defer { DebugLogger.setTestLogObserver(nil) }

        let board = self.makeBoard()
        defer { board.releaseGlobally() }
        let manager = SystemPasteboardManager(pasteboard: board)
        XCTAssertTrue(manager.writeIntentionalText("original"))
        let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: ReceiptTestPoster())
        _ = await DebugLogger.$pipelineID.withValue("receipt-trace") {
            await coordinator.deliver("trace text", preserveTranscriptOnClipboard: false)
        }
        XCTAssertNil(DebugLogger.pipelineID)
        _ = DebugLogger.$pipelineID.withValue("unrelated-reader") { board.string(forType: .string) }
        await self.waitUntil {
            recorder.contains(prefix: "PASTE_READ ", pipelineID: "receipt-trace")
        }
        XCTAssertFalse(recorder.contains(prefix: "PASTE_READ ", pipelineID: "unrelated-reader"))
        coordinator.runPendingSettlementForTesting()
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    private final class PipelineLogRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [(message: String, pipelineID: String?)] = []

        func record(message: String, pipelineID: String?) {
            self.lock.withLock { self.events.append((message, pipelineID)) }
        }

        func contains(prefix: String, pipelineID: String) -> Bool {
            self.lock.withLock {
                self.events.contains { $0.message.hasPrefix(prefix) && $0.pipelineID == pipelineID }
            }
        }
    }

    @MainActor
    private final class ReceiptObservingPasteboard: PasteboardManaging {
        nonisolated deinit {}
        let base: SystemPasteboardManager
        var handlers: [@MainActor @Sendable (TimeInterval) -> Void] = []
        private(set) var ownershipCheckCount = 0

        init(board: NSPasteboard) { self.base = SystemPasteboardManager(pasteboard: board) }

        var changeCount: Int { self.base.changeCount }
        func captureSnapshot() -> PasteboardSnapshot? { self.base.captureSnapshot() }
        func writeTemporaryText(_ text: String, sessionID: String) -> Bool { self.base.writeTemporaryText(text, sessionID: sessionID) }
        func writeIntentionalText(_ text: String) -> Bool { self.base.writeIntentionalText(text) }

        func isOwned(sessionID: String, expectedText: String) -> Bool {
            self.ownershipCheckCount += 1
            return self.base.isOwned(sessionID: sessionID, expectedText: expectedText)
        }

        func restore(_ snapshot: PasteboardSnapshot) -> Bool { self.base.restore(snapshot) }

        func restoreTemporarySnapshot(_ snapshot: PasteboardSnapshot, sessionID: String, expectedText: String) -> Bool {
            self.base.restoreTemporarySnapshot(snapshot, sessionID: sessionID, expectedText: expectedText)
        }

        func observeTemporaryTextRead(sessionID: String, onRead: @escaping @MainActor @Sendable (TimeInterval) -> Void) -> Bool {
            self.handlers.append(onRead)
            return self.base.observeTemporaryTextRead(sessionID: sessionID, onRead: onRead)
        }
    }

    @MainActor
    private final class ReceiptTestPoster: PasteCommandPosting {
        nonisolated deinit {}
        var count = 0

        func postGlobalPasteCommand() async -> Bool {
            self.count += 1
            return true
        }
    }
}
