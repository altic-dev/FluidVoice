@testable import FluidVoice_Debug
import XCTest

final class SnowfallSeasonTests: XCTestCase {
    func testSnowStopsAtMidnightOnJanuary15InTheLocalTimeZone() throws {
        for identifier in ["America/Los_Angeles", "Asia/Kolkata", "Pacific/Auckland"] {
            let zone = try XCTUnwrap(TimeZone(identifier: identifier))
            XCTAssertTrue(try self.isSnowing("2027-01-14T23:59:59", in: zone), identifier)
            XCTAssertFalse(try self.isSnowing("2027-01-15T00:00:00", in: zone), identifier)
        }
    }

    func testSnowRunsAcrossNewYearAndReturnsOnDecember15() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        for date in ["2026-12-15T00:00:00", "2026-12-31T23:59:59", "2027-01-01T00:00:00", "2027-12-15T00:00:00"] {
            XCTAssertTrue(try self.isSnowing(date, in: zone), date)
        }
        for date in ["2027-01-31T12:00:00", "2027-07-10T12:00:00", "2027-12-14T23:59:59"] {
            XCTAssertFalse(try self.isSnowing(date, in: zone), date)
        }
    }

    func testSettingsSearchFindsSnowfallOnlyInSeason() {
        for inSeason in [true, false] {
            let availability = SettingsSearchAvailability(
                microphoneAuthorized: true,
                accessibilityEnabled: true,
                savesTranscriptionHistory: false,
                savesAudioWithTranscriptionHistory: false,
                overlayAtBottom: false,
                privateAIAvailable: false,
                isSnowfallSeason: inSeason
            )
            let results = SettingsSearchIndex.results(for: "Snowfall", availability: availability)
            XCTAssertEqual(results.contains { $0.target == .snowfall }, inSeason)
        }
    }

    private func isSnowing(_ local: String, in zone: TimeZone) throws -> Bool {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        formatter.timeZone = zone
        return try SnowfallSeason.contains(XCTUnwrap(formatter.date(from: local)), timeZone: zone)
    }
}
