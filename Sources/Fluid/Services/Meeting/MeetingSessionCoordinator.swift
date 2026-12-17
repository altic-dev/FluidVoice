import Combine
import Darwin
import Foundation

enum MeetingCoordinatorState: Equatable {
    case idle
    case preparing(MeetingSessionID)
    case recording(MeetingSessionID)
    case recordingDegraded(MeetingSessionID)
    case stopping(MeetingSessionID)
    case processing(MeetingSessionID, MeetingProcessingStage)
    case completed(MeetingSessionID)
    case interrupted(MeetingSessionID)
    case failed(MeetingSessionID?, MeetingSessionFailure)
}

struct MeetingAudioActivityLease: Equatable {
    var id: UUID
}

@MainActor
protocol MeetingAudioActivityArbitrating: AnyObject {
    func acquireMeetingCapture() async throws -> MeetingAudioActivityLease
    func release(_ lease: MeetingAudioActivityLease) async
}

/// Matches ASRService's exclusive-activity lease API so the arbiter can depend on a protocol
/// instead of the concrete service (enables fakes in arbiter tests).
@MainActor
protocol ASRActivityLeasing: AnyObject {
    func acquireExclusiveActivity(_ activity: ASRExclusiveActivity) throws -> ASRActivityLease
    func releaseExclusiveActivity(_ lease: ASRActivityLease)
    func prepareMeetingAudioHandoff(_ lease: ASRActivityLease) async throws
    func completeMeetingAudioHandback(_ lease: ASRActivityLease) async
}

extension ASRService: ASRActivityLeasing {}

@MainActor
final class AudioActivityArbiter: MeetingAudioActivityArbitrating {
    private let asrServiceProvider: @MainActor () throws -> any ASRActivityLeasing
    private var meetingLease: MeetingAudioActivityLease?
    private var sharedActivityLease: ASRActivityLease?
    private weak var activeASRService: (any ASRActivityLeasing)?
    private var releaseTask: Task<Void, Never>?
    private var releaseTaskLease: MeetingAudioActivityLease?
    private let isSummaryRunning: @MainActor () -> Bool

    init(
        asrServiceProvider: @escaping @MainActor () throws -> any ASRActivityLeasing,
        isSummaryRunning: @escaping @MainActor () -> Bool = { MeetingSummaryActivityCoordinator.shared.isSummarizing }
    ) {
        self.asrServiceProvider = asrServiceProvider
        self.isSummaryRunning = isSummaryRunning
    }

    func acquireMeetingCapture() async throws -> MeetingAudioActivityLease {
        guard self.meetingLease == nil else { throw MeetingCoordinatorError.recordingAlreadyActive }
        // A summary holds model residency, which this meeting's processing will need.
        guard !self.isSummaryRunning() else { throw MeetingCoordinatorError.summaryInProgress }
        let asrService = try self.asrServiceProvider()
        let sharedLease = try asrService.acquireExclusiveActivity(.meeting)
        let lease = MeetingAudioActivityLease(id: UUID())
        self.activeASRService = asrService
        self.sharedActivityLease = sharedLease
        self.meetingLease = lease
        do {
            try await asrService.prepareMeetingAudioHandoff(sharedLease)
            try Task.checkCancellation()
            guard self.meetingLease == lease,
                  self.sharedActivityLease == sharedLease
            else { throw CancellationError() }
            return lease
        } catch {
            if self.meetingLease == lease, self.sharedActivityLease == sharedLease {
                // Rollback retains the ASR lease until every partially-started handoff
                // operation is drained; only then can dictation or another meeting enter.
                await asrService.completeMeetingAudioHandback(sharedLease)
                self.activeASRService = nil
                self.sharedActivityLease = nil
                self.meetingLease = nil
            }
            throw error
        }
    }

    func release(_ lease: MeetingAudioActivityLease) async {
        if self.releaseTaskLease == lease, let releaseTask = self.releaseTask {
            await releaseTask.value
            return
        }
        guard self.meetingLease == lease else { return }
        let sharedActivityLease = self.sharedActivityLease
        let asrService = self.activeASRService
        let releaseTask = Task { @MainActor in
            if let sharedActivityLease {
                await asrService?.completeMeetingAudioHandback(sharedActivityLease)
            }
        }
        self.releaseTaskLease = lease
        self.releaseTask = releaseTask
        await releaseTask.value
        guard self.releaseTaskLease == lease else { return }
        if self.meetingLease == lease, self.sharedActivityLease == sharedActivityLease {
            self.activeASRService = nil
            self.sharedActivityLease = nil
            self.meetingLease = nil
        }
        self.releaseTask = nil
        self.releaseTaskLease = nil
    }
}

@MainActor
// swiftlint:disable:next type_body_length
final class MeetingSessionCoordinator: ObservableObject {
    @Published private(set) var state: MeetingCoordinatorState = .idle
    @Published private(set) var activeSession: MeetingSession?
    @Published private(set) var latestCompletedSession: MeetingSession?
    @Published private(set) var trackHealth: [MeetingAudioTrackKind: MeetingTrackHealth] = [:]
    @Published private(set) var liveTranscript: MeetingLiveTranscriptSnapshot = .empty
    @Published private(set) var calendarChoices: [MeetingCalendarEvent] = []
    /// Meetings whose title the user asked for and is still being made.
    @Published private(set) var titlesBeingGenerated: Set<MeetingSessionID> = []
    /// A saved meeting whose title the transcript just named, for lists that cache saved meetings.
    let generatedTitleSaved = PassthroughSubject<MeetingSession, Never>()
    /// When live captions last heard words in the current recording. Nil without live captions.
    private(set) var lastLiveSpeechAt: Date?

    /// Sustained application-audio silence, in seconds, before the silence watchdog degrades the session.
    private static let silenceWatchdogThresholdSeconds: TimeInterval = 90
    /// How recently the microphone track must have had activity for the watchdog to treat it as "the
    /// user is talking into a silent meeting" rather than "nobody is in the meeting".
    private static let microphoneRecentActivityThresholdSeconds: TimeInterval = 15

    private let store: any MeetingSessionStoring
    private let capture: any MeetingCaptureControlling
    private let processing: any MeetingProcessingControlling
    private let audioArbiter: any MeetingAudioActivityArbitrating
    private let preferredMicrophoneUID: @MainActor () -> String?

    private enum DegradeReason { case silence, sourceLoss, startupWriterFailure, sticky }

    private var degradeReason: DegradeReason?
    private var silenceWatchdogActive = false
    private var activityLease: MeetingAudioActivityLease?
    /// Reservation held from the public start entry point through every async start step.
    /// This closes the preflight/lease window where two starts could otherwise pass guards.
    private var startReservation: UUID? {
        willSet { if (newValue != nil) != (self.startReservation != nil) { self.objectWillChange.send() } }
    }

    private var liveTranscriptionCoordinator: MeetingLiveTranscriptionCoordinator?
    private var startupTrackHealth: [MeetingAudioTrackID: MeetingTrackHealth] = [:]
    private var startupWriterFailures: Set<MeetingAudioTrackID?> = []
    private var captureGeneration: UUID?
    private var operationGeneration: UUID?
    private var stopTask: Task<MeetingSession, Error>? {
        willSet { if (newValue == nil) != (self.stopTask == nil) { self.objectWillChange.send() } }
    }

    private var interruptionTask: Task<Void, Never>? {
        willSet { if (newValue == nil) != (self.interruptionTask == nil) { self.objectWillChange.send() } }
    }

    private var terminationTask: Task<Void, Never>?
    private var retryTask: Task<MeetingSession, Error>? {
        willSet { if (newValue == nil) != (self.retryTask == nil) { self.objectWillChange.send() } }
    }

    private let persistence: MeetingSessionPersistenceQueue
    private var restoreTask: Task<Void, Never>?
    private var isDeleting = false {
        willSet { if newValue != self.isDeleting { self.objectWillChange.send() } }
    }

    private var isMutatingSession = false {
        willSet { if newValue != self.isMutatingSession { self.objectWillChange.send() } }
    }

    private var sweepPending = false
    private var retentionTimerTask: Task<Void, Never>?

    private enum TranscriptCorrection {
        case editText(segmentID: MeetingTranscriptSegmentID, previousText: String, previousOriginalText: String?, previousRevision: Int)
        case rename(speakerID: SessionSpeakerID, previousName: String)
        case reassign(
            segmentID: MeetingTranscriptSegmentID,
            previousSegments: [(index: Int, segment: MeetingTranscriptSegment)]
        )
        case nameUnknown(
            segmentID: MeetingTranscriptSegmentID,
            createdSpeakerID: SessionSpeakerID,
            previousOverlap: MeetingTranscriptOverlap,
            previousAttributionState: MeetingTranscriptAttributionState?,
            previousRevision: Int
        )
        case merge(
            sourceID: SessionSpeakerID,
            targetID: SessionSpeakerID,
            movedSegments: [(id: MeetingTranscriptSegmentID, previousRevision: Int)]
        )
        case renameBatch([(speakerID: SessionSpeakerID, previousName: String)])
        case speakerEdits(
            previousSpeakers: [MeetingSessionSpeaker],
            movedSegments: [(id: MeetingTranscriptSegmentID, speakerID: SessionSpeakerID?, revision: Int)]
        )
    }

    private var correctionUndoStacks: [MeetingSessionID: [TranscriptCorrection]] = [:]
    private let validateRecordingModels: @MainActor () async throws -> Void
    private let processingLogger: @MainActor (String) -> Void
    private let calendarProvider: any MeetingCalendarProviding
    private let isCalendarEnabled: @MainActor () -> Bool
    private let readCallLink: @MainActor (MeetingApplicationIdentity) async -> MeetingCallLink?
    private let detectedCallApplication: @MainActor () -> MeetingApplicationIdentity?
    /// Seconds after recording starts to look again when no meeting was found: an invite made
    /// just before the call may not have synced to this Mac yet.
    private let calendarRetryDelays: [TimeInterval]
    private let titleGenerator: MeetingTitleGenerator?
    private let titleContextGenerator: MeetingTitleContextGenerator
    private let titleTimeout: Duration
    /// One naming run per meeting. A newer transcript replaces the run for the older one.
    private var titleTasks: [MeetingSessionID: (id: UUID, task: Task<MeetingTitleGeneration.Outcome?, Never>)] = [:]
    private var savedMeetingNaming: Task<Void, Never>?
    private static let correctionUndoStackCap = 50

    init(
        store: any MeetingSessionStoring,
        capture: any MeetingCaptureControlling,
        processing: any MeetingProcessingControlling,
        audioArbiter: any MeetingAudioActivityArbitrating,
        preferredMicrophoneUID: @escaping @MainActor () -> String? = { nil },
        validateRecordingModels: @escaping @MainActor () async throws -> Void = {},
        processingLogger: @escaping @MainActor (String) -> Void = { DebugLogger.shared.info($0, source: "MeetingSessionCoordinator") },
        calendarProvider: any MeetingCalendarProviding = EventKitMeetingCalendarProvider(),
        isCalendarEnabled: @escaping @MainActor () -> Bool = { SettingsStore.shared.meetingCalendarEnabled },
        readCallLink: @escaping @MainActor (MeetingApplicationIdentity) async -> MeetingCallLink? = { await MeetingCallLinkReader.read($0) },
        detectedCallApplication: @escaping @MainActor () -> MeetingApplicationIdentity? = { nil },
        calendarRetryDelays: [TimeInterval] = [20, 60, 180],
        titleGenerator: MeetingTitleGenerator? = nil,
        titleContextGenerator: @escaping MeetingTitleContextGenerator = AppleIntelligenceMeetingTitler.generateWithContext,
        titleTimeout: Duration = MeetingTitleGeneration.timeout
    ) {
        self.store = store
        self.persistence = MeetingSessionPersistenceQueue(store: store)
        self.capture = capture
        self.processing = processing
        self.audioArbiter = audioArbiter
        self.preferredMicrophoneUID = preferredMicrophoneUID
        self.validateRecordingModels = validateRecordingModels
        self.processingLogger = processingLogger
        self.calendarProvider = calendarProvider
        self.isCalendarEnabled = isCalendarEnabled
        self.readCallLink = readCallLink
        self.detectedCallApplication = detectedCallApplication
        self.calendarRetryDelays = calendarRetryDelays
        self.titleGenerator = titleGenerator
        self.titleContextGenerator = titleContextGenerator
        self.titleTimeout = titleTimeout
    }

    var currentSession: MeetingSession? {
        self.activeSession ?? self.latestCompletedSession
    }

    var isRecording: Bool {
        switch self.state {
        case .recording, .recordingDegraded:
            return true
        default:
            return false
        }
    }

    var hasPendingStart: Bool {
        self.startReservation != nil
    }

    /// A recovery offer is not audio ownership. Only matching terminal states may
    /// be displaced; preparing/stopping and inconsistent states remain blocked.
    private var canBeginNewRecording: Bool {
        guard self.activityLease == nil else { return false }
        switch self.state {
        case .idle, .completed:
            return self.activeSession == nil
        case let .failed(id, _):
            return self.activeSession == nil ||
                (self.activeSession?.id == id && self.activeSession?.state == .failed)
        case let .interrupted(id):
            return self.activeSession == nil ||
                (self.activeSession?.id == id && self.activeSession?.state == .interrupted)
        case .preparing, .recording, .recordingDegraded, .stopping, .processing:
            return false
        }
    }

    var isProcessing: Bool {
        if case .processing = self.state { return true }
        return false
    }

    private var hasBlockingActivityTask: Bool {
        self.hasBlockingActivityTaskExceptStart || self.startReservation != nil
    }

    /// True when no capture/stop/interruption/termination/retry activity is in flight and the
    /// session isn't mid-transition — safe for the UI to offer delete/retry/record-again actions.
    var isQuiescent: Bool {
        guard !self.hasBlockingActivityTask,
              !self.isRecording,
              !self.isProcessing,
              !self.isDeleting,
              !self.isMutatingSession
        else { return false }
        switch self.state {
        case .preparing, .stopping:
            return false
        default:
            return true
        }
    }

    var elapsedTime: TimeInterval {
        guard let session = self.activeSession else { return 0 }
        return max(0, (session.endedAt ?? Date()).timeIntervalSince(session.startedAt))
    }

