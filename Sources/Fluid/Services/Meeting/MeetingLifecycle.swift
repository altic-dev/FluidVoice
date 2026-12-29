import Foundation

/// Everything that can happen to a meeting. The coordinator's state changes only through these.
enum MeetingAction: Equatable {
    case prepare(MeetingSessionID)
    case startRecording(MeetingSessionID, degraded: Bool)
    case degrade(MeetingSessionID)
    case recover(MeetingSessionID)
    case stop(MeetingSessionID)
    case process(MeetingSessionID, MeetingProcessingStage)
    /// The transcript is saved and the meeting is done.
    case finish(MeetingSessionID)
    /// Shows a transcript saved earlier, after a relaunch or a retranscription that did not finish.
    case restoreResult(MeetingSessionID)
    case interrupt(MeetingSessionID)
    case fail(MeetingSessionID, MeetingSessionFailure)
    case reset

    /// Changes a meeting's transcript, speakers, title or notes, never the state. The meeting may be any saved one.
    case edit(MeetingSessionID)
}

extension MeetingCoordinatorState {
    var sessionID: MeetingSessionID? {
        switch self {
        case .idle: nil
        case let .preparing(id), let .recording(id), let .recordingDegraded(id), let .stopping(id),
             let .processing(id, _), let .completed(id), let .interrupted(id): id
        case let .failed(id, _): id
        }
    }

    /// Being recorded or transcribed, so no other meeting can take over the state.
    var isInProgress: Bool {
        switch self {
        case .preparing, .recording, .recordingDegraded, .stopping, .processing: true
        case .idle, .completed, .interrupted, .failed: false
        }
    }

    /// The state after `action`, or nil when it is not possible from here.
    func next(on action: MeetingAction) -> MeetingCoordinatorState? {
        switch action {
        case let .prepare(id):
            return self.isInProgress ? nil : .preparing(id)
        case let .startRecording(id, degraded):
            guard self == .preparing(id) else { return nil }
            return degraded ? .recordingDegraded(id) : .recording(id)
        case let .degrade(id):
            return self == .recording(id) || self == .recordingDegraded(id) ? .recordingDegraded(id) : nil
        case let .recover(id):
            return self == .recordingDegraded(id) ? .recording(id) : nil
        case let .stop(id):
            switch self {
            case .preparing(id), .recording(id), .recordingDegraded(id), .stopping(id): return .stopping(id)
            default: return nil
            }
        case let .process(id, stage):
            switch self {
            case .preparing, .recording, .recordingDegraded: return nil
            default: return self.accepts(id) ? .processing(id, stage) : nil
            }
        case let .finish(id):
            switch self {
            case .stopping(id), .processing(id, _): return .completed(id)
            default: return nil
            }
        case let .restoreResult(id):
            return self.accepts(id) ? .completed(id) : nil
        case let .interrupt(id):
            return self.accepts(id) ? .interrupted(id) : nil
        case let .fail(id, failure):
            return self.accepts(id) ? .failed(id, failure) : nil
        case .reset:
            return .idle
        case .edit:
            return self
        }
    }

    private func accepts(_ id: MeetingSessionID) -> Bool {
        !self.isInProgress || self.sessionID == id
    }
}

/// Reacts to meetings without the coordinator knowing who listens. Add one to `AppServices.meetingHooks`.
@MainActor
protocol MeetingLifecycleHook: AnyObject {
    /// The transcript is saved. `afterTitle` returns once the title generated from it is saved too, or skipped.
    func meetingFinished(_ id: MeetingSessionID, afterTitle: @escaping @MainActor () async -> Void)
    /// A saved meeting's transcript, speakers, title or notes changed.
    func meetingEdited(_ id: MeetingSessionID)
    func meetingSummarized(_ id: MeetingSessionID, kind: MeetingSummaryKind)
}

extension MeetingLifecycleHook {
    func meetingFinished(_: MeetingSessionID, afterTitle _: @escaping @MainActor () async -> Void) {}
    func meetingEdited(_: MeetingSessionID) {}
    func meetingSummarized(_: MeetingSessionID, kind _: MeetingSummaryKind) {}
}
