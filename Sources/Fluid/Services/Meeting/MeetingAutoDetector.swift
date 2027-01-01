import AppKit
import Foundation

/// Standalone meeting-detection state machine. Zero dependency on `MeetingSessionCoordinator` —
/// it reads activity state through `DetectionActivityGate` and never materializes the lazy
/// coordinator. Prompt-only: it never starts or stops a recording itself.
///
/// Every ambiguity resolves to no prompt: a false negative here is free, a false positive is not.
@MainActor
final class MeetingAutoDetector {
    /// Explicitly nonisolated: on macOS 15.4+ the synthesized main-actor deinit can abort until the OS runtime has the fix (swiftlang/swift#88036).
    nonisolated deinit {}

    // MARK: - Tunables (Phase A plan v2)

    static let coincidenceWindowSeconds: TimeInterval = 30
    static let confirmDeadlineSeconds: TimeInterval = 30
    static let frontmostLeadSeconds: TimeInterval = 15
    static let windowLossGraceSeconds: TimeInterval = 5
    static let micReleaseEpisodeEndSeconds: TimeInterval = 60
    /// How long the meeting app must have let go of its audio, or been gone, before we ask whether
    /// the meeting ended. Short blips (a device switch, a crash and relaunch) stay under it.
    static let endSignalGraceSeconds: TimeInterval = 20
    /// A positive post-call page does not need the reconnect grace used for ambiguous audio loss.
    static let browserPostCallGraceSeconds: TimeInterval = 2
    /// Call controls that vanish from a native app's windows. An end also needs two complete reads
    /// in a row without them, so a single read caught mid-redraw (a view switch, screen sharing
    /// starting) cannot end the call.
    static let nativeCallControlsGoneGraceSeconds: TimeInterval = 5
    /// People still talking means the meeting is not over for them, whatever the app did. The
    /// question waits until nobody has said anything for this long.
    static let speechQuietSeconds: TimeInterval = 45
    static let dismissalSuppressionSeconds: TimeInterval = 30 * 60
    static let rollingDismissalWindowSeconds: TimeInterval = 14 * 24 * 3600
    static let dismissalCountThreshold = 3

    struct PromptRequest: Equatable {
        var episodeID: UUID
        var bundleIdentifier: String
        var pid: Int32
        var tier: MeetingDetectionTier
        var cta: PromptCTA = .record
        /// Browser tier only: the meeting service behind the tab, e.g. "Google Meet".
        var serviceName: String? = nil
        var browserCallEvidence: String? = nil
    }

    static func serviceName(forEvidenceKey key: String) -> String? {
        guard key.hasPrefix("url:") else { return nil }
        let host = key.dropFirst(4).split(separator: "/").first.map(String.init)?.lowercased() ?? ""
        if host == "meet.google.com" { return "Google Meet" }
        if host.hasSuffix("zoom.us") { return "Zoom" }
        if host.hasPrefix("teams.") { return "Microsoft Teams" }
        if host.contains("whereby.com") { return "Whereby" }
        if host == "meet.jit.si" { return "Jitsi" }
        return nil
    }

    enum PromptCTA: String, Equatable { case record, setup }

    enum Health: String, Equatable {
        case ready
        case zoomWindowTitleUnreadable
    }

    struct ResolvedTarget: Equatable {
        var bundleIdentifier: String
        var pid: Int32
        /// Set only for Tier 1 native evidence — the window auto-detection actually found.
        var windowID: UInt32?
    }

    var onPromptRequested: ((PromptRequest) -> Void)?
    var onStillRecordingNudge: (() -> Void)?
    /// End evidence was withdrawn or its recording ended. Cancel the prompt and pending stop.
    var onStillRecordingNudgeWithdrawn: (() -> Void)?
    var onSuggestDisablingAutoDetect: (() -> Void)?
    var onEpisodeInvalidated: ((UUID) -> Void)?
    var onHealthChanged: ((Health) -> Void)?
    /// Independent of prompt presentation/consumption; selecting a source never starts capture.
    var onAutomaticTargetChanged: ((ResolvedTarget?) -> Void)?
    private(set) var automaticTarget: ResolvedTarget?

    private struct CandidateRecord {
        var incarnation: UInt64
        var pid: Int32
        var bundleIdentifier: String
        var tier: MeetingDetectionTier
        var lastFrontmostAt: Date?
        var audioEvidenceAt: Date?
        var audioEvidenceSource: AudioEvidenceSource?
        var processAudioWasActive = false
        var processAudioObserved = false
        var processAudioInactiveAt: Date?
        var windowEvidenceAt: Date?
        var windowEvidenceKey: String?
        var windowEvidenceWindowID: UInt32?
        var hasLiveWindow = false
        var windowLostAt: Date?
    }

    private enum AudioEvidenceSource: Equatable {
        case device
        case process
    }

    private struct Episode {
        var id: UUID
        var pid: Int32
        var bundleIdentifier: String
        var tier: MeetingDetectionTier
        var key: String
        var windowID: UInt32?
        var confirmedAt: Date
        var consumed = false
        var duplicateEpisodeRejectionLogged = false
    }

    /// The meeting app behind our own live recording. Kept apart from the episode, which is
    /// retired by rules written for the next start prompt and can go while we still record.
    private struct WatchedRecording {
        var sessionID: MeetingSessionID? = nil
        var pid: Int32
        var bundleIdentifier: String
        var tier: MeetingDetectionTier
        var incarnation: UInt64?
        /// The app's own audio was seen running during this recording, so seeing it stop means something.
        var sawProcessAudio = false
        var appGoneAt: Date?
        /// Browser meetings only: when the browser was first seen without the microphone.
        var browserMicReleasedAt: Date?
        /// Keep a confirmed resume until the connected browser tab can be identified.
        var browserMicResumedAfterRelease = false
        var browserMicUnknown = false
        var browserCallEvidenceKey: String?
        var browserCallEndedAt: Date?
        /// Native apps that expose call controls (new Teams): the controls were seen during this recording.
        var nativeCallControlsSeen = false
        /// A complete read found the call controls gone; the next read decides.
        var nativeCallGoneSince: Date?
        /// Two complete reads in a row found the call controls gone: when the first one did.
        var nativeCallEndedAt: Date?
        var asked = false
        /// The user waved the question away. It stays away for the rest of this recording.
        var silenced = false
    }

    private let workspaceEvents: any WorkspaceEventsProviding
    private let micActivity: any MicActivitySignalProviding
    private let audioProcessActivity: any AudioProcessActivityProviding
    private let windowSnapshotProvider: any WindowSnapshotProviding
    private let browserTabReader: any BrowserTabReading
    private let nativeCallReader: (any NativeCallControlsReading)?
    private let activityGate: any DetectionActivityGate
    private let clock: any MeetingClockProviding
    private let isNativeDetectionEnabled: () -> Bool
    private let isBrowserDetectionEnabled: () -> Bool
    private let lastSpeechAt: () -> Date?
    private let rejectionLogger: (String) -> Void
    private var lastLoggedRejectionByPID: [Int32: String] = [:]

    private var records: [Int32: CandidateRecord] = [:] {
        didSet { self.publishAutomaticTarget() }
    }

    private var lastMicReleaseAt: Date?
    private var episodesByKey: [String: Episode] = [:] {
        didSet { self.publishAutomaticTarget() }
    }

    private var activeConsumedEpisodeKey: String?
    private var watchedRecording: WatchedRecording?
    private var recordingAwaitingCall: (sessionID: MeetingSessionID, bundleIdentifier: String?)?
    private var dismissedBundleUntil: [String: Date] = [:]
    private var dismissalTimestamps: [Date] = []
    private var pollTask: Task<Void, Never>?
    private var runGeneration: UInt64 = 0
    private var candidateIncarnation: UInt64 = 0
    private var lastBrowserPollAt: [Int32: Date] = [:]
    private var titleEnrichmentGeneration: [Int32: UInt64] = [:]
    private var titleEnrichmentInFlight: Set<Int32> = []
    private var lastHealth: Health?
    private var audioQueryUnknown = false
    private var lastEndWatchStatus: String?