    var sourceDisplayName: String {
        self.currentSession?.captureSourceName ?? "Computer audio"
    }

    var microphoneDisplayName: String {
        self.currentSession?.selectedMicrophone.displayName ?? "Microphone"
    }

    func defaultConfiguration(
        mode: MeetingCaptureMode,
        title: String
    ) async throws -> MeetingCaptureConfiguration {
        try await self.defaultConfiguration(mode: mode, title: title, preferredBundleIdentifier: nil, preferredWindowID: nil)
    }

    /// Used by the auto-detection Start path: `preferredBundleIdentifier` is the detected app.
    /// When `requirePreferredApplication` is true, that app must be available — no Zoom/Chrome/Teams
    /// fallback. `preferredWindowID` is threaded onto the resulting identity when it still matches.
    /// SCK content and microphone identities are refreshed here rather than reused.
    func defaultConfiguration(
        mode: MeetingCaptureMode,
        title: String,
        preferredBundleIdentifier: String?,
        preferredWindowID: UInt32?,
        preferredProcessID: Int32? = nil,
        requirePreferredApplication: Bool = false
    ) async throws -> MeetingCaptureConfiguration {
        let microphone = try await MeetingCaptureSourceCatalog.defaultMicrophone(
            preferredCoreAudioUID: self.preferredMicrophoneUID()
        )
        var application: MeetingApplicationIdentity?
        if mode == .onlineCall {
            let applications = try await MeetingCaptureSourceCatalog.availableApplications()
            var resolved = try MeetingCaptureSourceCatalog.resolveApplication(
                from: applications,
                preferredBundleIdentifier: preferredBundleIdentifier,
                preferredProcessID: preferredProcessID,
                requirePreferredApplication: requirePreferredApplication
            )
            if let preferredWindowID, resolved.bundleIdentifier == preferredBundleIdentifier {
                resolved.windowID = preferredWindowID
            }
            application = resolved
        } else {
            application = nil
        }
        return MeetingCaptureConfiguration(
            mode: mode,
            title: title,
            languageCode: SettingsStore.shared.meetingRecordingDefaults.languageCode ?? "en",
            application: application,
            microphone: microphone,
            timestampDefaultTitle: true
        )
    }

    @discardableResult
    func startRecording(configuration: MeetingCaptureConfiguration) async throws -> MeetingSession {
        return try await self.startRecording(configuration: configuration, passiveOffer: nil, resolvingSourceID: nil)
    }

    private func startRecording(
        configuration: MeetingCaptureConfiguration,
        passiveOffer: MeetingSession?,
        resolvingSourceID: MeetingSessionID?
    ) async throws -> MeetingSession {
        guard SettingsStore.shared.fluidMeetEnabled else { throw MeetingCoordinatorError.featureDisabled }
        guard self.startReservation == nil else { throw MeetingCoordinatorError.recordingAlreadyActive }
        guard !self.hasBlockingActivityTask,
              self.canBeginNewRecording, !self.isDeleting
        else { throw MeetingCoordinatorError.recordingAlreadyActive }
        let reservation = UUID()
        self.startReservation = reservation
        defer { if self.startReservation == reservation { self.startReservation = nil } }
        await self.ensureRestored()
        let passiveOffer = passiveOffer ?? self.activeSession.flatMap { offer in
            (offer.state == .interrupted || offer.state == .failed) ? offer : nil
        }
        return try await self.performStartRecording(
            configuration: configuration,
            passiveOffer: passiveOffer,
            resolvingSourceID: resolvingSourceID,
            reservation: reservation
        )
    }

    private func performStartRecording(
        configuration: MeetingCaptureConfiguration,
        passiveOffer: MeetingSession?,
        resolvingSourceID: MeetingSessionID?,
        reservation: UUID
    ) async throws -> MeetingSession {
        try Task.checkCancellation()
        try configuration.validate()
        guard self.startReservation == reservation,
              self.activeSession?.id == passiveOffer?.id,
              !self.hasBlockingActivityTaskExceptStart,
              self.canBeginNewRecording, !self.isDeleting
        else {
            throw MeetingCoordinatorError.recordingAlreadyActive
        }
        guard !self.isMutatingSession else {
            throw MeetingCoordinatorError.maintenanceInProgress
        }

        // Permission prompts are outside the exclusive audio lease. A prompt can remain
        // open indefinitely; reserving meeting audio first would unnecessarily block dictation.
        try await self.validateRecordingModels()
        try Task.checkCancellation()
        guard SettingsStore.shared.fluidMeetEnabled else { throw MeetingCoordinatorError.featureDisabled }
        try await self.capture.preflightPermissions()
        try Task.checkCancellation()
        guard SettingsStore.shared.fluidMeetEnabled else { throw MeetingCoordinatorError.featureDisabled }
        guard self.startReservation == reservation,
              self.activeSession?.id == passiveOffer?.id,
              !self.hasBlockingActivityTaskExceptStart,
              self.canBeginNewRecording, !self.isDeleting
        else {
            throw MeetingCoordinatorError.recordingAlreadyActive
        }
        guard !self.isMutatingSession else {
            throw MeetingCoordinatorError.maintenanceInProgress
        }

        let lease = try await self.audioArbiter.acquireMeetingCapture()
        do {
            try Task.checkCancellation()
            guard SettingsStore.shared.fluidMeetEnabled else { throw MeetingCoordinatorError.featureDisabled }
            guard self.startReservation == reservation,
                  self.activeSession?.id == passiveOffer?.id,
                  !self.hasBlockingActivityTaskExceptStart,
                  self.canBeginNewRecording, !self.isDeleting, !self.isMutatingSession
            else {
                throw CancellationError()
            }
        } catch {
            await self.audioArbiter.release(lease)
            throw error
        }
        self.activityLease = lease
        let generation = UUID()
        self.captureGeneration = generation
        self.degradeReason = nil
        self.silenceWatchdogActive = false
        self.operationGeneration = generation
        if passiveOffer != nil {
            self.activeSession = nil
            self.trackHealth = [:]
            self.state = .idle
        }
        let timebase = Self.makeTimebase()
        var session = MeetingSession(configuration: configuration, timebase: timebase)
        session.retention.retainAudioUntil = SettingsStore.shared.meetingAudioRetentionPolicy
            .retainUntil(startedAt: session.startedAt)
        self.activeSession = session
        self.state = .preparing(session.id)
        self.startupTrackHealth.removeAll()
        self.startupWriterFailures.removeAll()
        defer { self.startupTrackHealth.removeAll() }
        var captureStarted = false
        var captureStartAttempted = false

        let liveTranscriptionCoordinator = MeetingLiveTranscriptionCoordinator { [weak self] snapshot in
            // Common-modes trampoline, not the main dispatch queue: the queue is starved while the
            // user drags a window (event-tracking mode), which froze live captions mid-drag.
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated {
                    guard let self,
                          self.liveTranscriptionCoordinator != nil,
                          self.liveTranscript.accepts(snapshot, generation: generation, activeGeneration: self.captureGeneration)
                    else { return }
                    if snapshot.hasNewWords(since: self.liveTranscript) { self.lastLiveSpeechAt = Date() }
                    self.liveTranscript = snapshot
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        self.liveTranscriptionCoordinator = liveTranscriptionCoordinator
        self.liveTranscript = .empty
        self.lastLiveSpeechAt = nil
        liveTranscriptionCoordinator.start(mode: configuration.mode, languageCode: configuration.languageCode)

        do {
            try await self.store.create(session)
            let sessionDirectory = try await self.store.sessionDirectory(for: session.id)
            guard self.startReservation == reservation,
                  self.operationGeneration == generation,
                  self.terminationTask == nil,
                  !Task.isCancelled
            else { throw CancellationError() }
            captureStartAttempted = true
            let startResult = try await self.capture.start(
                session: session,
                configuration: configuration,
                sessionDirectory: sessionDirectory,
                eventHandler: { [weak self] event in
                    // Preserve failure/recovery emission order across the capture-to-main hop.
                    DispatchQueue.main.async { [weak self] in
                        self?.routeCaptureEvent(event, generation: generation)
                    }
                },
                liveAudioHandler: { [weak liveTranscriptionCoordinator] kind, sampleBuffer in
                    liveTranscriptionCoordinator?.offer(kind: kind, sampleBuffer: sampleBuffer)
                }
            )
            captureStarted = true
            guard self.operationGeneration == generation, !Task.isCancelled else {
                throw CancellationError()
            }
            if let microphoneTrack = startResult.tracks.first(where: { $0.kind == .microphone }) {
                liveTranscriptionCoordinator.setMicrophoneCaptureMethod(microphoneTrack.captureMethod)
            }
            session.audioTracks = startResult.tracks
            for index in session.audioTracks.indices {
                if let health = self.startupTrackHealth[session.audioTracks[index].id] {
                    session.audioTracks[index].health = health
                }
            }
            self.startupTrackHealth.removeAll()
            // Capture can report its first writer failure before start() returns. Preserve that
            // one-shot event and the settled writer health instead of replacing them with the
            // original preparing snapshot.
            session.events = self.activeSession?.events ?? session.events
            if let firstPresentationTime = startResult.firstPresentationTime {
                session.timebase.firstPresentationTime = firstPresentationTime
            }
            let hasOtherDegradedTrack = session.audioTracks.contains {
                $0.health.status == .degraded && !self.startupWriterFailures.contains($0.id)
            }
            let startedDegraded = self.degradeReason != nil || hasOtherDegradedTrack || !self.startupWriterFailures.isEmpty
            session.state = startedDegraded ? .recordingDegraded : .recording
            if startedDegraded {
                self.degradeReason = hasOtherDegradedTrack ? .sticky : (self.degradeReason ?? .startupWriterFailure)
            }
            session.updatedAt = Date()
            self.carryLiveNotes(into: &session)
            self.activeSession = session
            self.trackHealth = Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
            self.state = startedDegraded ? .recordingDegraded(session.id) : .recording(session.id)
            try await self.store.save(session)
            guard self.startReservation == reservation,
                  self.operationGeneration == generation, !Task.isCancelled
            else {
                throw CancellationError()
            }
            if let resolvingSourceID {
                // Keep the start reservation held while serializing the explicit
                // Record Again resolution against queued corrections/deletes.
                await self.flushQueuedPersistence()
                guard self.startReservation == reservation,
                      self.operationGeneration == generation, !Task.isCancelled
                else {
                    throw CancellationError()
                }
                if var source = try? await self.store.load(id: resolvingSourceID) {
                    guard self.startReservation == reservation,
                          self.operationGeneration == generation, !Task.isCancelled
                    else {
                        throw CancellationError()
                    }
                    source.recoveryResolvedAt = Date()
                    source.updatedAt = Date()
                    do {
                        try await self.store.save(source)
                    } catch {
                        DebugLogger.shared.log("Record Again source resolution failed; previous audio remains recoverable: \(error)")
                    }
                }
            }
            guard self.startReservation == reservation,
                  self.operationGeneration == generation, !Task.isCancelled
            else {
                throw CancellationError()
            }
            Task { @MainActor [weak self] in await self?.sweepExpiredAudio() }
            self.scheduleCalendarMatch(for: session)
            return session
        } catch {
            await self.tearDownLiveTranscription()
            if self.operationGeneration != generation {
                if captureStarted {
                    _ = try? await self.capture.stop(sessionID: session.id)
                }
                throw error
            }
            if captureStarted {
                do {
                    let stopResult = try await self.capture.stop(sessionID: session.id)
                    Self.apply(stopResult, to: &session)
                } catch let stopError {
                    if let partialResult = Self.partialStopResult(from: stopError) {
                        Self.apply(partialResult, to: &session)
                    } else {
                        await self.capture.shutdownForTermination()
                        session.endedAt = session.endedAt ?? Date()
                    }
                }
            }
            if let latestSession = self.activeSession, latestSession.id == session.id {
                session.events = latestSession.events
                session.notes = latestSession.notes
            }
            let hasRecoverableAudio = Self.hasRecoverableAudio(session)
            let failureDomain: MeetingFailureDomain = captureStarted
                ? .persistence
                : (captureStartAttempted ? .capture : .persistence)
            let failure = Self.failure(
                from: error,
                domain: failureDomain,
                recoverable: hasRecoverableAudio
            )
            session.state = .failed
            session.failures.append(failure)
            session.updatedAt = Date()
            await self.flushQueuedPersistence()
            try? await self.saveCarryingLiveNotes(&session)
            self.activeSession = hasRecoverableAudio ? session : nil
            self.trackHealth = hasRecoverableAudio
                ? Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
                : [:]
            self.captureGeneration = nil
            self.degradeReason = nil
            self.operationGeneration = nil
            self.state = .failed(session.id, failure)
            await self.releaseActivityLease()
            if let passiveOffer,
               self.startReservation == reservation,
               self.terminationTask == nil,
               !hasRecoverableAudio,
               self.activeSession == nil
            {
                self.activeSession = passiveOffer
                self.trackHealth = Dictionary(uniqueKeysWithValues: passiveOffer.audioTracks.map { ($0.kind, $0.health) })
                self.state = passiveOffer.state == .interrupted
                    ? .interrupted(passiveOffer.id)
                    : .failed(passiveOffer.id, passiveOffer.failures.last ?? failure)
            }
            throw error
        }
    }

    private var hasBlockingActivityTaskExceptStart: Bool {
        self.stopTask != nil || self.interruptionTask != nil || self.terminationTask != nil || self.retryTask != nil
    }

    @discardableResult
    func stopAndTranscribe() async throws -> MeetingSession {
        if let stopTask = self.stopTask { return try await stopTask.value }
        guard let session = self.activeSession else { throw MeetingCoordinatorError.noActiveMeeting }
        guard self.interruptionTask == nil, self.terminationTask == nil else {
            throw MeetingCoordinatorError.activityInProgress
        }
        guard [.preparing, .recording, .recordingDegraded, .stopping].contains(session.state),
              let generation = self.operationGeneration
        else { throw MeetingCoordinatorError.activityInProgress }

        let task = Task { @MainActor [weak self] () throws -> MeetingSession in
            guard let self else { throw MeetingCoordinatorError.noActiveMeeting }
            return try await self.performStopAndTranscribe(generation: generation)
        }
        self.stopTask = task
        do {
            let session = try await task.value
            self.stopTask = nil
            return session
        } catch {
            self.stopTask = nil
            throw error
        }
    }

    @discardableResult
    func retryProcessing() async throws -> MeetingSession {
        guard let activeSession else { throw MeetingCoordinatorError.noRecoverableAudio }
        return try await self.retryProcessing(sessionID: activeSession.id)
    }

    @discardableResult
    func retryProcessing(sessionID: MeetingSessionID, languageCode: String? = nil) async throws -> MeetingSession {
        guard self.retryTask == nil else { throw MeetingCoordinatorError.activityInProgress }
        let task = Task { @MainActor [weak self] () throws -> MeetingSession in
            guard let self else { throw MeetingCoordinatorError.noActiveMeeting }
            return try await self.performRetryProcessing(sessionID: sessionID, languageCode: languageCode)
        }
        self.retryTask = task
        do {
            let session = try await task.value
            self.retryTask = nil
            return session
        } catch {
            self.retryTask = nil
            throw error
        }
    }

    private func performRetryProcessing(sessionID: MeetingSessionID, languageCode: String?) async throws -> MeetingSession {
        let requestedLanguage: String?
        if let languageCode {
            guard let code = MeetingRetranscriptionLanguage.canonicalCode(languageCode) else {
                throw MeetingCoordinatorError.unsupportedRetranscriptionLanguage
            }
            requestedLanguage = code
        } else {
            requestedLanguage = nil
        }
        await self.ensureRestored()
        guard self.stopTask == nil,
              self.interruptionTask == nil,
              self.terminationTask == nil,
              !self.isProcessing,
              !self.isRecording,
              !self.isDeleting,
              self.startReservation == nil
        else { throw MeetingCoordinatorError.activityInProgress }
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.maintenanceInProgress }

        if self.activeSession?.id == sessionID {
            guard let session = self.activeSession, session.hasRetryableAudio else {
                throw MeetingCoordinatorError.noRecoverableAudio
            }
            let retainedLanguage = Self.retainedCompletedLanguage(for: session) ?? session.languageCode
            let hadVisibleTranscript = Self.retainedCompletedLanguage(for: session) != nil
            var prepared = session
            prepared.languageCode = retainedLanguage
            self.activeSession = prepared
            return try await self.beginProcessingRetry(
                prepared,
                retainedLanguage: retainedLanguage,
                hadVisibleTranscript: hadVisibleTranscript,
                requestedLanguageCode: requestedLanguage ?? session.languageCode
            )
        }

        if let offer = self.activeSession {
            guard offer.state == .interrupted || offer.state == .failed else {
                throw MeetingCoordinatorError.activityInProgress
            }
        }

        guard let session = try await self.store.load(id: sessionID) else {
            throw MeetingCoordinatorError.noActiveMeeting
        }
        // Re-validate: another operation may have started while we awaited the load above.
        guard self.stopTask == nil,
              self.interruptionTask == nil,
              self.terminationTask == nil,
              !self.isProcessing,
              !self.isRecording,
              !self.isDeleting,
              self.startReservation == nil
        else { throw MeetingCoordinatorError.activityInProgress }
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.maintenanceInProgress }
        guard session.hasRetryableAudio else { throw MeetingCoordinatorError.noRecoverableAudio }

        // Acquire before displacing/adopting so a throw here never strands activeSession mid-transition.
        if self.activityLease == nil {
            self.activityLease = try await self.audioArbiter.acquireMeetingCapture()
        }

        // Target is valid — only now displace the passive recovery offer it replaces.
        if var offer = self.activeSession {
            guard offer.state == .interrupted || offer.state == .failed else {
                throw MeetingCoordinatorError.activityInProgress
            }
            offer.recoveryResolvedAt = Date()
            offer.updatedAt = Date()
            try? await self.store.save(offer)
            Task { @MainActor [weak self] in await self?.sweepExpiredAudio() }
            guard self.terminationTask == nil else { throw MeetingCoordinatorError.activityInProgress }
            self.activeSession = nil
            self.trackHealth = [:]
            self.state = .idle
        }

        let retainedLanguage = Self.retainedCompletedLanguage(for: session) ?? session.languageCode
        let hadVisibleTranscript = Self.retainedCompletedLanguage(for: session) != nil
        var prepared = session
        prepared.languageCode = retainedLanguage
        self.activeSession = prepared
        self.trackHealth = Dictionary(uniqueKeysWithValues: prepared.audioTracks.map { ($0.kind, $0.health) })
        return try await self.beginProcessingRetry(
            prepared,
            retainedLanguage: retainedLanguage,
            hadVisibleTranscript: hadVisibleTranscript,
            requestedLanguageCode: requestedLanguage ?? session.languageCode
        )
    }

