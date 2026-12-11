import Foundation

nonisolated enum MeetingCalendarSpeakerNamer {
    static let currentUserSource = "calendar.currentUser"
    static let oneOnOneSource = "calendar.oneOnOne"
    static let accountNameSource = "system.accountName"

    /// Remote voices that leak into the microphone speak almost only while the call audio does.
    /// A microphone voice that overlaps call speech for more than this share of its time is not the user.
    static let localVoiceMaximumRemoteOverlap = 0.6

    static func isCalendarNamed(_ speaker: MeetingSessionSpeaker) -> Bool {
        guard let candidate = speaker.identityCandidates.first,
              [self.currentUserSource, self.oneOnOneSource].contains(candidate.source)
        else { return false }
        return candidate.displayName == speaker.displayName
    }

    /// Names only what the invitation and audio routing prove. A roster cannot say which of
    /// several voices is which person, so larger meetings are left for the user to assign.
    /// Without an invitation that lists the user, the user's own voice takes the Mac account name.
    static func applyNames(to session: inout MeetingSession, accountName: String = NSFullUserName()) {
        guard session.mode.capturesComputerAudio else { return }
        let event = session.mode == .onlineCall ? session.calendarLink?.event : nil
        let currentUser = event?.currentUser

        if session.microphoneEchoWarning == nil, let localVoice = self.localVoiceSpeakerID(in: session) {
            if let currentUser {
                self.assign(currentUser.displayName, source: self.currentUserSource, isLocalUser: true, to: localVoice, in: &session)
            } else {
                let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    self.assign(name, source: self.accountNameSource, isLocalUser: true, to: localVoice, in: &session)
                }
            }
        }

        guard let event, let currentUser else { return }
        let spoken = Set(session.transcriptSegments.filter { !$0.isEcho }.compactMap(\.speakerID))
        let remote = session.activeSpeakers.filter { spoken.contains($0.id) && $0.trackKind == .applicationAudio }
        let others = event.otherAttendees
        if remote.count == 1, others.count == 1, (event.unnamedAttendeeCount ?? 0) == 0,
           others[0].displayName.caseInsensitiveCompare(currentUser.displayName) != .orderedSame
        {
            self.assign(others[0].displayName, source: self.oneOnOneSource, isLocalUser: false, to: remote[0].id, in: &session)
        }
    }

    /// The user's own voice on the microphone track: the voice that speaks most while staying
    /// mostly clear of call speech. Leaked call audio is skipped, and two comparable voices
    /// (someone sharing the microphone) leave the choice to the user.
    static func localVoiceSpeakerID(in session: MeetingSession) -> SessionSpeakerID? {
        let trackKinds = Dictionary(uniqueKeysWithValues: session.activeSpeakers.map { ($0.id, $0.trackKind) })
        let turns = session.transcriptSegments.compactMap { segment -> (speakerID: SessionSpeakerID, start: Double, end: Double)? in
            guard !segment.isEcho, let speakerID = segment.speakerID, trackKinds[speakerID] != nil,
                  segment.end.seconds > segment.start.seconds
            else { return nil }
            return (speakerID, segment.start.seconds, segment.end.seconds)
        }
        let remoteTurns = turns.filter { trackKinds[$0.speakerID] == .applicationAudio }
        var speech: [SessionSpeakerID: (total: Double, overlap: Double)] = [:]
        for turn in turns where trackKinds[turn.speakerID] == .microphone {
            let duration = turn.end - turn.start
            let overlap = remoteTurns.reduce(0.0) { sum, remote in
                sum + max(0, min(turn.end, remote.end) - max(turn.start, remote.start))
            }
            speech[turn.speakerID, default: (0, 0)].total += duration
            speech[turn.speakerID, default: (0, 0)].overlap += min(overlap, duration)
        }
        let voices = speech
            .filter { $0.value.overlap / $0.value.total <= self.localVoiceMaximumRemoteOverlap }
            .sorted { $0.value.total > $1.value.total }
        guard let first = voices.first else { return nil }
        if voices.count > 1, voices[1].value.total * 2 > first.value.total { return nil }
        return first.key
    }

    private static func assign(
        _ displayName: String,
        source: String,
        isLocalUser: Bool,
        to speakerID: SessionSpeakerID,
        in session: inout MeetingSession
    ) {
        guard let index = session.speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        session.speakers[index].displayName = displayName
        session.speakers[index].isLocalUser = isLocalUser
        session.speakers[index].identityCandidates = [MeetingIdentityCandidate(
            id: UUID(),
            displayName: displayName,
            source: source,
            rejected: false,
            confirmedAt: nil
        )]
    }

    /// Attendees offered for one speaker, leaving out names already used by another speaker.
    static func suggestions(
        for speaker: MeetingSessionSpeaker,
        in session: MeetingSession,
        draftNames: [SessionSpeakerID: String]
    ) -> [MeetingCalendarAttendee] {
        guard let event = session.calendarLink?.event else { return [] }
        let taken = Set(session.activeSpeakers.filter { $0.id != speaker.id }.map {
            (draftNames[$0.id] ?? $0.displayName).lowercased()
        })
        return event.attendees
            .filter { $0.response != .declined && !taken.contains($0.displayName.lowercased()) }
            .sorted { ($0.isCurrentUser ? 1 : 0, $0.displayName) < ($1.isCurrentUser ? 1 : 0, $1.displayName) }
    }
}
