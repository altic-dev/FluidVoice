import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Result of a single chaptering pass over a window of transcript lines.
nonisolated struct GeneratedMeetingChapter: Equatable {
    var title: String
    var summary: String
    var sameTopic: Bool
}

typealias MeetingChapterPassGenerator = @Sendable (
    _ transcriptLines: [String],
    _ currentChapterTitle: String?
) async throws -> GeneratedMeetingChapter

/// Stateful live-chaptering accumulator using a 2-pass departure hysteresis rule.
///
/// Enforces hysteresis so brief tangents and LLM wording drift never shatter a meeting
/// into tiny chapters:
/// - The first named topic opens Chapter 1 at 0s.
/// - A candidate stays in the current chapter when >50% of its content words overlap with
///   the last 3 heard topic names (or when the model marks `sameTopic` with any word overlap).
/// - A departure is held as `pending` and only promoted to a new chapter on a second
///   consecutive departing pass after `minChapterSeconds` (90s), or when `close()` fires at Stop.
nonisolated struct MeetingLiveChaptering: Equatable {
    static let passIntervalSeconds: TimeInterval = 180
    static let minNewWords: Int = 40
    static let minChapterSeconds: TimeInterval = 90
    static let sameTopicOverlap: Double = 0.5
    static let heardTopicsLimit: Int = 3
    static let maxChapters: Int = 24
    static let maxTopicWords: Int = 6
    static let maxSummaryChars: Int = 160

    struct RawChapter: Equatable {
        var id: UUID = .init()
        var title: String
        var summary: String
        var startSeconds: TimeInterval
    }

    private(set) var rawChapters: [RawChapter] = []
    private var heard: [String] = []
    private var pending: RawChapter?
    private(set) var coveredSeconds: TimeInterval = 0
    private(set) var passes: Int = 0

    var currentTitle: String? {
        self.rawChapters.last?.title
    }

    /// Folds one chapter pass into the accumulator. Returns `true` if the chapter list changed.
    @discardableResult
    mutating func merge(
        _ generated: GeneratedMeetingChapter,
        windowStart: TimeInterval,
        windowEnd: TimeInterval
    ) -> Bool {
        let title = Self.cleanTopic(generated.title)
        let summary = Self.cleanSummary(generated.summary)
        var changed = false

        if !title.isEmpty {
            if self.rawChapters.isEmpty {
                self.open(RawChapter(title: title, summary: summary, startSeconds: 0))
                changed = true
            } else if self.stays(title: title, sameTopic: generated.sameTopic) {
                self.remember(title)
                self.pending = nil
            } else {
                let currentStart = self.rawChapters.last?.startSeconds ?? 0
                if let pending = self.pending,
                   self.rawChapters.count < Self.maxChapters,
                   pending.startSeconds >= currentStart + Self.minChapterSeconds
                {
                    let continues = Self.wordOverlap(title, against: [pending.title]) > Self.sameTopicOverlap
                    self.open(pending)
                    if continues {
                        self.remember(title)
                    } else {
                        self.pending = RawChapter(title: title, summary: summary, startSeconds: windowStart)
                    }
                    changed = true
                } else {
                    self.pending = RawChapter(title: title, summary: summary, startSeconds: windowStart)
                }
            }
        }

        self.coveredSeconds = max(self.coveredSeconds, windowEnd)
        self.passes += 1
        return changed
    }

    /// Opens a pending departure at meeting end if the current chapter met its minimum length.
    @discardableResult
    mutating func close() -> Bool {
        let currentStart = self.rawChapters.last?.startSeconds ?? 0
        guard let pending = self.pending,
              !self.rawChapters.isEmpty,
              self.rawChapters.count < Self.maxChapters,
              pending.startSeconds >= currentStart + Self.minChapterSeconds
        else {
            self.pending = nil
            return false
        }
        self.open(pending)
        return true
    }

    /// Materializes contiguous `[MeetingChapter]` spans bounded by `meetingEndSeconds`.
    func chapters(meetingEndSeconds: TimeInterval) -> [MeetingChapter] {
        guard !self.rawChapters.isEmpty else { return [] }
        let safeEnd = max(meetingEndSeconds, self.rawChapters.last?.startSeconds ?? 0)
        return self.rawChapters.enumerated().map { index, raw in
            let nextStart = index + 1 < self.rawChapters.count
                ? self.rawChapters[index + 1].startSeconds
                : safeEnd
            let end = max(raw.startSeconds, nextStart)
            return MeetingChapter(
                id: raw.id,
                title: raw.title,
                summary: raw.summary,
                startSeconds: raw.startSeconds,
                endSeconds: end
            )
        }
    }

    private mutating func open(_ chapter: RawChapter) {
        self.heard = [chapter.title]
        self.rawChapters.append(chapter)
        self.pending = nil
    }

    private mutating func remember(_ title: String) {
        self.heard.append(title)
        if self.heard.count > Self.heardTopicsLimit {
            self.heard.removeFirst(self.heard.count - Self.heardTopicsLimit)
        }
    }

    private func stays(title: String, sameTopic: Bool) -> Bool {
        let overlap = Self.wordOverlap(title, against: self.heard)
        return overlap > Self.sameTopicOverlap || (sameTopic && overlap > 0)
    }

    static func wordOverlap(_ title: String, against names: [String]) -> Double {
        let words = Self.contentWords(title)
        guard !words.isEmpty else { return 1.0 }
        let known = Set(names.flatMap(Self.contentWords))
        let shared = words.filter { known.contains($0) }.count
        return Double(shared) / Double(words.count)
    }

    static func contentWords(_ text: String) -> [String] {
        let stopWords: Set = [
            "a", "an", "and", "are", "as", "at", "be", "by", "for", "from", "in",
            "is", "it", "of", "on", "or", "that", "the", "this", "to", "with",
        ]
        return text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count > 1 && !stopWords.contains($0) }
    }

    static func cleanTopic(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”`•-*:#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: \.isWhitespace).prefix(Self.maxTopicWords)
        return words.joined(separator: " ")
    }

    static func cleanSummary(_ raw: String) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > Self.maxSummaryChars else { return collapsed }
        return String(collapsed.prefix(Self.maxSummaryChars - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// Generates topic chapters live during a meeting and refines/generates them post-meeting.
nonisolated enum MeetingChapterEngine {
    static let liveInstructions =
        "You split a meeting into chapters by topic. Each transcript line starts with [mm:ss] and a speaker. "
            + "Name what most of the new lines are about in 2 to 5 words, and write one short direct summary sentence. "
            + "Never describe the transcript itself (no 'The speakers discuss...'). "
            + "Small talk and follow-up questions on the same subject stay in the current chapter. "
            + "Reply strictly as JSON: {\"title\": \"...\", \"summary\": \"...\", \"same_topic\": true|false}."

    /// Full post-meeting chaptering across finalized segments (or refining existing live chapters).
    static func generateChapters(
        for session: MeetingSession,
        existingLiveChapters: [MeetingChapter] = [],
        generator: MeetingChapterPassGenerator? = nil
    ) async -> [MeetingChapter] {
        let turns = session.transcriptSegments
            .filter { !$0.isEcho && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start.seconds < $1.start.seconds }
        guard !turns.isEmpty else { return existingLiveChapters }

        let totalWords = turns.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        guard totalWords >= MeetingLiveChaptering.minNewWords else {
            return existingLiveChapters
        }

        let meetingEnd = max(
            session.duration,
            turns.map(\.end.seconds).max() ?? 0
        )

        // If we already have multiple live chapters, snap each boundary to the closest segment start.
        if existingLiveChapters.count >= 2 {
            return Self.snapBoundaries(existingLiveChapters, to: turns, meetingEnd: meetingEnd)
        }

        let windows = Self.partitionWindows(turns: turns, windowSeconds: MeetingLiveChaptering.passIntervalSeconds)
        guard !windows.isEmpty else { return existingLiveChapters }

        let passGenerator = generator ?? Self.defaultPassGenerator()
        var accumulator = MeetingLiveChaptering()
        for window in windows {
            let lines = window.segments.map { Self.formattedLine($0, in: session) }
            let generated: GeneratedMeetingChapter
            if let modelOutput = try? await passGenerator(lines, accumulator.currentTitle),
               !MeetingLiveChaptering.cleanTopic(modelOutput.title).isEmpty
            {
                generated = modelOutput
            } else {
                generated = Self.heuristicChapter(
                    segments: window.segments,
                    previousTitle: accumulator.currentTitle
                )
            }
            accumulator.merge(generated, windowStart: window.start, windowEnd: window.end)
        }
        accumulator.close()
        return Self.snapBoundaries(accumulator.chapters(meetingEndSeconds: meetingEnd), to: turns, meetingEnd: meetingEnd)
    }

    /// Evaluates whether a live meeting has enough new settled transcript for the next chapter pass.
    static func evaluateLivePass(
        accumulator: inout MeetingLiveChaptering,
        turns: [(start: TimeInterval, end: TimeInterval, speaker: String, text: String)],
        generator: MeetingChapterPassGenerator? = nil
    ) async -> Bool {
        let newTurns = turns.filter { $0.end > accumulator.coveredSeconds }
        guard let first = newTurns.first, let last = newTurns.last else { return false }
        let span = last.end - accumulator.coveredSeconds
        let wordCount = newTurns.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let requiredSpan: TimeInterval = accumulator.rawChapters.isEmpty
            ? MeetingLiveChaptering.minChapterSeconds
            : MeetingLiveChaptering.passIntervalSeconds
        guard span >= requiredSpan, wordCount >= MeetingLiveChaptering.minNewWords else { return false }

        let lines = newTurns.map { "[\(Self.clock($0.start))] \($0.speaker): \($0.text)" }
        let passGenerator = generator ?? Self.defaultPassGenerator()
        let generated: GeneratedMeetingChapter
        if let modelOutput = try? await passGenerator(lines, accumulator.currentTitle),
           !MeetingLiveChaptering.cleanTopic(modelOutput.title).isEmpty
        {
            generated = modelOutput
        } else {
            let combinedText = newTurns.map(\.text).joined(separator: " ")
            generated = Self.heuristicChapter(fromText: combinedText, previousTitle: accumulator.currentTitle)
        }
        return accumulator.merge(generated, windowStart: first.start, windowEnd: last.end)
    }

    // MARK: - Windowing & boundary snapping

    private struct SegmentWindow {
        var start: TimeInterval
        var end: TimeInterval
        var segments: [MeetingTranscriptSegment]
    }

    private static func partitionWindows(
        turns: [MeetingTranscriptSegment],
        windowSeconds: TimeInterval
    ) -> [SegmentWindow] {
        guard let first = turns.first else { return [] }
        var windows: [SegmentWindow] = []
        var bucket: [MeetingTranscriptSegment] = []
        var windowStart = first.start.seconds

        for segment in turns {
            if !bucket.isEmpty,
               segment.start.seconds - windowStart >= windowSeconds
            {
                let words = bucket.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
                if words >= MeetingLiveChaptering.minNewWords {
                    let end = bucket.last?.end.seconds ?? segment.start.seconds
                    windows.append(SegmentWindow(start: windowStart, end: end, segments: bucket))
                    bucket = [segment]
                    windowStart = segment.start.seconds
                    continue
                }
            }
            bucket.append(segment)
        }
        if !bucket.isEmpty {
            let end = bucket.last?.end.seconds ?? windowStart
            if windows.isEmpty {
                windows.append(SegmentWindow(start: windowStart, end: end, segments: bucket))
            } else {
                let words = bucket.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
                if words >= MeetingLiveChaptering.minNewWords {
                    windows.append(SegmentWindow(start: windowStart, end: end, segments: bucket))
                } else {
                    windows[windows.count - 1].segments.append(contentsOf: bucket)
                    windows[windows.count - 1].end = end
                }
            }
        }
        return windows
    }

    private static func snapBoundaries(
        _ chapters: [MeetingChapter],
        to turns: [MeetingTranscriptSegment],
        meetingEnd: TimeInterval
    ) -> [MeetingChapter] {
        guard !chapters.isEmpty else { return [] }
        var snapped = chapters.sorted { $0.startSeconds < $1.startSeconds }
        for idx in snapped.indices {
            if idx == 0 {
                snapped[idx].startSeconds = 0
                continue
            }
            let target = snapped[idx].startSeconds
            if let closest = turns.min(by: { abs($0.start.seconds - target) < abs($1.start.seconds - target) }),
               closest.start.seconds > snapped[idx - 1].startSeconds
            {
                snapped[idx].startSeconds = closest.start.seconds
            }
        }
        for idx in snapped.indices {
            let nextStart = idx + 1 < snapped.count ? snapped[idx + 1].startSeconds : max(meetingEnd, snapped[idx].startSeconds)
            snapped[idx].endSeconds = max(snapped[idx].startSeconds, nextStart)
        }
        return snapped
    }

    // MARK: - Generators (Apple Intelligence + offline deterministic fallback)

    static func defaultPassGenerator() -> MeetingChapterPassGenerator {
        { lines, currentChapter in
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let model = SystemLanguageModel.default
                if case .available = model.availability {
                    let session = LanguageModelSession(instructions: Self.liveInstructions)
                    var prompt = String(lines.joined(separator: "\n").prefix(3600))
                    if let currentChapter {
                        prompt += "\n\nCurrent chapter: \(currentChapter)"
                    }
                    let response = try await session.respond(to: prompt)
                    if let parsed = Self.parseModelJSON(response.content) {
                        return parsed
                    }
                }
            }
            #endif
            throw CancellationError()
        }
    }

    static func parseModelJSON(_ text: String) -> GeneratedMeetingChapter? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}")
        else { return nil }
        let jsonSlice = String(text[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["title"] as? String
        else { return nil }
        let summary = (object["summary"] as? String) ?? ""
        let sameTopic = (object["same_topic"] as? Bool) ?? (object["sameTopic"] as? Bool) ?? false
        return GeneratedMeetingChapter(title: title, summary: summary, sameTopic: sameTopic)
    }

    /// Offline deterministic fallback when no LLM is available: selects top salient keywords for
    /// the topic title and the cleanest representative sentence as the one-line summary.
    static func heuristicChapter(
        segments: [MeetingTranscriptSegment],
        previousTitle: String?
    ) -> GeneratedMeetingChapter {
        let text = segments.map(\.text).joined(separator: " ")
        return Self.heuristicChapter(fromText: text, previousTitle: previousTitle)
    }

    static func heuristicChapter(
        fromText text: String,
        previousTitle: String?
    ) -> GeneratedMeetingChapter {
        let words = MeetingLiveChaptering.contentWords(text)
        var counts: [String: Int] = [:]
        var firstPosition: [String: Int] = [:]
        for (idx, word) in words.enumerated() where word.count >= 4 {
            counts[word, default: 0] += 1
            if firstPosition[word] == nil { firstPosition[word] = idx }
        }
        let topTerms = counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return (firstPosition[lhs.key] ?? 0) < (firstPosition[rhs.key] ?? 0)
            }
            .prefix(3)
            .map { $0.key.capitalized }

        let title = topTerms.isEmpty ? "Discussion" : topTerms.joined(separator: " & ")
        let sentence = text
            .split(whereSeparator: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { $0.count >= 20 }) ?? text
        let sameTopic: Bool
        if let previousTitle {
            sameTopic = MeetingLiveChaptering.wordOverlap(title, against: [previousTitle]) >= 0.34
        } else {
            sameTopic = false
        }
        return GeneratedMeetingChapter(
            title: MeetingLiveChaptering.cleanTopic(title),
            summary: MeetingLiveChaptering.cleanSummary(sentence),
            sameTopic: sameTopic
        )
    }

    private static func formattedLine(_ segment: MeetingTranscriptSegment, in session: MeetingSession) -> String {
        let speaker = MeetingTranscriptExporter.speakerLabel(for: segment, in: session, speakerNames: [:])
        return "[\(Self.clock(segment.start.seconds))] \(speaker): \(segment.text)"
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
