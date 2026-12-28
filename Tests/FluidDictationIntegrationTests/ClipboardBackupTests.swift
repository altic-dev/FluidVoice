import AppKit
@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class ClipboardBackupTests: XCTestCase {
    private enum Scenario: String, CaseIterable {
        case success, snapshotFailure, writeFailure, earlyWriteFailure, commandFailure, newerUserCopy
        case externalCopyDuringFailedWrite, externalCopyDuringFailedPost
    }

    func testBackupScenariosAcrossFailureAndNewerCopyPaths() async {
        for keepBackup in [false, true] {
            for scenario in Scenario.allCases {
                let board = NSPasteboard(name: .init("fluidvoice.backup-reproduction.\(UUID().uuidString)"))
                defer { board.releaseGlobally() }
                let manager = InjectedPasteboard(board: board, scenario: scenario)
                XCTAssertTrue(manager.base.writeIntentionalText("old clipboard"))
                let poster = InjectedCommandPoster(succeeds: scenario != .commandFailure && scenario != .externalCopyDuringFailedPost)
                if scenario == .externalCopyDuringFailedPost {
                    poster.onPost = { XCTAssertTrue(manager.base.writeIntentionalText("new user copy")) }
                }
                let coordinator = PasteDeliveryCoordinator(
                    pasteboard: manager,
                    commandPoster: poster,
                    settlementDelayNanoseconds: .max
                )
                let result = await coordinator.deliver("dictated text", preserveTranscriptOnClipboard: keepBackup)
                if scenario == .newerUserCopy {
                    XCTAssertTrue(manager.base.writeIntentionalText("new user copy"))
                }
                coordinator.runPendingSettlementForTesting()

                let expectedResult: TextDeliveryResult = switch scenario {
                case .snapshotFailure: .recoverableFailure(.clipboardSnapshotFailed)
                case .writeFailure, .earlyWriteFailure, .externalCopyDuringFailedWrite: .recoverableFailure(.clipboardWriteFailed)
                case .commandFailure, .externalCopyDuringFailedPost: .recoverableFailure(.pasteCommandFailed)
                case .success, .newerUserCopy: .commandPosted
                }
                let hasNewerCopy = scenario == .newerUserCopy
                    || scenario == .externalCopyDuringFailedPost
                    || scenario == .externalCopyDuringFailedWrite
                let expectedText = hasNewerCopy ? "new user copy" : (keepBackup ? "dictated text" : "old clipboard")
                let expectedPosts = [.snapshotFailure, .writeFailure, .earlyWriteFailure, .externalCopyDuringFailedWrite].contains(scenario) ? 0 : 1
                let actualText = board.string(forType: .string)
                let isTemporary = board.types?.contains(.init("org.nspasteboard.TransientType")) == true
                let permanentBackup = !keepBackup || !isTemporary

                XCTAssertEqual(result, expectedResult, "backup=\(keepBackup) scenario=\(scenario.rawValue)")
                XCTAssertEqual(actualText, expectedText, "backup=\(keepBackup) scenario=\(scenario.rawValue)")
                XCTAssertEqual(poster.postCount, expectedPosts, "backup=\(keepBackup) scenario=\(scenario.rawValue)")
                XCTAssertTrue(permanentBackup, "backup=\(keepBackup) scenario=\(scenario.rawValue)")
                XCTAssertEqual(
                    manager.intentionalWrites,
                    keepBackup && !hasNewerCopy ? 1 : 0,
                    "backup=\(keepBackup) scenario=\(scenario.rawValue)"
                )
            }
        }
    }

    func testOversizedFileFallbackPreservesFileURLsAndExistingText() throws {
        for existingText in [nil, "original label"] as [String?] {
            for oversized in [false, true] {
                let board = NSPasteboard(name: .init("fluidvoice.filename-fallback.\(UUID().uuidString)"))
                defer { board.releaseGlobally() }
                let fileURL = URL(fileURLWithPath: "/tmp/Report with spaces.pdf")
                let payloadType = NSPasteboard.PasteboardType("com.fluidvoice.tests.payload")
                let item = NSPasteboardItem()
                XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
                XCTAssertTrue(item.setData(Data(count: oversized ? SystemPasteboardManager.maximumRepresentationBytes + 1 : 16), forType: payloadType))
                if let existingText {
                    XCTAssertTrue(item.setString(existingText, forType: .string))
                }
                XCTAssertTrue(board.writeObjects([item]))
                let manager = SystemPasteboardManager(pasteboard: board)
                let snapshot = try XCTUnwrap(manager.captureSnapshot())
                XCTAssertTrue(manager.writeTemporaryText("dictated", sessionID: "filename-test"))
                XCTAssertTrue(manager.restore(snapshot))
                XCTAssertEqual(board.string(forType: .fileURL).flatMap(URL.init(string:)), fileURL)
                XCTAssertEqual(board.string(forType: .string), existingText ?? (oversized ? fileURL.lastPathComponent : nil))
                XCTAssertEqual(board.data(forType: payloadType) == nil, oversized)
                if oversized {
                    XCTAssertNil(snapshot.items.first?.portableImage)
                }
            }
        }
    }

    func testPreparationFocusRestorationAndBackupInteraction() async {
        for backup in [false, true] {
            for returnToStart in [false, true] {
                for focusedPID: Int32? in [200, nil] {
                    let board = NSPasteboard(name: .init("fluidvoice.preparation.\(UUID().uuidString)"))
                    defer { board.releaseGlobally() }
                    let manager = InjectedPasteboard(board: board, scenario: .success)
                    XCTAssertTrue(manager.base.writeIntentionalText("old clipboard"))
                    let originalChangeCount = manager.changeCount
                    let poster = InjectedCommandPoster(succeeds: true)
                    let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: poster)
                    let target = DictationTargetPolicy.resolve(
                        returnToStartingField: returnToStart,
                        focusedPID: focusedPID,
                        ownPID: 999,
                        originalPID: 100,
                        originalFieldIsFocused: false
                    )
                    let ready = await coordinator.prepareForDelivery("dictated text", preserveTranscriptOnClipboard: backup) {
                        !target.shouldRestoreOriginalFocus
                    }
                    let expectedCopy = backup && target.shouldRestoreOriginalFocus
                    XCTAssertEqual(ready, !target.shouldRestoreOriginalFocus)
                    XCTAssertEqual(board.string(forType: .string), expectedCopy ? "dictated text" : "old clipboard")
                    XCTAssertEqual(manager.intentionalWrites, expectedCopy ? 1 : 0)
                    XCTAssertEqual(poster.postCount, 0)
                    XCTAssertTrue(expectedCopy || manager.changeCount == originalChangeCount)
                }
            }
        }
    }

    func testQueuedBackupOrderingAndStalePreparation() async {
        for backup in [false, true] {
            for externalCopy in [false, true] {
                let board = NSPasteboard(name: .init("fluidvoice.queued-backup.\(UUID().uuidString)"))
                defer { board.releaseGlobally() }
                let manager = InjectedPasteboard(board: board, scenario: .success)
                XCTAssertTrue(manager.base.writeIntentionalText("old clipboard"))
                let poster = InjectedCommandPoster(succeeds: true)
                let coordinator = PasteDeliveryCoordinator(pasteboard: manager, commandPoster: poster, settlementDelayNanoseconds: .max)
                _ = await coordinator.deliver("first", preserveTranscriptOnClipboard: false)
                var started = false
                let pending = Task { @MainActor in
                    started = true
                    return await coordinator.copyBackup("second", enabled: backup)
                }
                for _ in 0..<100 where !started {
                    await Task.yield()
                }
                XCTAssertEqual(board.string(forType: .string), "first")
                if externalCopy {
                    XCTAssertTrue(manager.base.writeIntentionalText("new user copy"))
                }
                coordinator.runPendingSettlementForTesting()
                let copied = await pending.value
                let expected = externalCopy ? "new user copy" : (backup ? "second" : "old clipboard")
                XCTAssertEqual(board.string(forType: .string), expected)
                XCTAssertEqual(copied, backup && !externalCopy)
                XCTAssertEqual(poster.postCount, 1)
                XCTAssertEqual(manager.intentionalWrites, backup && !externalCopy ? 1 : 0)
            }
        }

        for newerOutput in ["user copy", "paste", "copy only"] {
            let board = NSPasteboard(name: .init("fluidvoice.stale-backup.\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            let manager = InjectedPasteboard(board: board, scenario: .success)
            XCTAssertTrue(manager.base.writeIntentionalText("old clipboard"))
            let coordinator = PasteDeliveryCoordinator(
                pasteboard: manager,
                commandPoster: InjectedCommandPoster(succeeds: true),
                settlementDelayNanoseconds: .max
            )
            let ready = await coordinator.prepareForDelivery("stale text", preserveTranscriptOnClipboard: true) {
                if newerOutput == "paste" {
                    _ = await coordinator.deliver("newer text", preserveTranscriptOnClipboard: true)
                    coordinator.runPendingSettlementForTesting()
                } else if newerOutput == "copy only" {
                    _ = await coordinator.copyBackup("newer text", enabled: true)
                } else {
                    XCTAssertTrue(manager.base.writeIntentionalText("newer text"))
                }
                return false
            }
            XCTAssertFalse(ready)
            XCTAssertEqual(board.string(forType: .string), "newer text")
        }
    }

    @MainActor
    private final class InjectedCommandPoster: PasteCommandPosting {
        let succeeds: Bool
        private(set) var postCount = 0
        var onPost: (() -> Void)?

        init(succeeds: Bool) { self.succeeds = succeeds }

        func postGlobalPasteCommand() async -> Bool {
            self.postCount += 1
            self.onPost?()
            return self.succeeds
        }
    }

    @MainActor
    private final class InjectedPasteboard: PasteboardManaging {
        let base: SystemPasteboardManager
        let scenario: Scenario
        var changeCount: Int { self.base.changeCount }
        private(set) var intentionalWrites = 0

        init(board: NSPasteboard, scenario: Scenario) {
            self.base = SystemPasteboardManager(pasteboard: board)
            self.scenario = scenario
        }

        func captureSnapshot() -> PasteboardSnapshot? {
            self.scenario == .snapshotFailure ? nil : self.base.captureSnapshot()
        }

        func writeTemporaryText(_ text: String, sessionID: String) -> Bool {
            if self.scenario == .earlyWriteFailure { return false }
            let written = self.base.writeTemporaryText(text, sessionID: sessionID)
            if self.scenario == .externalCopyDuringFailedWrite {
                XCTAssertTrue(self.base.writeIntentionalText("new user copy"))
                return false
            }
            return self.scenario == .writeFailure ? false : written
        }

        func writeIntentionalText(_ text: String) -> Bool {
            self.intentionalWrites += 1
            return self.base.writeIntentionalText(text)
        }

        func isOwned(sessionID: String, expectedText: String) -> Bool {
            self.base.isOwned(sessionID: sessionID, expectedText: expectedText)
        }

        func restore(_ snapshot: PasteboardSnapshot) -> Bool { self.base.restore(snapshot) }

        func restoreTemporarySnapshot(_ snapshot: PasteboardSnapshot, sessionID: String, expectedText: String) -> Bool {
            self.base.restoreTemporarySnapshot(snapshot, sessionID: sessionID, expectedText: expectedText)
        }
    }
}