    /// Puts back the transcript that was already stored. A failed language change must not leave
    /// that transcript labeled with the language that did not finish, or hide it behind the failure screen.
    private func restoreStoredTranscript(_ session: inout MeetingSession, from inputSession: MeetingSession) {
        session.speakers = inputSession.speakers
        session.transcriptSegments = inputSession.transcriptSegments
        session.postProcessing = inputSession.postProcessing
        session.transcriptCoverageGaps = inputSession.transcriptCoverageGaps
        session.events.removeAll { $0.kind == .transcriptCoverageIncomplete }
        session.events.append(contentsOf: inputSession.events.filter { $0.kind == .transcriptCoverageIncomplete })
        session.resultSidecarReference = inputSession.resultSidecarReference
        session.transcriptIsComplete = inputSession.transcriptIsComplete
        session.transcriptTimeDomain = inputSession.transcriptTimeDomain
    }

    /// Puts the pre-retry language back. Legacy meetings may have no attempt language at all, so the
    /// session language from before this run is the one that still labels the stored transcript.
    private func restoreRetainedLanguage(_ session: inout MeetingSession, retainedLanguage: String) {
        guard retainedLanguage != session.languageCode else { return }
        session.languageCode = retainedLanguage
    }

    private func publishRetryOutcome(_ session: MeetingSession, failure: MeetingSessionFailure?) {
        self.operationGeneration = nil
        if session.state == .completed {
            self.activeSession = nil
            self.latestCompletedSession = session
            self.state = .completed(session.id)
        } else if session.state == .interrupted {
            self.activeSession = session
            self.state = .interrupted(session.id)
        } else if let failure {
            self.activeSession = session
            self.state = .failed(session.id, failure)
        }
    }

    private func beginProcessingRetry(
        _ inputSession: MeetingSession,
        retainedLanguage: String,
        hadVisibleTranscript: Bool,
        requestedLanguageCode: String
    ) async throws -> MeetingSession {
        var session = inputSession
        if self.activityLease == nil {
            self.activityLease = try await self.audioArbiter.acquireMeetingCapture()
        }
        let generation = UUID()
        self.operationGeneration = generation
        session.state = .processing
        self.state = .processing(session.id, .pending)
        // Close out zombie attempts left behind by a previous crash before starting a fresh one.
        let closedAt = Date()
        for index in session.processingAttempts.indices where session.processingAttempts[index].completedAt == nil {
            session.processingAttempts[index].completedAt = closedAt
            session.processingAttempts[index].errorCode = session.processingAttempts[index].errorCode ?? "interrupted"
        }
        // Record the language on the new attempt before the first save. A language change
        // otherwise leaves only the previous attempt's language, and persistence rejects the session.
        var attempt = Self.pendingProcessingAttempt()
        attempt.languageCode = requestedLanguageCode
        attempt.retainedTranscriptLanguageCode = hadVisibleTranscript ? retainedLanguage : nil
        session.processingAttempts.append(attempt)
        session.updatedAt = Date()
        self.activeSession = session
        try? await self.store.save(session)
        // Processing regenerates the transcript; only clear the undo stack once retry actually
        // proceeds so a lease/save failure above leaves the prior correction undoable.
        self.correctionUndoStacks[session.id] = nil
        return try await self.process(
            session,
            generation: generation,
            retainedLanguage: retainedLanguage,
            hadVisibleTranscript: hadVisibleTranscript,
            requestedLanguageCode: requestedLanguageCode
        )
    }

