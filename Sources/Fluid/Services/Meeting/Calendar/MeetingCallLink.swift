import Foundation

nonisolated enum MeetingCallService: String, Codable {
    case googleMeet, zoom, teams, webex

    init?(applicationBundleIdentifier: String) {
        switch applicationBundleIdentifier {
        case "us.zoom.xos": self = .zoom
        case "com.microsoft.teams2", "com.microsoft.teams": self = .teams
        case "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark": self = .webex
        default: return nil
        }
    }
}

/// One call, as named by a calendar invite or by the call FluidVoice recorded.
nonisolated struct MeetingCallLink: Codable, Equatable {
    var service: MeetingCallService
    /// The room on that service, such as a Meet code or Zoom meeting number. Nil when only the service is known.
    var room: String?

    init(service: MeetingCallService, room: String? = nil) {
        self.service = service
        self.room = room
    }

    /// `path` is percent-decoded, as `URL.path` and `URLComponents.path` return it.
    init?(host: String, path: String) {
        let host = host.lowercased()
        let segments = path.split(separator: "/").map(String.init)
        if host == "meet.google.com" {
            self.init(service: .googleMeet, room: Self.meetCode(segments))
        } else if host == "zoom.us" || host.hasSuffix(".zoom.us") {
            self.init(service: .zoom, room: Self.zoomMeetingNumber(segments))
        } else if host == "teams.microsoft.com" || host == "teams.live.com" {
            self.init(service: .teams, room: Self.teamsRoom(segments))
        } else if host == "webex.com" || host.hasSuffix(".webex.com") {
            self.init(service: .webex)
        } else {
            return nil
        }
    }

    static func links(in text: String) -> [MeetingCallLink] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var links: [MeetingCallLink] = []
        for match in detector.matches(in: text, range: range) {
            guard let url = match.url, let host = url.host,
                  let link = MeetingCallLink(host: host, path: url.path),
                  !links.contains(link)
            else { continue }
            links.append(link)
        }
        return links
    }

    private static func meetCode(_ segments: [String]) -> String? {
        let code = (segments.first == "meet" ? segments.dropFirst().first : segments.first)?.lowercased()
        guard let code, code.split(separator: "-").map(\.count) == [3, 4, 3] else { return nil }
        return code
    }

    /// `/j/123`, `/s/123`, `/wc/123/join` and `/wc/join/123` all name meeting 123.
    private static func zoomMeetingNumber(_ segments: [String]) -> String? {
        guard let first = segments.first, ["j", "s", "wc"].contains(first) else { return nil }
        return segments.dropFirst().prefix(2).first { !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }
    }

    /// Classic links carry the meeting thread (`/l/meetup-join/19:meeting_…@thread.v2/0`); newer ones `/meet/<id>`.
    private static func teamsRoom(_ segments: [String]) -> String? {
        if let index = segments.firstIndex(of: "meetup-join"), index + 1 < segments.count {
            return segments[index + 1].lowercased()
        }
        if let index = segments.firstIndex(of: "meet"), index + 1 < segments.count {
            return segments[index + 1].lowercased()
        }
        return nil
    }
}

@MainActor
enum MeetingCallLinkReader {
    private static let tabReader = AXBrowserTabReader()

    /// A browser call is read from its open tab, which must be in a call; a desktop app gives only its service.
    static func read(_ application: MeetingApplicationIdentity) async -> MeetingCallLink? {
        if let service = MeetingCallService(applicationBundleIdentifier: application.bundleIdentifier) {
            return MeetingCallLink(service: service)
        }
        guard MeetingAppRegistry.isBrowserApp(bundleIdentifier: application.bundleIdentifier),
              let processID = application.processID,
              let url = await self.tabReader.frontmostTabURL(bundleIdentifier: application.bundleIdentifier, processID: processID),
              MeetingInCallURLMatcher.isInCallURL(host: url.host, path: url.path)
        else { return nil }
        return MeetingCallLink(host: url.host, path: url.path)
    }
}

private extension Character {
    var isASCIIDigit: Bool {
        ("0"..."9").contains(self)
    }
}

extension MeetingAutoDetector.PromptRequest {
    nonisolated var calendarCall: MeetingCallLink? {
        if let browserCallEvidence, let url = URLComponents(string: "https://" + browserCallEvidence), let host = url.host {
            return MeetingCallLink(host: host, path: url.path)
        }
        return MeetingCallService(applicationBundleIdentifier: self.bundleIdentifier).map { MeetingCallLink(service: $0) }
    }

    nonisolated func matchingInvite(in events: [MeetingCalendarEvent], at now: Date) -> MeetingInviteSummary? {
        // A conflicting or linkless invite is too little evidence for naming a new call on screen.
        guard let call = self.calendarCall,
              case let .matched(event) = MeetingCalendarEventMatcher.match(events: events, recordingStart: now, call: call),
              MeetingCalendarEventMatcher.isJoined(event, call: call) else { return nil }
        return MeetingInviteSummary(event)
    }
}
