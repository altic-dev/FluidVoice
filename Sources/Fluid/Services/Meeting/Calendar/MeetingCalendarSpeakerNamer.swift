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
        let callSpeech = self.callSpeech(in: session)
        var speech: [SessionSpeakerID: (total: Double, overlap: Double)] = [:]
        for segment in self.timedSpeech(in: session) {
            guard let speakerID = segment.speakerID, trackKinds[speakerID] == .microphone else { continue }
            let (start, end) = (segment.start.seconds, segment.end.seconds)
            speech[speakerID, default: (0, 0)].total += end - start
            speech[speakerID, default: (0, 0)].overlap += self.overlap(start, end, with: callSpeech)
        }
        let voices = speech
            .filter { $0.value.overlap / $0.value.total <= self.localVoiceMaximumRemoteOverlap }
            .sorted { $0.value.total > $1.value.total }
        guard let first = voices.first else { return nil }
        if voices.count > 1, voices[1].value.total * 2 >= first.value.total { return nil }
        return first.key
    }

    /// Non-echo segments with real turn times. Whole-chunk fallback transcripts span a full
    /// chunk, so their times say nothing about who spoke when.
    static func timedSpeech(in session: MeetingSession) -> [MeetingTranscriptSegment] {
        session.transcriptSegments.filter { segment in
            !segment.isEcho && segment.end.seconds > segment.start.seconds
                && segment.speakerID.map { MeetingProcessingPipeline.wholeChunkFallbackSpeakerIDs.contains($0) } != true
        }
    }

    /// When anyone on the call was speaking, as disjoint time ranges. Counts call speech
    /// whose speaker was never resolved, and counts simultaneous speakers once.
    static func callSpeech(in session: MeetingSession) -> [(start: Double, end: Double)] {
        let trackKinds = Dictionary(session.audioTracks.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let speakerKinds = Dictionary(uniqueKeysWithValues: session.speakers.map { ($0.id, $0.trackKind) })
        let ranges = self.timedSpeech(in: session)
            .filter { (trackKinds[$0.sourceTrackID] ?? $0.speakerID.flatMap { speakerKinds[$0] }) == .applicationAudio }
            .map { (start: $0.start.seconds, end: $0.end.seconds) }
            .sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for range in ranges {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// Seconds of `start...end` covered by `ranges`, which must be disjoint.
    static func overlap(_ start: Double, _ end: Double, with ranges: [(start: Double, end: Double)]) -> Double {
        ranges.reduce(0) { $0 + max(0, min(end, $1.end) - max(start, $1.start)) }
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