    func deleteSession(id: MeetingSessionID) async throws {
        await self.ensureRestored()
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.maintenanceInProgress }
        guard self.isQuiescent else { throw MeetingCoordinatorError.activityInProgress }
        self.isDeleting = true
        defer { self.isDeleting = false }
        await self.flushQueuedPersistence()
        // Re-check: the flush await gives a racing operation a window to start.
        guard !self.hasBlockingActivityTask else { throw MeetingCoordinatorError.activityInProgress }
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.maintenanceInProgress }
        try await self.store.delete(id: id)
        self.correctionUndoStacks[id] = nil
        if self.activeSession?.id == id {
            self.activeSession = nil
            self.trackHealth = [:]
            self.state = .idle
        }
        if self.latestCompletedSession?.id == id {
            self.latestCompletedSession = nil
            if self.state == .completed(id) {
                self.state = .idle
            }
        }
    }

    @discardableResult
    func recordAgain(
        from sourceID: MeetingSessionID,
        configuration: MeetingCaptureConfiguration
    ) async throws -> MeetingSession {
        await self.ensureRestored()
        guard !self.hasBlockingActivityTask,
              !self.isProcessing,
              !self.isRecording,
              !self.isDeleting
        else { throw MeetingCoordinatorError.activityInProgress }
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.maintenanceInProgress }
        if let snapshot = self.activeSession, snapshot.id == sourceID {
            guard snapshot.state == .interrupted || snapshot.state == .failed else {
                throw MeetingCoordinatorError.activityInProgress
            }
            return try await self.recordAgainFromActiveOffer(snapshot, configuration: configuration)
        }
        return try await self.recordAgainFromHistory(sourceID: sourceID, configuration: configuration)
    }

    private func recordAgainFromActiveOffer(
        _ snapshot: MeetingSession,
        configuration: MeetingCaptureConfiguration
    ) async throws -> MeetingSession {
        return try await self.startRecording(
            configuration: configuration, passiveOffer: snapshot, resolvingSourceID: snapshot.id
        )
    }

    private func recordAgainFromHistory(
        sourceID: MeetingSessionID,
        configuration: MeetingCaptureConfiguration
    ) async throws -> MeetingSession {
        return try await self.startRecording(
            configuration: configuration, passiveOffer: nil, resolvingSourceID: sourceID
        )
    }

    // MARK: - Transcript corrections

    /// Gate → resolve → guard → mutate copy → save → commit (inverse pushed only after save).
    /// Active-slot targets also check the generations: closes the `.preparing` window that
    /// `!isProcessing && !isRecording` alone would miss.
    private func assertSafeToMutate(sessionID: MeetingSessionID) throws {
        guard !self.hasBlockingActivityTask, !self.isDeleting
        else { throw MeetingCoordinatorError.activityInProgress }
        if self.activeSession?.id == sessionID {
            guard self.captureGeneration == nil, self.operationGeneration == nil
            else { throw MeetingCoordinatorError.activityInProgress }
        } else if self.isProcessing, case let .processing(processingID, _) = self.state, processingID == sessionID {
            throw MeetingCoordinatorError.activityInProgress
        }
    }

    private func performCorrection(
        sessionID: MeetingSessionID,
        mutate: (inout MeetingSession) throws -> TranscriptCorrection
    ) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        var target = try await self.resolveSession(sessionID)

        // Re-check after the awaits above: another operation may have started while we waited.
        try self.assertSafeToMutate(sessionID: sessionID)

        let before = target
        let inverse = try mutate(&target)
        guard target != before else { return target }
        try await self.store.save(target)

        var stack = self.correctionUndoStacks[sessionID] ?? []
        stack.append(inverse)
        if stack.count > Self.correctionUndoStackCap {
            stack.removeFirst(stack.count - Self.correctionUndoStackCap)
        }
        self.correctionUndoStacks[sessionID] = stack

        self.refreshSlots(with: target)
        return target
    }

    private func resolveSession(_ id: MeetingSessionID) async throws -> MeetingSession {
        if let active = self.activeSession, active.id == id { return active }
        if let completed = self.latestCompletedSession, completed.id == id { return completed }
        if let loaded = try await self.store.loadTranscript(id: id) { return loaded }
        throw MeetingCoordinatorError.noActiveMeeting
    }

    private func refreshSlots(with session: MeetingSession) {
        if self.activeSession?.id == session.id { self.activeSession = session }
        if self.latestCompletedSession?.id == session.id { self.latestCompletedSession = session }
    }

    @discardableResult
    func editTranscriptText(sessionID: MeetingSessionID, segmentID: MeetingTranscriptSegmentID, text: String, expectedRevision: Int) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            guard let index = session.transcriptSegments.firstIndex(where: { $0.id == segmentID }) else {
                throw MeetingDomainError.segmentNotFound
            }
            let previous = session.transcriptSegments[index]
            guard previous.revision == expectedRevision else { throw MeetingDomainError.staleTranscriptEdit }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw MeetingDomainError.emptyTranscriptText }
            let inverse = TranscriptCorrection.editText(
                segmentID: segmentID,
                previousText: previous.text,
                previousOriginalText: previous.originalText,
                previousRevision: previous.revision
            )
            guard trimmed != previous.text else { return inverse }
            session.transcriptSegments[index].originalText = previous.originalText ?? previous.text
            session.transcriptSegments[index].text = trimmed
            session.transcriptSegments[index].revision += 1
            session.updatedAt = Date()
            return inverse
        }
    }

    @discardableResult
    func renameSpeaker(sessionID: MeetingSessionID, speakerID: SessionSpeakerID, to displayName: String) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            let previousName = session.speakers.first(where: { $0.id == speakerID })?.displayName ?? ""
            try session.renameSpeaker(id: speakerID, to: displayName)
            return .rename(speakerID: speakerID, previousName: previousName)
        }
    }

    @discardableResult
    func renameSpeakers(sessionID: MeetingSessionID, names: [SessionSpeakerID: String]) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            var applied: [(speakerID: SessionSpeakerID, previousName: String)] = []
            for (speakerID, name) in names {
                guard let existing = session.speakers.first(where: { $0.id == speakerID }),
                      existing.mergedIntoSpeakerID == nil else { continue }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != existing.displayName else { continue }
                try session.renameSpeaker(id: speakerID, to: trimmed)
                applied.append((speakerID, existing.displayName))
            }
            return .renameBatch(applied)
        }
    }

    @discardableResult
    func editSpeakers(sessionID: MeetingSessionID, edits: MeetingSpeakerEdits) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            let merges = try edits.resolvedMerges()
            let previousSpeakers = session.speakers
            let movedSegments: [(id: MeetingTranscriptSegmentID, speakerID: SessionSpeakerID?, revision: Int)] = session.transcriptSegments.compactMap { segment in
                guard let speakerID = segment.speakerID, merges[speakerID] != nil else { return nil }
                return (id: segment.id, speakerID: segment.speakerID, revision: segment.revision)
            }
            for source in merges.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                if let target = merges[source] { try session.mergeSpeakers(source, into: target) }
            }
            for (speakerID, name) in edits.names {
                guard session.speakers.contains(where: { $0.id == speakerID && $0.mergedIntoSpeakerID == nil }) else { continue }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                try session.renameSpeaker(id: speakerID, to: trimmed)
            }
            return .speakerEdits(previousSpeakers: previousSpeakers, movedSegments: movedSegments)
        }
    }

    @discardableResult
    func reassignSegment(
        sessionID: MeetingSessionID,
        segmentID: MeetingTranscriptSegmentID,
        to speakerID: SessionSpeakerID
    ) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            guard let segment = session.transcriptSegments.first(where: { $0.id == segmentID }) else {
                throw MeetingDomainError.segmentNotFound
            }
            let before = session.transcriptSegments
            try session.reassignSegment(id: segmentID, to: speakerID)
            let affectedIDs = segment.speakerID == nil
                ? session.mergeTaggedSegmentWithNeighbors(id: segmentID)
                : Set([segmentID])
            return .reassign(
                segmentID: segmentID,
                previousSegments: before.enumerated().compactMap {
                    affectedIDs.contains($0.element.id) ? (index: $0.offset, segment: $0.element) : nil
                }
            )
        }
    }

    @discardableResult
    func nameUnknownSegment(
        sessionID: MeetingSessionID,
        segmentID: MeetingTranscriptSegmentID,
        displayName: String
    ) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            guard let segment = session.transcriptSegments.first(where: { $0.id == segmentID }) else {
                throw MeetingDomainError.segmentNotFound
            }
            let speakerID = try session.nameUnknownSegment(id: segmentID, displayName: displayName)
            return .nameUnknown(
                segmentID: segmentID,
                createdSpeakerID: speakerID,
                previousOverlap: segment.overlap,
                previousAttributionState: segment.attributionState,
                previousRevision: segment.revision
            )
        }
    }

    @discardableResult
    func mergeSpeakers(sessionID: MeetingSessionID, source: SessionSpeakerID, into targetID: SessionSpeakerID) async throws -> MeetingSession {
        try await self.performCorrection(sessionID: sessionID) { session in
            let movedSegments = session.transcriptSegments
                .filter { $0.speakerID == source }
                .map { (id: $0.id, previousRevision: $0.revision) }
            try session.mergeSpeakers(source, into: targetID)
            return .merge(sourceID: source, targetID: targetID, movedSegments: movedSegments)
        }
    }

    @discardableResult
    func undoTranscriptCorrection(sessionID: MeetingSessionID) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        guard var stack = self.correctionUndoStacks[sessionID], let correction = stack.popLast() else {
            throw MeetingCoordinatorError.noCorrectionToUndo
        }

        var target = try await self.resolveSession(sessionID)

        try self.assertSafeToMutate(sessionID: sessionID)

        guard Self.applyInverse(correction, to: &target) else {
            // Inverse target no longer exists: drop the stale entry, never save a no-op.
            self.correctionUndoStacks[sessionID] = stack
            throw MeetingCoordinatorError.noCorrectionToUndo
        }
        // Deliberate: undo bumps updatedAt like any other mutation rather than restoring the prior value.
        target.updatedAt = Date()

        do {
            try await self.store.save(target)
        } catch {
            stack.append(correction)
            self.correctionUndoStacks[sessionID] = stack
            throw error
        }
        self.correctionUndoStacks[sessionID] = stack

        self.refreshSlots(with: target)
        return target
    }

    func canUndoCorrection(sessionID: MeetingSessionID) -> Bool {
        !(self.correctionUndoStacks[sessionID]?.isEmpty ?? true)
    }

    /// Not a transcript correction: does not push onto `correctionUndoStacks`.
    /// `replacing` names the title this change expects; a different title, renamed in the meantime, is kept.
    @discardableResult
    func renameSession(sessionID: MeetingSessionID, to title: String, replacing expected: String? = nil) async throws -> MeetingSession {
        if self.activeSession?.id == sessionID, self.isRecording {
            return try await self.renameRecordingSession(sessionID: sessionID, to: title)
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await self.changeSavedTitle(sessionID: sessionID) { session in
            if let expected, session.title != expected { return false }
            guard !trimmed.isEmpty else { throw MeetingDomainError.emptyMeetingTitle }
            // Submitting the name as shown keeps a default title default, so calendar naming still applies.
            guard session.title != trimmed, session.displayTitle != trimmed else { return false }
            session.title = trimmed
            session.defaultTitleBase = nil
            session.generatedTitle = nil
            return true
        }
    }

    /// The one path that retitles a saved meeting: a rename, or a title generated from the transcript.
    private func changeSavedTitle(
        sessionID: MeetingSessionID,
        _ change: (inout MeetingSession) throws -> Bool
    ) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        let current = try await self.resolveSession(sessionID)

        try self.assertSafeToMutate(sessionID: sessionID)

        var target = current
        guard try change(&target) else { return current }

        if let directory = try await self.store.existingSessionDirectory(for: sessionID) {
            try await Task.detached(priority: .utility) {
                try MeetingSummaryController.SavedSummary.migrateLegacySummaries(in: directory, for: current)
            }.value
        }

        target.updatedAt = Date()
        try await self.store.save(target)

        self.refreshSlots(with: target)
        return target
    }

    // MARK: - Generated titles

    /// Names finished meetings that still have their automatic name, newest first and one at a time,
    /// such as those recorded before titles came from the transcript. Waits out any recording,
    /// and stops for this launch when the model is unavailable.
    func nameSavedMeetings() {
        guard self.savedMeetingNaming == nil else { return }
        self.savedMeetingNaming = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            let sessionIDs: [MeetingSessionID]
            do {
                sessionIDs = try await self.store.loadHistory()
                    .filter { $0.state == .completed && $0.canTakeGeneratedTitle }
                    .map(\.id)
            } catch {
                DebugLogger.shared.log("Saved meetings were not named: history did not load", level: .warning, source: "MeetingTitle")
                return
            }
            for sessionID in sessionIDs {
                await self.waitForNoMeetingInProgress()
                guard !Task.isCancelled else { return }
                guard self.titleTasks[sessionID] == nil, !self.titlesBeingGenerated.contains(sessionID),
                      let session = try? await self.store.loadTranscript(id: sessionID),
                      let naming = self.generateTitleIfNeeded(for: session)
                else { continue }
                if await naming.value == .unavailable { return }
            }
        }
    }

    private func waitForNoMeetingInProgress() async {
        for await state in self.$state.values {
            switch state {
            case .preparing, .recording, .recordingDegraded, .stopping, .processing:
                continue
            case .idle, .completed, .interrupted, .failed:
                return
            }
        }
    }

    /// Names a finished meeting from its transcript because the user asked, whatever its name is now.
    /// Saved like a rename, so a calendar event found later does not replace it.
    func autoGenerateTitle(sessionID: MeetingSessionID) async throws -> MeetingSession {
        guard !self.titlesBeingGenerated.contains(sessionID) else { throw MeetingCoordinatorError.activityInProgress }
        self.titlesBeingGenerated.insert(sessionID)
        defer { self.titlesBeingGenerated.remove(sessionID) }
        await self.ensureRestored()
        let session = try await self.resolveSession(sessionID)
        guard session.state == .completed else { throw MeetingTitleRequestError.failed }
        // The user's request replaces an automatic run for the same meeting.
        self.titleTasks[sessionID]?.task.cancel()
        self.titleTasks[sessionID] = nil
        let folders = await self.availableFolders()
        let outcome: MeetingTitleGeneration.Outcome
        if let customGenerator = self.titleGenerator {
            outcome = await MeetingTitleGeneration.title(for: session, generate: customGenerator, timeout: self.titleTimeout)
        } else {
            outcome = await MeetingTitleGeneration.title(
                for: session,
                folders: folders,
                generateContext: self.titleContextGenerator,
                timeout: self.titleTimeout
            )
        }
        switch outcome {
        case let .titled(title):
            // A name typed while the model worked is newer than this one, so it stays.
            return try await self.renameSession(sessionID: sessionID, to: title, replacing: session.title)
        case .tooShort:
            throw MeetingTitleRequestError.tooShort
        case .unavailable:
            throw MeetingTitleRequestError.unavailable
        case let .failed(reason):
            DebugLogger.shared.log("Meeting \(sessionID): no title made on request (\(reason))", source: "MeetingTitle")
            throw MeetingTitleRequestError.failed
        }
    }

    /// Starts after the transcript is saved and never delays it. Any failure keeps the automatic name.
    @discardableResult
    private func generateTitleIfNeeded(for session: MeetingSession) -> Task<MeetingTitleGeneration.Outcome?, Never>? {
        guard session.state == .completed, session.canTakeGeneratedTitle else { return nil }
        let sessionID = session.id
        let runID = UUID()
        let customGenerator = self.titleGenerator
        let contextGenerator = self.titleContextGenerator
        let timeout = self.titleTimeout
        let store = self.store
        self.titleTasks[sessionID]?.task.cancel()
        let task = Task(priority: .utility) { @MainActor [weak self] () -> MeetingTitleGeneration.Outcome? in
            let folders: [MeetingFolder]
            if let root = await store.storageRootDirectory() {
                folders = MeetingFolderStore.load(from: root).folders
            } else {
                folders = MeetingFolderRegistry.defaultClientFolders
            }
            let outcome: MeetingTitleGeneration.Outcome
            if let customGenerator {
                outcome = await MeetingTitleGeneration.title(for: session, generate: customGenerator, timeout: timeout)
            } else {
                outcome = await MeetingTitleGeneration.title(
                    for: session,
                    folders: folders,
                    generateContext: contextGenerator,
                    timeout: timeout
                )
            }
            guard let self, !Task.isCancelled, self.titleTasks[sessionID]?.id == runID else { return nil }
            defer { if self.titleTasks[sessionID]?.id == runID { self.titleTasks[sessionID] = nil } }
            switch outcome {
            case .tooShort:
                DebugLogger.shared.log("Meeting \(sessionID): kept automatic title (transcript too short)", source: "MeetingTitle")
            case let .failed(reason):
                DebugLogger.shared.log("Meeting \(sessionID): kept automatic title (\(reason))", source: "MeetingTitle")
            case .unavailable:
                DebugLogger.shared.log("Meeting \(sessionID): kept automatic title (model unavailable)", source: "MeetingTitle")
            case let .titled(title):
                await self.saveGeneratedTitle(title, sessionID: sessionID, runID: runID)
            }
            return outcome
        }
        self.titleTasks[sessionID] = (runID, task)
        return task
    }

    private func saveGeneratedTitle(_ title: String, sessionID: MeetingSessionID, runID: UUID) async {
        // The transcript was saved moments ago, so the stop, an audio sweep or an edit may still hold the session.
        for _ in 0..<50 {
            guard self.titleTasks[sessionID]?.id == runID, !Task.isCancelled else { return }
            if !self.isMutatingSession, !self.hasBlockingActivityTask, !self.isDeleting { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard self.titleTasks[sessionID]?.id == runID, !Task.isCancelled else { return }
        do {
            let folders = await self.availableFolders()
            let saved = try await self.changeSavedTitle(sessionID: sessionID) { session in
                guard session.state == .completed else { return false }
                let applied = session.applyGeneratedTitle(title)
                if applied {
                    session.autoAssignFoldersIfEmpty(from: folders)
                }
                return applied
            }
            guard saved.generatedTitle?.title == title, saved.title == title else {
                DebugLogger.shared.log("Meeting \(sessionID): kept the title it was given while naming", source: "MeetingTitle")
                return
            }
            DebugLogger.shared.log("Meeting \(sessionID): named from its transcript", source: "MeetingTitle")
            self.generatedTitleSaved.send(saved)
        } catch {
            DebugLogger.shared.log(
                "Meeting \(sessionID): kept automatic title (\(String(describing: error).prefix { $0 != "(" }))",
                level: .warning,
                source: "MeetingTitle"
            )
        }
    }

    // MARK: - Audio retention

    /// Manifest-first: cleared manifest saved before file removal, so a crash between the two
    /// leaves a leftover `tracks/` that the sweep heals. Undo stack survives (audio-independent).
    @discardableResult
    func deleteAudio(sessionID: MeetingSessionID) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        var target = try await self.resolveSession(sessionID)

        try self.assertSafeToMutate(sessionID: sessionID)

        target = try await self.applyAudioDeletion(to: target)

        self.refreshSlots(with: target)
        return target
    }

    /// Shared by deleteAudio and the sweep — the sweep already holds the gate, so it must not
    /// call the public guard-throwing API.
    private func applyAudioDeletion(to inputTarget: MeetingSession) async throws -> MeetingSession {
        var target = inputTarget
        guard target.retention.audioDeletedAt == nil else { return target }
        for index in target.audioTracks.indices {
            target.audioTracks[index].chunks = []
        }
        target.retention.audioDeletedAt = Date()
        target.updatedAt = Date()
        try await self.store.save(target)
        do {
            try await self.store.deleteAudioFiles(for: target.id)
        } catch {
            DebugLogger.shared.warning(
                "Failed to remove audio files for \(target.id) after save; sweep will heal it later: \(error)",
                source: "MeetingSessionCoordinator"
            )
        }
        return target
    }

    private func releaseMutationGate() {
        self.isMutatingSession = false
        // A sweep re-armed during termination would race the app's exit.
        guard self.sweepPending else { return }
        self.sweepPending = false
        guard self.terminationTask == nil else { return }
        Task { @MainActor [weak self] in await self?.sweepExpiredAudio() }
    }

    /// Skips (pending) while another mutation holds the gate; the releasing op reschedules it.
    func sweepExpiredAudio() async {
        guard !self.isMutatingSession else {
            self.sweepPending = true
            return
        }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        // A queued tail save landing after our deletes would resurrect the audio manifest.
        await self.flushQueuedPersistence()

        let sessions: [MeetingSession]
        do {
            sessions = try await self.store.loadHistory()
        } catch {
            DebugLogger.shared.warning(
                "Retention sweep could not load sessions; leaving the current timer as-is: \(error)",
                source: "MeetingSessionCoordinator"
            )
            return
        }
        let policy = SettingsStore.shared.meetingAudioRetentionPolicy
        let now = Date()
        var nextDeadline: Date?

        for session in sessions {
            await self.healLeftoverAudio(for: session)

            guard session.retention.audioDeletedAt == nil else { continue }
            guard Self.isSweepEligible(session) else { continue }
            guard let deadline = policy.deadline(endedAt: session.endedAt, startedAt: session.startedAt) else { continue }

            guard deadline.timeIntervalSinceReferenceDate <= now.timeIntervalSinceReferenceDate else {
                if nextDeadline.map({ deadline < $0 }) ?? true { nextDeadline = deadline }
                continue
            }
            guard self.isSafeToSweep(sessionID: session.id) else {
                // Contended, not expired: retry soon.
                nextDeadline = min(nextDeadline ?? .distantFuture, Date().addingTimeInterval(60))
                continue
            }

            do {
                let target = try await self.applyAudioDeletion(to: session)
                self.refreshSlots(with: target)
            } catch {
                DebugLogger.shared.warning(
                    "Retention sweep failed for \(session.id): \(error)",
                    source: "MeetingSessionCoordinator"
                )
            }
        }

        self.scheduleRetentionTimer(nextDeadline: nextDeadline)
    }

    /// An empty recreated `tracks/` is not crash-window residue — heal only real content.
    private func healLeftoverAudio(for session: MeetingSession) async {
        guard session.retention.audioDeletedAt != nil,
              let directory = try? await self.store.existingSessionDirectory(for: session.id)
        else { return }
        let tracksPath = directory.appendingPathComponent("tracks", isDirectory: true).path
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: tracksPath), !contents.isEmpty
        else { return }
        try? await self.store.deleteAudioFiles(for: session.id)
    }

    /// A quiescent active slot (resolved offer, parked completed session) is safe to sweep.
    private func isSafeToSweep(sessionID: MeetingSessionID) -> Bool {
        guard self.activeSession?.id == sessionID else { return true }
        return !self.hasBlockingActivityTask && !self.isProcessing && !self.isRecording && !self.isDeleting
    }

    private static func isSweepEligible(_ session: MeetingSession) -> Bool {
        switch session.state {
        case .completed:
            return true
        case .failed, .interrupted:
            // Dismissed wrecks don't keep audio forever; unresolved ones are never swept.
            return session.recoveryResolvedAt != nil
        default:
            return false
        }
    }

    /// Exposed for tests only: whether a future-deadline sweep is currently scheduled.
    var hasScheduledRetentionSweep: Bool {
        self.retentionTimerTask != nil
    }

    private func scheduleRetentionTimer(nextDeadline: Date?) {
        self.retentionTimerTask?.cancel()
        guard let nextDeadline else {
            self.retentionTimerTask = nil
            return
        }
        // Daily bound: protects the UInt64 conversion and self-heals miscomputed deadlines.
        let delaySeconds = min(max(0, nextDeadline.timeIntervalSinceNow), 86_400)
        self.retentionTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.sweepExpiredAudio()
        }
    }

    /// False when the inverse's target no longer exists; caller must not save or re-push.
    private static func applyInverse(_ correction: TranscriptCorrection, to session: inout MeetingSession) -> Bool {
        switch correction {
        case let .editText(segmentID, previousText, previousOriginalText, previousRevision):
            guard let index = session.transcriptSegments.firstIndex(where: { $0.id == segmentID }) else { return false }
            session.transcriptSegments[index].text = previousText
            session.transcriptSegments[index].originalText = previousOriginalText
            session.transcriptSegments[index].revision = previousRevision
            return true
        case let .rename(speakerID, previousName):
            guard let index = session.speakers.firstIndex(where: { $0.id == speakerID }) else { return false }
            session.speakers[index].displayName = previousName
            return true
        case let .reassign(segmentID, previousSegments):
            guard session.transcriptSegments.contains(where: { $0.id == segmentID }) else { return false }
            session.transcriptSegments.removeAll { $0.id == segmentID }
            for original in previousSegments.sorted(by: { $0.index < $1.index }) {
                session.transcriptSegments.insert(original.segment, at: min(original.index, session.transcriptSegments.count))
            }
            return true
        case let .nameUnknown(
            segmentID,
            createdSpeakerID,
            previousOverlap,
            previousAttributionState,
            previousRevision
        ):
            guard let segmentIndex = session.transcriptSegments.firstIndex(where: { $0.id == segmentID }),
                  session.transcriptSegments[segmentIndex].speakerID == createdSpeakerID,
                  let speakerIndex = session.speakers.firstIndex(where: { $0.id == createdSpeakerID })
            else { return false }
            session.speakers.remove(at: speakerIndex)
            session.transcriptSegments[segmentIndex].speakerID = nil
            session.transcriptSegments[segmentIndex].overlap = previousOverlap
            session.transcriptSegments[segmentIndex].attributionState = previousAttributionState
            session.transcriptSegments[segmentIndex].revision = previousRevision
            return true
        case let .merge(sourceID, _, movedSegments):
            guard let index = session.speakers.firstIndex(where: { $0.id == sourceID }) else { return false }
            session.speakers[index].mergedIntoSpeakerID = nil
            let previousRevisionByID = Dictionary(uniqueKeysWithValues: movedSegments.map { ($0.id, $0.previousRevision) })
            for segmentIndex in session.transcriptSegments.indices {
                guard let previousRevision = previousRevisionByID[session.transcriptSegments[segmentIndex].id] else { continue }
                session.transcriptSegments[segmentIndex].speakerID = sourceID
                session.transcriptSegments[segmentIndex].revision = previousRevision
            }
            return true
        case let .renameBatch(entries):
            var restored = false
            for entry in entries {
                guard let index = session.speakers.firstIndex(where: { $0.id == entry.speakerID }) else { continue }
                session.speakers[index].displayName = entry.previousName
                restored = true
            }
            return restored
        case let .speakerEdits(previousSpeakers, movedSegments):
            guard Set(session.speakers.map(\.id)) == Set(previousSpeakers.map(\.id)) else { return false }
            let previous = Dictionary(uniqueKeysWithValues: movedSegments.map { ($0.id, $0) })
            session.speakers = previousSpeakers
            for index in session.transcriptSegments.indices {
                guard let original = previous[session.transcriptSegments[index].id] else { continue }
                session.transcriptSegments[index].speakerID = original.speakerID
                session.transcriptSegments[index].revision = original.revision
            }
            return true
        }
    }

    func resetForNewMeeting() throws {
        guard !self.isRecording,
              !self.isProcessing,
              !self.hasBlockingActivityTask,
              !self.isDeleting
        else {
            throw MeetingCoordinatorError.activityInProgress
        }
        guard !self.isMutatingSession else {
            throw MeetingCoordinatorError.maintenanceInProgress
        }
        if var session = self.activeSession,
           session.state == .interrupted || session.state == .failed
        {
            session.recoveryResolvedAt = Date()
            session.updatedAt = Date()
            self.enqueuePersistence(session)
            Task { @MainActor [weak self] in await self?.sweepExpiredAudio() }
        }
        self.activeSession = nil
        self.trackHealth = [:]
        self.state = .idle
    }

    func ensureRestored() async {
        if let restoreTask {
            await restoreTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.restoreRecoverableSessionIfNeeded()
        }
        self.restoreTask = task
        await task.value
    }

    private func restoreRecoverableSessionIfNeeded() async {
        guard self.activeSession == nil else { return }
        let recoverable: [MeetingSession]
        do {
            recoverable = try await self.store.loadRecoverable()
        } catch {
            DebugLogger.shared.log("Meeting recovery scan failed; will retry next ensureRestored: \(error)")
            self.restoreTask = nil
            return
        }
        guard !recoverable.isEmpty else { return }

        var viable: [MeetingSession] = []
        for session in recoverable {
            if let restored = Self.restoringCompletedResult(session) {
                do { try await self.store.save(restored) } catch {
                    self.restoreTask = nil
                    DebugLogger.shared.log("Failed to persist retained meeting result for \(session.id): \(error)")
                }
                if self.latestCompletedSession.map({ $0.startedAt < restored.startedAt }) ?? true {
                    self.latestCompletedSession = restored
                }
                continue
            }
            let expectedKinds: Set<MeetingAudioTrackKind> = session.mode.capturesComputerAudio
                ? [.applicationAudio, .microphone]
                : [.microphone]
            let hasExpectedTracks = Set(session.audioTracks.map(\.kind)) == expectedKinds
            if hasExpectedTracks, session.hasFinalizedAudio {
                viable.append(session)
                continue
            }
            // Non-viable sessions never occupy the active slot; a session already marked
            // .failed keeps its existing failure history instead of gaining a new one.
            if session.state == .failed {
                // Non-viable and already failed: nothing to offer now or later — resolve it
                // so it stops being rescanned. Audio stays on disk, reachable from history.
                if session.recoveryResolvedAt == nil {
                    var resolved = session
                    resolved.recoveryResolvedAt = Date()
                    resolved.updatedAt = Date()
                    try? await self.store.save(resolved)
                }
                continue
            }
            var failedSession = session
            failedSession.state = .failed
            if session.hasFinalizedAudio, failedSession.endedAt == nil {
                let backfilled = session.audioTracks
                    .compactMap(\.health.lastSampleAt)
                    .max() ?? session.updatedAt
                failedSession.endedAt = max(backfilled, session.startedAt)
            }
            let failure = Self.nonViableRecoveryFailure(for: session)
            if failedSession.failures.last?.code != failure.code {
                failedSession.failures.append(failure)
            }
            failedSession.updatedAt = Date()
            do { try await self.store.save(failedSession) } catch {
                DebugLogger.shared.log("Failed to persist non-viable recovery classification for \(session.id): \(error)")
            }
        }
        guard !viable.isEmpty else {
            if let completed = self.latestCompletedSession { self.state = .completed(completed.id) }
            return
        }

        guard let active = viable.sorted(by: { lhs, rhs in
            lhs.startedAt != rhs.startedAt
                ? lhs.startedAt < rhs.startedAt
                : lhs.id.uuidString < rhs.id.uuidString
        }).last else { return }

        for session in viable {
            guard session.id == active.id else {
                guard session.state != .interrupted, session.state != .failed else { continue }
                let updated = Self.markRecoverableInterrupted(session)
                do { try await self.store.save(updated) } catch {
                    DebugLogger.shared.log("Failed to persist deferred recovery for \(session.id): \(error)")
                }
                continue
            }
            if session.state == .failed,
               let failure = session.failures.last,
               failure.recoverable
            {
                // Preserve today's behavior: a failed-but-recoverable session is re-offered as-is.
                self.activeSession = session
                self.trackHealth = Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
                self.state = .failed(session.id, failure)
            } else {
                let updated = Self.markRecoverableInterrupted(session)
                try? await self.store.save(updated)
                self.activeSession = updated
                self.trackHealth = Dictionary(uniqueKeysWithValues: updated.audioTracks.map { ($0.kind, $0.health) })
                self.state = .interrupted(updated.id)
            }
        }
    }

    func shutdownForTermination() async {
        if let terminationTask = self.terminationTask {
            await terminationTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performShutdownForTermination()
        }
        self.terminationTask = task
        await task.value
    }

    private func performShutdownForTermination() async {
        // Invalidate a suspended permission/lease start before draining capture. Its
        // post-await ownership checks will then release any acquired lease and abort.
        self.startReservation = nil
        // Bounded: termination must never hang on a stuck mutation save.
        for _ in 0..<100 {
            guard self.isMutatingSession else { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await self.restoreTask?.value
        self.captureGeneration = nil
        self.degradeReason = nil
        self.operationGeneration = nil
        self.stopTask?.cancel()
        self.interruptionTask?.cancel()
        self.retryTask?.cancel()

        guard var session = self.activeSession else {
            await self.flushQueuedPersistence()
            await self.capture.shutdownForTermination()
            await self.tearDownLiveTranscription()
            await self.releaseActivityLease()
            return
        }

        let wasCapturing = [.preparing, .recording, .recordingDegraded, .stopping].contains(session.state)
        if wasCapturing {
            self.state = .stopping(session.id)
            do {
                let stopResult = try await self.capture.stop(sessionID: session.id)
                Self.apply(stopResult, to: &session)
            } catch {
                if let partialResult = Self.partialStopResult(from: error) {
                    Self.apply(partialResult, to: &session)
                } else {
                    await self.capture.shutdownForTermination()
                    session.endedAt = session.endedAt ?? Date()
                }
                session.failures.append(Self.failure(from: error, domain: .capture, recoverable: true))
            }
        } else {
            await self.capture.shutdownForTermination()
        }
        await self.tearDownLiveTranscription()

        let retainedResult = Self.restoringCompletedResult(session)
        session = retainedResult ?? session
        if retainedResult == nil { session.state = .interrupted }
        if !session.events.contains(where: { $0.kind == .appTermination }) {
            session.events.append(MeetingSessionEvent(
                id: UUID(),
                occurredAt: Date(),
                kind: .appTermination,
                trackID: nil,
                detail: wasCapturing
                    ? "Capture stopped at app termination; transcription is pending."
                    : retainedResult != nil
                    ? "Retranscription paused at app termination; the previous transcript was kept."
                    : "Transcription paused at app termination and will resume next launch."
            ))
        }
        if retainedResult == nil, Self.shouldQueuePendingAttempt(for: session) {
            session.processingAttempts.append(Self.pendingProcessingAttempt())
        }
        session.updatedAt = Date()
        await self.flushQueuedPersistence()
        do {
            try await self.store.save(session)
        } catch MeetingSessionStoreError.sessionDeleted {
            // Deleted mid-shutdown: don't resurrect it as an interrupted offer.
            self.activeSession = nil
            self.trackHealth = [:]
            self.state = .idle
            await self.releaseActivityLease()
            return
        } catch {
            // Preserve today's behavior: reinstall as interrupted despite the save failure.
        }
        if session.state == .completed {
            self.activeSession = nil
            self.latestCompletedSession = session
            self.state = .completed(session.id)
        } else {
            self.activeSession = session
            self.state = .interrupted(session.id)
        }
        await self.releaseActivityLease()
    }

    private func performStopAndTranscribe(generation: UUID) async throws -> MeetingSession {
        #if DEBUG
        AudioTopologyDiagnostics.record(.phaseBegin, owner: .meetingCoordinator, queueRole: .mainControl, phase: .coordinatorStop)
        var diagnosticsStopSucceeded = false
        defer {
            AudioTopologyDiagnostics.record(
                .phaseEnd,
                owner: .meetingCoordinator,
                queueRole: .mainControl,
                phase: .coordinatorStop,
                status: diagnosticsStopSucceeded ? 0 : -1
            )
        }
        #endif
        guard var session = self.activeSession else { throw MeetingCoordinatorError.noActiveMeeting }
        self.state = .stopping(session.id)
        session.state = .stopping
        session.updatedAt = Date()
        self.activeSession = session
        await self.flushQueuedPersistence()
        // Capture finalization takes priority over persistence availability.
        try? await self.store.save(session)

        let stopResult: MeetingCaptureStopResult
        do {
            #if DEBUG
            AudioTopologyDiagnostics.record(.phaseBegin, owner: .meetingCoordinator, queueRole: .mainControl, phase: .captureStop)
            #endif
            stopResult = try await self.capture.stop(sessionID: session.id)
            #if DEBUG
            AudioTopologyDiagnostics.record(.phaseEnd, owner: .meetingCoordinator, queueRole: .mainControl, phase: .captureStop)
            #endif
        } catch {
            #if DEBUG
            AudioTopologyDiagnostics.record(.phaseEnd, owner: .meetingCoordinator, queueRole: .mainControl, phase: .captureStop, status: -1)
            #endif
            await self.handleStopFailure(error, session: session, generation: generation)
            throw error
        }
        await self.tearDownLiveTranscription()
        guard self.operationGeneration == generation, !Task.isCancelled else {
            throw CancellationError()
        }
        self.captureGeneration = nil
        self.degradeReason = nil
        Self.apply(stopResult, to: &session)
        session.state = .processing
        session.processingAttempts.append(Self.pendingProcessingAttempt())
        session.updatedAt = Date()
        self.carryLiveNotes(into: &session)
        self.activeSession = session
        self.trackHealth = Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
        try? await self.store.save(session)
        let processed = try await self.process(
            session,
            generation: generation,
            retainedLanguage: session.languageCode,
            hadVisibleTranscript: false
        )
        #if DEBUG
        diagnosticsStopSucceeded = true
        #endif
        return processed
    }

    private func process(
        _ inputSession: MeetingSession,
        generation: UUID,
        retainedLanguage: String,
        hadVisibleTranscript: Bool,
        requestedLanguageCode: String? = nil
    ) async throws -> MeetingSession {
        let diagnosticStarted = ContinuousClock.now
        var diagnosticStage = MeetingProcessingStage.pending
        var diagnosticOutcome = "failed"
        var diagnosticFailure: MeetingSessionFailure?
        defer {
            let elapsed = diagnosticStarted.duration(to: .now).components
            let elapsedMs = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
            var line = "Meeting processing outcome=\(diagnosticOutcome) session=\(inputSession.id) stage=\(diagnosticStage.rawValue) elapsedMs=\(elapsedMs)"
            if let failure = diagnosticFailure {
                // One bounded line; never add meeting titles, transcripts or audio contents.
                let detail = String(failure.message.prefix(512)).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                let code = String(failure.code.prefix(128)).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
                line += " errorCode=\(code) detail=\(detail)"
            }
            self.processingLogger(line)
        }
        #if DEBUG
        AudioTopologyDiagnostics.record(.phaseBegin, owner: .meetingCoordinator, queueRole: .mainControl, phase: .processing)
        var diagnosticsProcessingSucceeded = false
        defer {
            AudioTopologyDiagnostics.record(
                .phaseEnd,
                owner: .meetingCoordinator,
                queueRole: .mainControl,
                phase: .processing,
                status: diagnosticsProcessingSucceeded ? 0 : -1
            )
        }
        #endif
        var session = inputSession
        do {
            let sessionDirectory = try await self.store.sessionDirectory(for: session.id)
            var processingSession = session
            processingSession.languageCode = requestedLanguageCode ?? session.languageCode
            let result = try await self.processing.process(
                session: processingSession,
                sessionDirectory: sessionDirectory
            ) { [weak self] stage in
                guard self?.operationGeneration == generation else { return }
                diagnosticStage = stage
                self?.updateProcessingStage(stage, generation: generation)
            }
            guard self.operationGeneration == generation,
                  !Task.isCancelled || result.postProcessing != nil
            else {
                throw CancellationError()
            }
            session.languageCode = processingSession.languageCode
            var completedAttempt = result.attempt
            if requestedLanguageCode != nil { completedAttempt.languageCode = processingSession.languageCode }
            completedAttempt.retainedTranscriptLanguageCode = nil
            session.speakers = result.speakers
            session.transcriptSegments = result.segments
            session.postProcessing = result.postProcessing
            session.transcriptCoverageGaps = result.coverageGaps.isEmpty ? nil : result.coverageGaps
            // Canonical attempts carry a sidecar that was already written and read-back verified
            // by the pipeline; legacy attempts leave this nil. The reference only becomes durable
            // with the session save below, and the checkpoint survives until that save succeeds.
            session.resultSidecarReference = result.resultSidecarReference
            session.transcriptIsComplete = result.resultSidecarReference == nil
                ? nil
                : result.isComplete
            if result.resultSidecarReference != nil {
                session.transcriptTimeDomain = .meetingRelative
            }
            session.processingAttempts.removeAll {
                $0.completedAt == nil && $0.id != result.attempt.id
            }
            if let index = session.processingAttempts.lastIndex(where: { $0.id == result.attempt.id }) {
                session.processingAttempts[index] = completedAttempt
            } else {
                session.processingAttempts.append(completedAttempt)
            }
            if !result.skippedChunkIDs.isEmpty {
                session.events.append(MeetingSessionEvent(
                    id: UUID(),
                    occurredAt: Date(),
                    kind: .writerFailure,
                    trackID: nil,
                    detail: "\(result.skippedChunkIDs.count) audio chunk(s) could not be read and were skipped."
                ))
                let skipped = Set(result.skippedChunkIDs)
                for trackIndex in session.audioTracks.indices {
                    for chunkIndex in session.audioTracks[trackIndex].chunks.indices
                        where skipped.contains(session.audioTracks[trackIndex].chunks[chunkIndex].id)
                    {
                        session.audioTracks[trackIndex].chunks[chunkIndex].finalizationState = .failed
                    }
                }
            }
            // This is the current transcript's status, not a permanent capture interruption.
            session.events.removeAll { $0.kind == .transcriptCoverageIncomplete }
            if !result.coverageGaps.isEmpty {
                let excludedSeconds = result.coverageGaps.reduce(0.0) { total, gap in
                    total + max(0, gap.end - gap.start)
                }
                let allUnprotectedMicrophone = result.coverageGaps.allSatisfy {
                    $0.reason == .unprotectedMicrophone
                }
                let allMicrophoneAdmission = result.coverageGaps.allSatisfy {
                    $0.reason == .unprotectedMicrophone || $0.reason == .inadmissibleCaptureEra
                }
                session.events.append(MeetingSessionEvent(
                    id: UUID(),
                    occurredAt: Date(),
                    kind: .transcriptCoverageIncomplete,
                    trackID: result.coverageGaps.first?.trackID,
                    detail: allUnprotectedMicrophone
                        ? String(
                            format: "%.1f seconds of unprotected microphone audio were excluded from the transcript.",
                            excludedSeconds
                        )
                        : allMicrophoneAdmission
                        ? String(
                            format: "%.1f seconds of microphone audio were excluded because capture admission was not verified.",
                            excludedSeconds
                        )
                        : String(
                            format: "%.1f seconds of meeting audio have no transcript coverage.",
                            excludedSeconds
                        )
                ))
            }
            if !result.isComplete, result.coverageGaps.isEmpty {
                session.events.append(MeetingSessionEvent(
                    id: UUID(),
                    occurredAt: Date(),
                    kind: .transcriptCoverageIncomplete,
                    trackID: nil,
                    detail: "Some recognized text could not be safely placed on the meeting timeline."
                ))
            }
            await self.finalizeCalendarContext(&session)
            guard self.operationGeneration == generation else { throw CancellationError() }
            MeetingCalendarSpeakerNamer.applyNames(to: &session)
            session.state = .completed
            session.updatedAt = Date()
            await self.flushQueuedPersistence()
            try await self.saveCarryingLiveNotes(&session)
            self.removeCheckpoint(sessionDirectory: sessionDirectory)
            self.activeSession = nil
            self.latestCompletedSession = session
            self.state = .completed(session.id)
            self.operationGeneration = nil
            await self.releaseActivityLease()
            diagnosticOutcome = "completed"
            diagnosticStage = .completed
            // afterTranscription policy deletes here; sweep failures are logged, never affect this result.
            Task { @MainActor [weak self] in await self?.sweepExpiredAudio() }
            self.generateTitleIfNeeded(for: session)
            #if DEBUG
            diagnosticsProcessingSucceeded = true
            #endif
            return session
        } catch {
            if error is CancellationError { diagnosticOutcome = "cancelled" }
            guard self.operationGeneration == generation else {
                diagnosticOutcome = "superseded"
                throw error
            }
            if error is CancellationError {
                self.restoreStoredTranscript(&session, from: inputSession)
                if requestedLanguageCode != nil, let lastIndex = session.processingAttempts.indices.last {
                    session.processingAttempts[lastIndex].errorCode = "cancelled"
                    session.processingAttempts[lastIndex].completedAt = Date()
                }
                self.restoreRetainedLanguage(&session, retainedLanguage: retainedLanguage)
                session.state = hadVisibleTranscript ? .completed : .interrupted
                session.updatedAt = Date()
                await self.flushQueuedPersistence()
                try? await self.saveCarryingLiveNotes(&session)
                self.publishRetryOutcome(session, failure: nil)
                await self.releaseActivityLease()
                throw error
            }
            let failure = Self.failure(from: error, domain: .processing, recoverable: true)
            diagnosticFailure = failure
            // A failed completed-session save must not durably publish a sidecar or overwrite the
            // last saved transcript under `.failed`. The verified new sidecar remains unreferenced
            // for retry/journal reconciliation.
            self.restoreStoredTranscript(&session, from: inputSession)
            if let lastIndex = session.processingAttempts.indices.last {
                session.processingAttempts[lastIndex].errorCode = failure.code
                session.processingAttempts[lastIndex].completedAt = Date()
            }
            session.failures.append(failure)
            self.restoreRetainedLanguage(&session, retainedLanguage: retainedLanguage)
            session.state = hadVisibleTranscript ? .completed : .failed
            session.updatedAt = Date()
            await self.flushQueuedPersistence()
            try? await self.saveCarryingLiveNotes(&session)
            self.publishRetryOutcome(session, failure: hadVisibleTranscript ? nil : failure)
            await self.releaseActivityLease()
            throw error
        }
    }

    private func updateProcessingStage(_ stage: MeetingProcessingStage, generation: UUID) {
        guard self.operationGeneration == generation, var session = self.activeSession else { return }
        session.state = .processing
        if let lastIndex = session.processingAttempts.indices.last {
            session.processingAttempts[lastIndex].stage = stage
        }
        session.updatedAt = Date()
        self.activeSession = session
        self.state = .processing(session.id, stage)
        self.enqueuePersistence(session)
    }

    private func handleCaptureEvent(_ event: MeetingCaptureEvent, generation: UUID) {
        guard self.captureGeneration == generation, var session = self.activeSession else { return }
        self.liveTranscriptionCoordinator?.recordComparisonCaptureEvent(event)
        switch event {
        case .sourceApplicationEnded: return // routeCaptureEvent converts it before it gets here.
        case let .audioComparisonProbeStarted(probe):
            self.liveTranscriptionCoordinator?.attachComparisonProbe(probe)
            return // Diagnostic-only: no recording, persistence, navigation or transcript writes.
        case let .microphoneEchoProtectionChanged(protection):
            let kind: MeetingInterruptionKind = protection == .unfiltered ? .echoFilteringUnavailable : .echoFilteringRestored
            if session.events.last(where: { $0.kind == .echoFilteringUnavailable || $0.kind == .echoFilteringRestored })?.kind == kind {
                return
            }
            session.events.append(MeetingSessionEvent(
                id: UUID(),
                occurredAt: Date(),
                kind: kind,
                trackID: nil,
                detail: protection.transcriptWarning
            ))
        case let .trackHealth(trackID, health):
            if health.status == .healthy {
                self.startupWriterFailures.remove(trackID)
            }
            guard let index = session.audioTracks.firstIndex(where: { $0.id == trackID }) else {
                if session.state == .preparing {
                    self.startupTrackHealth[trackID] = health
                }
                return
            }
            var health = health
            let kind = session.audioTracks[index].kind
            let watchdogTripped = kind == .applicationAudio && health.status != .degraded
                && (health.silentForSeconds ?? 0) >= Self.silenceWatchdogThresholdSeconds
                && (self.trackHealth[.microphone]?.silentForSeconds).map {
                    $0 < Self.microphoneRecentActivityThresholdSeconds
                } == true
            if kind == .applicationAudio {
                self.silenceWatchdogActive = watchdogTripped
            }
            if watchdogTripped {
                health.status = .degraded
                health.detail = "No meeting audio is being captured while your microphone is active."
            }
            session.audioTracks[index].health = health
            self.trackHealth[kind] = health
            if health.status == .degraded {
                session.state = .recordingDegraded
                self.state = .recordingDegraded(session.id)
                if watchdogTripped {
                    self.degradeReason = self.degradeReason ?? .silence
                } else if !self.startupWriterFailures.contains(trackID) {
                    self.degradeReason = .sticky
                }
            } else if session.state == .recordingDegraded,
                      self.degradeReason == .startupWriterFailure,
                      self.startupWriterFailures.isEmpty,
                      !session.audioTracks.contains(where: { $0.health.status == .degraded })
            {
                session.state = .recording
                self.state = .recording(session.id)
                self.degradeReason = nil
            } else if kind == .applicationAudio, session.state == .recordingDegraded,
                      self.degradeReason == .silence,
                      (health.silentForSeconds ?? 0) < Self.silenceWatchdogThresholdSeconds,
                      !session.audioTracks.contains(where: { $0.id != trackID && $0.health.status == .degraded })
            {
                session.state = .recording
                self.state = .recording(session.id)
                self.degradeReason = nil
            }
        case let .chunkFinalized(trackID, chunk, format):
            guard let index = session.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
            if !session.audioTracks[index].chunks.contains(where: { $0.id == chunk.id }) {
                session.audioTracks[index].chunks.append(chunk)
            }
            session.audioTracks[index].format = format
            if let currentFirstPresentationTime = session.timebase.firstPresentationTime {
                session.timebase.firstPresentationTime = min(currentFirstPresentationTime, chunk.presentationStart)
            } else {
                session.timebase.firstPresentationTime = chunk.presentationStart
            }
        case let .captureMethodChanged(trackID, method, ack):
            // Resumed after this lands, before the upgrade opens the gate. Downgrades pass `ack: nil`.
            defer { ack?.resume() }
            guard let index = session.audioTracks.firstIndex(where: { $0.id == trackID }) else { return }
            session.audioTracks[index].captureMethod = method
            if session.audioTracks[index].kind == .microphone {
                self.liveTranscriptionCoordinator?.setMicrophoneCaptureMethod(method)
                self.liveTranscriptionCoordinator?.resetMicrophoneUtterance()
            }
            session.events.append(MeetingSessionEvent(
                id: UUID(),
                occurredAt: Date(),
                kind: .microphoneChanged,
                trackID: trackID,
                detail: "Microphone capture switched to \(method.rawValue)."
            ))
            // Only clear degradation this change plausibly caused — never a sticky one.
            if session.state == .recordingDegraded,
               self.degradeReason == nil || self.degradeReason == .sourceLoss || self.degradeReason == .silence,
               !session.audioTracks.contains(where: { $0.health.status == .degraded })
            {
                session.state = .recording
                self.state = .recording(session.id)
                self.degradeReason = nil
            }
        case let .interrupted(kind, trackID, detail):
            if session.state == .preparing {
                switch kind {
                case .writerFailure:
                    self.startupWriterFailures.insert(trackID)
                    if let trackID {
                        var health = self.startupTrackHealth[trackID] ?? .waiting
                        health.status = .degraded
                        health.detail = detail
                        self.startupTrackHealth[trackID] = health
                    }
                case .sourceLost:
                    self.degradeReason = self.degradeReason ?? .sourceLoss
                case .sourceRecovered:
                    if self.degradeReason == .sourceLoss { self.degradeReason = nil }
                case .voiceProcessingDeclined:
                    break
                default:
                    self.degradeReason = .sticky
                }
            }
            session.events.append(MeetingSessionEvent(
                id: UUID(),
                occurredAt: Date(),
                kind: kind,
                trackID: trackID,
                detail: detail
            ))
            if kind == .captureStoppedUnexpectedly {
                session.state = .interrupted
                self.state = .interrupted(session.id)
                session.updatedAt = Date()
                self.activeSession = session
                self.captureGeneration = nil
                self.degradeReason = nil
                self.operationGeneration = nil
                self.enqueuePersistence(session)
                self.beginUnexpectedStop(sessionID: session.id)
                return
            } else if kind == .sourceRecovered, session.state == .recordingDegraded,
                      self.degradeReason == .sourceLoss
            {
                if !self.startupWriterFailures.isEmpty {
                    self.degradeReason = .startupWriterFailure
                } else if !session.audioTracks.contains(where: { $0.health.status == .degraded }) {
                    session.state = .recording
                    self.state = .recording(session.id)
                    self.degradeReason = nil
                } else if self.silenceWatchdogActive,
                          !session.audioTracks.contains(where: { $0.kind != .applicationAudio && $0.health.status == .degraded })
                {
                    self.degradeReason = .silence
                }
            } else if kind != .sourceRecovered, kind != .voiceProcessingDeclined,
                      session.state == .recording || session.state == .recordingDegraded
            {
                session.state = .recordingDegraded
                self.state = .recordingDegraded(session.id)
                if kind == .sourceLost, self.degradeReason != .sticky {
                    self.degradeReason = .sourceLoss
                } else {
                    self.degradeReason = .sticky
                }
            }
        }
        session.updatedAt = Date()
        self.activeSession = session
        // startRecording persists the settled tracks and any startup events together. Queuing
        // a preparing snapshot here could overwrite that newer state after start returns.
        if session.state != .preparing {
            self.enqueuePersistence(session)
        }
    }

    private func beginUnexpectedStop(sessionID: MeetingSessionID) {
        guard self.interruptionTask == nil, self.terminationTask == nil else { return }
        self.interruptionTask = Task { @MainActor [weak self] in
            await self?.finishUnexpectedStop(sessionID: sessionID)
        }
    }

    private func finishUnexpectedStop(sessionID: MeetingSessionID) async {
        guard var session = self.activeSession, session.id == sessionID else {
            self.interruptionTask = nil
            return
        }
        do {
            let stopResult = try await self.capture.stop(sessionID: sessionID)
            Self.apply(stopResult, to: &session)
        } catch {
            if let partialResult = Self.partialStopResult(from: error) {
                Self.apply(partialResult, to: &session)
            } else {
                await self.capture.shutdownForTermination()
                session.endedAt = session.endedAt ?? Date()
            }
            session.failures.append(Self.failure(from: error, domain: .capture, recoverable: true))
        }
        await self.tearDownLiveTranscription()
        guard self.terminationTask == nil, !Task.isCancelled else { return }

        session.state = .interrupted
        if Self.shouldQueuePendingAttempt(for: session) {
            session.processingAttempts.append(Self.pendingProcessingAttempt())
        }
        session.updatedAt = Date()
        await self.flushQueuedPersistence()
        try? await self.store.save(session)
        self.activeSession = session
        self.trackHealth = Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
        self.state = .interrupted(session.id)
        await self.releaseActivityLease()
        self.interruptionTask = nil
    }

    private func handleStopFailure(
        _ error: Error,
        session inputSession: MeetingSession,
        generation: UUID
    ) async {
        guard self.operationGeneration == generation else { return }
        var session = inputSession
        self.captureGeneration = nil
        self.degradeReason = nil
        self.operationGeneration = nil
        if let partialResult = Self.partialStopResult(from: error) {
            Self.apply(partialResult, to: &session)
        } else {
            await self.capture.shutdownForTermination()
            session.endedAt = session.endedAt ?? Date()
        }
        await self.tearDownLiveTranscription()
        let failure = Self.failure(from: error, domain: .capture, recoverable: true)
        session.failures.append(failure)
        session.events.append(MeetingSessionEvent(
            id: UUID(),
            occurredAt: Date(),
            kind: .captureStoppedUnexpectedly,
            trackID: nil,
            detail: error.localizedDescription
        ))
        session.state = .interrupted
        if Self.shouldQueuePendingAttempt(for: session) {
            session.processingAttempts.append(Self.pendingProcessingAttempt())
        }
        session.updatedAt = Date()
        await self.flushQueuedPersistence()
        try? await self.saveCarryingLiveNotes(&session)
        self.activeSession = session
        self.trackHealth = Dictionary(uniqueKeysWithValues: session.audioTracks.map { ($0.kind, $0.health) })
        self.state = .interrupted(session.id)
        await self.releaseActivityLease()
    }

    private func enqueuePersistence(_ session: MeetingSession) {
        self.persistence.enqueue(session)
    }

    private func flushQueuedPersistence() async {
        await self.persistence.flush()
    }

    /// Must complete before any code path that calls into `processing.process`, so both live
    /// engines' CoreML models are released before the batch pipeline's `ensureAsrReady()` loads.
    private func tearDownLiveTranscription() async {
        guard let coordinator = self.liveTranscriptionCoordinator else { return }
        self.liveTranscriptionCoordinator = nil
        await coordinator.stop()
        self.liveTranscript = .empty
    }

    private func releaseActivityLease() async {
        guard let lease = self.activityLease else { return }
        #if DEBUG
        AudioTopologyDiagnostics.record(.phaseBegin, owner: .meetingCoordinator, queueRole: .mainControl, phase: .activityLease)
        defer { AudioTopologyDiagnostics.record(.phaseEnd, owner: .meetingCoordinator, queueRole: .mainControl, phase: .activityLease) }
        #endif
        await self.audioArbiter.release(lease)
        self.activityLease = nil
    }

    /// Only called after the completed session save succeeds; on failure the checkpoint stays so a
    /// retry can resume from it.
    private func removeCheckpoint(sessionDirectory: URL) {
        let url = sessionDirectory.appendingPathComponent("checkpoint.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            DebugLogger.shared.warning(
                "Failed to remove meeting checkpoint after completion: \(error)",
                source: "MeetingSessionCoordinator"
            )
        }
    }

    private static func makeTimebase() -> MeetingTimebaseMetadata {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return MeetingTimebaseMetadata(
            startedHostTime: mach_absolute_time(),
            machTimebaseNumerator: info.numer,
            machTimebaseDenominator: info.denom,
            firstPresentationTime: nil
        )
    }

    private static func pendingProcessingAttempt() -> MeetingProcessingAttempt {
        MeetingProcessingAttempt(
            id: UUID(),
            startedAt: Date(),
            completedAt: nil,
            stage: .pending,
            pipelineVersion: MeetingProcessingPipeline.pipelineVersion,
            asrProvider: nil,
            asrModel: nil,
            diarizationModel: nil,
            lastCompletedTrackID: nil,
            errorCode: nil
        )
    }

    private static func apply(_ stopResult: MeetingCaptureStopResult, to session: inout MeetingSession) {
        session.audioTracks = stopResult.tracks
        session.endedAt = stopResult.stoppedAt
        session.timebase.firstPresentationTime = self.firstPresentationTime(in: stopResult.tracks)
    }

    private static func partialStopResult(from error: Error) -> MeetingCaptureStopResult? {
        guard let captureError = error as? MeetingCaptureError else { return nil }
        switch captureError {
        case let .captureStopFailed(_, partialResult):
            return partialResult
        default:
            return nil
        }
    }

    private static func shouldQueuePendingAttempt(for session: MeetingSession) -> Bool {
        session.hasFinalizedAudio
            && !session.processingAttempts.contains(where: { $0.completedAt == nil })
    }

    private static func nonViableRecoveryFailure(for session: MeetingSession) -> MeetingSessionFailure {
        let hasAudio = session.hasFinalizedAudio
        let message: String
        if session.audioTracks.isEmpty {
            message = "Recording never started — no audio was captured."
        } else if hasAudio {
            message = "Some tracks are missing, but captured audio was preserved."
        } else {
            message = "No finalized audio survived."
        }
        return Self.failure(
            from: MeetingCoordinatorError.noRecoverableAudio,
            domain: .persistence,
            recoverable: hasAudio,
            message: message
        )
    }

    private static func markRecoverableInterrupted(_ inputSession: MeetingSession) -> MeetingSession {
        var session = inputSession
        let previousState = session.state
        session.state = .interrupted
        if session.endedAt == nil {
            session.endedAt = session.audioTracks
                .compactMap(\.health.lastSampleAt)
                .max() ?? session.updatedAt
        }
        if previousState != .interrupted {
            session.events.append(MeetingSessionEvent(
                id: UUID(),
                occurredAt: Date(),
                kind: .captureStoppedUnexpectedly,
                trackID: nil,
                detail: previousState == .processing
                    ? "FluidVoice restarted before transcription completed."
                    : "FluidVoice restarted before capture finalized."
            ))
        }
        if Self.shouldQueuePendingAttempt(for: session) {
            session.processingAttempts.append(Self.pendingProcessingAttempt())
        }
        session.updatedAt = Date()
        return session
    }

    private static func hasRecoverableAudio(_ session: MeetingSession) -> Bool {
        session.endedAt != nil && session.hasFinalizedAudio
    }

    private static func firstPresentationTime(in tracks: [MeetingAudioTrack]) -> MeetingMediaTime? {
        tracks.flatMap(\.chunks).map(\.presentationStart).min()
    }

    private static func failure(
        from error: Error,
        domain: MeetingFailureDomain,
        recoverable: Bool,
        message: String? = nil
    ) -> MeetingSessionFailure {
        let nsError = error as NSError
        return MeetingSessionFailure(
            id: UUID(),
            occurredAt: Date(),
            domain: domain,
            code: "\(nsError.domain).\(nsError.code)",
            message: message ?? error.localizedDescription,
            recoverable: recoverable
        )
    }
}