    init(
        workspaceEvents: any WorkspaceEventsProviding,
        micActivity: any MicActivitySignalProviding,
        audioProcessActivity: any AudioProcessActivityProviding,
        windowSnapshotProvider: any WindowSnapshotProviding,
        browserTabReader: any BrowserTabReading,
        nativeCallReader: (any NativeCallControlsReading)? = nil,
        activityGate: any DetectionActivityGate,
        clock: any MeetingClockProviding,
        isNativeDetectionEnabled: @escaping () -> Bool,
        isBrowserDetectionEnabled: @escaping () -> Bool,
        lastSpeechAt: @escaping () -> Date? = { nil },
        rejectionLogger: @escaping (String) -> Void = { DebugLogger.shared.log($0, source: "MeetingAutoDetector") }
    ) {
        self.workspaceEvents = workspaceEvents
        self.micActivity = micActivity
        self.audioProcessActivity = audioProcessActivity
        self.windowSnapshotProvider = windowSnapshotProvider
        self.browserTabReader = browserTabReader
        self.nativeCallReader = nativeCallReader
        self.activityGate = activityGate
        self.clock = clock
        self.isNativeDetectionEnabled = isNativeDetectionEnabled
        self.isBrowserDetectionEnabled = isBrowserDetectionEnabled
        self.lastSpeechAt = lastSpeechAt
        self.rejectionLogger = rejectionLogger
    }

    // MARK: - Lifecycle

