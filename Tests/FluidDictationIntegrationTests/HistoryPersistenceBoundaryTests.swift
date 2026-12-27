import Combine
@testable import FluidVoice_Debug
import Foundation
import SQLite3
import XCTest

@MainActor
final class HistoryPersistenceBoundaryTests: XCTestCase {
    private static let legacyKey = "TranscriptionHistoryEntries"

    private final class MockAudioStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var _usageBytes: Int64 = 0
        private var _orphanSweeps = 0
        private var _usageMeasurements = 0
        private var _onUsageMeasured: (@Sendable () -> Void)?
        private var _deletedFileNames: [String] = []
        private var _storedFileNames: Set<String> = []
        private var _fileSizes: [String: Int64] = [:]

        var usageBytes: Int64 {
            get { self.lock.withLock { self._usageBytes } }
            set { self.lock.withLock { self._usageBytes = newValue } }
        }

        var orphanSweeps: Int { self.lock.withLock { self._orphanSweeps } }
        var usageMeasurements: Int { self.lock.withLock { self._usageMeasurements } }

        var onUsageMeasured: (@Sendable () -> Void)? {
            get { self.lock.withLock { self._onUsageMeasured } }
            set { self.lock.withLock { self._onUsageMeasured = newValue } }
        }

        var deletedFileNames: [String] { self.lock.withLock { self._deletedFileNames } }

        var storedFileNames: Set<String> {
            get { self.lock.withLock { self._storedFileNames } }
            set { self.lock.withLock { self._storedFileNames = newValue } }
        }

        var fileSizes: [String: Int64] {
            get { self.lock.withLock { self._fileSizes } }
            set { self.lock.withLock { self._fileSizes = newValue } }
        }

        func insertStoredFileName(_ name: String) {
            self.lock.withLock { _ = self._storedFileNames.insert(name) }
        }