private extension MeetingSessionCoordinator {
    nonisolated static func retainedCompletedLanguage(for session: MeetingSession) -> String? {
        guard !session.transcriptSegments.isEmpty else { return nil }
        if session.state == .completed { return session.languageCode }
        if let completed = session.processingAttempts.last(where: {
            $0.stage == .completed && $0.completedAt != nil && $0.errorCode == nil && $0.languageCode != nil
        })?.languageCode { return completed }
        return session.processingAttempts.reversed().compactMap(\.retainedTranscriptLanguageCode).first
    }

    nonisolated static func restoringCompletedResult(_ input: MeetingSession) -> MeetingSession? {
        guard [.processing, .interrupted].contains(input.state),
              let language = retainedCompletedLanguage(for: input)
        else { return nil }
        var session = input
        session.languageCode = language
        session.state = .completed
        let now = Date()
        for index in session.processingAttempts.indices where session.processingAttempts[index].completedAt == nil {
            session.processingAttempts[index].completedAt = now
            session.processingAttempts[index].errorCode = session.processingAttempts[index].errorCode ?? "interrupted"
        }
        session.updatedAt = now
        return session
    }
}

// MARK: - Notes

extension MeetingSessionCoordinator {
    /// Skips the mutation gate while capture or processing owns the session, so autosave doesn't wait behind
    /// other edits. Callers retry on activityInProgress.
    @discardableResult
    func updateNotes(sessionID: MeetingSessionID, to text: String) async throws -> MeetingSession {
        let notes = MeetingSession.normalizedNotes(text)
        // A passive recovery offer has no in-flight save to carry the notes, so it takes the gated path.
        if var session = self.activeSession, session.id == sessionID,
           self.captureGeneration != nil || self.operationGeneration != nil
        {
            guard session.notes != notes else { return session }
            session.notes = notes
            session.updatedAt = Date()
            self.activeSession = session
            // Otherwise the next start, stop, processing or failure save carries these notes (carryLiveNotes).
            if self.isRecording { self.enqueuePersistence(session) }
            return session
        }
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()
        var target = try await self.resolveSession(sessionID)
        try self.assertSafeToMutate(sessionID: sessionID)
        guard target.notes != notes else { return target }
        target.notes = notes
        target.updatedAt = Date()
        try await self.store.save(target)
        self.refreshSlots(with: target)
        return target
    }

