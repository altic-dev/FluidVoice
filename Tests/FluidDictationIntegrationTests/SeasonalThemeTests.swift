@testable import FluidVoice_Debug
import XCTest

@MainActor
final class SeasonalThemeTests: XCTestCase {
    func testThemeStopsAtMidnightOnJanuary15InTheLocalTimeZone() throws {
        for (identifier, kind) in [
            ("America/Los_Angeles", SeasonalTheme.Kind.snow),
            ("Asia/Kolkata", .snow),
            ("Pacific/Auckland", .summer),
        ] {
            XCTAssertEqual(try self.kind("2027-01-14T23:59:59", in: identifier), kind, identifier)
            XCTAssertNil(try self.kind("2027-01-15T00:00:00", in: identifier), identifier)
        }
    }

    func testThemeRunsAcrossNewYearAndReturnsOnDecember15() throws {
        for (identifier, kind) in [("UTC", SeasonalTheme.Kind.snow), ("Australia/Sydney", .summer)] {
            for date in ["2026-12-15T00:00:00", "2026-12-31T23:59:59", "2027-01-01T00:00:00", "2027-12-15T00:00:00"] {
                XCTAssertEqual(try self.kind(date, in: identifier), kind, "\(identifier) \(date)")
            }
            for date in ["2027-01-31T12:00:00", "2027-07-10T12:00:00", "2027-12-14T23:59:59"] {
                XCTAssertNil(try self.kind(date, in: identifier), "\(identifier) \(date)")
            }
        }
    }

    func testHemisphereDecidesBetweenSnowAndSummer() throws {
        for identifier in [
            "Australia/Perth", "Australia/NSW", "NZ", "Africa/Johannesburg", "America/Sao_Paulo",
            "America/Argentina/Buenos_Aires", "America/Buenos_Aires", "America/Santiago",
        ] {
            XCTAssertEqual(try self.kind("2026-12-25T12:00:00", in: identifier), .summer, identifier)
        }
        for identifier in ["Europe/London", "America/New_York", "America/Bogota", "Asia/Singapore", "Antarctica/McMurdo"] {
            XCTAssertEqual(try self.kind("2026-12-25T12:00:00", in: identifier), .snow, identifier)
        }
    }

    func testThemeUpdatesWhenTheDayOrTimeZoneChangesWhileTheAppIsOpen() async throws {
        let center = NotificationCenter()
        var zone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        var now = try self.date("2027-01-14T12:00:00", in: zone)
        let season = SeasonalTheme(now: { now }, timeZone: { zone }, notificationCenter: center)
        XCTAssertEqual(season.current, .snow)

        let sydney = try XCTUnwrap(TimeZone(identifier: "Australia/Sydney"))
        let steps: [(Notification.Name, String, SeasonalTheme.Kind?)] = [
            (.NSSystemTimeZoneDidChange, "2027-01-14T23:59:59", .summer),
            (.NSCalendarDayChanged, "2027-01-15T00:00:00", nil),
            (.NSCalendarDayChanged, "2027-12-15T00:00:00", .summer),
        ]
        for (notification, date, kind) in steps {
            zone = sydney
            now = try self.date(date, in: zone)
            let changed = self.expectation(description: date)
            let subscription = season.$current.dropFirst().sink { _ in changed.fulfill() }
            center.post(name: notification, object: nil)
            await self.fulfillment(of: [changed], timeout: 5)
            XCTAssertEqual(season.current, kind, date)
            subscription.cancel()
        }
    }

    func testSettingsSearchFindsOnlyTheThemeInSeason() {
        for kind in [SeasonalTheme.Kind.snow, .summer, nil] {
            let availability = SettingsSearchAvailability(
                microphoneAuthorized: true,
                accessibilityEnabled: true,
                savesTranscriptionHistory: false,
                savesAudioWithTranscriptionHistory: false,
                overlayAtBottom: false,
                privateAIAvailable: false,
                seasonalTheme: kind
            )
            let snow = SettingsSearchIndex.results(for: "Snowfall", availability: availability)
            XCTAssertEqual(snow.contains { $0.target == .snowfall }, kind == .snow)
            let summer = SettingsSearchIndex.results(for: "Summer Sun", availability: availability)
            XCTAssertEqual(summer.contains { $0.target == .summerSun }, kind == .summer)
        }
    }

    private func kind(_ local: String, in identifier: String) throws -> SeasonalTheme.Kind? {
        let zone = try XCTUnwrap(TimeZone(identifier: identifier))
        return try SeasonalTheme.kind(on: self.date(local, in: zone), in: zone)
    }

    private func date(_ local: String, in zone: TimeZone) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        formatter.timeZone = zone
        return try XCTUnwrap(formatter.date(from: local))
    }
}