    func start() {
        guard self.pollTask == nil else { return }
        self.runGeneration &+= 1
        let runGeneration = self.runGeneration
        self.workspaceEvents.onEvent = { [weak self] event in self?.handleWorkspaceEvent(event, at: self?.clock.now() ?? Date()) }
        self.workspaceEvents.start(isRegistryApp: { MeetingAppRegistry.tier(forBundleIdentifier: $0) != nil }) { [weak self] backfill in
            self?.handleBackfill(backfill)
        }
        self.micActivity.onEdge = { [weak self] edge in self?.handleMicEdge(edge, at: self?.clock.now() ?? Date()) }
        self.micActivity.start()
        self.installTransientDisarmObservers()

        self.pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                await self.pollTick(runGeneration: runGeneration)
            }
        }
    }

    func stop() {
        self.recordingStopped(reason: "detector-stopped")
        self.automaticTarget = nil
        self.onAutomaticTargetChanged?(nil)
        self.runGeneration &+= 1
        self.pollTask?.cancel()
        self.pollTask = nil
        self.workspaceEvents.stop()
        self.micActivity.stop()
        self.titleEnrichmentInFlight.removeAll()
        self.titleEnrichmentGeneration.removeAll()
        self.removeTransientDisarmObservers()
        self.lastLoggedRejectionByPID.removeAll()
    }

    func pollTick(runGeneration: UInt64? = nil) async {
        let runGeneration = runGeneration ?? self.runGeneration
        guard self.isCurrentRun(runGeneration) else { return }
        let now = self.clock.now()
        if self.shouldPollAudio {
            await self.pollAudioProcessActivity(at: now, expectedRunGeneration: runGeneration)
            guard self.isCurrentRun(runGeneration) else { return }
        }
        await self.pollNativeCallControls(expectedRunGeneration: runGeneration)
        guard self.isCurrentRun(runGeneration) else { return }
        if self.shouldCollectEvidence(at: now) {
            if self.isNativeDetectionEnabled() || self.watchedRecording?.tier == .nativeTier1 {
                let nativePIDs = Set(self.records.filter { $0.value.tier == .nativeTier1 && self.shouldObserve($0.value) }.keys)
                if !nativePIDs.isEmpty {
                    self.handleWindowSnapshot(self.windowSnapshotProvider.snapshot(interestPIDs: nativePIDs), at: now)
                }
            }
            if self.isBrowserDetectionEnabled() || self.watchedRecording?.tier == .browserTier2 {
                await self.pollBrowserTabsIfDue(at: now, runGeneration: runGeneration)
                guard self.isCurrentRun(runGeneration) else { return }
            }
        } else {
            // Unwatched, a Teams or Webex window can close unseen. Forget it so the next mic edge
            // waits for a fresh snapshot instead of confirming on a window that may be gone.
            for (pid, record) in self.records where record.hasLiveWindow && !Self.liveWindowIsCallEvidence(record) {
                self.records[pid]?.hasLiveWindow = false
                self.records[pid]?.windowEvidenceAt = nil
                self.records[pid]?.windowEvidenceKey = nil
                self.records[pid]?.windowEvidenceWindowID = nil
            }
        }
        guard self.isCurrentRun(runGeneration) else { return }
        self.tick(at: self.clock.now())
    }

    private func isCurrentRun(_ generation: UInt64) -> Bool {
        !Task.isCancelled && self.runGeneration == generation && self.pollTask != nil
    }

    private var shouldPollAudio: Bool {
        // A snapshot costs dozens of CoreAudio and LaunchServices calls. With no native meeting
        // app running and nothing being watched, nothing reads it, so skip it while idle.
        (self.isNativeDetectionEnabled() && self.records.values.contains { $0.tier == .nativeTier1 })
            || self.watchedRecording != nil
            || (self.recordingAwaitingCall != nil && self.isBrowserDetectionEnabled())
    }

    private func shouldObserve(_ record: CandidateRecord) -> Bool {
        if record.tier == .nativeTier1 ? self.isNativeDetectionEnabled() : self.isBrowserDetectionEnabled() { return true }
        guard let watched = self.watchedRecording else { return false }
        return watched.pid == record.pid && watched.bundleIdentifier == record.bundleIdentifier && watched.incarnation == record.incarnation
    }

    /// Zoom's meeting-titled window and an in-call tab mean a call. Teams and Webex count any
    /// window as live (see `matchingNativeWindow`) and keep one open all day.
    private static func liveWindowIsCallEvidence(_ record: CandidateRecord) -> Bool {
        record.tier == .browserTier2 || record.bundleIdentifier == "us.zoom.xos"
    }

    private func shouldCollectEvidence(at now: Date) -> Bool {
        if self.watchedRecording != nil || self.recordingAwaitingCall != nil { return true }
        if !self.episodesByKey.isEmpty { return true }
        return self.records.values.contains { record in
            // windowLostAt is never cleared, so an old loss would keep window and tab reads
            // running until the app quits. Past the episode-end window it says nothing new.
            (record.hasLiveWindow && Self.liveWindowIsCallEvidence(record))
                || record.windowLostAt.map { now.timeIntervalSince($0) <= Self.micReleaseEpisodeEndSeconds } == true
                || record.audioEvidenceAt.map { now.timeIntervalSince($0) <= Self.confirmDeadlineSeconds } == true
        }
    }

    func pollNativeCallControls() async {
        await self.pollNativeCallControls(expectedRunGeneration: nil)
    }

    /// Only the app behind our own recording is read, and only while it is still the same process.
    private func pollNativeCallControls(expectedRunGeneration: UInt64?) async {
        guard let reader = self.nativeCallReader,
              let watched = self.watchedRecording, watched.tier == .nativeTier1, !watched.silenced,
              MeetingNativeCallEvidence.supports(bundleIdentifier: watched.bundleIdentifier),
              self.isStillRunning(watched)
        else { return }
        let state = await reader.callState(bundleIdentifier: watched.bundleIdentifier, processID: watched.pid)
        guard !Task.isCancelled, expectedRunGeneration.map({ self.isCurrentRun($0) }) ?? true,
              self.watchedRecording?.incarnation == watched.incarnation
        else { return }
        self.handleNativeCallState(state, pid: watched.pid, bundleIdentifier: watched.bundleIdentifier, at: self.clock.now())
    }

    func handleNativeCallState(_ state: MeetingNativeCallState, pid: Int32, bundleIdentifier: String, at now: Date) {
        guard var watched = self.watchedRecording, watched.tier == .nativeTier1,
              watched.pid == pid, watched.bundleIdentifier == bundleIdentifier, self.isStillRunning(watched)
        else { return }
        var shouldWithdraw = false
        switch state {
        case .inCall:
            if !watched.nativeCallControlsSeen || watched.nativeCallEndedAt != nil {
                DebugLogger.shared.log("native-call-state=in-call bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
            }
            watched.nativeCallControlsSeen = true
            watched.nativeCallGoneSince = nil
            if watched.nativeCallEndedAt != nil {
                // Rejoined, or the controls were only redrawn: the end it was waiting on did not happen.
                watched.nativeCallEndedAt = nil
                shouldWithdraw = watched.asked && !watched.silenced
                watched.asked = false
            }
        case .noCallControls:
            // A pre-join screen has no controls either: only controls seen and then gone are an end.
            guard watched.nativeCallControlsSeen, watched.nativeCallEndedAt == nil else { break }
            if let goneSince = watched.nativeCallGoneSince {
                watched.nativeCallEndedAt = goneSince
                DebugLogger.shared.log("native-call-state=ended evidence=call-controls-gone bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
            } else {
                watched.nativeCallGoneSince = now
            }
        case .unknown:
            // An unreadable window cannot invent an end, or undo one, but it breaks a confirmation.
            watched.nativeCallGoneSince = nil
        }
        self.watchedRecording = watched
        if shouldWithdraw { self.onStillRecordingNudgeWithdrawn?() }
    }

    private func pollBrowserTabsIfDue(at now: Date, runGeneration: UInt64) async {
        for (pid, record) in self.records where record.tier == .browserTier2 {
            guard self.isCurrentRun(runGeneration) else { return }
            guard self.shouldObserve(record) else { continue }
            let lastPoll = self.lastBrowserPollAt[pid]
            guard lastPoll.map { now.timeIntervalSince($0) >= 2 } ?? true else { continue }
            let url = await self.browserTabReader.frontmostTabURL(bundleIdentifier: record.bundleIdentifier, processID: pid)
            guard self.isCurrentRun(runGeneration), self.shouldObserve(record),
                  self.records[pid]?.incarnation == record.incarnation
            else { continue }
            self.lastBrowserPollAt[pid] = now
            self.handleBrowserTabURL(url, pid: pid, bundleIdentifier: record.bundleIdentifier, at: self.clock.now())
        }
    }

    // MARK: - Workspace events

    func handleWorkspaceEvent(_ event: WorkspaceEvent, at now: Date) {
        guard let tier = MeetingAppRegistry.tier(forBundleIdentifier: event.bundleIdentifier) else { return }
        let watchesProcess = self.watchedRecording.map { $0.pid == event.processID && $0.bundleIdentifier == event.bundleIdentifier } == true
        guard watchesProcess || (tier == .nativeTier1 ? self.isNativeDetectionEnabled() : self.isBrowserDetectionEnabled()) else { return }

        switch event.kind {
        case .launched:
            self.armIfNeeded(pid: event.processID, bundleIdentifier: event.bundleIdentifier, tier: tier)
        case .activated:
            self.armIfNeeded(pid: event.processID, bundleIdentifier: event.bundleIdentifier, tier: tier)
            self.records[event.processID]?.lastFrontmostAt = now
            DebugLogger.shared.log("app-activated bundle=\(event.bundleIdentifier)", source: "MeetingAutoDetector")
        case .terminated:
            self.records[event.processID] = nil
            self.lastLoggedRejectionByPID[event.processID] = nil
            self.lastBrowserPollAt[event.processID] = nil
            self.titleEnrichmentInFlight.remove(event.processID)
            self.titleEnrichmentGeneration[event.processID] = nil
        }
    }

    /// Backfill only arms known-running apps; it never seeds mic/frontmost timestamps. A backfilled
    /// app is only stamped frontmost later, at a mic edge while it is actually in front.
    func handleBackfill(_ events: [WorkspaceEvent]) {
        for event in events {
            guard let tier = MeetingAppRegistry.tier(forBundleIdentifier: event.bundleIdentifier) else { continue }
            self.armIfNeeded(pid: event.processID, bundleIdentifier: event.bundleIdentifier, tier: tier)
        }
    }

    private func armIfNeeded(pid: Int32, bundleIdentifier: String, tier: MeetingDetectionTier) {
        guard self.records[pid] == nil else { return }
        self.candidateIncarnation &+= 1
        self.records[pid] = CandidateRecord(
            incarnation: self.candidateIncarnation,
            pid: pid,
            bundleIdentifier: bundleIdentifier,
            tier: tier
        )
        DebugLogger.shared.log("record-armed bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
    }

    // MARK: - Mic activity

    func handleMicEdge(_ edge: MicActivityEdge, at now: Date) {
        guard edge.isActive else {
            self.lastMicReleaseAt = now
            for pid in self.records.keys where self.records[pid]?.audioEvidenceSource == .device {
                self.records[pid]?.audioEvidenceAt = nil
                self.records[pid]?.audioEvidenceSource = nil
                if let bundleIdentifier = self.records[pid]?.bundleIdentifier {
                    DebugLogger.shared.log("audio-evidence-end path=device bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
                }
            }
            return
        }
        self.lastMicReleaseAt = nil
        let frontmostPID = self.workspaceEvents.frontmostProcessID
        for pid in self.records.keys {
            guard var record = self.records[pid] else { continue }
            // A browser the user has been sitting in for minutes (Calendar → Meet) never re-activates;
            // being in front at the moment the mic opens is equally strong evidence because the tab
            // URL still gates confirmation. Native apps keep the activation rule: Teams and Webex
            // windows persist all day and would otherwise confirm on any unrelated mic edge.
            if record.tier == .browserTier2, frontmostPID == pid, !self.isFrontmostNearEdge(record, edge: now) {
                record.lastFrontmostAt = now
                self.records[pid] = record
            }
            guard self.isFrontmostNearEdge(record, edge: now) else { continue }
            self.records[pid]?.audioEvidenceAt = now
            self.records[pid]?.audioEvidenceSource = .device
            DebugLogger.shared.log("audio-evidence-begin path=device bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
            self.attemptConfirm(pid: pid, at: now)
        }
    }

    func pollAudioProcessActivity(at now: Date) async {
        await self.pollAudioProcessActivity(at: now, expectedRunGeneration: nil)
    }

    private func pollAudioProcessActivity(at now: Date, expectedRunGeneration: UInt64?) async {
        guard !Task.isCancelled,
              expectedRunGeneration.map({ self.isCurrentRun($0) && self.shouldPollAudio }) ?? true
        else { return }
        let candidates = self.records.filter { $0.value.tier == .nativeTier1 && self.shouldObserve($0.value) }
        let waiting = self.recordingAwaitingCall
        let waitingBrowsers = waiting == nil ? [:] : self.records.filter { $0.value.tier == .browserTier2 && self.shouldObserve($0.value) }
        let snapshot = await self.audioProcessActivity.snapshot()
        guard !Task.isCancelled,
              expectedRunGeneration.map({ self.isCurrentRun($0) && self.shouldPollAudio }) ?? true
        else { return }
        self.noteWatchedBrowserMicrophone(snapshot, at: now)
        guard let activeInputByPID = MeetingAudioProcessResolver.activeOwnerInputByPID(snapshot: snapshot) else {
            if !self.audioQueryUnknown {
                DebugLogger.shared.warning("audio-query-unavailable native confirmation paused", source: "MeetingAutoDetector")
            }
            self.audioQueryUnknown = true
            for (pid, record) in candidates where self.records[pid]?.incarnation == record.incarnation {
                self.records[pid]?.processAudioInactiveAt = nil
            }
            return
        }
        if self.audioQueryUnknown {
            DebugLogger.shared.info("audio-query-recovered native activity reconciliation resumed", source: "MeetingAutoDetector")
        }
        self.audioQueryUnknown = false
        // Our own microphone is already open. A browser joining later may produce no new
        // device-wide edge, so use the existing process snapshot to attribute its input.
        let browserInputByPID = waitingBrowsers.isEmpty ? nil : MeetingAudioProcessResolver.activeOwnerInputByPID(
            snapshot: snapshot, owning: MeetingAppRegistry.isBrowserApp(bundleIdentifier:)
        )
        for (pid, record) in waitingBrowsers {
            guard let waiting, self.recordingAwaitingCall?.sessionID == waiting.sessionID,
                  self.records[pid]?.incarnation == record.incarnation,
                  self.shouldObserve(record)
            else { continue }
            let active = browserInputByPID.map {
                Self.browserHoldsMicrophone(bundleIdentifier: record.bundleIdentifier, pid: pid, owners: snapshot.owners, inputByPID: $0) == true
            } == true
            self.records[pid]?.processAudioWasActive = active
            self.records[pid]?.processAudioInactiveAt = active ? nil : now
            if active {
                self.records[pid]?.audioEvidenceAt = now
                self.records[pid]?.audioEvidenceSource = .process
                if self.workspaceEvents.frontmostProcessID == pid { self.records[pid]?.lastFrontmostAt = now }
            }
        }
        for (pid, record) in candidates {
            guard !Task.isCancelled,
                  expectedRunGeneration.map({ self.isCurrentRun($0) && self.shouldObserve(record) }) ?? true,
                  self.records[pid]?.incarnation == record.incarnation
            else { continue }
            let isActive = activeInputByPID[pid] != nil
            let hasInput = activeInputByPID[pid] == true
            guard !isActive || snapshot.owners.contains(where: { $0.processID == pid && $0.bundleIdentifier == record.bundleIdentifier }) else { continue }
            // Generic helpers often expose output-only media while the app is idle. Require
            // input for a new generic episode; an already-established episode is enough
            // to make output-only activity meaningful. Zoom's muted output-only path remains
            // supported because Zoom also requires an explicit meeting-window title.
            let hasEstablishedEpisode = self.episodesByKey.values.contains { $0.pid == pid }
            // The process behind our own recording stays established after its episode retires, so
            // a muted call that resumes still reads as audio. Only that process: a relaunched copy
            // playing a notification sound is not a call. We are busy recording, so this cannot
            // raise a start prompt.
            let isBehindOurRecording = self.watchedRecording.map { $0.pid == pid && $0.incarnation == record.incarnation } == true
            if isActive, !hasInput, record.bundleIdentifier != "us.zoom.xos", !hasEstablishedEpisode, !isBehindOurRecording {
                self.handleAudioProcessActivity(false, pid: pid, at: now, confirm: waiting == nil)
                continue
            }
            self.handleAudioProcessActivity(isActive, pid: pid, at: now, confirm: waiting == nil)
        }
        // Consider the complete snapshot before choosing an end watch. Iteration order must
        // not select the first of two simultaneous calls.
        if let waiting, self.recordingAwaitingCall?.sessionID == waiting.sessionID {
            for pid in Array(candidates.keys) + Array(waitingBrowsers.keys) {
                guard self.recordingAwaitingCall != nil else { break }
                self.attemptConfirm(pid: pid, at: now)
            }
        }
    }

    /// A web meeting is over when the browser lets go of the microphone, whichever tab is in front.
    /// Only a browser we saw holding the microphone during this recording can be read this way.
    private func noteWatchedBrowserMicrophone(_ snapshot: AudioProcessActivitySnapshot, at now: Date) {
        guard var watched = self.watchedRecording, watched.tier == .browserTier2 else { return }
        let inputByPID = MeetingAudioProcessResolver.activeOwnerInputByPID(
            snapshot: snapshot,
            owning: MeetingAppRegistry.isBrowserApp(bundleIdentifier:)
        )
        var inUse: Bool?
        if let inputByPID {
            func holdsMicrophone(_ bundleIdentifier: String, _ pid: Int32) -> Bool? {
                Self.browserHoldsMicrophone(bundleIdentifier: bundleIdentifier, pid: pid, owners: snapshot.owners, inputByPID: inputByPID)
            }
            if !self.isStillRunning(watched) {
                // The microphone alone could be a voice recorder page. It has to be on a meeting tab.
                self.follow(&watched, to: self.records.values.filter {
                    $0.bundleIdentifier == watched.bundleIdentifier && $0.tier == .browserTier2
                        && $0.hasLiveWindow && holdsMicrophone($0.bundleIdentifier, $0.pid) == true
                })
            }
            inUse = holdsMicrophone(watched.bundleIdentifier, watched.pid)
        }
        switch inUse {
        case true?:
            watched.browserMicUnknown = false
            watched.sawProcessAudio = true
            if watched.browserMicReleasedAt != nil { watched.browserMicResumedAfterRelease = true }
            watched.browserMicReleasedAt = nil
        case false?:
            watched.browserMicUnknown = false
            watched.browserMicResumedAfterRelease = false
            if watched.sawProcessAudio, watched.browserMicReleasedAt == nil { watched.browserMicReleasedAt = now }
        case nil:
            // Not readable is not a release. The quiet has to be seen again from the start.
            watched.browserMicUnknown = true
            watched.browserMicReleasedAt = nil
        }
        self.watchedRecording = watched
    }

    /// Whether a browser holds the microphone, or nil when that cannot be told. A web app records
    /// through the browser it runs in, and with two copies of that browser open there is no
    /// telling which one it is.
    private static func browserHoldsMicrophone(
        bundleIdentifier: String,
        pid: Int32,
        owners: [MeetingProcessOwner],
        inputByPID: [Int32: Bool]
    ) -> Bool? {
        guard let browser = MeetingAppRegistry.parentBrowser(ofWebApp: bundleIdentifier) else { return inputByPID[pid] == true }
        let browsers = owners.filter { $0.bundleIdentifier == browser }
        guard browsers.count == 1, let owner = browsers.first else { return nil }
        return inputByPID[owner.processID] == true
    }

    private func isStillRunning(_ watched: WatchedRecording) -> Bool {
        guard let record = self.records[watched.pid] else { return false }
        return watched.incarnation == nil || record.incarnation == watched.incarnation
    }

    /// The app behind the recording crashed or was restarted and is in a call again under a new
    /// process. Follow it, so the question can be taken back. Only one clear match of the same
    /// app is ever adopted.
    private func follow(_ watched: inout WatchedRecording, to relaunched: [CandidateRecord]) {
        guard relaunched.count == 1, let record = relaunched.first else { return }
        self.nativeCallReader?.watchEnded(processID: watched.pid)
        watched.pid = record.pid
        watched.incarnation = record.incarnation
        watched.sawProcessAudio = true
        watched.appGoneAt = nil
        watched.nativeCallControlsSeen = false
        watched.nativeCallGoneSince = nil
        watched.nativeCallEndedAt = nil
        DebugLogger.shared.log("end-of-meeting-watch-followed bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
    }

    func handleAudioProcessActivity(_ isActive: Bool, pid: Int32, at now: Date, confirm: Bool = true) {
        guard var record = self.records[pid], record.tier == .nativeTier1 else { return }
        record.processAudioObserved = true
        if isActive, self.watchedRecording?.pid == pid, self.watchedRecording?.incarnation == record.incarnation {
            self.watchedRecording?.sawProcessAudio = true
        }
        if isActive, record.processAudioWasActive {
            // A continuous stream is still fresh evidence. Refreshing here allows a late window
            // snapshot/activation to confirm without synthesizing duplicate episodes.
            record.audioEvidenceAt = now
            record.audioEvidenceSource = .process
            record.processAudioInactiveAt = nil
            self.records[pid] = record
            if confirm { self.attemptConfirm(pid: pid, at: now) }
            return
        }
        if !isActive, !record.processAudioWasActive {
            // Inactivity must be continuously observed; an unknown snapshot resets this timer.
            if record.processAudioInactiveAt == nil { record.processAudioInactiveAt = now }
            self.records[pid] = record
            return
        }
        record.processAudioWasActive = isActive
        if isActive {
            record.processAudioInactiveAt = nil
            record.audioEvidenceAt = now
            record.audioEvidenceSource = .process
            self.records[pid] = record
            DebugLogger.shared.log("audio-evidence-begin path=process bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
            if confirm { self.attemptConfirm(pid: pid, at: now) }
        } else {
            record.processAudioInactiveAt = now
            if record.audioEvidenceSource == .process {
                record.audioEvidenceAt = nil
                record.audioEvidenceSource = nil
            }
            self.records[pid] = record
            DebugLogger.shared.log("audio-evidence-end path=process bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
        }
    }

    private func isFrontmostNearEdge(_ record: CandidateRecord, edge: Date) -> Bool {
        guard let frontmostAt = record.lastFrontmostAt else { return false }
        let delta = edge.timeIntervalSince(frontmostAt)
        return delta >= -5 && delta <= Self.frontmostLeadSeconds
    }

    // MARK: - Window evidence (Tier 1)

    func handleWindowSnapshot(_ snapshots: [WindowSnapshot], at now: Date) {
        for pid in self.records.keys where self.records[pid]?.tier == .nativeTier1 {
            guard let bundleIdentifier = self.records[pid]?.bundleIdentifier else { continue }
            let ownedWindows = snapshots.filter { $0.processID == pid && $0.layer == 0 }
            let matched = self.matchingNativeWindow(ownedWindows, bundleIdentifier: bundleIdentifier)

            if matched == nil, bundleIdentifier == "us.zoom.xos",
               let unreadableWindow = ownedWindows.first(where: { $0.title == nil })
            {
                guard !self.titleEnrichmentInFlight.contains(pid) else { continue }
                self.titleEnrichmentInFlight.insert(pid)
                let generation = (self.titleEnrichmentGeneration[pid] ?? 0) &+ 1
                self.titleEnrichmentGeneration[pid] = generation
                let provider = self.windowSnapshotProvider
                Task { [weak self] in
                    let titles = await provider.titles(processID: pid)
                    guard let self else { return }
                    guard self.titleEnrichmentGeneration[pid] == generation else {
                        self.titleEnrichmentInFlight.remove(pid)
                        return
                    }
                    self.titleEnrichmentInFlight.remove(pid)
                    guard self.titleEnrichmentGeneration[pid] == generation,
                          let current = self.records[pid], current.bundleIdentifier == bundleIdentifier
                    else { return }
                    guard let title = titles.first(where: MeetingAppRegistry.isZoomMeetingWindowTitle) else {
                        self.publishHealth(titles.isEmpty ? .zoomWindowTitleUnreadable : .ready)
                        return
                    }
                    self.publishHealth(.ready)
                    self.handleWindowSnapshot(
                        ownedWindows.map { snapshot in
                            snapshot.windowID == unreadableWindow.windowID
                                ? WindowSnapshot(processID: snapshot.processID, windowID: snapshot.windowID, title: title, layer: snapshot.layer)
                                : snapshot
                        }, at: self.clock.now()
                    )
                }
            }

            if let matched {
                if bundleIdentifier == "us.zoom.xos" { self.publishHealth(.ready) }
                let wasLiveWindow = self.records[pid]?.hasLiveWindow == true
                self.records[pid]?.hasLiveWindow = true
                self.records[pid]?.windowLostAt = nil
                self.records[pid]?.windowEvidenceAt = now
                self.records[pid]?.windowEvidenceKey = "win:\(matched.windowID)"
                self.records[pid]?.windowEvidenceWindowID = matched.windowID
                if !wasLiveWindow {
                    DebugLogger.shared.log("window-evidence-found bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
                }
                self.attemptConfirm(pid: pid, at: now)
            } else if self.records[pid]?.hasLiveWindow == true {
                self.records[pid]?.hasLiveWindow = false
                if self.records[pid]?.windowLostAt == nil {
                    self.records[pid]?.windowLostAt = now
                    DebugLogger.shared.log("window-evidence-lost bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
                }
            }
        }
    }

    /// Zoom requires a meeting/webinar-titled window (the home window never qualifies); Teams and
    /// Webex have no generically nameable meeting window, so presence + frontmost-at-edge is the
    /// whole attribution for them.
    private func matchingNativeWindow(_ windows: [WindowSnapshot], bundleIdentifier: String) -> WindowSnapshot? {
        if bundleIdentifier == "us.zoom.xos" {
            return windows.first { MeetingAppRegistry.isZoomMeetingWindowTitle($0.title ?? "") }
        }
        return windows.first
    }

    private func publishHealth(_ health: Health) {
        guard self.lastHealth != health else { return }
        self.lastHealth = health
        DebugLogger.shared.log("detector-health=\(health.rawValue)", source: "MeetingAutoDetector")
        self.onHealthChanged?(health)
    }

    // MARK: - Browser evidence (Tier 2)

    func handleBrowserTabURL(_ url: BrowserTabURL?, pid: Int32, bundleIdentifier: String, at now: Date) {
        if let url { self.noteBrowserCallState(url, pid: pid, bundleIdentifier: bundleIdentifier, at: now) }
        if let url, url.callState == .ended, MeetingBrowserCallEvidence.supports(url) {
            self.records[pid]?.windowEvidenceAt = nil
            let key = "pid:\(pid)|url:\(url.host)\(url.path)"
            if let episode = self.episodesByKey[key], !episode.consumed {
                self.episodesByKey[key] = nil
                self.onEpisodeInvalidated?(episode.id)
            }
        }
        guard let url, url.callState != .ended, MeetingInCallURLMatcher.isInCallURL(host: url.host, path: url.path) else {
            // Unreadable AXURL (nil) or the tab navigated off an in-call URL: fail closed and,
            // if this record had live evidence, start the loss clock so the episode can end.
            if self.records[pid]?.hasLiveWindow == true {
                self.records[pid]?.hasLiveWindow = false
                if self.records[pid]?.windowLostAt == nil {
                    self.records[pid]?.windowLostAt = now
                    DebugLogger.shared.log("window-evidence-lost bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
                }
            }
            return
        }
        let wasLiveWindow = self.records[pid]?.hasLiveWindow == true
        self.records[pid]?.windowEvidenceAt = now
        self.records[pid]?.windowEvidenceKey = "url:\(url.host)\(url.path)"
        self.records[pid]?.hasLiveWindow = true
        self.records[pid]?.windowLostAt = nil
        if !wasLiveWindow {
            DebugLogger.shared.log("window-evidence-found bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
        }
        self.attemptConfirm(pid: pid, at: now)
    }

    private func noteBrowserCallState(_ url: BrowserTabURL, pid: Int32, bundleIdentifier: String, at now: Date) {
        guard MeetingBrowserCallEvidence.supports(url),
              var watched = self.watchedRecording, watched.tier == .browserTier2,
              watched.pid == pid, watched.bundleIdentifier == bundleIdentifier, self.isStillRunning(watched)
        else { return }
        let key = "url:\(url.host)\(url.path)"
        let joinedReplacementCall = url.callState == .inCall && watched.browserCallEvidenceKey != key
        if url.callState == .inCall,
           watched.browserCallEvidenceKey == nil || watched.browserCallEndedAt != nil || watched.browserMicReleasedAt != nil || watched.browserMicResumedAfterRelease
        {
            watched.browserCallEvidenceKey = key
        }
        guard watched.browserCallEvidenceKey == key else { return }
        var shouldWithdraw = false
        switch url.callState {
        case .ended:
            if watched.browserCallEndedAt == nil {
                watched.browserCallEndedAt = now
                DebugLogger.shared.log("browser-call-state=ended evidence=post-call-page bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
            }
        case .inCall:
            watched.browserMicResumedAfterRelease = false
            if watched.browserCallEndedAt != nil || joinedReplacementCall {
                // A rejoin or connected replacement call invalidates the previous call's
                // countdown and microphone-release edge. Its old post-call tab cannot rearm it.
                watched.browserMicReleasedAt = nil
                shouldWithdraw = watched.asked && !watched.silenced
                watched.asked = false
            }
            watched.browserCallEndedAt = nil
        case .unknown:
            break // A failed read or a tab switch cannot undo a positive post-call observation.
        }
        self.watchedRecording = watched
        if shouldWithdraw { self.onStillRecordingNudgeWithdrawn?() }
    }

    // MARK: - Confirm + episode lifecycle

    private func attemptConfirm(pid: Int32, at now: Date) {
        guard let record = self.records[pid],
              record.tier == .nativeTier1 ? self.isNativeDetectionEnabled() : self.isBrowserDetectionEnabled(),
              let audioEvidenceAt = record.audioEvidenceAt,
              let audioEvidenceSource = record.audioEvidenceSource,
              let windowEvidenceAt = record.windowEvidenceAt,
              let evidenceKey = record.windowEvidenceKey
        else { return }
        if record.tier == .nativeTier1, self.audioQueryUnknown {
            return // a transient HAL failure is not an inactive edge, but cannot confirm anew
        }
        guard now.timeIntervalSince(audioEvidenceAt) <= Self.confirmDeadlineSeconds else {
            self.logConfirmRejected("deadline", record: record)
            return
        }
        guard abs(windowEvidenceAt.timeIntervalSince(audioEvidenceAt)) <= Self.coincidenceWindowSeconds else {
            self.logConfirmRejected("coincidence", record: record)
            return
        }
        let frontmostPasses = audioEvidenceSource == .process ? record.lastFrontmostAt != nil : self.isFrontmostNearEdge(record, edge: audioEvidenceAt)
        guard frontmostPasses else {
            self.logConfirmRejected("frontmost", record: record)
            return
        }

        // A manually started recording can precede the call. Attach its end observation
        // independently of prompt admission: recording itself makes the activity gate busy.
        if let waiting = self.recordingAwaitingCall {
            guard !self.audioQueryUnknown, record.processAudioWasActive else { return }
            let candidates = self.records.values.filter {
                (waiting.bundleIdentifier == nil || $0.bundleIdentifier == waiting.bundleIdentifier)
                    && ($0.tier == .nativeTier1 ? self.isNativeDetectionEnabled() : self.isBrowserDetectionEnabled())
                    && $0.hasLiveWindow && $0.windowEvidenceKey != nil
                    && $0.processAudioWasActive && $0.audioEvidenceAt != nil && $0.processAudioInactiveAt == nil
            }
            if candidates.count == 1, candidates.first?.pid == pid {
                self.recordingStarted(sessionID: waiting.sessionID, application: MeetingApplicationIdentity(
                    bundleIdentifier: record.bundleIdentifier, processID: pid, displayName: record.bundleIdentifier
                ))
            }
            return
        }

        let readiness = self.activityGate.preflightState()
        guard readiness != .busy else {
            self.logConfirmRejected("busy", record: record)
            return
        }

        let episodeKey = "pid:\(pid)|\(evidenceKey)"
        if var existingEpisode = self.episodesByKey[episodeKey] {
            if !existingEpisode.duplicateEpisodeRejectionLogged {
                self.logConfirmRejected("duplicate-episode", record: record)
                existingEpisode.duplicateEpisodeRejectionLogged = true
                self.episodesByKey[episodeKey] = existingEpisode
            }
            return
        }
        guard (self.dismissedBundleUntil[record.bundleIdentifier].map { $0 > now }) != true else {
            self.logConfirmRejected("bundle-suppressed", record: record)
            return
        }

        let episode = Episode(
            id: UUID(),
            pid: pid,
            bundleIdentifier: record.bundleIdentifier,
            tier: record.tier,
            key: episodeKey,
            windowID: record.tier == .nativeTier1 ? record.windowEvidenceWindowID : nil,
            confirmedAt: now
        )
        self.episodesByKey[episodeKey] = episode
        self.lastLoggedRejectionByPID[pid] = nil

        DebugLogger.shared.log("preflight-state=\(Self.readinessToken(readiness)) bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
        guard readiness != .busy else {
            return
        }
        DebugLogger.shared.log("confirm-accepted bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
        DebugLogger.shared.log("prompt-requested bundle=\(record.bundleIdentifier)", source: "MeetingAutoDetector")
        let cta: PromptCTA = readiness == .ready ? .record : .setup
        self.onPromptRequested?(PromptRequest(
            episodeID: episode.id,
            bundleIdentifier: episode.bundleIdentifier,
            pid: pid,
            tier: episode.tier,
            cta: cta,
            serviceName: Self.serviceName(forEvidenceKey: evidenceKey),
            browserCallEvidence: evidenceKey.hasPrefix("url:") ? String(evidenceKey.dropFirst(4)) : nil
        ))
    }

    private func logConfirmRejected(_ reason: String, record: CandidateRecord) {
        // Diagnostics follow reason changes; prompt admission still runs on every event.
        // These slots share the candidate lifetime and never mutate source-selection state.
        guard self.lastLoggedRejectionByPID[record.pid] != reason else { return }
        self.lastLoggedRejectionByPID[record.pid] = reason
        self.rejectionLogger("confirm-rejected reason=\(reason) bundle=\(record.bundleIdentifier)")
    }

    private static func readinessToken(_ state: DetectionPreflightState) -> String {
        switch state {
        case .ready: return "ready"
        case .busy: return "busy"
        case let .needsSetup(reason): return "setup-\(reason.rawValue)"
        }
    }

    // MARK: - Prompt outcomes

    enum StartError: LocalizedError, Equatable {
        case cannotStart

        var errorDescription: String? {
            "Can't start recording right now."
        }
    }

    func canStart(episodeID: UUID) -> Bool {
        guard let episode = self.episodesByKey.values.first(where: { $0.id == episodeID }),
              !episode.consumed
        else { return false }
        return self.activityGate.preflightState() == .ready
    }

    /// Adopt after recording has actually started. Skips preflight because the live
    /// recording itself would fail the idle gate. Re-adopts timeout-consumed episodes so
    /// the live session still owns the key and clears the dismissal counter.
    func adoptStartedEpisode(episodeID: UUID) {
        guard let key = self.episodesByKey.first(where: { $0.value.id == episodeID })?.key,
              var episode = self.episodesByKey[key]
        else {
            DebugLogger.shared.log("end-of-meeting-watch-not-attached reason=episode-retired", source: "MeetingAutoDetector")
            return
        }
        episode.consumed = true
        self.episodesByKey[key] = episode
        self.activeConsumedEpisodeKey = key
        self.dismissalTimestamps.removeAll()
        let record = self.records[episode.pid]
        // The shared recording-state observer may already have attached this session.
        // Consuming its start prompt must not reset a pending or dismissed end question.
        if let watched = self.watchedRecording,
           watched.pid == episode.pid, watched.bundleIdentifier == episode.bundleIdentifier,
           watched.incarnation == record?.incarnation
        { return }
        if let previous = self.watchedRecording {
            if previous.asked, !previous.silenced { self.onStillRecordingNudgeWithdrawn?() }
            self.nativeCallReader?.watchEnded(processID: previous.pid)
        }
        self.watchedRecording = WatchedRecording(
            pid: episode.pid,
            bundleIdentifier: episode.bundleIdentifier,
            tier: episode.tier,
            incarnation: record?.incarnation,
            sawProcessAudio: record?.processAudioWasActive == true,
            browserCallEvidenceKey: record?.windowEvidenceKey
        )
        self.lastEndWatchStatus = nil
        DebugLogger.shared.log("end-of-meeting-watch-started path=prompt bundle=\(episode.bundleIdentifier)", source: "MeetingAutoDetector")
    }

    /// Wait for positive call evidence while preserving the recording's chosen capture scope.
    func awaitDetectedCall(sessionID: MeetingSessionID, applicationBundleIdentifier: String?) {
        guard self.watchedRecording?.sessionID != sessionID else { return }
        if let waiting = self.recordingAwaitingCall,
           waiting.sessionID == sessionID, waiting.bundleIdentifier == applicationBundleIdentifier { return }
        self.recordingStopped()
        if let applicationBundleIdentifier, MeetingAppRegistry.tier(forBundleIdentifier: applicationBundleIdentifier) == nil { return }
        self.recordingAwaitingCall = (sessionID, applicationBundleIdentifier)
        let now = self.clock.now()
        for pid in Array(self.records.keys) {
            guard self.recordingAwaitingCall != nil else { break }
            self.attemptConfirm(pid: pid, at: now)
        }
    }

    /// Called for every real recording, including manual and menu-bar starts. This observes
    /// the explicitly captured app; it never confirms an episode or changes capture/source state.
    func recordingStarted(sessionID: MeetingSessionID, application: MeetingApplicationIdentity?) {
        guard self.watchedRecording?.sessionID != sessionID else { return }
        self.recordingAwaitingCall = nil
        guard let application, let pid = application.processID, pid > 0,
              let tier = MeetingAppRegistry.tier(forBundleIdentifier: application.bundleIdentifier)
        else {
            self.recordingStopped()
            return
        }
        self.armIfNeeded(pid: pid, bundleIdentifier: application.bundleIdentifier, tier: tier)
        guard let record = self.records[pid], record.bundleIdentifier == application.bundleIdentifier else {
            self.recordingStopped()
            return
        }
        if var watched = self.watchedRecording,
           watched.sessionID == nil, watched.pid == pid,
           watched.bundleIdentifier == application.bundleIdentifier, watched.incarnation == record.incarnation
        {
            watched.sessionID = sessionID
            self.watchedRecording = watched
        } else {
            if self.watchedRecording?.asked == true, self.watchedRecording?.silenced == false {
                self.onStillRecordingNudgeWithdrawn?()
            }
            if let previous = self.watchedRecording { self.nativeCallReader?.watchEnded(processID: previous.pid) }
            self.watchedRecording = WatchedRecording(
                sessionID: sessionID,
                pid: pid,
                bundleIdentifier: application.bundleIdentifier,
                tier: tier,
                incarnation: record.incarnation,
                sawProcessAudio: record.processAudioWasActive,
                browserCallEvidenceKey: record.windowEvidenceKey
            )
            self.lastEndWatchStatus = nil
        }
        DebugLogger.shared.log("end-of-meeting-watch-started bundle=\(application.bundleIdentifier)", source: "MeetingAutoDetector")
    }

    /// Our recording is over, however it ended. Nothing is left to ask about.
    func recordingStopped(reason: String = "recording-stopped") {
        let shouldWithdraw = self.watchedRecording?.asked == true && self.watchedRecording?.silenced == false
        if let watched = self.watchedRecording {
            DebugLogger.shared.log("end-of-meeting-watch-stopped reason=\(reason) bundle=\(watched.bundleIdentifier)", source: "MeetingAutoDetector")
            self.nativeCallReader?.watchEnded(processID: watched.pid)
        }
        self.watchedRecording = nil
        self.recordingAwaitingCall = nil
        self.lastEndWatchStatus = nil
        if shouldWithdraw { self.onStillRecordingNudgeWithdrawn?() }
    }

    var pendingEndConfirmationSessionID: MeetingSessionID? {
        guard let watched = self.watchedRecording, watched.asked, !watched.silenced else { return nil }
        return watched.sessionID
    }

    /// Re-evaluate observed evidence at expiry; never perform hardware queries from the countdown.
    func canStopAfterEndConfirmation(sessionID: MeetingSessionID) -> Bool {
        guard self.pendingEndConfirmationSessionID == sessionID else { return false }
        self.evaluateEndOfMeeting(at: self.clock.now())
        return self.pendingEndConfirmationSessionID == sessionID
    }

    /// The user closed the "Meeting ended?" question without stopping.
    func stillRecordingNudgeDismissed(sessionID: MeetingSessionID? = nil) {
        if let sessionID, self.watchedRecording?.sessionID != sessionID { return }
        self.watchedRecording?.silenced = true
        if let watched = self.watchedRecording {
            self.logEndWatchStatus("dismissed-by-user", bundleIdentifier: watched.bundleIdentifier)
        }
    }

    private func logEndWatchStatus(_ status: String, bundleIdentifier: String) {
        guard self.lastEndWatchStatus != status else { return }
        self.lastEndWatchStatus = status
        DebugLogger.shared.log("end-of-meeting-watch state=\(status) bundle=\(bundleIdentifier)", source: "MeetingAutoDetector")
    }

    /// Atomic gate re-check + single-shot consume. Returns false if the episode is unknown,
    /// already consumed, or the gate no longer passes — callers must not proceed with Start.
    @discardableResult
    func startTapped(episodeID: UUID) -> Bool {
        guard self.canStart(episodeID: episodeID) else { return false }
        self.adoptStartedEpisode(episodeID: episodeID)
        return true
    }

    func resolvedTarget(for episodeID: UUID) -> ResolvedTarget? {
        guard let episode = self.episodesByKey.values.first(where: { $0.id == episodeID }) else { return nil }
        return ResolvedTarget(bundleIdentifier: episode.bundleIdentifier, pid: episode.pid, windowID: episode.windowID)
    }

    private func publishAutomaticTarget() {
        let eligible = self.episodesByKey.values.filter { episode in
            guard self.isNativeDetectionEnabled(),
                  episode.tier == .nativeTier1 || self.isBrowserDetectionEnabled(),
                  let record = self.records[episode.pid],
                  record.bundleIdentifier == episode.bundleIdentifier,
                  episode.key == "pid:\(episode.pid)|\(record.windowEvidenceKey ?? "")",
                  record.hasLiveWindow,
                  record.processAudioInactiveAt == nil
            else { return false }
            return true
        }
        // Ambiguity requires an explicit source, never arbitrary dictionary order.
        let target = eligible.count == 1 ? eligible.first.map {
            ResolvedTarget(bundleIdentifier: $0.bundleIdentifier, pid: $0.pid, windowID: $0.windowID)
        } : nil
        guard target != self.automaticTarget else { return }
        self.automaticTarget = target
        self.onAutomaticTargetChanged?(target)
    }

    /// Explicit "X" dismiss: suppresses the bundle for 30 minutes and counts toward the rolling
    /// 14-day counter. A 20s auto-dismiss timeout must call `timeoutDismissed` instead.
    func dismissTapped(episodeID: UUID, at now: Date) {
        guard let key = self.episodesByKey.first(where: { $0.value.id == episodeID })?.key,
              var episode = self.episodesByKey[key], !episode.consumed
        else { return }
        episode.consumed = true
        self.episodesByKey[key] = episode

        self.dismissedBundleUntil[episode.bundleIdentifier] = now.addingTimeInterval(Self.dismissalSuppressionSeconds)
        self.dismissalTimestamps.append(now)
        self.dismissalTimestamps.removeAll { now.timeIntervalSince($0) > Self.rollingDismissalWindowSeconds }
        if self.dismissalTimestamps.count >= Self.dismissalCountThreshold {
            self.onSuggestDisablingAutoDetect?()
        }
    }

    /// 20s auto-dismiss: consumes the episode (no re-prompt into the same meeting) but does NOT
    /// suppress the bundle and does NOT count toward the dismissal counter.
    func timeoutDismissed(episodeID: UUID) {
        guard let key = self.episodesByKey.first(where: { $0.value.id == episodeID })?.key,
              var episode = self.episodesByKey[key], !episode.consumed
        else { return }
        episode.consumed = true
        self.episodesByKey[key] = episode
    }

    // MARK: - Tick — grace, release, episode teardown, still-recording nudge

    func tick(at now: Date) {
        defer { self.publishAutomaticTarget() }
        for pid in self.records.keys {
            guard var record = self.records[pid] else { continue }
            if let windowLostAt = record.windowLostAt, now.timeIntervalSince(windowLostAt) > Self.windowLossGraceSeconds {
                record.windowEvidenceAt = nil
                record.windowEvidenceKey = nil
                record.windowEvidenceWindowID = nil
            }
            self.records[pid] = record
        }

        self.evaluateEndOfMeeting(at: now)

        // Uniform episode-end eviction (window/URL evidence gone ≥60s, or the app quit) applies
        // even to a consumed episode still backing our own live recording — that IS episode end,
        // e.g. the "stop mid-call, keep talking" rule: the episode stays consumed for as long as
        // the meeting's own evidence persists, never merely because our recording stopped.
        // Mic release ≥60s ends episodes too — Teams/Webex main windows persist after a call, so
        // window loss alone would keep their episodes alive (and back-to-back meetings silent) forever.
        for (key, episode) in self.episodesByKey {
            let ended: Bool
            if let record = self.records[episode.pid] {
                let windowGone = record.windowLostAt.map { now.timeIntervalSince($0) >= Self.micReleaseEpisodeEndSeconds } == true
                let processAudioInactiveLongEnough = !self.audioQueryUnknown &&
                    (record.processAudioInactiveAt.map { now.timeIntervalSince($0) >= Self.micReleaseEpisodeEndSeconds } == true)
                // A global mic release can belong to another app/device transition. Process
                // audio is app-specific and therefore wins over that global signal.
                let micReleasedLongEnough = (record.processAudioObserved || (record.tier == .nativeTier1 && self.audioQueryUnknown)) ? false :
                    (self.lastMicReleaseAt.map { now.timeIntervalSince($0) >= Self.micReleaseEpisodeEndSeconds } == true)
                ended = windowGone || micReleasedLongEnough || processAudioInactiveLongEnough
            } else {
                ended = true // the app quit
            }
            guard ended else { continue }
            self.episodesByKey[key] = nil
            if key == self.activeConsumedEpisodeKey { self.activeConsumedEpisodeKey = nil }
            if !episode.consumed {
                self.onEpisodeInvalidated?(episode.id)
            }
            DebugLogger.shared.log("episode-ended bundle=\(episode.bundleIdentifier)", source: "MeetingAutoDetector")
        }
    }

    /// Asks "Meeting ended?" once the app behind our recording looks done: it quit, it let go of
    /// its audio, or its meeting window has been gone for a while. It only ever asks.
    private func evaluateEndOfMeeting(at now: Date) {
        guard var watched = self.watchedRecording, !watched.silenced else { return }
        if watched.tier == .nativeTier1, !self.isStillRunning(watched) {
            self.follow(&watched, to: self.records.values.filter {
                $0.bundleIdentifier == watched.bundleIdentifier && $0.tier == .nativeTier1 && $0.processAudioWasActive && $0.hasLiveWindow
            })
        }
        let askAt: Date?
        var audioUnknown = false
        if let record = self.records[watched.pid], self.isStillRunning(watched) {
            watched.appGoneAt = nil
            var moments: [Date] = []
            if record.tier == .browserTier2 {
                // We only ever read the front tab, so a meeting tab that is no longer in front says
                // nothing: the call may be running behind another tab. The microphone decides.
                audioUnknown = watched.browserMicUnknown
                if let releasedAt = watched.browserMicReleasedAt {
                    moments.append(releasedAt.addingTimeInterval(Self.endSignalGraceSeconds))
                }
                if let endedAt = watched.browserCallEndedAt {
                    moments.append(endedAt.addingTimeInterval(Self.browserPostCallGraceSeconds))
                }
            } else {
                audioUnknown = self.audioQueryUnknown
                // A meeting window can disappear while the call is still active (for example,
                // when it is minimized). Only consider that loss after observing app audio stop.
                if record.processAudioObserved, !record.processAudioWasActive, !self.audioQueryUnknown,
                   record.windowEvidenceAt == nil, let windowLostAt = record.windowLostAt
                {
                    moments.append(windowLostAt.addingTimeInterval(Self.micReleaseEpisodeEndSeconds))
                }
                // An unknown audio query is not a release, and an app whose audio we never saw running
                // gives no release to read. Teams and Webex keep a window open all day, so for them
                // this is the only sign the call is over.
                if watched.sawProcessAudio, !self.audioQueryUnknown, let inactiveAt = record.processAudioInactiveAt {
                    moments.append(inactiveAt.addingTimeInterval(Self.endSignalGraceSeconds))
                }
                // Call controls seen and then gone end the call whatever the app does with its audio:
                // Teams can take the microphone again seconds after hanging up.
                if let endedAt = watched.nativeCallEndedAt {
                    moments.append(endedAt.addingTimeInterval(Self.nativeCallControlsGoneGraceSeconds))
                }
            }
            askAt = moments.min()
        } else {
            let goneAt = watched.appGoneAt ?? now
            watched.appGoneAt = goneAt
            askAt = goneAt.addingTimeInterval(Self.endSignalGraceSeconds)
        }
        // Speech can explain an ambiguous disconnect. A positive post-call page, or call controls
        // that are gone, is already an explicit end; its question still leaves capture running
        // until the user chooses Stop.
        let hasExplicitEnd = (watched.tier == .browserTier2 && watched.browserCallEndedAt != nil)
            || (watched.tier == .nativeTier1 && watched.nativeCallEndedAt != nil)
        let stillTalking = !hasExplicitEnd && self.lastSpeechAt().map { now.timeIntervalSince($0) < Self.speechQuietSeconds } == true
        let evidenceUncertain = audioUnknown && !hasExplicitEnd && watched.appGoneAt == nil
        let shouldAsk = askAt.map { now.timeIntervalSinceReferenceDate >= $0.timeIntervalSinceReferenceDate } == true
            && !stillTalking && !evidenceUncertain && !watched.asked
        // An automatic stop requires continued evidence. Resume, fresh speech, or an unreadable
        // query cancels it; valid end evidence can offer a new full countdown later.
        let shouldWithdraw = watched.asked && (askAt == nil || stillTalking || evidenceUncertain)
        if shouldAsk { watched.asked = true }
        if shouldWithdraw { watched.asked = false }
        self.watchedRecording = watched
        let status: String
        if watched.asked {
            status = "question-requested"
        } else if askAt != nil {
            status = stillTalking ? "waiting-for-caption-quiet" : "waiting-for-end-grace"
        } else if audioUnknown {
            status = "audio-query-unknown"
        } else {
            status = watched.sawProcessAudio ? "no-end-signal" : "waiting-for-app-audio"
        }
        self.logEndWatchStatus(status, bundleIdentifier: watched.bundleIdentifier)
        if shouldAsk {
            DebugLogger.shared.log("end-of-meeting-asked", source: "MeetingAutoDetector")
            self.onStillRecordingNudge?()
        } else if shouldWithdraw {
            DebugLogger.shared.log("end-of-meeting-withdrawn", source: "MeetingAutoDetector")
            self.onStillRecordingNudgeWithdrawn?()
        }
    }

    // MARK: - Disarm on lock / sleep / fast-user-switch — mic bits are unreliable across these.

    func disarmAndClearTransientState() {
        self.audioQueryUnknown = false
        let unconsumedIDs = self.episodesByKey.values.compactMap { episode in
            episode.consumed ? nil : episode.id
        }
        self.records = [:]
        self.lastLoggedRejectionByPID.removeAll()
        self.titleEnrichmentInFlight.removeAll()
        self.titleEnrichmentGeneration.removeAll()
        self.lastMicReleaseAt = nil
        self.episodesByKey = [:]
        self.activeConsumedEpisodeKey = nil
        // With the records gone the app would look like it quit. Stop watching instead of guessing.
        // A pending automatic stop must not survive a lock, sleep, or user switch.
        self.recordingStopped(reason: "lock-sleep-or-session-switch")
        self.lastBrowserPollAt = [:]
        for episodeID in unconsumedIDs {
            self.onEpisodeInvalidated?(episodeID)
        }
    }

    private var transientDisarmObservers: [NSObjectProtocol] = []

    private func installTransientDisarmObservers() {
        let center = NSWorkspace.shared.notificationCenter
        self.transientDisarmObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.disarmAndClearTransientState() }
            },
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.disarmAndClearTransientState() }
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.disarmAndClearTransientState() }
            },
        ]
        self.transientDisarmObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.disarmAndClearTransientState() } }
        )
    }

    private func removeTransientDisarmObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in self.transientDisarmObservers {
            center.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        self.transientDisarmObservers = []
    }
}