    /// Start, stop and processing finish from an earlier snapshot; notes typed meanwhile live only on activeSession.
    private func carryLiveNotes(into session: inout MeetingSession) {
        guard let live = self.activeSession, live.id == session.id else { return }
        session.notes = live.notes
    }

    /// Re-saves until no edit landed during the await, so the stored copy ends with the latest notes.
    private func saveCarryingLiveNotes(_ session: inout MeetingSession) async throws {
        repeat {
            self.carryLiveNotes(into: &session)
            try await self.store.save(session)
        } while self.activeSession?.id == session.id && self.activeSession?.notes != session.notes
    }
}

enum MeetingCoordinatorError: LocalizedError {
    case featureDisabled
    case recordingAlreadyActive
    case noActiveMeeting
    case noRecoverableAudio
    case activityInProgress
    case dictationActive
    case noCorrectionToUndo
    case maintenanceInProgress
    case unsupportedRetranscriptionLanguage
    case summaryInProgress

    var errorDescription: String? {
        switch self {
        case .featureDisabled:
            return "Enable FluidMeet in Settings to record a meeting."
        case .recordingAlreadyActive:
            return "Another meeting recording is already active."
        case .noActiveMeeting:
            return "There is no active meeting."
        case .noRecoverableAudio:
            return "This meeting has no finalized audio to retry."
        case .activityInProgress:
            return "Stop the active meeting activity first."
        case .dictationActive:
            return "Stop dictation before starting a meeting recording."
        case .noCorrectionToUndo:
            return "There is nothing to undo."
        case .maintenanceInProgress:
            return "FluidVoice is tidying up meeting storage. Try again in a moment."
        case .unsupportedRetranscriptionLanguage:
            return "Choose a language the meeting transcription model supports."
        case .summaryInProgress:
            return "Wait for the meeting summary to finish, then try again."
        }
    }
}

