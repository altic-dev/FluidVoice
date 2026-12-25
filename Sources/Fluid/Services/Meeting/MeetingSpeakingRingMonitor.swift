import AppKit
import ApplicationServices
import Foundation

/// Sanitized speaker display name read from a call app's UI.
/// Never logged verbatim; strips Markdown/markup control characters and caps length at 64 chars.
nonisolated enum MeetingSpeakingRingNameSanitizer {
    static let maxLength = 64
    private static let forbiddenMarkup: Set<Character> = ["*", "`", "[", "]", "<", ">", "\\"]

    static func sanitize(_ raw: String) -> String? {
        let filtered = String(raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        })
        let stripped = String(filtered.filter { !Self.forbiddenMarkup.contains($0) })
        let collapsed = stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let clipped = collapsed.count > Self.maxLength
            ? String(collapsed.prefix(Self.maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
            : collapsed
        guard !clipped.isEmpty else { return nil }
        // Reject obvious non-name UI chrome strings.
        let lowered = clipped.lowercased()
        let ignoredLabels: Set = [
            "you", "me", "speaking", "muted", "unmuted", "host", "guest", "unknown",
            "more options", "leave call", "rejoin", "participants", "chat", "share screen",
        ]
        if ignoredLabels.contains(lowered) { return nil }
        return clipped
    }
}

/// Lightweight snapshot of an Accessibility node used by pure, testable call-app adapters.
nonisolated struct MeetingAXNodeSnapshot: Equatable {
    var role: String
    var title: String?
    var description: String?
    var value: String?
    var domIdentifier: String?
    var domClasses: [String]
    var children: [MeetingAXNodeSnapshot]

    init(
        role: String = "",
        title: String? = nil,
        description: String? = nil,
        value: String? = nil,
        domIdentifier: String? = nil,
        domClasses: [String] = [],
        children: [MeetingAXNodeSnapshot] = []
    ) {
        self.role = role
        self.title = title
        self.description = description
        self.value = value
        self.domIdentifier = domIdentifier
        self.domClasses = domClasses
        self.children = children
    }

    func hasClass(_ name: String) -> Bool {
        self.domClasses.contains(name)
    }

    func descendants() -> [MeetingAXNodeSnapshot] {
        var result: [MeetingAXNodeSnapshot] = [self]
        var idx = 0
        while idx < result.count {
            result.append(contentsOf: result[idx].children)
            idx += 1
        }
        return result
    }
}

/// Pure call-app speaking-ring adapters for Google Meet, Slack Huddles, Zoom, and FaceTime.
/// extended for Zoom and FaceTime).
nonisolated enum MeetingSpeakingRingAdapters {
    enum AdapterKind: Equatable {
        case googleMeet
        case slackHuddle
        case zoom
        case faceTime

        static func forBundleIdentifier(_ bundleIdentifier: String) -> AdapterKind? {
            switch bundleIdentifier {
            case "com.tinyspeck.slackmacgap":
                return .slackHuddle
            case "us.zoom.xos":
                return .zoom
            case "com.apple.FaceTime":
                return .faceTime
            default:
                if MeetingAppRegistry.isBrowserApp(bundleIdentifier: bundleIdentifier) {
                    return .googleMeet
                }
                return nil
            }
        }
    }

    /// Returns the sole active remote speaker's sanitized display name, or `nil` if nobody
    /// is speaking, multiple remote people speak simultaneously, or the UI is ambiguous.
    static func activeRemoteSpeaker(
        in windows: [MeetingAXNodeSnapshot],
        adapter: AdapterKind
    ) -> String? {
        switch adapter {
        case .googleMeet:
            // Browsers can host either Google Meet or a Slack web huddle.
            if let meetSpeaker = observeGoogleMeet(windows: windows) { return meetSpeaker }
            return Self.observeSlackHuddle(windows: windows)
        case .slackHuddle:
            return self.observeSlackHuddle(windows: windows)
        case .zoom:
            return self.observeZoom(windows: windows)
        case .faceTime:
            return self.observeFaceTime(windows: windows)
        }
    }

    // MARK: - Google Meet

    private static let meetTileClass = "dkjMxf"
    private static let meetOwnTileClass = "Gt2yUd"
    private static let meetSelfViewClass = "aGWPv"
    private static let meetRemoteClass = "iPFm3e"
    private static let meetLocalClass = "eQJ1qd"
    private static let meetNameClass = "XEazBc"
    private static let meetSpeakingClass = "kssMZb"

    static func observeGoogleMeet(windows: [MeetingAXNodeSnapshot]) -> String? {
        var matchedWindows: [[(node: MeetingAXNodeSnapshot, inSelfView: Bool)]] = []
        for window in windows {
            let tiles = Self.collectMeetTiles(node: window, inSelfView: false)
            if !tiles.isEmpty { matchedWindows.append(tiles) }
        }
        guard matchedWindows.count == 1, let tiles = matchedWindows.first else { return nil }

        var remoteSpeakers: [String] = []
        var sawUnknownSpeaker = false
        for (tile, inSelfView) in tiles {
            let allNodes = tile.descendants()
            let isSpeaking = allNodes.contains { $0.hasClass(Self.meetSpeakingClass) }
            guard isSpeaking else { continue }
            let isLocal = inSelfView || tile.hasClass(Self.meetOwnTileClass) || tile.hasClass(Self.meetLocalClass)
            let isRemote = tile.hasClass(Self.meetRemoteClass)
            if isLocal, !isRemote { continue }
            guard isRemote, !isLocal else {
                sawUnknownSpeaker = true
                continue
            }
            let nameText = allNodes
                .filter { $0.hasClass(Self.meetNameClass) }
                .flatMap { $0.descendants() }
                .compactMap { node -> String? in
                    guard node.role == "AXStaticText" else { return nil }
                    return node.value ?? node.title
                }
                .compactMap(MeetingSpeakingRingNameSanitizer.sanitize)
                .first
            if let nameText {
                if !remoteSpeakers.contains(nameText) { remoteSpeakers.append(nameText) }
            } else {
                sawUnknownSpeaker = true
            }
        }
        guard !sawUnknownSpeaker, remoteSpeakers.count == 1 else { return nil }
        return remoteSpeakers[0]
    }

    private static func collectMeetTiles(
        node: MeetingAXNodeSnapshot,
        inSelfView: Bool
    ) -> [(MeetingAXNodeSnapshot, Bool)] {
        let nowInSelf = inSelfView || node.hasClass(Self.meetSelfViewClass)
        if node.hasClass(Self.meetTileClass) {
            return [(node, nowInSelf)]
        }
        return node.children.flatMap { Self.collectMeetTiles(node: $0, inSelfView: nowInSelf) }
    }

    // MARK: - Slack Huddles

    private static let slackTileClass = "p-huddle_peer_tile"
    private static let slackNameOverlayClass = "p-huddle_peer_tile__name_overlay"
    private static let slackSpeakingClass = "p-huddle_peer_tile__overlay--active_speaker"
    private static let slackTileIDPrefix = "huddle-grid-gridcell-"
    private static let slackOwnTileIDPrefix = "huddle-grid-gridcell-self_"

    static func observeSlackHuddle(windows: [MeetingAXNodeSnapshot]) -> String? {
        var matchedWindows: [[MeetingAXNodeSnapshot]] = []
        for window in windows {
            let tiles = Self.collectSlackTiles(node: window)
            if !tiles.isEmpty { matchedWindows.append(tiles) }
        }
        guard matchedWindows.count == 1, let tiles = matchedWindows.first else { return nil }

        var remoteSpeakers: [String] = []
        var sawUnknownSpeaker = false
        for tile in tiles {
            let allNodes = tile.descendants()
            let isSpeaking = allNodes.contains { $0.hasClass(Self.slackSpeakingClass) }
            guard isSpeaking else { continue }
            if let domID = tile.domIdentifier, domID.hasPrefix(Self.slackOwnTileIDPrefix) {
                continue
            }
            let overlayName = allNodes
                .filter { $0.hasClass(Self.slackNameOverlayClass) }
                .flatMap { $0.descendants() }
                .compactMap { node -> String? in
                    guard node.role == "AXStaticText" else { return nil }
                    return node.value ?? node.title
                }
                .compactMap(MeetingSpeakingRingNameSanitizer.sanitize)
                .first
            let fallbackProfileName = [tile.title, tile.description]
                .compactMap { $0 }
                .compactMap(Self.extractSlackProfileName)
                .compactMap(MeetingSpeakingRingNameSanitizer.sanitize)
                .first
            if let name = overlayName ?? fallbackProfileName {
                if !remoteSpeakers.contains(name) { remoteSpeakers.append(name) }
            } else {
                sawUnknownSpeaker = true
            }
        }
        guard !sawUnknownSpeaker, remoteSpeakers.count == 1 else { return nil }
        return remoteSpeakers[0]
    }

    private static func collectSlackTiles(node: MeetingAXNodeSnapshot) -> [MeetingAXNodeSnapshot] {
        if node.hasClass(self.slackTileClass)
            || (node.domIdentifier?.hasPrefix(self.slackTileIDPrefix) == true)
        {
            return [node]
        }
        return node.children.flatMap(self.collectSlackTiles)
    }

    private static func extractSlackProfileName(_ label: String) -> String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("view ") else { return nil }
        let rest = String(trimmed.dropFirst(5))
        for suffix in ["'s profile", "’s profile", "' profile", "’ profile"] where rest.lowercased().hasSuffix(suffix) {
            return String(rest.dropLast(suffix.count))
        }
        return nil
    }

    // MARK: - Zoom (`us.zoom.xos`)

    static func observeZoom(windows: [MeetingAXNodeSnapshot]) -> String? {
        var candidates: [String] = []
        for window in windows {
            for node in window.descendants() {
                for raw in [node.value, node.title, node.description].compactMap({ $0 }) {
                    if let parsed = Self.extractZoomSpeakingName(raw),
                       let clean = MeetingSpeakingRingNameSanitizer.sanitize(parsed),
                       !candidates.contains(clean)
                    {
                        candidates.append(clean)
                    }
                }
            }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func extractZoomSpeakingName(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        for prefix in ["currently speaking:", "speaking:", "talking:"] where lowered.hasPrefix(prefix) {
            let name = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        for suffix in [" is speaking", " is talking"] where lowered.hasSuffix(suffix) {
            let name = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    // MARK: - FaceTime (`com.apple.FaceTime`)

    static func observeFaceTime(windows: [MeetingAXNodeSnapshot]) -> String? {
        var candidates: [String] = []
        for window in windows {
            for node in window.descendants() {
                for raw in [node.description, node.title, node.value].compactMap({ $0 }) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    let lowered = trimmed.lowercased()
                    if lowered.hasSuffix(", speaking") || lowered.hasSuffix(" is speaking") {
                        let cut = lowered.hasSuffix(", speaking") ? ", speaking".count : " is speaking".count
                        let rawName = String(trimmed.dropLast(cut))
                        if let clean = MeetingSpeakingRingNameSanitizer.sanitize(rawName),
                           !candidates.contains(clean)
                        {
                            candidates.append(clean)
                        }
                    }
                }
            }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// Coalesced RAM-only speaking interval from a call app's UI speaking ring.
nonisolated struct MeetingSpeakingRingInterval: Equatable {
    var speakerName: String
    var startSeconds: TimeInterval
    var endSeconds: TimeInterval
}

/// RAM-only debounced floor timeline using an 800 ms hold rule.
/// Never serialized to disk.
nonisolated struct MeetingSpeakingRingTimeline: Equatable {
    static let minHoldSeconds: TimeInterval = 0.8
    static let maxGapSeconds: TimeInterval = 2.0

    private(set) var intervals: [MeetingSpeakingRingInterval] = []
    private var activeName: String?
    private var activeStart: TimeInterval = 0
    private var activeLast: TimeInterval = 0

    mutating func record(speakerName: String?, at timestampSeconds: TimeInterval) {
        guard timestampSeconds.isFinite, timestampSeconds >= 0 else { return }
        guard let speakerName else {
            self.flushActiveIfConfirmed()
            return
        }
        if let current = self.activeName,
           current == speakerName,
           timestampSeconds >= self.activeLast,
           timestampSeconds - self.activeLast <= Self.maxGapSeconds
        {
            self.activeLast = timestampSeconds
            return
        }
        self.flushActiveIfConfirmed()
        self.activeName = speakerName
        self.activeStart = timestampSeconds
        self.activeLast = timestampSeconds
    }

    mutating func finish() -> [MeetingSpeakingRingInterval] {
        self.flushActiveIfConfirmed()
        return self.intervals
    }

    mutating func clear() {
        self.intervals.removeAll(keepingCapacity: false)
        self.activeName = nil
        self.activeStart = 0
        self.activeLast = 0
    }

    private mutating func flushActiveIfConfirmed() {
        defer { self.activeName = nil }
        guard let name = self.activeName else { return }
        guard self.activeLast - self.activeStart >= Self.minHoldSeconds else { return }
        if var last = self.intervals.last,
           last.speakerName == name,
           self.activeStart - last.endSeconds <= Self.maxGapSeconds
        {
            last.endSeconds = max(last.endSeconds, self.activeLast)
            self.intervals[self.intervals.count - 1] = last
        } else {
            self.intervals.append(MeetingSpeakingRingInterval(
                speakerName: name,
                startSeconds: self.activeStart,
                endSeconds: self.activeLast
            ))
        }
    }
}

/// Maps RAM-only speaking-ring intervals onto FluidVoice's Sortformer `Speaker 1 / 2 / 3` clusters.
nonisolated enum MeetingSpeakingRingSpeakerMapper {
    static let identitySource = "callUI.speakingRing"
    static let minimumOverlapSeconds: TimeInterval = 1.5
    static let minimumDominanceRatio: Double = 0.65
    static let alignmentSlackSeconds: TimeInterval = 0.6

    /// Names generic remote Sortformer speakers on `session` when temporal overlap with
    /// RAM-only speaking-ring intervals clearly identifies who was speaking.
    @discardableResult
    static func applyNames(
        intervals: [MeetingSpeakingRingInterval],
        to session: inout MeetingSession
    ) -> Int {
        guard !intervals.isEmpty else { return 0 }
        let remoteSegments = session.transcriptSegments.filter { !$0.isEcho && $0.speakerID != nil }
        guard !remoteSegments.isEmpty else { return 0 }

        // Only rename active remote speakers that still have generic labels (e.g. "Speaker 1").
        let eligibleSpeakers = session.activeSpeakers.filter { speaker in
            !speaker.isLocalUser
                && speaker.trackKind == .applicationAudio
                && Self.isGenericSpeakerLabel(speaker.displayName)
        }
        guard !eligibleSpeakers.isEmpty else { return 0 }

        struct CandidateAssignment {
            var speakerID: SessionSpeakerID
            var name: String
            var overlapSeconds: TimeInterval
            var dominance: Double
        }

        var candidates: [CandidateAssignment] = []
        for speaker in eligibleSpeakers {
            let speakerSegments = remoteSegments.filter { $0.speakerID == speaker.id }
            guard !speakerSegments.isEmpty else { continue }

            var overlapByName: [String: TimeInterval] = [:]
            for segment in speakerSegments {
                let segStart = segment.start.seconds - Self.alignmentSlackSeconds
                let segEnd = segment.end.seconds + Self.alignmentSlackSeconds
                for interval in intervals {
                    let lo = max(segStart, interval.startSeconds)
                    let hi = min(segEnd, interval.endSeconds)
                    if hi > lo {
                        overlapByName[interval.speakerName, default: 0] += (hi - lo)
                    }
                }
            }

            let totalOverlap = overlapByName.values.reduce(0, +)
            guard totalOverlap >= Self.minimumOverlapSeconds,
                  let best = overlapByName.max(by: { $0.value < $1.value })
            else { continue }

            let dominance = best.value / totalOverlap
            guard best.value >= Self.minimumOverlapSeconds, dominance >= Self.minimumDominanceRatio else { continue }
            candidates.append(CandidateAssignment(
                speakerID: speaker.id,
                name: best.key,
                overlapSeconds: best.value,
                dominance: dominance
            ))
        }

        // Greedy 1-to-1 assignment (highest overlap confidence first) so two distinct clusters
        // never get assigned the same remote name.
        candidates.sort { lhs, rhs in
            if lhs.overlapSeconds != rhs.overlapSeconds { return lhs.overlapSeconds > rhs.overlapSeconds }
            return lhs.dominance > rhs.dominance
        }

        var usedNames = Set(session.activeSpeakers.filter { !Self.isGenericSpeakerLabel($0.displayName) }.map { $0.displayName.lowercased() })
        var assignedSpeakers = Set<SessionSpeakerID>()
        var renamedCount = 0

        for candidate in candidates {
            let lowered = candidate.name.lowercased()
            guard !usedNames.contains(lowered), !assignedSpeakers.contains(candidate.speakerID) else { continue }
            guard let index = session.speakers.firstIndex(where: { $0.id == candidate.speakerID }) else { continue }
            session.speakers[index].displayName = candidate.name
            session.speakers[index].identityCandidates = [
                MeetingIdentityCandidate(
                    id: UUID(),
                    displayName: candidate.name,
                    source: Self.identitySource,
                    rejected: false,
                    confirmedAt: nil
                ),
            ]
            usedNames.insert(lowered)
            assignedSpeakers.insert(candidate.speakerID)
            renamedCount += 1
        }
        return renamedCount
    }

    static func isGenericSpeakerLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "them" || trimmed == "remote" || trimmed == "speaker" || trimmed == "unknown speaker" {
            return true
        }
        if trimmed.hasPrefix("speaker ") {
            let suffix = trimmed.dropFirst("speaker ".count)
            return Int(suffix) != nil
        }
        return false
    }
}

/// Bounded off-main Accessibility sampler that watches the active call app's speaking ring
/// during a live recording. Strictly RAM-only: nothing is written to disk.
@MainActor
final class MeetingSpeakingRingMonitor {
    private static let pollIntervalNanoseconds: UInt64 = 500_000_000
    private static let axTimeoutSeconds: Float = 0.25
    private static let maxNodesPerPoll = 400
    private static let maxDepthPerPoll = 16

    private let axQueue = DispatchQueue(label: "com.fluidvoice.meeting.speaking-ring.ax", qos: .utility)
    private var pollTask: Task<Void, Never>?
    private var timeline = MeetingSpeakingRingTimeline()
    private var activeSessionID: MeetingSessionID?
    private var startedAt: Date?

    func start(
        sessionID: MeetingSessionID,
        mode: MeetingCaptureMode,
        capturedApplication: MeetingApplicationIdentity?,
        startedAt: Date
    ) {
        guard mode.capturesComputerAudio else {
            self.stopAndClear()
            return
        }
        if let app = capturedApplication {
            self.start(
                sessionID: sessionID,
                bundleIdentifier: app.bundleIdentifier,
                processID: app.processID,
                startedAt: startedAt
            )
            return
        }
        // In systemAudio mode (e.g. FaceTime/Phone daemon capture or broad system capture),
        // watch the frontmost supported call app or any running supported native call app.
        let workspace = NSWorkspace.shared
        if let frontmost = workspace.frontmostApplication,
           let bundleID = frontmost.bundleIdentifier,
           MeetingSpeakingRingAdapters.AdapterKind.forBundleIdentifier(bundleID) != nil
        {
            self.start(
                sessionID: sessionID,
                bundleIdentifier: bundleID,
                processID: frontmost.processIdentifier,
                startedAt: startedAt
            )
            return
        }
        let nativePriority = ["com.apple.FaceTime", "us.zoom.xos", "com.tinyspeck.slackmacgap"]
        for bundleID in nativePriority {
            if let running = workspace.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
                self.start(
                    sessionID: sessionID,
                    bundleIdentifier: bundleID,
                    processID: running.processIdentifier,
                    startedAt: startedAt
                )
                return
            }
        }
        self.stopAndClear()
    }

    func start(
        sessionID: MeetingSessionID,
        bundleIdentifier: String?,
        processID: Int32?,
        startedAt: Date
    ) {
        self.stopAndClear()
        guard AXIsProcessTrusted(),
              let bundleIdentifier,
              let adapter = MeetingSpeakingRingAdapters.AdapterKind.forBundleIdentifier(bundleIdentifier)
        else { return }

        self.activeSessionID = sessionID
        self.startedAt = startedAt
        let resolvedPID = processID ?? NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == bundleIdentifier })?.processIdentifier
        guard let pid = resolvedPID, pid > 0 else { return }

        self.pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeSessionID == sessionID else { return }
                let sampleTime = max(0, Date().timeIntervalSince(startedAt))
                let speakerName = await self.readActiveSpeakerOffMain(pid: pid, adapter: adapter)
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.timeline.record(speakerName: speakerName, at: sampleTime)
                try? await Task.sleep(nanoseconds: Self.pollIntervalNanoseconds)
            }
        }
    }

    /// Stops polling and returns the coalesced RAM-only intervals for `sessionID`,
    /// immediately wiping all in-memory state afterwards.
    func consumeIntervals(for sessionID: MeetingSessionID) -> [MeetingSpeakingRingInterval] {
        self.pollTask?.cancel()
        self.pollTask = nil
        guard self.activeSessionID == sessionID else {
            self.timeline.clear()
            return []
        }
        let result = self.timeline.finish()
        self.timeline.clear()
        self.activeSessionID = nil
        self.startedAt = nil
        return result
    }

    func stopAndClear() {
        self.pollTask?.cancel()
        self.pollTask = nil
        self.timeline.clear()
        self.activeSessionID = nil
        self.startedAt = nil
    }

    private func readActiveSpeakerOffMain(
        pid: Int32,
        adapter: MeetingSpeakingRingAdapters.AdapterKind
    ) async -> String? {
        await withCheckedContinuation { continuation in
            self.axQueue.async {
                let windows = Self.captureWindows(pid: pid)
                let name = MeetingSpeakingRingAdapters.activeRemoteSpeaker(in: windows, adapter: adapter)
                continuation.resume(returning: name)
            }
        }
    }

    private nonisolated static func captureWindows(pid: Int32) -> [MeetingAXNodeSnapshot] {
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, Self.axTimeoutSeconds)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let axWindows = windowsValue as? [AXUIElement]
        else { return [] }
        var budget = Self.maxNodesPerPoll
        return axWindows.prefix(4).compactMap { window in
            Self.snapshot(element: window, depth: 0, budget: &budget)
        }
    }

    private nonisolated static func snapshot(
        element: AXUIElement,
        depth: Int,
        budget: inout Int
    ) -> MeetingAXNodeSnapshot? {
        guard depth <= self.maxDepthPerPoll, budget > 0 else { return nil }
        budget -= 1
        let role = Self.stringAttr(element, kAXRoleAttribute as String) ?? ""
        let title = Self.stringAttr(element, kAXTitleAttribute as String)
        let desc = Self.stringAttr(element, kAXDescriptionAttribute as String)
        let value = Self.stringAttr(element, kAXValueAttribute as String)
        let domID = Self.stringAttr(element, "AXDOMIdentifier")
        let domClasses = Self.stringArrayAttr(element, "AXDOMClassList")

        var children: [MeetingAXNodeSnapshot] = []
        if depth < Self.maxDepthPerPoll, budget > 0 {
            var childRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childRef) == .success,
               let axChildren = childRef as? [AXUIElement]
            {
                children.reserveCapacity(min(axChildren.count, 24))
                for child in axChildren.prefix(24) {
                    if budget <= 0 { break }
                    if let snap = Self.snapshot(element: child, depth: depth + 1, budget: &budget) {
                        children.append(snap)
                    }
                }
            }
        }
        return MeetingAXNodeSnapshot(
            role: role,
            title: title,
            description: desc,
            value: value,
            domIdentifier: domID,
            domClasses: domClasses,
            children: children
        )
    }

    private nonisolated static func stringAttr(_ element: AXUIElement, _ name: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private nonisolated static func stringArrayAttr(_ element: AXUIElement, _ name: String) -> [String] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success else { return [] }
        if let arr = ref as? [String] { return arr }
        if let str = ref as? String { return str.split(whereSeparator: \.isWhitespace).map(String.init) }
        return []
    }
}