        func makeStorage() -> TranscriptionHistoryStore.AudioStorage {
            TranscriptionHistoryStore.AudioStorage(
                deleteAudio: { [weak self] fileName in
                    guard let self else { return 0 }
                    return self.lock.withLock {
                        self._deletedFileNames.append(fileName)
                        self._storedFileNames.remove(fileName)
                        let bytes = self._fileSizes.removeValue(forKey: fileName) ?? 0
                        self._usageBytes -= bytes
                        return bytes
                    }
                },
                audioUsageBytes: { [weak self] in
                    guard let self else { return 0 }
                    let (callback, bytes) = self.lock.withLock { () -> ((@Sendable () -> Void)?, Int64) in
                        self._usageMeasurements += 1
                        let cb = self._onUsageMeasured
                        self._onUsageMeasured = nil
                        return (cb, self._usageBytes)
                    }
                    callback?()
                    return bytes
                },
                deleteUnreferencedAudioFiles: { [weak self] referencedFileNames in
                    guard let self else { return (0, 0) }
                    return self.lock.withLock {
                        self._orphanSweeps += 1
                        let orphans = self._storedFileNames.subtracting(referencedFileNames).sorted()
                        self._storedFileNames.subtract(orphans)
                        self._deletedFileNames.append(contentsOf: orphans)
                        let bytes = orphans.reduce(Int64(0)) { $0 + (self._fileSizes.removeValue(forKey: $1) ?? 0) }
                        self._usageBytes -= bytes
                        return (orphans.count, bytes)
                    }
                }
            )
        }
    }

    private final class RewritingDefaults: UserDefaults {
        var replacement: Data?

        override func data(forKey name: String) -> Data? {
            let snapshot = super.data(forKey: name)
            if let replacement = self.replacement {
                self.replacement = nil
                super.set(replacement, forKey: name)
            }
            return snapshot
        }
    }

    private final class ImportingDefaults: UserDefaults {
        var onNextRead: (() -> Void)?

        override func data(forKey name: String) -> Data? {
            if let onNextRead = self.onNextRead {
                self.onNextRead = nil
                onNextRead()
            }
            return super.data(forKey: name)
        }
    }

    private struct SendableRef<Value>: @unchecked Sendable {
        let value: Value
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fluid-history-tests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeSampleAudio(fileName: String = "test.wav") -> DictationAudioMetadata {
        DictationAudioMetadata(
            fileName: fileName,
            durationMilliseconds: 1000,
            byteCount: 32_000,
            sampleRate: 16_000,
            channels: 1,
            model: "test"
        )
    }

    private func makeStore(
        writer: TranscriptionHistoryWriter,
        audio: MockAudioStorage = MockAudioStorage(),
        budget: @escaping () -> Int64 = { 1_000_000 },
        summaryNow: @escaping () -> Date = Date.init,
        summaryCalendar: @escaping () -> Calendar = { Calendar.current },
        deleteAllAudioFiles: @escaping () -> Void = {}
    ) -> TranscriptionHistoryStore {
        TranscriptionHistoryStore(
            writer: writer,
            summaryNow: summaryNow,
            summaryCalendar: summaryCalendar,
            deleteAllAudioFiles: deleteAllAudioFiles,
            audioStorage: audio.makeStorage(),
            audioBudgetBytes: budget,
            weekendsDontBreakStreak: { false }
        )
    }

    private nonisolated static func runSQL(_ url: URL, _ command: String) {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 2000)
        XCTAssertEqual(sqlite3_exec(handle, command, nil, nil, nil), SQLITE_OK)
    }

    // MARK: - Migration, Persistence Errors, Clear, Bad Row, Restore

    func testLargeMigrationSingleRowUpdatesDiskErrorsClearAndRestore() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-tests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let audio = self.makeSampleAudio()
        let legacy = (0..<8400).map { index in
            TranscriptionHistoryEntry(
                timestamp: Date(timeIntervalSince1970: Double(index)),
                rawText: "Raw \(index)",
                processedText: String(repeating: "Test dictation \(index). ", count: 12),
                appName: "Test",
                windowTitle: "Test",
                wasAIProcessed: true,
                processingModel: "test",
                transcriptionDurationMilliseconds: 50,
                aiProcessingDurationMilliseconds: 100,
                aiTokensPerSecond: 500,
                audio: index == 0 ? audio : nil
            )
        }
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [[String: Any]])
        for index in legacyJSON.indices {
            legacyJSON[index].removeValue(forKey: "isStarred")
        }
        try defaults.set(JSONSerialization.data(withJSONObject: legacyJSON), forKey: Self.legacyKey)

        let url = root.appendingPathComponent("history.sqlite3")
        let writer = TranscriptionHistoryWriter(defaults: defaults, url: url)
        let store = self.makeStore(writer: writer)

        let newID = UUID()
        store.addEntry(id: newID, rawText: "new", processedText: "New dictation", appName: "Test", windowTitle: "Test")
        store.toggleStar(id: newID)
        store.attachAudio(audio, to: newID)
        store.deleteEntry(id: legacy[1].id)
        try await store.waitUntilLoaded()
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 2, transcriptions: 1))
        await store.finishPendingWrites()
        XCTAssertNil(defaults.data(forKey: Self.legacyKey))
        XCTAssertEqual(store.entries.count, 8400)
        XCTAssertEqual(store.entries.first(where: { $0.id == newID })?.audio, audio)
        XCTAssertEqual(store.entries.first(where: { $0.id == newID })?.isStarred, true)
        XCTAssertEqual(store.entries.filter(\.isStarred).count, 1)
        XCTAssertFalse(store.entries.contains(where: { $0.id == legacy[1].id }))
        let reloaded = try await TranscriptionHistoryWriter(defaults: defaults, url: url).load()
        XCTAssertEqual(reloaded, store.entries)

        Self.runSQL(url, "CREATE TRIGGER reject_old BEFORE INSERT ON history WHEN NEW.id != '\(newID.uuidString)' BEGIN SELECT RAISE(FAIL, 'unrelated row rewritten'); END")
        store.attachAudio(audio, to: newID)
        store.toggleStar(id: newID)
        store.toggleStar(id: newID)
        await store.finishPendingWrites()
        await Task.yield()
        XCTAssertNil(store.persistenceError)
        let afterStar = try await writer.load()
        XCTAssertEqual(afterStar, store.entries)
        Self.runSQL(url, "DROP TRIGGER reject_old")

        Self.runSQL(url, "CREATE TRIGGER reject_all BEFORE INSERT ON history BEGIN SELECT RAISE(FAIL, 'test disk failure'); END")
        let failedID = UUID()
        store.addEntry(id: failedID, rawText: "pending", processedText: "Unsaved", appName: "Test", windowTitle: "Test")
        await store.finishPendingWrites()
        for _ in 0..<10 {
            await Task.yield()
        }
        XCTAssertNotNil(store.persistenceError)
        XCTAssertTrue(store.entries.contains(where: { $0.id == failedID }))
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 3, transcriptions: 2))
        let afterFailure = try await writer.load()
        XCTAssertFalse(afterFailure.contains(where: { $0.id == failedID }))
        store.retryPersistence()
        await store.finishPendingWrites()
        let afterFailedReplacement = try await writer.load()
        XCTAssertEqual(afterFailedReplacement, afterFailure)
        Self.runSQL(url, "DROP TRIGGER reject_all")
        store.retryPersistence()
        await store.finishPendingWrites()
        for _ in 0..<10 {
            await Task.yield()
        }
        XCTAssertNil(store.persistenceError)
        let afterRetry = try await writer.load()
        XCTAssertTrue(afterRetry.contains(where: { $0.id == failedID }))

        store.clearAllHistory()
        store.attachAudio(audio, to: newID)
        await store.finishPendingWrites()
        let afterClear = try await writer.load()
        XCTAssertTrue(afterClear.isEmpty)
        XCTAssertNil(defaults.data(forKey: Self.legacyKey))
        let afterRestart = try await TranscriptionHistoryWriter(defaults: defaults, url: url).load()
        XCTAssertTrue(afterRestart.isEmpty)

        let badURL = root.appendingPathComponent("bad.sqlite3")
        let source = try JSONEncoder().encode([legacy[0]])
        defaults.set(source, forKey: Self.legacyKey)
        _ = try TranscriptionHistoryDatabase(url: badURL)
        Self.runSQL(badURL, "INSERT INTO history VALUES ('\(UUID().uuidString)', x'00')")
        let badStore = self.makeStore(writer: TranscriptionHistoryWriter(defaults: defaults, url: badURL))
        do {
            try await badStore.waitUntilLoaded()
            XCTFail("An unreadable saved row must fail visibly")
        } catch {}
        XCTAssertFalse(badStore.isLoading)
        XCTAssertNotNil(badStore.persistenceError)
        XCTAssertEqual(defaults.data(forKey: Self.legacyKey), source)
        Self.runSQL(badURL, "DELETE FROM history WHERE id != '\(legacy[0].id.uuidString)'")
        badStore.retryPersistence()
        try await badStore.waitUntilLoaded()
        XCTAssertEqual(badStore.entries, [legacy[0]])
        XCTAssertNil(defaults.data(forKey: Self.legacyKey))

        let restoreStore = self.makeStore(writer: TranscriptionHistoryWriter(defaults: defaults, url: url))
        restoreStore.restore(from: [legacy[3]])
        try await restoreStore.waitUntilLoaded()
        await restoreStore.finishPendingWrites()
        let restored = try XCTUnwrap(restoreStore.entries.first)
        let revision = try XCTUnwrap(restored.searchRevision)
        XCTAssertGreaterThan(revision, legacy[3].searchRevision ?? 1)
        var expectedRestore = legacy[3]
        expectedRestore.searchRevision = revision
        XCTAssertEqual(restoreStore.entries, [expectedRestore])
        let afterRestore = try await TranscriptionHistoryWriter(defaults: defaults, url: url).load()
        XCTAssertEqual(afterRestore, [expectedRestore])
        restoreStore.restore(from: [legacy[3]])
        await restoreStore.finishPendingWrites()
        let nextRevision = try XCTUnwrap(restoreStore.entries.first?.searchRevision)
        XCTAssertGreaterThan(nextRevision, revision)
        expectedRestore.searchRevision = nextRevision
        let afterRepeatedRestore = try await TranscriptionHistoryWriter(defaults: defaults, url: url).load()
        XCTAssertEqual(afterRepeatedRestore, [expectedRestore])
    }

    // MARK: - Legacy Recovery

    func testLegacyRecovery() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = (0..<2).map { "history-recovery-\($0)-\(UUID())" }
        let own = try XCTUnwrap(RewritingDefaults(suiteName: names[0]))
        let other = try XCTUnwrap(UserDefaults(suiteName: names[1]))
        defer { names.forEach { UserDefaults().removePersistentDomain(forName: $0) } }

        let url = root.appendingPathComponent("recovery/history.sqlite3")
        let writer = TranscriptionHistoryWriter(defaults: own, url: url, otherInstallDefaults: [other])
        let bad = Data("unreadable original history".utf8)
        own.set(bad, forKey: Self.legacyKey)
        other.set(bad, forKey: Self.legacyKey)

        let audio = MockAudioStorage()
        let store = self.makeStore(writer: writer, audio: audio)
        try await store.waitUntilLoaded()
        XCTAssertTrue(store.audioPruningDeferred)
        store.addEntry(rawText: "keep me", processedText: "keep me", appName: "Test", windowTitle: "Test")
        await store.finishPendingWrites()
        let savedIDs = store.entries.map(\.id)

        audio.usageBytes = 2_000_000
        audio.storedFileNames = ["unknown-old.wav"]
        audio.fileSizes = ["unknown-old.wav": 2_000_000]
        let deletions = audio.deletedFileNames.count
        _ = await store.pruneAudioToBudget()
        XCTAssertEqual(audio.deletedFileNames.count, deletions)
        XCTAssertEqual(own.data(forKey: Self.legacyKey), bad)

        let recoveryRoot = url.deletingLastPathComponent().appendingPathComponent("History Recovery")
        try Data("block directory creation".utf8).write(to: recoveryRoot)
        do {
            _ = try await store.archiveLegacyHistoryAndResumeAudioCleanup()
            XCTFail("Failed copy must fail recovery")
        } catch {}
        XCTAssertEqual(own.data(forKey: Self.legacyKey), bad)
        XCTAssertEqual(other.data(forKey: Self.legacyKey), bad)
        XCTAssertTrue(store.audioPruningDeferred)
        XCTAssertEqual(audio.deletedFileNames.count, deletions)
        try FileManager.default.removeItem(at: recoveryRoot)

        let audioDirectory = url.deletingLastPathComponent().appendingPathComponent("DictationAudioHistory")
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let unknownAudio = Data([1, 2, 3, 4])
        try unknownAudio.write(to: audioDirectory.appendingPathComponent("unknown-old.wav"))

        let newer = Data("newer unreadable history".utf8)
        own.replacement = newer
        do {
            _ = try await store.archiveLegacyHistoryAndResumeAudioCleanup()
            XCTFail("Concurrent rewrite must fail recovery")
        } catch {}
        XCTAssertEqual(own.data(forKey: Self.legacyKey), newer)
        XCTAssertEqual(other.data(forKey: Self.legacyKey), bad)
        XCTAssertEqual(audio.deletedFileNames.count, deletions)

        let failedCopies = try FileManager.default.contentsOfDirectory(at: recoveryRoot, includingPropertiesForKeys: nil)
        XCTAssertTrue(failedCopies.isEmpty)
        let originalAudio = try Data(contentsOf: audioDirectory.appendingPathComponent("unknown-old.wav"))
        XCTAssertEqual(originalAudio, unknownAudio)

        let directory = try await store.archiveLegacyHistoryAndResumeAudioCleanup()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let copies = try Set(files.filter { $0.pathExtension == "json" }.map { try Data(contentsOf: $0) })
        let recoveredAudio = try Data(contentsOf: directory.appendingPathComponent("audio/unknown-old.wav"))
        XCTAssertEqual(recoveredAudio, unknownAudio)
        XCTAssertEqual(copies, Set([newer, bad]))
        XCTAssertNil(own.data(forKey: Self.legacyKey))
        XCTAssertNil(other.data(forKey: Self.legacyKey))
        XCTAssertFalse(store.audioPruningDeferred)
        XCTAssertEqual(audio.usageBytes, 0)
        XCTAssertEqual(store.entries.map(\.id), savedIDs)

        let restarted = self.makeStore(writer: TranscriptionHistoryWriter(defaults: own, url: url, otherInstallDefaults: [other]), audio: audio)
        try await restarted.waitUntilLoaded()
        XCTAssertFalse(restarted.audioPruningDeferred)
        XCTAssertEqual(restarted.entries.map(\.id), savedIDs)

        try other.set(JSONEncoder().encode(store.entries), forKey: Self.legacyKey)
        do {
            _ = try await writer.archiveUnreadableLegacyHistory()
            XCTFail("Readable history must be imported on restart, never archived away")
        } catch {}
        XCTAssertNotNil(other.data(forKey: Self.legacyKey))
        _ = try await writer.load()
        XCTAssertNil(other.data(forKey: Self.legacyKey))
    }

    // MARK: - Manual Prune Responsiveness & Revalidation

    func testManualPruneResponsiveness() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-manual-prune-\(UUID())"
        let defaults = try XCTUnwrap(ImportingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let writer = TranscriptionHistoryWriter(defaults: defaults, url: root.appendingPathComponent("manual.sqlite3"))
        let audioStore = MockAudioStorage()
        let store = self.makeStore(writer: writer, audio: audioStore)
        try await store.waitUntilLoaded()

        audioStore.usageBytes = 2_000_000
        audioStore.storedFileNames = ["manual-orphan.wav"]

        let release = DispatchSemaphore(value: 0)
        let (writerResults, writerResult) = AsyncStream<Bool>.makeStream()
        await withCheckedContinuation { continuation in
            writer.write(upserts: []) { error in
                XCTAssertNil(error)
                continuation.resume()
                writerResult.yield(release.wait(timeout: .now() + 2) == .success)
                writerResult.finish()
            }
        }
        audioStore.onUsageMeasured = {
            Task { @MainActor in release.signal() }
        }
        let pruned = await store.pruneAudioToBudget()
        _ = await writer.drain()
        var results = writerResults.makeAsyncIterator()
        let releasedInTime = await results.next()
        XCTAssertEqual(releasedInTime, true, "Manual prune blocked main-actor progress until watchdog expired")
        XCTAssertEqual(pruned, 0)
        XCTAssertFalse(audioStore.storedFileNames.contains("manual-orphan.wav"))
    }

    func testManualPruneChangesDuringRead() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        for scenario in ["budget raised", "budget lowered", "zero budget", "restore", "repeated prune", "legacy arrives"] {
            let suite = "fluid-history-manual-change-\(UUID())"
            let defaults = try XCTUnwrap(ImportingDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let writer = TranscriptionHistoryWriter(defaults: defaults, url: root.appendingPathComponent("\(scenario).sqlite3"))
            var deleteAllCalls = 0
            var budgetBytes: Int64 = 1_000_000
            let audioStore = MockAudioStorage()
            let store = self.makeStore(
                writer: writer,
                audio: audioStore,
                budget: { budgetBytes },
                deleteAllAudioFiles: { deleteAllCalls += 1 }
            )
            try await store.waitUntilLoaded()

            func recorded(_ timestamp: TimeInterval, _ fileName: String) -> TranscriptionHistoryEntry {
                var entry = TranscriptionHistoryEntry(
                    timestamp: Date(timeIntervalSince1970: timestamp),
                    rawText: fileName,
                    processedText: fileName,
                    appName: "Test",
                    windowTitle: "Test",
                    wasAIProcessed: false
                )
                entry = entry.replacingAudio(DictationAudioMetadata(
                    fileName: fileName,
                    durationMilliseconds: 1000,
                    byteCount: 600_000,
                    sampleRate: 16_000,
                    channels: 1,
                    model: nil
                ))
                return entry
            }

            let oldest = recorded(1, "old.wav")
            let newest = recorded(2, "new.wav")
            store.restore(from: [newest, oldest])
            await store.finishPendingWrites()

            audioStore.fileSizes = ["old.wav": 600_000, "new.wav": 600_000, "orphan.wav": 800_000]
            audioStore.storedFileNames = Set(audioStore.fileSizes.keys)
            audioStore.usageBytes = 2_000_000
            let deletionStart = audioStore.deletedFileNames.count
            let generation = store.audioSaveGeneration

            let release = DispatchSemaphore(value: 0)
            await withCheckedContinuation { continuation in
                writer.write(upserts: []) { error in
                    XCTAssertNil(error)
                    continuation.resume()
                    XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                }
            }

            var repeated: Task<Int, Never>?
            let defaultsRef = SendableRef(value: defaults)
            audioStore.onUsageMeasured = {
                Task { @MainActor in
                    switch scenario {
                    case "budget raised":
                        budgetBytes = 3_000_000
                    case "budget lowered":
                        budgetBytes = 500_000
                    case "zero budget":
                        budgetBytes = 0
                    case "restore":
                        store.restore(from: [recorded(3, "orphan.wav")])
                    case "repeated prune":
                        audioStore.onUsageMeasured = { release.signal() }
                        repeated = Task { @MainActor in await store.pruneAudioToBudget() }
                        return
                    case "legacy arrives":
                        defaultsRef.value.set(Data("pending legacy".utf8), forKey: Self.legacyKey)
                    default:
                        XCTFail("Unknown scenario")
                    }
                    release.signal()
                }
            }

            let count = await store.pruneAudioToBudget()
            let repeatedCount = await repeated?.value ?? 0
            await store.finishPendingWrites()
            let deleted = Array(audioStore.deletedFileNames.dropFirst(deletionStart))
            switch scenario {
            case "budget raised", "legacy arrives":
                XCTAssertEqual(count, 0, scenario)
                XCTAssertTrue(deleted.isEmpty, scenario)
                XCTAssertTrue(store.entries.allSatisfy { $0.audio != nil }, scenario)
            case "budget lowered":
                XCTAssertEqual(count, 2)
                XCTAssertEqual(deleted, ["orphan.wav", "old.wav", "new.wav"])
                XCTAssertEqual(audioStore.usageBytes, 0)
            case "zero budget":
                XCTAssertEqual(count, 2)
                XCTAssertEqual(deleteAllCalls, 1)
                XCTAssertTrue(store.entries.allSatisfy { $0.audio == nil })
                XCTAssertGreaterThan(store.audioSaveGeneration, generation)
            case "restore":
                XCTAssertEqual(count, 0)
                XCTAssertEqual(Set(deleted), ["old.wav", "new.wav"])
                XCTAssertEqual(store.entries.count, 1)
                XCTAssertEqual(store.entries[0].audio?.fileName, "orphan.wav")
                XCTAssertEqual(audioStore.usageBytes, 800_000)
            case "repeated prune":
                XCTAssertEqual(count + repeatedCount, 1)
                XCTAssertEqual(deleted, ["orphan.wav", "old.wav"])
                XCTAssertEqual(store.entries.first?.audio?.fileName, "new.wav")
                XCTAssertEqual(audioStore.usageBytes, 600_000)
            default:
                XCTFail("Unknown scenario")
            }
        }
    }

    // MARK: - Legacy Import Across Builds & Shared Database

    func testLegacyImportAcrossBuildsAndSharedAudioOrphanSweeps() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = self.makeSampleAudio()
        let audioStore = MockAudioStorage()

        let suites = (0..<3).map { "fluid-history-legacy-\($0)-\(UUID())" }
        defer { suites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        let debugDefaults = try XCTUnwrap(UserDefaults(suiteName: suites[0]))
        let releaseDefaults = try XCTUnwrap(UserDefaults(suiteName: suites[1]))
        let upgradeDefaults = try XCTUnwrap(UserDefaults(suiteName: suites[2]))

        func makeEntry(_ seconds: TimeInterval, _ text: String, starred: Bool = false) -> TranscriptionHistoryEntry {
            TranscriptionHistoryEntry(
                timestamp: Date(timeIntervalSince1970: seconds),
                rawText: text,
                processedText: text,
                appName: "Test",
                windowTitle: "Test",
                wasAIProcessed: false,
                isStarred: starred
            )
        }

        let sharedURL = root.appendingPathComponent("shared.sqlite3")
        let debugLoad = try await TranscriptionHistoryWriter(defaults: debugDefaults, url: sharedURL).load()
        XCTAssertTrue(debugLoad.isEmpty)
        let release = [makeEntry(2, "release two"), makeEntry(1, "release one")]
        try releaseDefaults.set(JSONEncoder().encode(release), forKey: Self.legacyKey)
        let releaseLoad = try await TranscriptionHistoryWriter(defaults: releaseDefaults, url: sharedURL).load()
        XCTAssertEqual(releaseLoad, release)
        XCTAssertNil(releaseDefaults.data(forKey: Self.legacyKey))

        let upgradeURL = root.appendingPathComponent("upgrade.sqlite3")
        let original = makeEntry(1, "before downgrade")
        try upgradeDefaults.set(JSONEncoder().encode([original]), forKey: Self.legacyKey)
        let upgradeWriter = TranscriptionHistoryWriter(defaults: upgradeDefaults, url: upgradeURL)
        _ = try await upgradeWriter.load()
        var starred = original
        starred.isStarred = true
        let starError = await withCheckedContinuation { continuation in
            upgradeWriter.write(upserts: [starred]) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(starError)
        let downgraded = makeEntry(2, "dictated after downgrade")
        try upgradeDefaults.set(JSONEncoder().encode([downgraded, original]), forKey: Self.legacyKey)
        let reupgraded = try await TranscriptionHistoryWriter(defaults: upgradeDefaults, url: upgradeURL).load()
        XCTAssertEqual(reupgraded, [downgraded, starred])
        XCTAssertNil(upgradeDefaults.data(forKey: Self.legacyKey))

        let unreadable = Data("invalid JSON".utf8)
        upgradeDefaults.set(unreadable, forKey: Self.legacyKey)
        let store = self.makeStore(writer: TranscriptionHistoryWriter(defaults: upgradeDefaults, url: upgradeURL), audio: audioStore)
        try await store.waitUntilLoaded()
        XCTAssertEqual(store.entries, [downgraded, starred])
        let newID = UUID()
        store.addEntry(id: newID, rawText: "new", processedText: "New dictation", appName: "Test", windowTitle: "Test")
        await store.finishPendingWrites()
        let restarted = try await TranscriptionHistoryWriter(defaults: upgradeDefaults, url: upgradeURL).load()
        XCTAssertEqual(restarted.map(\.id), [newID, downgraded.id, original.id])
        XCTAssertEqual(upgradeDefaults.data(forKey: Self.legacyKey), unreadable)

        audioStore.usageBytes = 2_000_000
        let sweeps = audioStore.orphanSweeps
        let measurements = audioStore.usageMeasurements
        let deletions = audioStore.deletedFileNames.count
        store.attachAudio(audio, to: newID)
        for _ in 0..<200 where audioStore.usageMeasurements == measurements {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(audioStore.usageMeasurements, measurements)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(store.entries.first { $0.id == newID }?.audio, audio)
        await store.pruneAudioToBudget()
        XCTAssertEqual(store.entries.first { $0.id == newID }?.audio, audio)
        XCTAssertEqual(audioStore.deletedFileNames.count, deletions)
        XCTAssertEqual(audioStore.orphanSweeps, sweeps)
        upgradeDefaults.removeObject(forKey: Self.legacyKey)
        await store.pruneAudioToBudget()
        XCTAssertEqual(audioStore.orphanSweeps, sweeps + 1)
        XCTAssertEqual(Array(audioStore.deletedFileNames.dropFirst(deletions)), [audio.fileName])
        XCTAssertTrue(store.entries.allSatisfy { $0.audio == nil })

        let installSuites = (0..<2).map { "fluid-history-install-\($0)-\(UUID())" }
        defer { installSuites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        let ownDefaults = try XCTUnwrap(UserDefaults(suiteName: installSuites[0]))
        let otherInstallDefaults = try XCTUnwrap(UserDefaults(suiteName: installSuites[1]))
        let otherInstallLegacy = try JSONEncoder().encode([makeEntry(1, "recorded by the other install")])
        otherInstallDefaults.set(otherInstallLegacy, forKey: Self.legacyKey)
        let installStore = self.makeStore(
            writer: TranscriptionHistoryWriter(
                defaults: ownDefaults,
                url: root.appendingPathComponent("installs.sqlite3"),
                otherInstallDefaults: [otherInstallDefaults]
            ),
            audio: audioStore
        )
        try await installStore.waitUntilLoaded()
        XCTAssertEqual(installStore.entries.count, 1)
        XCTAssertNil(otherInstallDefaults.data(forKey: Self.legacyKey))
        let installSweeps = audioStore.orphanSweeps
        await installStore.pruneAudioToBudget()
        XCTAssertEqual(audioStore.orphanSweeps, installSweeps + 1)
        XCTAssertFalse(installStore.audioPruningDeferred)
    }

    func testMultiInstallConcurrentImportsAndRaces() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = self.makeSampleAudio()
        let audioStore = MockAudioStorage()
        audioStore.usageBytes = 2_000_000

        // Measuring usage starts the prune. The database read can take longer than a fixed sleep.
        func waitForPrune(after deletionCount: Int) async throws {
            for _ in 0..<200 {
                if audioStore.deletedFileNames.count >= deletionCount + 2 { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        func recorded(_ seconds: TimeInterval, _ fileName: String) -> TranscriptionHistoryEntry {
            TranscriptionHistoryEntry(
                timestamp: Date(timeIntervalSince1970: seconds),
                rawText: fileName,
                processedText: fileName,
                appName: "Test",
                windowTitle: "Test",
                wasAIProcessed: false,
                audio: DictationAudioMetadata(
                    fileName: fileName,
                    durationMilliseconds: 1000,
                    byteCount: 32_000,
                    sampleRate: 16_000,
                    channels: 1,
                    model: "test"
                )
            )
        }

        let runningSuites = (0..<2).map { "fluid-history-running-\($0)-\(UUID())" }
        defer { runningSuites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        let runningDefaults = try XCTUnwrap(UserDefaults(suiteName: runningSuites[0]))
        let otherRunningDefaults = try XCTUnwrap(UserDefaults(suiteName: runningSuites[1]))
        let runningURL = root.appendingPathComponent("running.sqlite3")
        let runningStore = self.makeStore(
            writer: TranscriptionHistoryWriter(
                defaults: runningDefaults,
                url: runningURL,
                otherInstallDefaults: [otherRunningDefaults]
            ),
            audio: audioStore
        )
        try await runningStore.waitUntilLoaded()
        try otherRunningDefaults.set(JSONEncoder().encode([recorded(1, "imported-by-other.wav")]), forKey: Self.legacyKey)
        let otherWriter = TranscriptionHistoryWriter(defaults: otherRunningDefaults, url: runningURL)
        _ = try await otherWriter.load()
        XCTAssertNil(otherRunningDefaults.data(forKey: Self.legacyKey))
        let otherSaveError = await withCheckedContinuation { continuation in
            otherWriter.write(upserts: [recorded(2, "recorded-by-other.wav")]) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(otherSaveError)

        audioStore.storedFileNames = ["imported-by-other.wav", "recorded-by-other.wav", "orphan.wav"]
        let runningDeletions = audioStore.deletedFileNames.count
        await runningStore.pruneAudioToBudget()
        XCTAssertEqual(Array(audioStore.deletedFileNames.dropFirst(runningDeletions)), ["orphan.wav"])
        XCTAssertEqual(audioStore.storedFileNames, ["imported-by-other.wav", "recorded-by-other.wav"])

        let ownID = UUID()
        runningStore.addEntry(id: ownID, rawText: "own", processedText: "Own dictation", appName: "Test", windowTitle: "Test")
        audioStore.insertStoredFileName("orphan.wav")
        let automaticDeletions = audioStore.deletedFileNames.count
        runningStore.attachAudio(audio, to: ownID)
        try await waitForPrune(after: automaticDeletions)
        XCTAssertEqual(Array(audioStore.deletedFileNames.dropFirst(automaticDeletions)), ["orphan.wav", audio.fileName])
        XCTAssertEqual(audioStore.storedFileNames, ["imported-by-other.wav", "recorded-by-other.wav"])

        Self.runSQL(runningURL, "INSERT INTO history VALUES ('\(UUID().uuidString)', x'00')")
        audioStore.insertStoredFileName("orphan.wav")
        let unreadableSweeps = audioStore.orphanSweeps
        let unreadableDeletions = audioStore.deletedFileNames.count
        let unreadableMeasurements = audioStore.usageMeasurements
        runningStore.attachAudio(audio, to: ownID)
        await runningStore.pruneAudioToBudget()
        for _ in 0..<200 where audioStore.usageMeasurements < unreadableMeasurements + 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(audioStore.orphanSweeps, unreadableSweeps)
        XCTAssertEqual(audioStore.deletedFileNames.count, unreadableDeletions)
        XCTAssertEqual(runningStore.entries.first { $0.id == ownID }?.audio, audio)
        XCTAssertTrue(audioStore.storedFileNames.contains("orphan.wav"))

        let importingSuites = (0..<2).map { "fluid-history-importing-\($0)-\(UUID())" }
        defer { importingSuites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        let importingOwnDefaults = try XCTUnwrap(UserDefaults(suiteName: importingSuites[0]))
        let importingDefaults = try XCTUnwrap(ImportingDefaults(suiteName: importingSuites[1]))
        let importingURL = root.appendingPathComponent("importing.sqlite3")
        let lateImport = recorded(3, "imported-during-prune.wav")
        let importingStore = self.makeStore(
            writer: TranscriptionHistoryWriter(
                defaults: importingOwnDefaults,
                url: importingURL,
                otherInstallDefaults: [importingDefaults]
            ),
            audio: audioStore
        )
        try await importingStore.waitUntilLoaded()
        try importingDefaults.set(JSONEncoder().encode([lateImport]), forKey: Self.legacyKey)
        let lateImportPayload = try JSONEncoder().encode(lateImport).map { String(format: "%02x", $0) }.joined()
        importingDefaults.onNextRead = {
            Self.runSQL(importingURL, "INSERT INTO history VALUES ('\(lateImport.id.uuidString)', x'\(lateImportPayload)')")
            importingDefaults.removeObject(forKey: Self.legacyKey)
        }
        let importingOwnID = UUID()
        importingStore.addEntry(id: importingOwnID, rawText: "own", processedText: "Own dictation", appName: "Test", windowTitle: "Test")
        audioStore.storedFileNames = ["imported-during-prune.wav", "orphan.wav"]
        let importingDeletions = audioStore.deletedFileNames.count
        importingStore.attachAudio(audio, to: importingOwnID)
        try await waitForPrune(after: importingDeletions)
        XCTAssertNil(importingDefaults.onNextRead)
        XCTAssertEqual(Array(audioStore.deletedFileNames.dropFirst(importingDeletions)), ["orphan.wav", audio.fileName])
        XCTAssertEqual(audioStore.storedFileNames, ["imported-during-prune.wav"])

        let racingSuite = "fluid-history-legacy-race-\(UUID())"
        defer { UserDefaults().removePersistentDomain(forName: racingSuite) }
        let racingDefaults = try XCTUnwrap(RewritingDefaults(suiteName: racingSuite))
        let racingURL = root.appendingPathComponent("racing.sqlite3")
        let first = TranscriptionHistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1),
            rawText: "imported",
            processedText: "imported",
            appName: "Test",
            windowTitle: "Test",
            wasAIProcessed: false
        )
        let concurrent = TranscriptionHistoryEntry(
            timestamp: Date(timeIntervalSince1970: 2),
            rawText: "saved by the older instance during load",
            processedText: "saved by the older instance during load",
            appName: "Test",
            windowTitle: "Test",
            wasAIProcessed: false
        )
        try racingDefaults.set(JSONEncoder().encode([first]), forKey: Self.legacyKey)
        let rewritten = try JSONEncoder().encode([concurrent, first])
        racingDefaults.replacement = rewritten
        let racedStore = self.makeStore(writer: TranscriptionHistoryWriter(defaults: racingDefaults, url: racingURL), audio: audioStore)
        try await racedStore.waitUntilLoaded()
        XCTAssertEqual(racedStore.entries, [first])
        let racedSweeps = audioStore.orphanSweeps
        await racedStore.pruneAudioToBudget()
        XCTAssertEqual(audioStore.orphanSweeps, racedSweeps)
        XCTAssertEqual(racingDefaults.data(forKey: Self.legacyKey), rewritten)
        let nextLoad = try await TranscriptionHistoryWriter(defaults: racingDefaults, url: racingURL).load()
        XCTAssertEqual(nextLoad, [concurrent, first])
        XCTAssertNil(racingDefaults.data(forKey: Self.legacyKey))

        let markedURL = root.appendingPathComponent("marked.sqlite3")
        Self.runSQL(markedURL, "CREATE TABLE history (id TEXT PRIMARY KEY, payload BLOB NOT NULL)")
        Self.runSQL(markedURL, "CREATE TABLE metadata (key TEXT PRIMARY KEY)")
        Self.runSQL(markedURL, "INSERT INTO metadata(key) VALUES ('legacy_imported')")
        let markedSuite = "fluid-history-legacy-marked-\(UUID())"
        defer { UserDefaults().removePersistentDomain(forName: markedSuite) }
        let markedDefaults = try XCTUnwrap(UserDefaults(suiteName: markedSuite))
        let unimported = [concurrent, first]
        try markedDefaults.set(JSONEncoder().encode(unimported), forKey: Self.legacyKey)
        let markedLoad = try await TranscriptionHistoryWriter(defaults: markedDefaults, url: markedURL).load()
        XCTAssertEqual(markedLoad, unimported)
        XCTAssertNil(markedDefaults.data(forKey: Self.legacyKey))

        let source = try JSONEncoder().encode([first])
        markedDefaults.set(source, forKey: Self.legacyKey)
        Self.runSQL(markedURL, "CREATE TRIGGER reject_import BEFORE INSERT ON history BEGIN SELECT RAISE(FAIL, 'test disk failure'); END")
        do {
            _ = try await TranscriptionHistoryWriter(defaults: markedDefaults, url: markedURL).load()
            XCTFail("A failed legacy import must fail the load")
        } catch {}
        XCTAssertEqual(markedDefaults.data(forKey: Self.legacyKey), source)
    }

    // MARK: - Stars & Today Summary

    func testUnpinnedHistorySharesTheLoadedListUntilAnEdit() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-order-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let entries = [2, 4, 1, 3].map { index in
            TranscriptionHistoryEntry(
                timestamp: Date(timeIntervalSince1970: Double(index)),
                rawText: "Entry \(index)",
                processedText: "Entry \(index)",
                appName: index.isMultiple(of: 2) ? "Editor" : "Mail",
                windowTitle: "",
                wasAIProcessed: false
            )
        }
        try defaults.set(JSONEncoder().encode(entries), forKey: Self.legacyKey)
        let url = root.appendingPathComponent("history.sqlite3")
        let writer = TranscriptionHistoryWriter(defaults: defaults, url: url)
        let store = self.makeStore(writer: writer)
        try await store.waitUntilLoaded()

        let original = entries.sorted { $0.timestamp > $1.timestamp }
        let displayed = store.search(query: "", pinnedFirst: true)
        XCTAssertEqual(displayed, original)
        store.entries.withUnsafeBufferPointer { stored in
            displayed.withUnsafeBufferPointer { visible in
                XCTAssertEqual(visible.baseAddress, stored.baseAddress, "Opening unpinned History should not copy every entry")
            }
        }

        let ids = original.map(\.id)
        store.toggleStar(id: ids[3])
        store.toggleStar(id: ids[2])
        XCTAssertEqual(store.search(query: "", pinnedFirst: true).map(\.id), [ids[2], ids[3], ids[0], ids[1]])
        XCTAssertEqual(store.search(query: "Editor", pinnedFirst: true).map(\.id), [ids[2], ids[0]])
        XCTAssertEqual(store.search(query: "Mail", starredOnly: true, pinnedFirst: true).map(\.id), [ids[3]])
        XCTAssertEqual(store.entries.map(\.id), ids)
        XCTAssertEqual(displayed, original)
        await store.finishPendingWrites()
        let saved = try await writer.load()
        XCTAssertEqual(saved, store.entries)
    }

    func testInvalidRowIDCannotPublishPartialHistoryOrAudioReferences() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-invalid-id-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = root.appendingPathComponent("history.sqlite3")
        // Two full audio batches and a final partial batch, then a corrupt row.
        let entries = (0 ..< 513).map { index in
            TranscriptionHistoryEntry(
                timestamp: Date(timeIntervalSince1970: Double(1000 - index)),
                rawText: "Saved",
                processedText: "Saved",
                appName: "Mail",
                windowTitle: "",
                wasAIProcessed: false,
                audio: index == 1 ? nil : self.makeSampleAudio(fileName: "\(index).wav")
            )
        }
        let legacy = try JSONEncoder().encode(entries)
        defaults.set(legacy, forKey: Self.legacyKey)
        let writer = TranscriptionHistoryWriter(defaults: defaults, url: url)
        _ = try await writer.load()
        Self.runSQL(url, "INSERT INTO history SELECT 'bad-id', payload FROM history LIMIT 1")
        defaults.set(legacy, forKey: Self.legacyKey)
        let store = self.makeStore(writer: writer)
        await store.finishPendingWrites()
        XCTAssertFalse(store.hasLoaded)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNotNil(store.persistenceError)
        XCTAssertEqual(defaults.data(forKey: Self.legacyKey), legacy)
        do {
            _ = try await writer.savedAudioFileNames()
            XCTFail("A partial audio reference list could delete a saved recording")
        } catch {}

        Self.runSQL(url, "DELETE FROM history WHERE id = 'bad-id'")
        store.retryPersistence()
        try await store.waitUntilLoaded()
        XCTAssertEqual(store.entries, entries)
        XCTAssertNil(defaults.data(forKey: Self.legacyKey))
        let names = try await writer.savedAudioFileNames()
        XCTAssertEqual(names, Set(entries.compactMap { $0.audio?.fileName }))
    }

    func testStarsSearchBackupAndDeletion() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-stars-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let url = root.appendingPathComponent("stars.sqlite3")
        let writer = TranscriptionHistoryWriter(defaults: defaults, url: url)
        let store = self.makeStore(writer: writer)
        try await store.waitUntilLoaded()

        let older = TranscriptionHistoryEntry(
            timestamp: Date(timeIntervalSince1970: 1),
            rawText: "Original phrasing",
            processedText: "Reusable prompt",
            appName: "Editor",
            windowTitle: "Reference",
            wasAIProcessed: true,
            audio: self.makeSampleAudio(),
            isStarred: true
        )
        let newer = TranscriptionHistoryEntry(
            timestamp: Date(timeIntervalSince1970: 2),
            rawText: "Another prompt",
            processedText: "Another prompt",
            appName: "Test",
            windowTitle: "Test",
            wasAIProcessed: false
        )
        store.restore(from: [older, newer])
        XCTAssertEqual(store.search(query: "").map(\.id), [newer.id, older.id])
        XCTAssertEqual(store.search(query: "", pinnedFirst: true).map(\.id), [older.id, newer.id])
        XCTAssertEqual(store.search(query: "prompt", pinnedFirst: true).map(\.id), [older.id, newer.id])
        XCTAssertEqual(store.search(query: "Another", pinnedFirst: true).map(\.id), [newer.id])

        let storedOrder = store.entries
        let selectedID = store.selectedEntryID
        store.toggleStar(id: newer.id)
        XCTAssertEqual(store.search(query: "", pinnedFirst: true).map(\.id), [newer.id, older.id])
        store.toggleStar(id: older.id)
        XCTAssertEqual(store.search(query: "", pinnedFirst: true).map(\.id), [newer.id, older.id])
        store.toggleStar(id: newer.id)
        store.toggleStar(id: older.id)
        XCTAssertEqual(store.entries, storedOrder)
        XCTAssertEqual(store.selectedEntryID, selectedID)
        XCTAssertEqual(store.search(query: " ", starredOnly: true).map(\.id), [older.id])
        for query in ["PROMPT", "Original", "Editor", "Reference"] {
            XCTAssertEqual(store.search(query: query, starredOnly: true).map(\.id), [older.id])
        }
        XCTAssertTrue(store.search(query: "Another", starredOnly: true).isEmpty)
        XCTAssertTrue(older.replacingAudio(nil).isStarred)

        let backup = try JSONDecoder().decode([TranscriptionHistoryEntry].self, from: JSONEncoder().encode(store.makeBackupPayload()))
        store.toggleStar(id: older.id)
        await store.finishPendingWrites()
        let unstarred = try await writer.load()
        XCTAssertFalse(unstarred.contains(where: \.isStarred))
        store.restore(from: backup)
        await store.finishPendingWrites()
        let restored = try await TranscriptionHistoryWriter(defaults: defaults, url: url).load()
        let normalizedRestore = restored.map { entry in
            var copy = entry
            copy.searchRevision = backup.first(where: { $0.id == entry.id })?.searchRevision
            return copy
        }
        XCTAssertEqual(normalizedRestore, backup)

        store.selectEntryFromSearch(id: older.id)
        let firstRequest = try XCTUnwrap(store.searchSelectionRequest)
        store.selectEntryFromSearch(id: older.id)
        let repeatedRequest = try XCTUnwrap(store.searchSelectionRequest)
        XCTAssertNotEqual(firstRequest, repeatedRequest)
        store.consumeSearchSelectionRequest(firstRequest)
        XCTAssertEqual(store.searchSelectionRequest, repeatedRequest)
        store.consumeSearchSelectionRequest(repeatedRequest)
        XCTAssertNil(store.searchSelectionRequest)

        store.selectedEntryID = older.id
        store.toggleStar(id: older.id)
        XCTAssertNil(store.searchSelectionRequest)
        store.deleteEntry(id: older.id)
        XCTAssertEqual(store.selectedEntryID, newer.id)
        XCTAssertNil(store.searchSelectionRequest)
        store.toggleStar(id: older.id)
        await store.finishPendingWrites()
        let afterDelete = try await writer.load()
        XCTAssertEqual(afterDelete, restored.filter { $0.id == newer.id })
    }

    func testTodaySummaryDSTBoundariesAndCalendarChanges() async throws {
        let root = try self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "fluid-history-summary-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let formatter = ISO8601DateFormatter()
        var now = try XCTUnwrap(formatter.date(from: "2026-03-08T18:00:00Z"))
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let plusFourteen = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        var clockReads = 0

        let writer = TranscriptionHistoryWriter(defaults: defaults, url: root.appendingPathComponent("summary.sqlite3"))
        let store = self.makeStore(
            writer: writer,
            summaryNow: { clockReads += 1; return now },
            summaryCalendar: { calendar }
        )
        try await store.waitUntilLoaded()
        await store.waitForTodaySummary()

        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: now))
        XCTAssertEqual(day.duration, 23 * 3600)

        func makeEntry(_ timestamp: Date, _ text: String) -> TranscriptionHistoryEntry {
            TranscriptionHistoryEntry(
                timestamp: timestamp,
                rawText: text,
                processedText: text,
                appName: "Test",
                windowTitle: "Test",
                wasAIProcessed: false
            )
        }

        let yesterday = makeEntry(day.start.addingTimeInterval(-1), "not today")
        let first = makeEntry(day.start, "  one\t two\nthree  ")
        let last = makeEntry(day.end.addingTimeInterval(-1), "four")
        let tomorrow = makeEntry(day.end, "next day")

        store.restore(from: [yesterday])
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 0, transcriptions: 0))

        store.restore(from: [yesterday, first, last, tomorrow])
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 4, transcriptions: 2))
        XCTAssertEqual(store.entriesInRange(from: day.start, to: day.end).map(\.id), [tomorrow.id, last.id, first.id])

        let reads = clockReads
        let unchangedEntries = store.entries
        for _ in 0..<10_000 {
            XCTAssertEqual(store.todaySummary.words, 4)
        }
        XCTAssertEqual(clockReads, reads)
        store.attachAudio(self.makeSampleAudio(), to: first.id)
        await store.waitForTodaySummary()
        XCTAssertEqual(clockReads, reads)
        XCTAssertEqual(store.entries.map(\.processedText), unchangedEntries.map(\.processedText))
        XCTAssertEqual(store.selectedEntryID, unchangedEntries.first?.id)
        store.deleteEntry(id: UUID())
        store.deleteEntries(ids: [])
        await store.waitForTodaySummary()
        XCTAssertEqual(clockReads, reads)

        let additionID = UUID()
        store.addEntry(id: additionID, timestamp: now, rawText: "new text", processedText: "new text", appName: "Test", windowTitle: "Test")
        store.deleteEntry(id: first.id)
        store.deleteEntries(ids: [last.id])
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 2, transcriptions: 1))
        store.addEntry(timestamp: now, rawText: "", processedText: " \n ", appName: "Test", windowTitle: "Test")
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 2, transcriptions: 1))

        store.restore(from: Array(repeating: first, count: 10_000))
        await Task.yield()
        store.restore(from: [yesterday, first, last, tomorrow])
        store.deleteEntries(ids: [first.id, last.id])
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 0, transcriptions: 0))

        var replacedFromSubscriber = false
        let subscription = store.$todaySummary.sink { summary in
            guard summary.words == 3, !replacedFromSubscriber else { return }
            replacedFromSubscriber = true
            store.restore(from: [yesterday, tomorrow])
        }
        store.restore(from: [first])
        await store.waitForTodaySummary()
        XCTAssertTrue(replacedFromSubscriber)
        XCTAssertEqual(store.todaySummary, .init(words: 0, transcriptions: 0))
        subscription.cancel()

        now = day.end.addingTimeInterval(1)
        store.refreshTodaySummaryForCalendarChange()
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 2, transcriptions: 1))

        now = day.end.addingTimeInterval(12 * 3600)
        calendar.timeZone = plusFourteen
        store.refreshTodaySummaryForCalendarChange()
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 0, transcriptions: 0))

        now = yesterday.timestamp
        calendar.timeZone = losAngeles
        store.refreshTodaySummaryForCalendarChange()
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 2, transcriptions: 1))

        let settledReads = clockReads
        store.refreshTodaySummaryForCalendarChange()
        await store.waitForTodaySummary()
        XCTAssertEqual(clockReads, settledReads + 1)

        store.clearAllHistory()
        await store.waitForTodaySummary()
        XCTAssertEqual(store.todaySummary, .init(words: 0, transcriptions: 0))
        await store.finishPendingWrites()
    }
}