extension MeetingSessionCoordinator {
    /// Change only title metadata before suspending, so every subsequent capture/stop snapshot keeps it.
    /// The serialized persistence queue prevents a slow rename save from overwriting newer audio or state.
    private func renameRecordingSession(sessionID: MeetingSessionID, to title: String) async throws -> MeetingSession {
        guard !self.isMutatingSession, !self.hasBlockingActivityTask, !self.isDeleting,
              var session = self.activeSession, session.id == sessionID, self.isRecording
        else { throw MeetingCoordinatorError.activityInProgress }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MeetingDomainError.emptyMeetingTitle }
        // The shown default name submitted as is changes nothing. Any other name, even the current
        // one, saves again so a rename whose save failed can be retried.
        if session.defaultTitleBase != nil, trimmed == session.displayTitle { return session }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }
        session.title = trimmed
        session.defaultTitleBase = nil
        session.updatedAt = Date()
        self.activeSession = session
        do {
            try await self.persistence.save(session)
        } catch {
            // Keep the edited title in the live snapshot so capture updates and stopping can retry it.
            throw NSError(domain: "MeetingTitle", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The title could not be saved yet. Recording can continue; try renaming again to retry.",
                NSUnderlyingErrorKey: error,
            ])
        }
        // Capture or Stop may have advanced the session while its title was being saved.
        if let current = self.activeSession, current.id == sessionID { return current }
        if let completed = self.latestCompletedSession, completed.id == sessionID { return completed }
        return session
    }
}

