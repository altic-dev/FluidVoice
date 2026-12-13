import Foundation

nonisolated enum MeetingCalendarSpeakerNamer {
    static let currentUserSource = "calendar.currentUser"
    static let oneOnOneSource = "calendar.oneOnOne"

    static func isCalendarNamed(_ speaker: MeetingSessionSpeaker) -> Bool {
        guard let candidate = speaker.identityCandidates.first,
              [self.currentUserSource, self.oneOnOneSource].contains(candidate.source)
        else { return false }
        return candidate.displayName == speaker.displayName
    }

    /// Names only what the invitation and audio routing prove. A roster cannot say which of
    /// several voices is which person, so larger meetings are left for the user to assign.
    static func applyNames(to session: inout MeetingSession) {
        guard session.mode == .onlineCall, let event = session.calendarLink?.event,
              let currentUser = event.currentUser
        else { return }
        let spoken = Set(session.transcriptSegments.filter { !$0.isEcho }.compactMap(\.speakerID))
        let speakers = session.activeSpeakers.filter { spoken.contains($0.id) }
        let microphone = speakers.filter { $0.trackKind == .microphone }
        let remote = speakers.filter { $0.trackKind == .applicationAudio }

        if microphone.count == 1, session.microphoneEchoWarning == nil {
            self.assign(currentUser, source: self.currentUserSource, isLocalUser: true, to: microphone[0].id, in: &session)
        }
        let others = event.otherAttendees
        if remote.count == 1, others.count == 1, (event.unnamedAttendeeCount ?? 0) == 0,
           others[0].displayName.caseInsensitiveCompare(currentUser.displayName) != .orderedSame
        {
            self.assign(others[0], source: self.oneOnOneSource, isLocalUser: false, to: remote[0].id, in: &session)
        }
    }

    private static func assign(
        _ attendee: MeetingCalendarAttendee,
        source: String,
        isLocalUser: Bool,
        to speakerID: SessionSpeakerID,
        in session: inout MeetingSession
    ) {
        guard let index = session.speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        session.speakers[index].displayName = attendee.displayName
        session.speakers[index].isLocalUser = isLocalUser
        session.speakers[index].identityCandidates = [MeetingIdentityCandidate(
            id: UUID(),
            displayName: attendee.displayName,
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
