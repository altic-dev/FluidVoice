import AppKit
@testable import FluidVoice_Debug
import UserNotifications
import XCTest

@MainActor
final class YearReviewTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: "America/Los_Angeles") else {
            preconditionFailure("Missing test time zone")
        }
        value.timeZone = zone
        return value
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        guard let result = self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) else {
            preconditionFailure("Invalid test date")
        }
        return result
    }

    private var period: ReviewPeriod {
        ReviewPeriod(now: self.date(2026, 12, 20), calendar: self.calendar)
    }

    private var lines: ReviewLines {
        ReviewLines(seed: 0, year: 2026)
    }

    /// Enough data for every slide.
    private var fullReview: YearReview {
        var review = YearReview(
            period: self.period,
            words: 118_800,
            count: 2148,
            days: 186,
            best: 21,
            longest: 842,
            singles: 7,
            cleanups: 1246
        )
        review.apps = [
            .init(name: "Mail", sessions: 408, words: 16_320),
            .init(name: "Notes", sessions: 350, words: 4200),
            .init(name: "Safari", sessions: 57, words: 1140),
        ]
        review.speech = YearReview.Model(["parakeet-tdt": 1800, "other": 348])
        review.editor = YearReview.Model(["fluid-1.1-splash": 902])
        review.peakHour = 23
        review.peakCount = 312
        return review
    }

    private let fullExtras = ReviewExtras(dictionary: 42, chats: 18, meetings: 42, meetingSeconds: 94_500, files: 14, fileSeconds: 23_456)

    private func temporaryDefaults() throws -> (UserDefaults, String) {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        self.addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    private func entry(
        _ day: Int,
        app: String = "Notes",
        text: String = "Hello",
        model: String? = nil,
        cleanup: String? = nil,
        failed: Bool = false,
        hour: Int = 11
    ) -> TranscriptionHistoryEntry {
        let audio = model.map {
            DictationAudioMetadata(fileName: "private.wav", durationMilliseconds: 2000, byteCount: 10, sampleRate: 16_000, channels: 1, model: $0)
        }
        return TranscriptionHistoryEntry(
            timestamp: self.date(2026, 3, day, hour),
            rawText: text,
            processedText: text,
            appName: app,
            windowTitle: "private",
            wasAIProcessed: cleanup != nil,
            processingModel: cleanup,
            aiProcessingError: failed ? "fallback" : nil,
            audio: audio
        )
    }

    private func review(_ entries: [TranscriptionHistoryEntry]) throws -> YearReview? {
        try StatsSnapshot.build(entries: entries, now: self.period.now, calendar: self.calendar).yearReview
    }

    func testSeasonAndLocalYearBoundary() {
        let preview = ReviewPeriod(now: self.date(2026, 12, 15), calendar: self.calendar)
        XCTAssertTrue(preview.isAvailable)
        XCTAssertFalse(preview.contains(preview.now.addingTimeInterval(1)))
        XCTAssertEqual(ReviewPeriod(now: self.date(2026, 12, 14), calendar: self.calendar).year, 2025)
        let january = ReviewPeriod(now: self.date(2027, 1, 14), calendar: self.calendar)
        XCTAssertTrue(january.isAvailable)
        XCTAssertEqual(january.year, 2026)
        XCTAssertTrue(january.contains(self.date(2026, 1, 1)))
        XCTAssertFalse(january.contains(self.date(2026, 1, 1).addingTimeInterval(-1)))
        XCTAssertTrue(january.contains(self.date(2027, 1, 1).addingTimeInterval(-1)))
        XCTAssertFalse(january.contains(self.date(2027, 1, 1)))
        XCTAssertFalse(ReviewPeriod(now: self.date(2027, 2, 1), calendar: self.calendar).isAvailable)
    }

    func testReviewDisappearsAtLocalMidnightWithoutChangingStats() throws {
        let entries = (0..<20).map { self.entry(1 + $0 % 5) }
        let cutoff = self.date(2027, 1, 15)
        let start = self.date(2026, 12, 15)
        func stats(_ now: Date) throws -> StatsSnapshot {
            try StatsSnapshot.build(entries: entries, now: now, calendar: self.calendar)
        }
        XCTAssertNil(try stats(start.addingTimeInterval(-1)).yearReview)
        XCTAssertEqual(try stats(start).yearReview?.count, 20)
        let before = try stats(cutoff.addingTimeInterval(-1))
        XCTAssertEqual(before.yearReview?.period.year, 2026)
        let after = try stats(cutoff)
        XCTAssertNil(after.yearReview)
        XCTAssertEqual(after.totalWords, before.totalWords)
        XCTAssertEqual(after.totalTranscriptions, 20)
        XCTAssertNil(try stats(self.date(2027, 6, 1)).yearReview)
    }

    func testNotificationPermissionAndPayload() {
        typealias Service = NotificationService
        XCTAssertEqual(Service.Permission(status: .authorized), .granted)
        XCTAssertEqual(Service.Permission(status: .notDetermined), .undetermined)
        XCTAssertEqual(Service.Permission(status: .denied), .denied)
        XCTAssertEqual(Service.Payload(userInfo: Service.yearReviewContent(year: 2026).userInfo), .yearReview(year: 2026))
        for payload in [Service.Payload.aiProcessingFallback, .commandModeFailure] {
            XCTAssertEqual(Service.Payload(userInfo: payload.userInfo), payload)
        }
        XCTAssertNil(Service.Payload(userInfo: ["kind": "yearReview"]))
    }

    func testEligibilityIgnoresWhitespaceAndOutOfPeriodHistory() throws {
        var entries = (0..<19).map { self.entry(6 + $0 % 4) }
        entries.append(self.entry(10, text: " \n "))
        entries.append(TranscriptionHistoryEntry(
            timestamp: self.period.start.addingTimeInterval(-1),
            rawText: "",
            processedText: "previous year",
            appName: "Mail",
            windowTitle: "",
            wasAIProcessed: false
        ))
        XCTAssertNil(try self.review(entries))
        entries.append(self.entry(6))
        XCTAssertNil(try self.review(entries))
        entries.append(self.entry(10))
        let result = try XCTUnwrap(self.review(entries))
        XCTAssertEqual(result.words, 21)
        XCTAssertEqual(result.best, 5)
        XCTAssertEqual(result.days, 5)
        XCTAssertNil(try self.review([]))
    }

    func testCoverageAndSuccessfulCleanups() throws {
        let rows = (0..<40).map { index in
            self.entry(index % 5 + 1, model: index < 20 ? "parakeet-tdt" : nil, cleanup: "fluid-1.1-splash", failed: index >= 10)
        }
        let result = try XCTUnwrap(self.review(rows))
        XCTAssertEqual(result.speech?.known, 20)
        XCTAssertEqual(result.cleanups, 10)
        XCTAssertEqual(result.editor?.count, 10)
        XCTAssertNil(try self.review(rows + [self.entry(3)])?.speech)
        XCTAssertNil(try self.review(Array(rows.dropFirst()))?.speech)
        XCTAssertNil(try self.review(Array(rows.dropFirst()))?.editor)
        XCTAssertNil(YearReview.Model(["a": 10, "b": 10]))
    }

    func testAppTiesComparisonAndUnknownNames() throws {
        var rows = (0..<20).map { self.entry(1 + $0 % 5, app: "Mail") }
        rows += (0..<20).map { self.entry(1 + $0 % 5, text: "two words", hour: 13) }
        let result = try XCTUnwrap(self.review(rows))
        XCTAssertNil(result.peakHour)
        func scenes(_ review: YearReview) -> [ReviewScene] {
            review.scenes(typingWPM: 150, weekdays: false, extras: ReviewExtras(), lines: self.lines)
        }
        XCTAssertEqual(scenes(result).map(\.id), [.privacy, .words, .apps, .comparison, .finale])
        XCTAssertEqual(scenes(result)[2].bars.map(\.name), ["Mail", "Notes"])
        XCTAssertEqual(scenes(result)[3].bars.map(\.name), ["Mail", "Notes"])
        let fewer = try XCTUnwrap(self.review(Array(rows.dropLast())))
        XCTAssertFalse(scenes(fewer).contains { $0.id == .comparison })
        let unknown = try XCTUnwrap(self.review((0..<20).map { self.entry($0 % 5 + 1, app: " Unknown ") }))
        XCTAssertTrue(unknown.apps.isEmpty)
        XCTAssertFalse(scenes(unknown).contains { $0.id == .apps })
    }

    func testAppHighlightsIncludeSingleUsesAndKeepTheTopThree() throws {
        let names = ["Mail", "Mail", "Notes", "Safari", "Xcode"]
        var rows = names.enumerated().map { self.entry($0.offset + 1, app: $0.element) }
        rows += (0..<15).map { self.entry(1 + $0 % 5, app: "Unknown") }
        let data = try XCTUnwrap(self.review(rows))
        let scenes = data.scenes(typingWPM: 40, weekdays: false, extras: ReviewExtras(), lines: self.lines)
        let apps = try XCTUnwrap(scenes.first { $0.id == .apps })
        XCTAssertEqual(apps.bars.map(\.name), ["Mail", "Notes", "Safari"])
        XCTAssertEqual(apps.bars.last?.sessions, 1)
        XCTAssertFalse(scenes.contains { $0.id == .comparison })
    }

    func testOptionalSceneThresholdsAndDependents() {
        var data = YearReview(period: self.period, words: 800, count: 20, days: 7, best: 6, longest: 299, singles: 5, cleanups: 9)
        let sparse = ReviewExtras(dictionary: 2, chats: 1, meetings: 1, files: 1)
        XCTAssertEqual(data.scenes(typingWPM: 0, weekdays: false, extras: sparse, lines: self.lines).map(\.id), [.privacy, .words, .finale])
        data.longest = 300
        data.best = 7
        data.cleanups = 10
        data.editor = YearReview.Model(["private-deployment-name": 10])
        let eligible = ReviewExtras(dictionary: 3, chats: 2, meetings: 2, meetingSeconds: 60, files: 2, fileSeconds: 45)
        let scenes = data.scenes(typingWPM: 40, weekdays: false, extras: eligible, lines: self.lines)
        XCTAssertEqual(scenes.map(\.id), [.privacy, .words, .time, .cleanup, .dictionary, .command, .meetings, .files, .streak, .longest, .singles, .finale])
    }

    func testRetainedRecordsAndDistinctDictionaryRules() {
        let start = self.period.start
        let message = ChatMessage(role: .user, content: "private")
        let chats = [
            ChatSession(createdAt: start, isArchived: true, messages: [message]),
            ChatSession(createdAt: start),
            ChatSession(createdAt: start.addingTimeInterval(-1), messages: [message]),
        ]
        let rule = SettingsStore.CustomDictionaryEntry(triggers: ["one", "two"], replacement: "private")
        let files = [0, 10, -1].map { FileTranscriptionEntry(
            timestamp: start,
            fileName: "private",
            duration: Double($0),
            processingTime: 0,
            confidence: 1,
            text: "private"
        ) }
        let config = MeetingCaptureConfiguration(mode: .inRoom, title: "private", microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic"))
        var meeting = MeetingSession(
            configuration: config,
            startedAt: start,
            timebase: MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
        let unfinished = meeting
        meeting.state = .completed
        meeting.endedAt = start.addingTimeInterval(500)
        let result = ReviewExtras.summarize(period: self.period, meetings: [unfinished, meeting], files: files, chats: chats, dictionary: [rule, rule])
        XCTAssertEqual(result.chats, 1)
        XCTAssertEqual(result.files, 1)
        XCTAssertEqual(result.fileSeconds, 10)
        XCTAssertEqual(result.dictionary, 1)
        XCTAssertEqual(result.meetings, 1)
        XCTAssertEqual(result.meetingSeconds, 500)
    }

    func testCampaignRequiresAnUpgradeAndReservesOnce() throws {
        let (defaults, _) = try self.temporaryDefaults()
        let campaign = YearReviewCampaign(defaults: defaults, year: 2026)
        XCTAssertFalse(campaign.prepare(version: "1.6.9", build: "1", fresh: false, available: false))
        XCTAssertFalse(campaign.prepare(version: "1.6.9", build: "1", fresh: false, available: true))
        XCTAssertFalse(campaign.prepare(version: "1.6.7", build: "1", fresh: false, available: true))
        XCTAssertTrue(campaign.prepare(version: "1.6.15", build: "1", fresh: false, available: true))
        XCTAssertTrue(campaign.prepare(version: "1.6.15", build: "1", fresh: false, available: true))
        XCTAssertTrue(campaign.finish())
        XCTAssertFalse(campaign.finish())
        XCTAssertFalse(campaign.prepare(version: "1.6.16", build: "2", fresh: false, available: true))
        let following = YearReviewCampaign(defaults: defaults, year: 2027)
        XCTAssertFalse(following.prepare(version: "1.6.17", build: "1", fresh: false, available: false))
        XCTAssertTrue(following.prepare(version: "1.6.17", build: "2", fresh: false, available: true))
    }

    func testFirstInstallAndLegacyUpgrade() throws {
        let (defaults, name) = try self.temporaryDefaults()
        let campaign = YearReviewCampaign(defaults: defaults, year: 2026)
        XCTAssertTrue(campaign.prepare(version: "1.6.15", build: "1", fresh: false, available: true))
        defaults.removePersistentDomain(forName: name)
        defaults.set(["1.5.0 (7)"], forKey: ReleaseHighlightsPolicy.seenKey)
        XCTAssertTrue(campaign.prepare(version: "1.6.15", build: "10", fresh: false, available: true))
        defaults.removePersistentDomain(forName: name)
        XCTAssertFalse(campaign.prepare(version: "1.6.15", build: "10", fresh: true, available: true))
        XCTAssertFalse(campaign.prepare(version: "1.6.15", build: "11", fresh: false, available: true))
    }

    func testTotalsLeaveOutTimeWhenNoneWasSaved() {
        let data = YearReview(period: self.period, words: 118_800, count: 2148, days: 186)
        XCTAssertEqual(
            ReviewTotals(review: data, typingWPM: 40).metrics.map(\.1),
            [data.count.formatted(), data.days.formatted(), "36h 18m"]
        )
        XCTAssertEqual(ReviewTotals(review: data, typingWPM: 150).metrics.count, 2)
    }

    func testFinaleDisclosesOnlyCharactersThatRevealSomething() throws {
        let plain = YearReview(period: self.period, words: 9000, count: 100, days: 20)
        var nocturnal = plain
        nocturnal.peakHour = 23
        nocturnal.peakCount = 60
        let busy = ReviewExtras(meetings: 5, meetingSeconds: 9000)
        func disclosure(_ review: YearReview, _ extras: ReviewExtras) throws -> String? {
            let scenes = review.scenes(typingWPM: 40, weekdays: false, extras: extras, lines: self.lines)
            return try ReviewSlide(scene: XCTUnwrap(scenes.last), review: review, typingWPM: 40, weekdays: false).disclosure
        }
        XCTAssertNil(try disclosure(plain, ReviewExtras()))
        let peak = try XCTUnwrap(disclosure(nocturnal, ReviewExtras()))
        let meetings = try XCTUnwrap(disclosure(plain, busy))
        let both = try XCTUnwrap(disclosure(nocturnal, busy))
        XCTAssertEqual(Set([peak, meetings, both]).count, 3)
    }

    func testEveryStorySlideExportsBothSizes() async throws {
        let review = self.fullReview
        let scenes = review.scenes(typingWPM: 40, weekdays: false, extras: self.fullExtras, lines: self.lines)
        XCTAssertEqual(scenes.map(\.id), [.privacy, .words, .time, .apps, .comparison, .speech, .cleanup, .editor, .dictionary, .command, .meetings, .files, .peak, .streak, .longest, .singles, .finale])
        for scene in scenes {
            let export = ReviewSlide(scene: scene, review: review, typingWPM: 40, weekdays: false)
            XCTAssertTrue(export.imageDescription.contains(scene.title))
            if [.apps, .comparison, .finale].contains(scene.id) {
                XCTAssertNotNil(export.disclosure)
            } else {
                XCTAssertNil(export.disclosure)
            }
            for format in ReviewExportFormat.allCases {
                let rendered = await export.rendered(format: format)
                let bitmap = try XCTUnwrap(rendered)
                XCTAssertEqual(bitmap.pixelsWide, format == .story ? 1080 : 1600)
                XCTAssertEqual(bitmap.pixelsHigh, format == .story ? 1920 : 900)
                // An HDR app icon would switch the whole export to a dim 16-bit image.
                XCTAssertEqual(bitmap.bitsPerSample, 8)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 10_000)
            }
        }
    }

    func testStreakTracksTheSelectedCalendar() throws {
        let data = YearReview(period: self.period, words: 1000, count: 40, days: 21, best: 7, weekdayBest: 15)
        for weekdays in [false, true] {
            let scenes = data.scenes(typingWPM: 40, weekdays: weekdays, extras: ReviewExtras(), lines: self.lines)
            let scene = try XCTUnwrap(scenes.first { $0.id == .streak })
            XCTAssertTrue(scene.title.contains(weekdays ? "15" : "7"))
        }
    }

    func testSparseAndMissingAppAndModelData() throws {
        for count in [1, 4, 9, 10, 11] {
            var rows = (0..<count).map { self.entry(1 + $0 % 5, app: "Notes", cleanup: "fluid-1.1-splash") }
            rows += (count..<20).map { self.entry(1 + $0 % 5, app: " ", hour: 11 + $0 % 2) }
            let data = try XCTUnwrap(self.review(rows))
            let ids = data.scenes(typingWPM: 40, weekdays: true, extras: ReviewExtras(), lines: self.lines).map(\.id)
            XCTAssertTrue(ids.contains(.apps))
            XCTAssertEqual(ids.contains(.cleanup), count >= 10)
            XCTAssertEqual(ids.contains(.editor), count >= 10)
            XCTAssertFalse(ids.contains(.speech))
            XCTAssertFalse(ids.contains(.time))
        }
    }

    func testLightWavePropagatesOvershootsAndSettles() {
        XCTAssertEqual(ReviewLightWave.response(phase: 0, position: 0), 0)
        XCTAssertGreaterThan(ReviewLightWave.response(phase: 0.16, position: 0), 1)
        XCTAssertEqual(ReviewLightWave.response(phase: 0.16, position: 1), 0)
        for line in 0...40 {
            let x = Double(line) / 40
            XCTAssertEqual(ReviewLightWave.response(phase: 0.99, position: x), 1, accuracy: 0.002)
            XCTAssertEqual(ReviewLightWave.response(phase: 1, position: x), 1)
        }
    }

    func testHighlightsIncludeWorkDoneAfterStatsWasBuilt() {
        let later = self.period.now.addingTimeInterval(3600)
        let file = FileTranscriptionEntry(timestamp: later, fileName: "private", duration: 60, processingTime: 0, confidence: 1, text: "private")
        func files(at now: Date) -> Int {
            let period = self.period.extended(to: now, calendar: self.calendar)
            return ReviewExtras.summarize(period: period, meetings: [], files: [file], chats: [], dictionary: []).files
        }
        XCTAssertEqual(files(at: self.period.now), 0)
        XCTAssertEqual(files(at: later), 1)
        XCTAssertEqual(self.period.extended(to: self.date(2027, 12, 20), calendar: self.calendar), self.period)
    }

    func testShortPlaybackStaysStoppedAfterItEnds() {
        var playback = ReviewPlayback(length: 4)
        playback.play(at: 10)
        playback.pause(at: 15)
        playback.play(at: 100)
        XCTAssertFalse(playback.running)
        XCTAssertEqual(playback.time(at: 200), 4)
    }

    func testPlaybackStartsPausesAndHoldsUntilManualNavigation() {
        var playback = ReviewPlayback()
        playback.play(at: 10)
        XCTAssertTrue(playback.running)
        XCTAssertEqual(playback.time(at: 12), 2)
        playback.pause(at: 12)
        XCTAssertFalse(playback.running)
        XCTAssertEqual(playback.time(at: 60), 2)
        playback.play(at: 60)
        playback.play(at: 61)
        XCTAssertEqual(playback.time(at: 64), ReviewPlayback.duration)
        playback.pause(at: 65)
        XCTAssertTrue(playback.finished)
        playback.play(at: 100)
        XCTAssertFalse(playback.running)
        XCTAssertEqual(playback.time(at: 102), ReviewPlayback.duration)
    }

    func testEachUserKeepsOneOfThreeLinesAcrossReplays() throws {
        let (defaults, _) = try self.temporaryDefaults()
        let first = ReviewLines.saved(year: 2026, defaults: defaults)
        XCTAssertEqual(ReviewLines.saved(year: 2026, defaults: defaults).seed, first.seed)
        // A fixed expectation catches a hash that changes between launches.
        XCTAssertEqual([ReviewScene.Kind.privacy, .words, .meetings].map(self.lines.index), [2, 2, 2])

        let review = self.fullReview
        var seen: [ReviewScene.Kind: Set<String>] = [:]
        for seed in 0..<60 {
            let lines = ReviewLines(seed: seed, year: 2026)
            let story = [review.cover(lines)] + review.scenes(typingWPM: 40, weekdays: false, extras: self.fullExtras, lines: lines)
            for scene in story {
                seen[scene.id, default: []].insert(scene.caption)
            }
        }
        XCTAssertEqual(seen.count, 18)
        for (kind, captions) in seen {
            XCTAssertEqual(captions.count, 3, kind.rawValue)
        }
    }

    func testPausedAndCompletedStoryFrames() {
        let motion = ReviewMotion(time: 0.5)
        XCTAssertEqual(motion.spring(1), 0)
        XCTAssertGreaterThan(motion.spring(0.1, damping: 0.6), 1)
        XCTAssertEqual(motion.ramp(0, 1), 0.5)
        let last = ReviewMotion(time: ReviewPlayback.duration)
        XCTAssertEqual(last.spring(2), 1)
        XCTAssertEqual(last.ramp(0.6, 5.4), 1)
    }
}