private extension MeetingSessionCoordinator {
    /// A meeting app that can no longer be captured cannot resume the call. Stop like any other
    /// unexpected stop, then transcribe the preserved audio through the same path as the Retry button.
    /// If that cannot start, the session keeps its usual retry offer.
    func routeCaptureEvent(_ event: MeetingCaptureEvent, generation: UUID) {
        guard case let .sourceApplicationEnded(detail) = event else {
            self.handleCaptureEvent(event, generation: generation)
            return
        }
        guard self.captureGeneration == generation, let sessionID = self.activeSession?.id else { return }
        self.handleCaptureEvent(
            .interrupted(kind: .captureStoppedUnexpectedly, trackID: nil, detail: detail),
            generation: generation
        )
        guard let interruption = self.interruptionTask else { return }
        Task { @MainActor [weak self] in
            await interruption.value
            guard let self, self.terminationTask == nil,
                  let session = self.activeSession, session.id == sessionID,
                  session.state == .interrupted, session.hasRetryableAudio
            else { return }
            do {
                _ = try await self.retryProcessing(sessionID: sessionID)
            } catch {
                DebugLogger.shared.log("Meeting \(sessionID): transcription after the meeting app ended did not start: \(error)")
            }
        }
    }
}

extension MeetingSessionCoordinator {
    /// `order` is the full list Settings shows, so ties follow it even before the user reorders.
    private func calendarEvents(start: Date, end: Date?) async -> (events: [MeetingCalendarEvent], order: [String]) {
        let provider = self.calendarProvider
        let excluded = SettingsStore.shared.meetingCalendarDisabledIDs
        let savedOrder = SettingsStore.shared.meetingCalendarOrder
        let queryEnd = (end ?? start).addingTimeInterval(MeetingCalendarEventMatcher.earlyStart)
        return await Task.detached(priority: .utility) {
            let events = provider.events(from: start, to: queryEnd, excludingCalendarIDs: excluded)
            let order = MeetingCalendarSource.ranked(provider.calendars(), order: savedOrder).map(\.id)
            return (events, order)
        }.value
    }

    private func canLinkCalendarEvent(to sessionID: MeetingSessionID) -> Bool {
        guard let session = self.activeSession, session.id == sessionID, self.isRecording else { return false }
        return session.calendarLink == nil && session.calendarLinkDeclined != true && self.isCalendarEnabled()
    }

    /// Runs beside capture so a slow calendar read can never delay recording.
    private func scheduleCalendarMatch(for session: MeetingSession) {
        self.calendarChoices = []
        guard self.isCalendarEnabled() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var call: MeetingCallLink?
            var savedCall: MeetingCallLink?
            var waited: TimeInterval = 0
            for attempt in 0...self.calendarRetryDelays.count {
                if attempt > 0 {
                    let delay = self.calendarRetryDelays[attempt - 1]
                    try? await Task.sleep(nanoseconds: UInt64(max(0, delay - waited) * 1_000_000_000))
                    waited = delay
                }
                // The user can disconnect Calendar mid-recording, and macOS access stays granted.
                guard self.isCalendarEnabled() else {
                    self.calendarChoices = []
                    return
                }
                // Detection can confirm a call after recording starts, so a missing call is read again.
                if call == nil { call = await self.currentCall(for: session) }
                let (events, order) = await self.calendarEvents(start: session.startedAt, end: nil)
                guard self.canLinkCalendarEvent(to: session.id) else {
                    if !self.isCalendarEnabled() { self.calendarChoices = [] }
                    return
                }
                let match = MeetingCalendarEventMatcher.match(
                    events: events,
                    recordingStart: session.startedAt,
                    call: call,
                    calendarOrder: order
                )
                DebugLogger.shared.log(
                    "Meeting \(session.id): calendar attempt \(attempt + 1) read \(events.count) events for call \(call?.service.rawValue ?? "none"); \(match.logDescription)",
                    source: "Calendar"
                )
                switch match {
                case let .matched(event):
                    await self.saveCalendarContext(call: call, event: event, sessionID: session.id)
                    if self.activeSession?.calendarLink != nil { self.calendarChoices = [] }
                    return
                case .none, .choices:
                    if call != savedCall {
                        await self.saveCalendarContext(call: call, event: nil, sessionID: session.id)
                        savedCall = call
                    }
                    guard self.canLinkCalendarEvent(to: session.id) else { return }
                    if case let .choices(events) = match { self.calendarChoices = events }
                }
            }
        }
    }

    /// A recording of all computer audio has no captured app, so the call auto-detection confirmed stands in.
    private func currentCall(for session: MeetingSession) async -> MeetingCallLink? {
        guard session.mode.capturesComputerAudio,
              let application = session.capturedApplication ?? self.detectedCallApplication()
        else { return nil }
        return await self.readCallLink(application)
    }

    /// A link missed here is retried when processing finishes.
    private func saveCalendarContext(call: MeetingCallLink?, event: MeetingCalendarEvent?, sessionID: MeetingSessionID) async {
        guard call != nil || event != nil, self.canLinkCalendarEvent(to: sessionID) else { return }
        let folders = await self.availableFolders()
        _ = try? await self.updateRecordingCalendarLink(sessionID: sessionID) {
            $0.callLink = call
            if let event, $0.calendarLink == nil, $0.calendarLinkDeclined != true {
                $0.linkCalendarEvent(event, source: .automatic)
                $0.autoAssignFoldersIfEmpty(from: folders)
            }
        }
    }

    @discardableResult
    func chooseCalendarEvent(_ event: MeetingCalendarEvent, sessionID: MeetingSessionID) async throws -> MeetingSession {
        let folders = await self.availableFolders()
        let session = try await self.updateRecordingCalendarLink(sessionID: sessionID) {
            $0.linkCalendarEvent(event, source: .user)
            $0.autoAssignFoldersIfEmpty(from: folders)
        }
        self.calendarChoices = []
        return session
    }

    @discardableResult
    func declineCalendarEvent(sessionID: MeetingSessionID) async throws -> MeetingSession {
        let previous = self.activeSession?.calendarLink?.event
        let session = try await self.updateRecordingCalendarLink(sessionID: sessionID) {
            $0.unlinkCalendarEvent(declined: true)
        }
        self.calendarChoices = previous.map { [$0] } ?? []
        return session
    }

    /// Follows `renameRecordingSession`: the serialized queue keeps this save behind newer audio state.
    private func updateRecordingCalendarLink(
        sessionID: MeetingSessionID,
        _ update: (inout MeetingSession) -> Void
    ) async throws -> MeetingSession {
        // The audio sweep started with recording, or another calendar save, can hold the gate briefly.
        for _ in 0..<10 {
            guard self.activeSession?.id == sessionID, self.isRecording else { break }
            if !self.isMutatingSession, !self.hasBlockingActivityTask, !self.isDeleting { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard !self.isMutatingSession, !self.hasBlockingActivityTask, !self.isDeleting,
              var session = self.activeSession, session.id == sessionID, self.isRecording
        else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }
        update(&session)
        self.activeSession = session
        try await self.persistence.save(session)
        if let current = self.activeSession, current.id == sessionID { return current }
        return session
    }

    private func finalizeCalendarContext(_ session: inout MeetingSession) async {
        self.calendarChoices = []
        // A meeting the user picked stays; one the app picked while recording is checked against the full recording.
        guard session.calendarLink?.source != .user, session.calendarLinkDeclined != true, self.isCalendarEnabled() else { return }
        let (events, order) = await self.calendarEvents(start: session.startedAt, end: session.endedAt)
        let match = MeetingCalendarEventMatcher.match(
            events: events,
            recordingStart: session.startedAt,
            recordingEnd: session.endedAt,
            call: session.callLink,
            calendarOrder: order
        )
        if case let .matched(event) = match {
            if event.id != session.calendarLink?.event.id { session.linkCalendarEvent(event, source: .automatic) }
        } else if let linked = session.calendarLink?.event, let end = session.endedAt,
                  MeetingCalendarEventMatcher.overlap(linked, start: session.startedAt, end: end) == 0
        {
            // Linked as it was about to start, but the recording ended first.
            session.unlinkCalendarEvent(declined: false)
        }
        let folders = await self.availableFolders()
        session.autoAssignFoldersIfEmpty(from: folders)
    }

    // MARK: - Folders & Summary Templates

    func availableFolders() async -> [MeetingFolder] {
        guard let root = await self.store.storageRootDirectory() else {
            return MeetingFolderRegistry.defaultClientFolders
        }
        return MeetingFolderStore.load(from: root).folders
    }

    @discardableResult
    func createFolder(
        name: String,
        description: String? = nil,
        domainRules: [String] = [],
        titleKeywords: [String] = []
    ) async throws -> MeetingFolder {
        guard let root = await self.store.storageRootDirectory() else {
            return MeetingFolder(
                id: "fol_\(UUID().uuidString.prefix(8).lowercased())",
                name: name,
                description: description,
                domainRules: domainRules,
                titleKeywords: titleKeywords
            )
        }
        return try MeetingFolderStore.createFolder(
            name: name,
            description: description,
            domainRules: domainRules,
            titleKeywords: titleKeywords,
            in: root
        )
    }

    @discardableResult
    func assignFolders(sessionID: MeetingSessionID, folderIDs: [String]) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        var target = try await self.resolveSession(sessionID)
        let registry = await self.availableFolders()
        let selected = folderIDs.compactMap { id in registry.first(where: { $0.id == id }) }
        target.assignFolders(selected)
        try await self.store.save(target)
        self.refreshSlots(with: target)
        return target
    }

    @discardableResult
    func setSummaryTemplate(sessionID: MeetingSessionID, templateID: String?) async throws -> MeetingSession {
        guard !self.isMutatingSession else { throw MeetingCoordinatorError.activityInProgress }
        self.isMutatingSession = true
        defer { self.releaseMutationGate() }

        await self.ensureRestored()
        await self.flushQueuedPersistence()

        var target = try await self.resolveSession(sessionID)
        let normalized = templateID?.trimmingCharacters(in: .whitespacesAndNewlines)
        target.summaryTemplateID = (normalized?.isEmpty == false && normalized != MeetingSummaryTemplate.defaultAuto.id)
            ? normalized
            : nil
        target.updatedAt = Date()
        try await self.store.save(target)
        self.refreshSlots(with: target)
        return target
    }
}
