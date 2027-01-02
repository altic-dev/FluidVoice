@testable import FluidVoice_Debug
import Foundation
import SQLite3
import XCTest

final class AnalyticsDatabaseTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        self.temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FluidVoiceAnalyticsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: self.temporaryDirectory)
    }

    func testBetaPerformanceCollectionUsesInstalledVersion() {
        XCTAssertTrue(AnalyticsBuildPolicy.automaticallyCollectsDictationPerformance(appVersion: "1.6.10-beta.1"))
        XCTAssertTrue(AnalyticsBuildPolicy.automaticallyCollectsDictationPerformance(appVersion: "2.0-BETA"))
        XCTAssertFalse(AnalyticsBuildPolicy.automaticallyCollectsDictationPerformance(appVersion: "1.6.10"))
        XCTAssertFalse(AnalyticsBuildPolicy.automaticallyCollectsDictationPerformance(appVersion: "unknown"))
    }

    func testDictationSummaryIsOneStableLineAndNamesSlowestStage() {
        let line = DictationPerformanceLogSummary.line(
            asrMilliseconds: 52,
            aiMilliseconds: 150,
            readyMilliseconds: 225,
            outcome: "success"
        )

        XCTAssertEqual(
            line,
            "DICTATION_SUMMARY asrMs=52 aiMs=150 appOverheadMs=23 readyMs=225 " +
                "slowest=ai outcome=success"
        )
        XCTAssertFalse(line.contains("\n"))
    }

    func testBetaPerformanceIsAggregatedIntoOneDailyDistribution() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        try database.recordDictationPerformance(
            asrMilliseconds: 20,
            fluidIntelligenceMilliseconds: 100,
            measuredAppVersion: "1.6.10-beta.1",
            at: firstDay
        )
        try database.recordDictationPerformance(
            asrMilliseconds: 60,
            fluidIntelligenceMilliseconds: 900,
            measuredAppVersion: "1.6.10-beta.1",
            at: firstDay.addingTimeInterval(60)
        )
        try database.recordDictationPerformance(
            asrMilliseconds: 1600,
            fluidIntelligenceMilliseconds: nil,
            measuredAppVersion: "1.6.10-beta.1",
            at: firstDay.addingTimeInterval(120)
        )
        try database.finalizeDays(before: secondDay)

        let events = try self.events(in: database).filter {
            $0.name == AnalyticsEvent.dictationPerformanceDailySummary.rawValue
        }
        let summary = try XCTUnwrap(events.first)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(summary.properties["measured_app_version"] as? String, "1.6.10-beta.1")
        XCTAssertEqual(summary.properties["measured_os_version"] as? String, "macOS 15.6.1")
        XCTAssertEqual(summary.properties["asr_sample_count"] as? Int, 3)
        XCTAssertEqual(summary.properties["asr_p50_bucket"] as? String, "75")
        XCTAssertEqual(summary.properties["asr_p95_bucket"] as? String, "2000")
        XCTAssertEqual(summary.properties["fluid_intelligence_sample_count"] as? Int, 2)
        XCTAssertEqual(summary.properties["fluid_intelligence_p50_bucket"] as? String, "100")
        XCTAssertEqual(summary.properties["fluid_intelligence_p95_bucket"] as? String, "1000")
        XCTAssertNil(summary.properties["asr_average_ms"])
        XCTAssertNil(summary.properties["asr_max_ms"])
        XCTAssertNil(summary.properties["fluid_intelligence_average_ms"])
        XCTAssertNil(summary.properties["fluid_intelligence_max_ms"])
        XCTAssertNil(summary.properties["os_version"])
        XCTAssertNil(summary.properties["transcript"])
        XCTAssertNil(summary.properties["window_title"])
    }

    func testBetaPerformanceAggregatesTPSByFluidModelWithoutRawDictationData() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        for tps in [145.0, 201.0, 254.0] {
            try database.recordDictationPerformance(
                fluidModel: .mini,
                tokensPerSecond: tps,
                measuredAppVersion: "1.6.10-beta.7",
                at: firstDay
            )
        }
        try database.recordDictationPerformance(
            fluidModel: .pico,
            tokensPerSecond: 317,
            measuredAppVersion: "1.6.10-beta.7",
            at: firstDay
        )
        try database.finalizeDays(before: secondDay)

        let summary = try XCTUnwrap(
            try self.events(in: database).first {
                $0.name == AnalyticsEvent.dictationPerformanceDailySummary.rawValue
            }
        )
        XCTAssertEqual(summary.properties["histogram_schema_version"] as? Int, 2)
        XCTAssertEqual(summary.properties["mini_tps_sample_count"] as? Int, 3)
        XCTAssertEqual(summary.properties["mini_tps_p50_bucket"] as? String, "300")
        XCTAssertEqual(summary.properties["mini_tps_p95_bucket"] as? String, "300")
        XCTAssertEqual(summary.properties["pico_tps_sample_count"] as? Int, 1)
        XCTAssertEqual(summary.properties["pico_tps_p50_bucket"] as? String, "500")
        XCTAssertNil(summary.properties["transcript"])
        XCTAssertNil(summary.properties["output_tokens"])
        XCTAssertNil(summary.properties["generation_seconds"])
    }

    func testBetaPerformanceRejectsUnknownModelsAndInvalidTPS() throws {
        XCTAssertNil(AnalyticsFluidIntelligenceModel(modelID: "custom-model"))

        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)
        try database.recordDictationPerformance(
            fluidModel: .mini,
            tokensPerSecond: .nan,
            measuredAppVersion: "1.6.10-beta.7",
            at: firstDay
        )
        try database.finalizeDays(before: secondDay)

        XCTAssertTrue(try self.events(in: database).isEmpty)
    }

    func testOptOutClearsUnfinishedBetaPerformanceSummary() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        try database.recordDictationPerformance(
            asrMilliseconds: 75,
            fluidIntelligenceMilliseconds: 200,
            measuredAppVersion: "1.6.10-beta.1",
            at: firstDay
        )
        try database.purgeAll()
        try database.finalizeDays(before: secondDay)

        XCTAssertTrue(try self.events(in: database).isEmpty)
    }

    func testOptOutClearsQueuedAndPendingInsertionAndBetaPerformance() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        // Keep both an already queued summary and an unfinished day's aggregates.
        for day in [firstDay, secondDay] {
            try database.recordDictationPerformance(
                asrMilliseconds: 75,
                fluidIntelligenceMilliseconds: 200,
                measuredAppVersion: "1.6.10-beta.1",
                at: day
            )
            try database.recordInsertionLatency(
                path: .clipboard,
                outcome: .dispatched,
                requestMilliseconds: 80,
                readyMilliseconds: 90,
                toggleStopMilliseconds: 100,
                at: day
            )
        }

        try database.purgeAll()

        XCTAssertTrue(try self.events(in: database).isEmpty)

        // A same-day opt-in must not resurrect either insertion or toggle-stop samples.
        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .dispatched,
            requestMilliseconds: 5,
            readyMilliseconds: nil,
            at: secondDay.addingTimeInterval(60)
        )
        try database.finalizeDays(before: secondDay.addingTimeInterval(24 * 60 * 60))

        let events = try self.events(in: database)
        let betaSummaries = events.filter { $0.name == AnalyticsEvent.dictationPerformanceDailySummary.rawValue }
        XCTAssertTrue(betaSummaries.isEmpty)
        let insertionSummaries = try self.insertionSummaries(in: database)
        XCTAssertEqual(insertionSummaries.count, 1)
        let insertion = try XCTUnwrap(insertionSummaries.first)
        XCTAssertEqual(insertion.properties["request_count"] as? Int, 1)
        XCTAssertEqual(insertion.properties["request_total_ms"] as? Int, 5)
        XCTAssertEqual(insertion.properties["ready_count"] as? Int, 0)
        XCTAssertNil(insertion.properties["toggle_stop_to_dispatch_count"])
        XCTAssertNil(insertion.properties["toggle_stop_to_dispatch_total_ms"])
    }

    func testPerformanceSummaryKeepsOSVersionFromMeasurementTime() throws {
        let databaseURL = self.temporaryDirectory.appendingPathComponent("analytics-os.sqlite3")
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        do {
            let database = try self.makeDatabase(
                url: databaseURL,
                osVersion: "macOS 15.6.1"
            )
            try database.recordDictationPerformance(
                asrMilliseconds: 75,
                fluidIntelligenceMilliseconds: 200,
                measuredAppVersion: "1.6.10-beta.1",
                at: firstDay
            )
        }

        let upgraded = try self.makeDatabase(
            url: databaseURL,
            osVersion: "macOS 16.0"
        )
        try upgraded.finalizeDays(before: secondDay)
        let summary = try XCTUnwrap(
            try self.events(in: upgraded).first {
                $0.name == AnalyticsEvent.dictationPerformanceDailySummary.rawValue
            }
        )
        XCTAssertEqual(summary.properties["measured_os_version"] as? String, "macOS 15.6.1")
    }

    func testDetailedSummaryDoesNotContainAnActivityPing() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 UTC
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)
        let transcription = AnalyticsModelDescriptor(provider: "Fluid Audio", model: "Parakeet TDT")
        let ai = AnalyticsModelDescriptor(provider: "OpenAI", model: "gpt-x")

        try database.recordUsage(mode: .dictation, transcriptionModel: transcription, aiModel: ai, at: firstDay)
        try database.recordUsage(mode: .dictation, transcriptionModel: transcription, aiModel: nil, at: firstDay)
        try database.recordUsage(mode: .command, transcriptionModel: transcription, aiModel: nil, at: firstDay)
        try database.recordInsertionLatency(
            path: .direct,
            outcome: .dispatched,
            requestMilliseconds: 10,
            readyMilliseconds: nil,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .pasteCommandFailed,
            requestMilliseconds: 10,
            readyMilliseconds: nil,
            at: firstDay
        )
        XCTAssertTrue(try self.events(in: database).isEmpty)

        try database.finalizeDays(before: secondDay)

        // Detailed summaries are ready right away rather than waiting for the week to end.
        let events = try self.events(in: database, at: secondDay)
        XCTAssertEqual(events.map(\.name), [AnalyticsEvent.dailySummary.rawValue])
        let summary = try XCTUnwrap(events.first?.properties)
        XCTAssertEqual(summary["summary_date"] as? String, "2025-01-01")
        XCTAssertNil(summary["activity_kind"])
        XCTAssertNil(summary["activity_date"])
        XCTAssertEqual(summary["dictation_count"] as? Int, 2)
        XCTAssertEqual(summary["command_count"] as? Int, 1)
        XCTAssertEqual(summary["ram_gb"] as? Int, 24)
        XCTAssertEqual(summary["chip"] as? String, "Apple M3 Pro")
        XCTAssertNil(summary["$set"])
        XCTAssertNil(summary["$geoip_disable"])

        XCTAssertEqual(summary["transcription_models"] as? [String], ["fluid_audio/parakeet_tdt"])
        XCTAssertEqual(summary["ai_models"] as? [String], ["openai/gpt-x"])
        let models = try XCTUnwrap(summary["model_usage"] as? [[String: Any]])
        XCTAssertEqual(models.count, 3)
        let dictationTranscription = try XCTUnwrap(models.first {
            $0["role"] as? String == "transcription" && $0["mode"] as? String == "dictation"
        })
        XCTAssertEqual(dictationTranscription["provider"] as? String, "fluid_audio")
        XCTAssertEqual(dictationTranscription["model"] as? String, "parakeet_tdt")
        XCTAssertEqual(dictationTranscription["use_count"] as? Int, 2)

        XCTAssertEqual((summary["insertion_latency"] as? [[String: Any]])?.count, 2)

        let payload = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: XCTUnwrap(database.readyOutbox(limit: 1, at: secondDay).first).payload)
                as? [String: Any]
        )
        XCTAssertEqual(payload["timestamp"] as? String, "2025-01-01T12:00:00Z")

        try database.finalizeDays(before: secondDay.addingTimeInterval(60))
        XCTAssertEqual(try self.events(in: database).count, 1)
    }

    func testYearReviewActivityJoinsTheDailySummary() throws {
        let database = try self.makeDatabase()
        let day = Date(timeIntervalSince1970: 1_735_689_600)
        let events: [AnalyticsReviewEvent] = [
            .available, .available, .played(.home), .played(.home), .played(.notification), .finished,
            .closed(.meetings), .closed(.meetings), .closed(.finale), .shareOpened(.words),
        ]
        for event in events {
            try database.recordReview(event, at: day)
        }
        XCTAssertTrue(try self.events(in: database).isEmpty)
        try database.finalizeDays(before: day.addingTimeInterval(24 * 60 * 60))

        let summaries = try self.events(in: database)
        XCTAssertEqual(summaries.map(\.name), [AnalyticsEvent.dailySummary.rawValue])
        let properties = try XCTUnwrap(summaries.first).properties
        XCTAssertEqual(properties["year_review_available"] as? Bool, true)
        XCTAssertEqual(properties["year_review_plays"] as? Int, 3)
        XCTAssertEqual(properties["year_review_plays_home"] as? Int, 2)
        XCTAssertEqual(properties["year_review_plays_notification"] as? Int, 1)
        XCTAssertNil(properties["year_review_plays_stats"])
        XCTAssertEqual(properties["year_review_finishes"] as? Int, 1)
        XCTAssertEqual(properties["year_review_closed_on"] as? [String], ["finale", "meetings", "meetings"])
        XCTAssertEqual(properties["year_review_share_opens"] as? Int, 1)
        XCTAssertEqual(properties["year_review_shared_slides"] as? [String], ["words"])
        XCTAssertNil(properties["dictation_count"])
    }

    func testOptOutClearsPendingYearReviewActivity() throws {
        let database = try self.makeDatabase()
        let day = Date(timeIntervalSince1970: 1_735_689_600)
        try database.recordReview(.played(.stats), at: day)
        try database.purgeAll()
        try database.finalizeDays(before: day.addingTimeInterval(24 * 60 * 60))
        XCTAssertTrue(try self.events(in: database).isEmpty)
    }

    func testInsertionLatencyIsAggregatedUntilTheDayIsFinalized() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 UTC
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        try database.recordInsertionLatency(
            path: .direct,
            outcome: .dispatched,
            requestMilliseconds: 10,
            readyMilliseconds: 40,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .direct,
            outcome: .dispatched,
            requestMilliseconds: 20,
            readyMilliseconds: nil,
            at: firstDay.addingTimeInterval(60)
        )
        try database.recordInsertionLatency(
            path: .direct,
            outcome: .dispatched,
            requestMilliseconds: 35,
            readyMilliseconds: 70,
            at: firstDay.addingTimeInterval(120)
        )

        XCTAssertTrue(try self.events(in: database).isEmpty)

        try database.finalizeDays(before: secondDay)
        let summary = try XCTUnwrap(
            try self.insertionSummaries(in: database).first {
                $0.name == AnalyticsEvent.dailySummary.rawValue
            }
        )
        XCTAssertEqual(summary.properties["latency_date"] as? String, "2025-01-01")
        XCTAssertEqual(summary.properties["delivery_path"] as? String, "direct")
        XCTAssertEqual(summary.properties["outcome"] as? String, "dispatched")
        XCTAssertEqual(summary.properties["request_count"] as? Int, 3)
        XCTAssertEqual(summary.properties["request_total_ms"] as? Int, 65)
        XCTAssertEqual(summary.properties["request_average_ms"] as? Double, 21.7)
        XCTAssertEqual(summary.properties["request_min_ms"] as? Int, 10)
        XCTAssertEqual(summary.properties["request_max_ms"] as? Int, 35)
        XCTAssertEqual(summary.properties["ready_count"] as? Int, 2)
        XCTAssertEqual(summary.properties["ready_total_ms"] as? Int, 110)
        XCTAssertEqual(summary.properties["ready_average_ms"] as? Double, 55)
        XCTAssertEqual(summary.properties["ready_min_ms"] as? Int, 40)
        XCTAssertEqual(summary.properties["ready_max_ms"] as? Int, 70)

        try database.finalizeDays(before: secondDay.addingTimeInterval(60))
        let summaries = try self.insertionSummaries(in: database).filter {
            $0.name == AnalyticsEvent.dailySummary.rawValue
        }
        XCTAssertEqual(summaries.count, 1)
    }

    func testInsertionLatencySeparatesPathsAndOutcomes() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .dispatched,
            requestMilliseconds: 5,
            readyMilliseconds: nil,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .clipboardFallback,
            outcome: .pasteCommandFailed,
            requestMilliseconds: 12,
            readyMilliseconds: nil,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .notAttempted,
            outcome: .accessibilityNotTrusted,
            requestMilliseconds: -4,
            readyMilliseconds: nil,
            at: firstDay
        )
        try database.finalizeDays(before: secondDay)

        let summaries = try self.insertionSummaries(in: database).filter {
            $0.name == AnalyticsEvent.dailySummary.rawValue
        }
        XCTAssertEqual(summaries.count, 3)
        XCTAssertTrue(summaries.contains {
            $0.properties["delivery_path"] as? String == "clipboard" &&
                $0.properties["outcome"] as? String == "dispatched"
        })
        XCTAssertTrue(summaries.contains {
            $0.properties["delivery_path"] as? String == "clipboard_fallback" &&
                $0.properties["outcome"] as? String == "paste_command_failed"
        })
        let rejected = try XCTUnwrap(summaries.first {
            $0.properties["delivery_path"] as? String == "not_attempted"
        })
        XCTAssertEqual(rejected.properties["request_min_ms"] as? Int, 0)
        XCTAssertEqual(rejected.properties["ready_count"] as? Int, 0)
        XCTAssertNil(rejected.properties["ready_total_ms"])
        XCTAssertNil(rejected.properties["ready_average_ms"])
        XCTAssertNil(rejected.properties["ready_min_ms"])
        XCTAssertNil(rejected.properties["ready_max_ms"])
    }

    func testClipboardToggleLatencyAggregatesOnlySuccessfulClipboardDispatches() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .dispatched,
            requestMilliseconds: 4,
            readyMilliseconds: 12,
            toggleStopMilliseconds: 100,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .dispatched,
            requestMilliseconds: 5,
            readyMilliseconds: 15,
            toggleStopMilliseconds: 250,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .clipboardFallback,
            outcome: .dispatched,
            requestMilliseconds: 7,
            readyMilliseconds: 18,
            toggleStopMilliseconds: 400,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .direct,
            outcome: .dispatched,
            requestMilliseconds: 3,
            readyMilliseconds: 10,
            toggleStopMilliseconds: 500,
            at: firstDay
        )
        try database.recordInsertionLatency(
            path: .clipboard,
            outcome: .pasteCommandFailed,
            requestMilliseconds: 6,
            readyMilliseconds: 20,
            toggleStopMilliseconds: 600,
            at: firstDay
        )

        XCTAssertTrue(try self.events(in: database).isEmpty)
        try database.finalizeDays(before: secondDay)

        let summaries = try self.insertionSummaries(in: database).filter {
            $0.name == AnalyticsEvent.dailySummary.rawValue &&
                $0.properties["outcome"] as? String == "dispatched" &&
                $0.properties["toggle_stop_to_dispatch_count"] != nil
        }
        XCTAssertEqual(summaries.count, 2)
        let clipboard = try XCTUnwrap(summaries.first {
            $0.properties["delivery_path"] as? String == "clipboard"
        })
        XCTAssertEqual(clipboard.properties["outcome"] as? String, "dispatched")
        XCTAssertEqual(clipboard.properties["toggle_stop_to_dispatch_count"] as? Int, 2)
        XCTAssertEqual(clipboard.properties["toggle_stop_to_dispatch_total_ms"] as? Int, 350)
        XCTAssertEqual(clipboard.properties["toggle_stop_to_dispatch_average_ms"] as? Double, 175)
        XCTAssertEqual(clipboard.properties["toggle_stop_to_dispatch_min_ms"] as? Int, 100)
        XCTAssertEqual(clipboard.properties["toggle_stop_to_dispatch_max_ms"] as? Int, 250)

        let fallback = try XCTUnwrap(summaries.first {
            $0.properties["delivery_path"] as? String == "clipboard_fallback"
        })
        XCTAssertEqual(fallback.properties["toggle_stop_to_dispatch_count"] as? Int, 1)
        XCTAssertEqual(fallback.properties["toggle_stop_to_dispatch_average_ms"] as? Double, 400)

        let failedClipboard = try XCTUnwrap(try self.insertionSummaries(in: database).first {
            $0.name == AnalyticsEvent.dailySummary.rawValue &&
                $0.properties["delivery_path"] as? String == "clipboard" &&
                $0.properties["outcome"] as? String == "paste_command_failed"
        })
        XCTAssertNil(failedClipboard.properties["toggle_stop_to_dispatch_count"])
    }

    func testInsertionLatencySurvivesReopeningAndIsPurgedOnOptOut() throws {
        let databaseURL = self.temporaryDirectory.appendingPathComponent("analytics.sqlite3")
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600)
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)

        do {
            let database = try self.makeDatabase(url: databaseURL)
            try database.recordInsertionLatency(
                path: .clipboard,
                outcome: .dispatched,
                requestMilliseconds: 8,
                readyMilliseconds: 18,
                toggleStopMilliseconds: 28,
                at: firstDay
            )
        }

        do {
            let reopened = try self.makeDatabase(url: databaseURL)
            try reopened.finalizeDays(before: secondDay)
            let summaries = try self.insertionSummaries(in: reopened).filter {
                $0.name == AnalyticsEvent.dailySummary.rawValue
            }
            XCTAssertEqual(summaries.count, 1)
            XCTAssertEqual(summaries.first?.properties["toggle_stop_to_dispatch_count"] as? Int, 1)
            XCTAssertEqual(summaries.first?.properties["toggle_stop_to_dispatch_average_ms"] as? Double, 28)
        }

        let reopened = try self.makeDatabase(url: databaseURL)
        try reopened.recordInsertionLatency(
            path: .clipboard,
            outcome: .dispatched,
            requestMilliseconds: 4,
            readyMilliseconds: nil,
            toggleStopMilliseconds: 12,
            at: secondDay
        )
        try reopened.purgeAll()
        XCTAssertTrue(try self.events(in: reopened).isEmpty)
        try reopened.finalizeDays(before: secondDay.addingTimeInterval(24 * 60 * 60))
        XCTAssertTrue(try self.events(in: reopened).isEmpty)
    }

    func testAcknowledgementPurgesOutboxAndTruncatesWAL() throws {
        let databaseURL = self.temporaryDirectory.appendingPathComponent("analytics.sqlite3")
        let database = try self.makeDatabase(url: databaseURL)
        let flushDate = Date()
        try database.recordActivity(at: flushDate.addingTimeInterval(-8 * 24 * 60 * 60))
        try database.finalizeDays(before: flushDate)
        let items = try database.readyOutbox(limit: 50, at: flushDate)
        XCTAssertEqual(items.count, 1)

        try database.acknowledgeUploaded(ids: items.map(\.id), at: flushDate)

        XCTAssertTrue(try database.readyOutbox(limit: 50, at: flushDate).isEmpty)
        let walURL = URL(fileURLWithPath: databaseURL.path + "-wal")
        if FileManager.default.fileExists(atPath: walURL.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath: walURL.path)
            XCTAssertEqual(attributes[.size] as? UInt64, 0)
        }
    }

    func testUsageOnAlreadySummarizedDayIsStillSent() throws {
        let database = try self.makeDatabase()
        let monday = Date(timeIntervalSince1970: 1_736_121_600) // 2025-01-06 UTC
        let tuesday = monday.addingTimeInterval(24 * 60 * 60)

        try database.recordUsage(mode: .dictation, transcriptionModel: nil, aiModel: nil, at: monday)
        try database.finalizeDays(before: tuesday)

        // The clock moves back to Monday after it was summarized.
        try database.recordUsage(mode: .command, transcriptionModel: nil, aiModel: nil, at: monday.addingTimeInterval(60))
        try database.finalizeDays(before: tuesday)

        let summaries = try self.events(in: database).filter { $0.name == AnalyticsEvent.dailySummary.rawValue }
        XCTAssertEqual(summaries.count, 2)
        XCTAssertTrue(summaries.allSatisfy { $0.properties["summary_date"] as? String == "2025-01-06" })
        XCTAssertEqual(summaries.compactMap { $0.properties["command_count"] as? Int }.sorted(), [0, 1])

        try database.finalizeDays(before: tuesday)
        XCTAssertEqual(try self.events(in: database).count, 2)
    }

    func testOneDailyPingAcrossRestartRetryAndRepeatedActivity() throws {
        let day = Date(timeIntervalSince1970: 1_736_121_600)
        let url = self.temporaryDirectory.appendingPathComponent("days.sqlite3")
        let first = try self.makeDatabase(url: url)
        try first.recordActivity(at: day)
        try first.recordActivity(at: day.addingTimeInterval(60))
        let original = try first.readyOutbox(limit: 10, at: day)
        XCTAssertEqual(original.count, 1)
        try first.retry(ids: original.map(\.id), at: day)
        let next = try self.makeDatabase(url: url)
        try next.recordActivity(at: day.addingTimeInterval(120))
        XCTAssertEqual(try next.readyOutbox(limit: 10, at: .distantFuture).map(\.id), original.map(\.id))
        try next.acknowledgeUploaded(ids: original.map(\.id), at: day)
        try next.recordActivity(at: day.addingTimeInterval(180))
        XCTAssertTrue(try self.events(in: next).isEmpty)
        try next.recordActivity(at: day.addingTimeInterval(86_400))
        XCTAssertEqual(try self.events(in: next).map(\.name), ["active_user"])
    }

    func testInterruptedDownloadIsRecoveredWithoutDuration() throws {
        let databaseURL = self.temporaryDirectory.appendingPathComponent("analytics.sqlite3")
        let id = UUID().uuidString.lowercased()
        let descriptor = AnalyticsModelDescriptor(provider: "whisper", model: "large")

        do {
            let database = try self.makeDatabase(url: databaseURL)
            try database.recordModelDownloadStarted(
                id: id,
                descriptor: descriptor,
                source: .settings,
                at: Date(timeIntervalSince1970: 100)
            )
        }

        let recovered = try self.makeDatabase(url: databaseURL)
        try recovered.recoverInterruptedModelDownloads(at: Date(timeIntervalSince1970: 200))
        let finish = try XCTUnwrap(
            try self.events(in: recovered).first { $0.name == AnalyticsEvent.modelDownloadFinished.rawValue }
        )
        XCTAssertEqual(finish.properties["outcome"] as? String, "interrupted")
        XCTAssertNil(finish.properties["duration_seconds"])
    }

    func testDownloadFinishBeforeStartProducesOnlyOneFinishedEvent() throws {
        let database = try self.makeDatabase()
        let id = UUID().uuidString.lowercased()
        let descriptor = AnalyticsModelDescriptor(provider: "whisper", model: "large")
        let finishedAt = Date(timeIntervalSince1970: 200)

        try database.recordModelDownloadFinished(
            id: id,
            descriptor: descriptor,
            source: .settings,
            outcome: .succeeded,
            duration: 25,
            at: finishedAt
        )
        try database.recordModelDownloadStarted(
            id: id,
            descriptor: descriptor,
            source: .settings,
            at: finishedAt.addingTimeInterval(1)
        )

        try database.recoverInterruptedModelDownloads(at: finishedAt.addingTimeInterval(2))

        let events = try self.events(in: database)
        XCTAssertEqual(events.map(\.name), [AnalyticsEvent.modelDownloadFinished.rawValue])
        let finish = try XCTUnwrap(events.first { $0.name == AnalyticsEvent.modelDownloadFinished.rawValue })
        XCTAssertEqual(finish.properties["duration_seconds"] as? Double, 25)
    }

    func testOnboardingTryoutTerminalEventAggregatesAttemptsAndDimensions() throws {
        let database = try self.makeDatabase()
        let enteredAt = Date(timeIntervalSince1970: 100)

        try database.recordOnboardingStepViewed(.playground, origin: .firstRun, at: enteredAt)
        try database.recordOnboardingTryoutAttemptStarted(
            startMethod: .hotkey,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(5)
        )
        try database.recordOnboardingTryoutAttemptResult(
            outcome: .empty,
            failureStage: nil,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(20)
        )
        try database.recordOnboardingTryoutAttemptStarted(
            startMethod: .button,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(35)
        )
        try database.finishOnboardingTryout(
            outcome: .success,
            failureStage: .postProcessing,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(75)
        )
        try database.finishOnboardingTryout(
            outcome: .error,
            failureStage: .transcription,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(80)
        )

        let events = try self.events(in: database)
        let tryoutEvents = events.filter { $0.name == AnalyticsEvent.onboardingTryoutFinished.rawValue }
        let tryout = try XCTUnwrap(tryoutEvents.first)
        XCTAssertEqual(tryoutEvents.count, 1)
        XCTAssertEqual(tryout.properties["outcome"] as? String, "success")
        XCTAssertEqual(tryout.properties["attempt_count_bucket"] as? String, "2")
        XCTAssertEqual(tryout.properties["duration_bucket"] as? String, "30s_plus")
        XCTAssertEqual(tryout.properties["start_method"] as? String, "button")
        XCTAssertEqual(tryout.properties["failure_stage"] as? String, "post_processing")
        XCTAssertEqual(tryout.properties["$os"] as? String, "macOS")
        XCTAssertEqual(tryout.properties["ram_gb"] as? Int, 24)
        XCTAssertEqual(tryout.properties["chip"] as? String, "Apple M3 Pro")
    }

    func testOnboardingTryoutSkipBeforeAttemptOmitsAttemptProperties() throws {
        let database = try self.makeDatabase()
        let enteredAt = Date(timeIntervalSince1970: 100)

        try database.recordOnboardingStepViewed(.playground, origin: .firstRun, at: enteredAt)
        try database.skipOnboardingTryout(origin: .firstRun, at: enteredAt.addingTimeInterval(10))

        let tryout = try XCTUnwrap(
            try self.events(in: database).first { $0.name == AnalyticsEvent.onboardingTryoutFinished.rawValue }
        )
        XCTAssertEqual(tryout.properties["outcome"] as? String, "skipped_before_attempt")
        XCTAssertEqual(tryout.properties["duration_bucket"] as? String, "10s")
        XCTAssertNil(tryout.properties["attempt_count_bucket"])
        XCTAssertNil(tryout.properties["start_method"])
    }

    func testSkippingTheLastStepStaysInOneFlow() async throws {
        let identity = try AnalyticsIdentityStore(defaults: self.makeDefaults())
        let url = self.temporaryDirectory.appendingPathComponent("skip.sqlite3")
        let context = try self.context(id: XCTUnwrap(identity.installID))
        let core = AnalyticsCore(identity: identity, storageURL: url)
        await core.recordOnboardingStepViewed(.playground, origin: .firstRun, context: context)
        await core.skipOnboardingTryout(origin: .firstRun, completesFlow: true, context: context)

        let events = try self.events(in: self.makeDatabase(url: url))
        let expected: [AnalyticsEvent] = [.onboardingStepViewed, .onboardingTryoutFinished, .onboardingStepCompleted, .onboardingCompleted]
        XCTAssertEqual(Set(events.map(\.name)), Set(expected.map(\.rawValue)))
        XCTAssertEqual(Set(events.compactMap { $0.properties["flow_id"] as? String }).count, 1)
    }

    func testOnboardingTryoutDurationUsesGranularSubThirtySecondBuckets() throws {
        let cases: [(duration: TimeInterval, bucket: String)] = [
            (0, "500ms"),
            (0.5, "500ms"),
            (0.501, "1s"),
            (1, "1s"),
            (1.001, "1_5s"),
            (1.5, "1_5s"),
            (1.501, "2s"),
            (5.2, "5_5s"),
            (10, "10s"),
            (20.01, "20_5s"),
            (29.9, "30s"),
            (30, "30s_plus"),
            (75, "30s_plus"),
        ]

        for (index, testCase) in cases.enumerated() {
            let databaseURL = self.temporaryDirectory
                .appendingPathComponent("analytics-duration-\(index).sqlite3")
            let database = try self.makeDatabase(url: databaseURL)
            let enteredAt = Date(timeIntervalSince1970: 100)

            try database.recordOnboardingStepViewed(.playground, origin: .firstRun, at: enteredAt)
            try database.skipOnboardingTryout(
                origin: .firstRun,
                at: enteredAt.addingTimeInterval(testCase.duration)
            )

            let tryout = try XCTUnwrap(
                try self.events(in: database).first {
                    $0.name == AnalyticsEvent.onboardingTryoutFinished.rawValue
                }
            )
            XCTAssertEqual(tryout.properties["duration_bucket"] as? String, testCase.bucket)
        }
    }

    func testOnboardingTryoutSkipAfterFailureRetainsAttemptContext() throws {
        let database = try self.makeDatabase()
        let enteredAt = Date(timeIntervalSince1970: 100)

        try database.recordOnboardingStepViewed(.playground, origin: .firstRun, at: enteredAt)
        try database.recordOnboardingTryoutAttemptStarted(
            startMethod: .hotkey,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(5)
        )
        try database.recordOnboardingTryoutAttemptResult(
            outcome: .error,
            failureStage: .transcription,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(15)
        )
        try database.skipOnboardingTryout(origin: .firstRun, at: enteredAt.addingTimeInterval(40))

        let tryout = try XCTUnwrap(
            try self.events(in: database).first { $0.name == AnalyticsEvent.onboardingTryoutFinished.rawValue }
        )
        XCTAssertEqual(tryout.properties["outcome"] as? String, "skipped_after_attempt")
        XCTAssertEqual(tryout.properties["attempt_count_bucket"] as? String, "1")
        XCTAssertEqual(tryout.properties["duration_bucket"] as? String, "30s_plus")
        XCTAssertEqual(tryout.properties["start_method"] as? String, "hotkey")
        XCTAssertEqual(tryout.properties["failure_stage"] as? String, "transcription")
    }

    func testOnboardingTryoutAttemptStateSurvivesDatabaseReopen() throws {
        let databaseURL = self.temporaryDirectory.appendingPathComponent("analytics.sqlite3")
        let enteredAt = Date(timeIntervalSince1970: 100)

        do {
            let database = try self.makeDatabase(url: databaseURL)
            try database.recordOnboardingStepViewed(.playground, origin: .firstRun, at: enteredAt)
            try database.recordOnboardingTryoutAttemptStarted(
                startMethod: .hotkey,
                origin: .firstRun,
                at: enteredAt.addingTimeInterval(5)
            )
            try database.recordOnboardingTryoutAttemptResult(
                outcome: .empty,
                failureStage: nil,
                origin: .firstRun,
                at: enteredAt.addingTimeInterval(15)
            )
        }

        let reopened = try self.makeDatabase(url: databaseURL)
        try reopened.recordOnboardingTryoutAttemptStarted(
            startMethod: .hotkey,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(30)
        )
        try reopened.finishOnboardingTryout(
            outcome: .success,
            failureStage: nil,
            origin: .firstRun,
            at: enteredAt.addingTimeInterval(65)
        )

        let tryout = try XCTUnwrap(
            try self.events(in: reopened).first { $0.name == AnalyticsEvent.onboardingTryoutFinished.rawValue }
        )
        XCTAssertEqual(tryout.properties["attempt_count_bucket"] as? String, "2")
        XCTAssertEqual(tryout.properties["duration_bucket"] as? String, "30s_plus")
    }

    func testOptOutClearsActivityUsageAndDownloads() throws {
        let database = try self.makeDatabase()
        let firstDay = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 UTC
        let secondDay = firstDay.addingTimeInterval(24 * 60 * 60)
        let descriptor = AnalyticsModelDescriptor(provider: "Fluid Audio", model: "Parakeet TDT")
        let downloadID = UUID().uuidString.lowercased()

        try database.recordActivity(at: firstDay)
        try database.recordUsage(mode: .dictation, transcriptionModel: descriptor, aiModel: nil, at: firstDay)
        try database.recordOnboardingStarted(origin: .firstRun, at: firstDay)
        try database.recordOnboardingStepViewed(.welcome, origin: .firstRun, at: firstDay)
        try database.recordModelDownloadStarted(
            id: downloadID,
            descriptor: descriptor,
            source: .onboarding,
            at: firstDay
        )
        try database.finalizeDays(before: secondDay)

        try database.purgeAll()

        try database.recoverInterruptedModelDownloads(at: secondDay)
        XCTAssertTrue(try self.events(in: database).isEmpty)
        try database.recordActivity(at: firstDay)
        try database.finalizeDays(before: secondDay)
        let events = try self.events(in: database)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.name, "active_user")
    }

    private func assertBasic(_ properties: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(properties["$geoip_disable"] as? Bool, true, file: file, line: line)
        for key in ["ram_gb", "chip", "$set"] {
            XCTAssertNil(properties[key], key, file: file, line: line)
        }
    }

    func testActivityOnlyReportNeverReadsHardware() throws {
        let database = try self.makeDatabase()
        let day = Date(timeIntervalSince1970: 1_735_689_600)
        try database.recordActivity(at: day)
        try database.finalizeDays(before: day.addingTimeInterval(86_400))
        let item = try XCTUnwrap(database.readyOutbox(limit: 1, at: .distantFuture).first)
        func unexpectedRead() -> AnalyticsSystemConfiguration {
            XCTFail("Basic uploads must not query hardware")
            return AnalyticsSystemConfiguration(ramGB: 0, chip: "unexpected")
        }
        let payload = try item.eventForUpload(hardware: unexpectedRead())
        let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
        self.assertBasic(properties)
        XCTAssertEqual(properties["distinct_id"] as? String, "test-install-id")
        XCTAssertEqual(properties["activity_date"] as? String, "2025-01-01")
        XCTAssertEqual(Set(properties.keys), ["distinct_id", "activity_date", "$geoip_disable", "$process_person_profile"])
        XCTAssertEqual(properties["$process_person_profile"] as? Bool, false)
        XCTAssertEqual(payload["timestamp"] as? String, "2025-01-01T00:00:00Z")
    }

    func testLegacyAndMixedBatchesUsePerEventPrivacyOnEveryRetry() throws {
        let hardware = AnalyticsSystemConfiguration(ramGB: 24, chip: "Apple M3 Pro")
        for (name, detailed) in [
            ("daily_summary", false),
            ("dictation_performance_daily_summary", false),
            ("onboarding_started", true),
            ("model_download_finished", true),
            ("unknown", false),
        ] {
            let properties: [String: Any] = ["chip": "old", "ram_gb": 8, "$set": ["chip": "old", "ram_gb": 8]]
            let data = try JSONSerialization.data(withJSONObject: ["event": name, "properties": properties])
            let item = AnalyticsOutboxItem(id: "retry", payload: data)
            for _ in 0..<2 {
                let payload = try item.eventForUpload(hardware: hardware)
                let sent = try XCTUnwrap(payload["properties"] as? [String: Any])
                if detailed {
                    XCTAssertEqual(sent["chip"] as? String, hardware.chip)
                    XCTAssertEqual(sent["ram_gb"] as? Int, hardware.ramGB)
                    XCTAssertNil(sent["$set"])
                    XCTAssertNil(sent["$geoip_disable"])
                } else {
                    self.assertBasic(sent)
                }
            }
        }
    }

    func testUpgradeDropsOldActivityAndPreservesDetailedReports() throws {
        let url = self.temporaryDirectory.appendingPathComponent("legacy.sqlite3")
        let day = Date(timeIntervalSince1970: 1_735_689_600)
        do {
            let database = try self.makeDatabase(url: url)
            try database.recordActivity(at: day)
            try database.recordUsage(mode: .dictation, transcriptionModel: nil, aiModel: nil, at: day)
            try database.finalizeDays(before: day.addingTimeInterval(86_400))
        }
        var legacy: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &legacy), SQLITE_OK)
        let sql = """
        PRAGMA user_version = 0;
        INSERT INTO outbox (event_id, event_name, payload, created_at)
        VALUES ('legacy', 'daily_summary', CAST('{"event":"daily_summary","properties":{"activity_date":"2025-01-01"}}' AS BLOB), 0);
        CREATE TABLE daily_activity(day TEXT PRIMARY KEY, activity_kind TEXT);
        INSERT INTO daily_activity VALUES ('2025-01-01', 'core_action');
        UPDATE outbox SET payload = CAST(json_set(CAST(payload AS TEXT),
            '$.properties.chip', 'legacy', '$.properties.ram_gb', 8,
            '$.properties."$set"', json_object('chip', 'legacy', 'ram_gb', 8)) AS BLOB);
        """
        XCTAssertEqual(sqlite3_exec(legacy, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(legacy)

        for _ in 0..<2 {
            let database = try self.makeDatabase(url: url)
            try database.finalizeDays(before: day.addingTimeInterval(86_400))
            let items = try database.readyOutbox(limit: 2, at: .distantFuture)
            XCTAssertEqual(items.count, 1)
            let item = try XCTUnwrap(items.first)
            let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: item.payload) as? [String: Any])
            let properties = try XCTUnwrap(stored["properties"] as? [String: Any])
            XCTAssertEqual(properties["summary_date"] as? String, "2025-01-01")
            XCTAssertEqual(properties["dictation_count"] as? Int, 1)
            XCTAssertNil(properties["chip"])
            XCTAssertNil(properties["ram_gb"])
            XCTAssertNil(properties["$set"])
        }
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "AnalyticsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        self.addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func context(id: String) -> AnalyticsContext {
        AnalyticsContext(
            config: AnalyticsConfig(postHogApiKey: "test", postHogHost: "https://analytics.invalid"),
            distinctID: id,
            appVersion: "1.6.10-beta.1",
            collectsBetaPerformance: true
        )
    }

    func testExistingAnalyticsChoicesAndDefaultSurviveUpgrade() throws {
        for choice: Bool? in [nil, true, false] {
            let defaults = try self.makeDefaults()
            defaults.set(choice, forKey: "ShareAnonymousAnalytics")
            defaults.set("previous", forKey: "AnalyticsAnonymousInstallID")
            let identity = AnalyticsIdentityStore(defaults: defaults)
            let daily = AnalyticsIdentityStore(defaults: defaults, report: .daily)
            XCTAssertEqual(daily.installID != nil, choice != false)
            XCTAssertNotEqual(daily.installID, "previous")
            XCTAssertEqual(identity.installID, choice == false ? nil : "previous")
            XCTAssertEqual(identity.needsPurge, choice == false)
            XCTAssertEqual(defaults.string(forKey: "AnalyticsAnonymousInstallID"), identity.installID)
        }
    }

    func testDailyAndDetailedChoicesRemainIndependentAcrossRestarts() throws {
        for dailyOn in [true, false] {
            for detailedOn in [true, false] {
                let defaults = try self.makeDefaults()
                let daily = AnalyticsIdentityStore(defaults: defaults, report: .daily)
                let detailed = AnalyticsIdentityStore(defaults: defaults)
                let originalDaily = try XCTUnwrap(daily.installID)
                let originalDetailed = try XCTUnwrap(detailed.installID)
                XCTAssertNotEqual(originalDaily, originalDetailed)
                detailed.setEnabled(detailedOn)
                daily.setEnabled(dailyOn)
                let reopened = AnalyticsIdentityStore(defaults: defaults, report: .daily)
                XCTAssertEqual(reopened.installID, dailyOn ? originalDaily : nil)
                XCTAssertEqual(AnalyticsIdentityStore(defaults: defaults).installID, detailedOn ? originalDetailed : nil)
                reopened.setEnabled(true)
                if !dailyOn { XCTAssertNotEqual(reopened.installID, originalDaily) }
                XCTAssertEqual(detailed.installID, detailedOn ? originalDetailed : nil)
            }
        }
    }

    func testDailyOptOutCancelsOnlyItsOwnPingAndRejectsStaleWork() async throws {
        let defaults = try self.makeDefaults()
        let daily = AnalyticsIdentityStore(defaults: defaults, report: .daily)
        let detailed = AnalyticsIdentityStore(defaults: defaults)
        let detailID = try XCTUnwrap(detailed.installID)
        let url = self.temporaryDirectory.appendingPathComponent("daily.sqlite3")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingAnalyticsUpload.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let context = try self.context(id: XCTUnwrap(daily.installID))
        let core = AnalyticsCore(identity: daily, storageURL: url, session: session)
        await core.recordOnboardingStarted(origin: .firstRun, context: context)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let started = self.expectation(forNotification: PendingAnalyticsUpload.started, object: nil)
        let cancelled = self.expectation(forNotification: PendingAnalyticsUpload.cancelled, object: nil)
        let upload = Task { await core.recordActivity(context: context) }
        await self.fulfillment(of: [started], timeout: 3)
        let database = try self.makeDatabase(url: url)
        XCTAssertEqual(try self.events(in: database).map(\.name), ["active_user"])
        daily.setEnabled(false)
        await core.bootstrap(context: nil)
        await self.fulfillment(of: [cancelled], timeout: 3)
        await upload.value
        await core.recordActivity(context: context)
        XCTAssertTrue(try self.events(in: database).isEmpty)
        XCTAssertEqual(detailed.installID, detailID)
    }

    func testDisabledStartupAndStaleWorkDoNotCreateAnalytics() async throws {
        let defaults = try self.makeDefaults()
        defaults.set(false, forKey: "ShareAnonymousAnalytics")
        let identity = AnalyticsIdentityStore(defaults: defaults)
        let url = self.temporaryDirectory.appendingPathComponent("disabled.sqlite3")
        let core = AnalyticsCore(identity: identity, storageURL: url)
        let stale = self.context(id: "old")
        await core.bootstrap(context: nil)
        await core.bootstrap(context: stale)
        await core.recordActivity(context: stale)
        await core.recordUsage(mode: .dictation, transcriptionModel: nil, aiModel: nil, context: stale)
        await core.recordBetaDictationPerformance(fluidModel: .mini, tokensPerSecond: 10, context: stale)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(defaults.string(forKey: "AnalyticsAnonymousInstallID"))
    }

    func testPreviouslyDisabledLaunchPurgesLegacyQueueBeforeAnyUpload() async throws {
        let url = self.temporaryDirectory.appendingPathComponent("disabled.sqlite3")
        let defaults = try self.makeDefaults()
        defaults.set(false, forKey: "ShareAnonymousAnalytics")
        let identity = AnalyticsIdentityStore(defaults: defaults)
        identity.ensureFirstOpenRecorded()
        let database = try self.makeDatabase(url: url)
        try database.recordActivity(at: Date(timeIntervalSince1970: 1_735_689_600))
        try database.recordOnboardingStarted(origin: .firstRun, at: Date())
        XCTAssertFalse(try self.events(in: database).isEmpty)
        let core = AnalyticsCore(identity: identity, storageURL: url)
        await core.bootstrap(context: nil)
        XCTAssertTrue(try self.events(in: database).isEmpty)
        XCTAssertFalse(identity.needsPurge)
        XCTAssertNotNil(identity.firstOpenAt)
        XCTAssertNil(identity.installID)
    }

    func testRapidReenableAndRelaunchRejectOldWorkAndPurgeBeforeNewEvents() async throws {
        let defaults = try self.makeDefaults()
        let identity = AnalyticsIdentityStore(defaults: defaults)
        let stale = try self.context(id: XCTUnwrap(identity.installID))
        let url = self.temporaryDirectory.appendingPathComponent("rapid.sqlite3")
        let database = try self.makeDatabase(url: url)
        try database.recordOnboardingStarted(origin: .firstRun, at: Date())
        identity.setEnabled(false)
        XCTAssertNil(identity.installID)
        identity.setEnabled(true)
        identity.didPurge(for: nil)
        let reopened = AnalyticsIdentityStore(defaults: defaults)
        XCTAssertTrue(reopened.needsPurge)
        let fresh = try self.context(id: XCTUnwrap(reopened.installID))
        XCTAssertNotEqual(fresh.distinctID, stale.distinctID)
        let core = AnalyticsCore(identity: reopened, storageURL: url)
        await core.recordUsage(mode: .command, transcriptionModel: nil, aiModel: nil, context: fresh)
        await core.recordUsage(mode: .dictation, transcriptionModel: nil, aiModel: nil, context: stale)
        await core.recordBetaDictationPerformance(fluidModel: .mini, tokensPerSecond: 42, context: stale)
        await core.bootstrap(context: nil)
        XCTAssertFalse(reopened.needsPurge)
        try database.finalizeDays(before: Date().addingTimeInterval(172_800))
        let events = try self.events(in: database)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.properties["command_count"] as? Int, 1)
        XCTAssertEqual(events.first?.properties["dictation_count"] as? Int, 0)
        reopened.setEnabled(false)
        await core.bootstrap(context: nil)
        XCTAssertTrue(try self.events(in: database).isEmpty)
    }

    /// A save off the main thread while the lock is held can freeze the app with Settings open.
    func testFinishingAPurgeInTheBackgroundSavesOnTheMainThread() async throws {
        let defaults = try self.makeDefaults()
        let identity = AnalyticsIdentityStore(defaults: defaults)
        identity.setEnabled(false)

        let saved = self.expectation(description: "Purge saved")
        saved.assertForOverFulfill = false
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in
            XCTAssertTrue(Thread.isMainThread)
            saved.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        await Task.detached { identity.didPurge(for: nil) }.value
        await self.fulfillment(of: [saved], timeout: 2)
        XCTAssertNil(defaults.object(forKey: "AnalyticsPurgePending"))
    }

    func testOptOutCancelsInFlightUploadAndDiscardsRetries() async throws {
        let identity = try AnalyticsIdentityStore(defaults: self.makeDefaults())
        let context = try self.context(id: XCTUnwrap(identity.installID))
        let url = self.temporaryDirectory.appendingPathComponent("upload.sqlite3")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingAnalyticsUpload.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let core = AnalyticsCore(identity: identity, storageURL: url, session: session)
        let started = self.expectation(forNotification: PendingAnalyticsUpload.started, object: nil)
        let cancelled = self.expectation(forNotification: PendingAnalyticsUpload.cancelled, object: nil)
        await core.recordOnboardingStarted(origin: .firstRun, context: context)
        let upload = Task { await core.bootstrap(context: context) }
        await self.fulfillment(of: [started], timeout: 3)
        identity.setEnabled(false)
        await core.bootstrap(context: nil)
        await self.fulfillment(of: [cancelled], timeout: 3)
        await upload.value
        let database = try self.makeDatabase(url: url)
        XCTAssertTrue(try self.events(in: database).isEmpty)
    }

    func testInaccessibleQueueDoesNotClearPendingPurge() async throws {
        let identity = try AnalyticsIdentityStore(defaults: self.makeDefaults())
        identity.setEnabled(false)
        // An unresolvable parent makes fileExists return false even though the queue may still exist.
        let parent = self.temporaryDirectory.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(atPath: parent.path, withDestinationPath: "loop")
        let url = parent.appendingPathComponent("analytics.sqlite3")
        let core = AnalyticsCore(identity: identity, storageURL: url)
        await core.bootstrap(context: nil)
        XCTAssertTrue(identity.needsPurge)
        try FileManager.default.removeItem(at: parent)
        await core.bootstrap(context: nil)
        XCTAssertFalse(identity.needsPurge)
    }

    func testFailedPurgeStaysPendingUntilStorageRecovers() async throws {
        let defaults = try self.makeDefaults()
        let identity = AnalyticsIdentityStore(defaults: defaults)
        identity.setEnabled(false)
        identity.setEnabled(true)
        let fresh = try self.context(id: XCTUnwrap(identity.installID))
        let url = self.temporaryDirectory.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let core = AnalyticsCore(identity: identity, storageURL: url)
        await core.recordUsage(mode: .command, transcriptionModel: nil, aiModel: nil, context: fresh)
        XCTAssertTrue(identity.needsPurge)
        try FileManager.default.removeItem(at: url)
        await core.recordUsage(mode: .command, transcriptionModel: nil, aiModel: nil, context: fresh)
        XCTAssertFalse(identity.needsPurge)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        identity.setEnabled(false)
        await core.bootstrap(context: nil)
    }

    private func makeDatabase(
        url: URL? = nil,
        osVersion: String = "macOS 15.6.1"
    ) throws -> AnalyticsDatabase {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2
        return try AnalyticsDatabase(
            url: url ?? self.temporaryDirectory.appendingPathComponent("analytics.sqlite3"),
            distinctID: "test-install-id",
            appVersion: "test",
            osVersion: osVersion,
            calendar: calendar
        )
    }

    /// Flattens each daily summary's `insertion_latency` entries, tagging them with the summary date.
    private func insertionSummaries(
        in database: AnalyticsDatabase
    ) throws -> [(name: String, properties: [String: Any])] {
        try self.events(in: database)
            .filter { $0.name == AnalyticsEvent.dailySummary.rawValue }
            .flatMap { summary in
                (summary.properties["insertion_latency"] as? [[String: Any]] ?? []).map { entry in
                    var properties = entry
                    properties["latency_date"] = summary.properties["summary_date"]
                    return (summary.name, properties)
                }
            }
    }

    private func events(
        in database: AnalyticsDatabase,
        at date: Date = .distantFuture
    ) throws -> [(name: String, properties: [String: Any])] {
        try database.readyOutbox(limit: 100, at: date).map { item in
            let object = try item.eventForUpload(
                hardware: AnalyticsSystemConfiguration(ramGB: 24, chip: "Apple M3 Pro")
            )
            let name = try XCTUnwrap(object["event"] as? String)
            let properties = try XCTUnwrap(object["properties"] as? [String: Any])
            return (name, properties)
        }
    }
}

private nonisolated class PendingAnalyticsUpload: URLProtocol {
    static let started = Notification.Name("PendingAnalyticsUploadStarted")
    static let cancelled = Notification.Name("PendingAnalyticsUploadCancelled")

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        NotificationCenter.default.post(name: Self.started, object: nil)
    }

    override func stopLoading() {
        NotificationCenter.default.post(name: Self.cancelled, object: nil)
    }
}
