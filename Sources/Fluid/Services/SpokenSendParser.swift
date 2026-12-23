import Combine
import Foundation

struct SpokenSendParseResult: Equatable {
    let text: String
    let shouldSend: Bool
}

/// Tracks whether streaming partials have armed the spoken send.
struct SpokenSendArmingState: Equatable {
    private(set) var armedText: String?

    var wasArmed: Bool {
        self.armedText != nil
    }

    mutating func reset() {
        self.armedText = nil
    }

    /// Returns whether this partial keeps the send armed. Only a live partial may
    /// disarm, so the final stop still knows the send was armed.
    mutating func update(partial: String, isEligible: Bool, phrase: String) -> Bool {
        guard isEligible else { return false }
        if SpokenSendParser.parse(partial, phrase: phrase, enabled: true).shouldSend {
            self.armedText = partial
            return true
        }
        if let armedText = self.armedText,
           SpokenSendParser.wordCount(partial) <= SpokenSendParser.wordCount(armedText)
        {
            return true
        }
        self.armedText = nil
        return false
    }
}

/// Decides when a spoken send may finish. The words decide: only new words cancel a send.
/// - It sends after a short quiet, once the newest live preview was made from audio taken after
///   the last voice heard. Any word said, however short, is then in that preview, so it either
///   cancels the send or the preview still ends in the phrase.
/// - Previews don't catch up: it gives up rather than send words it never saw, and that phrase
///   stays put aside until new words arrive or a new recording starts.
/// Only a voice clearly above the room counts, so a fan, a hum or typing never holds it back. The
/// room is learned for the whole recording. Not observed by SwiftUI, so ~94 level ticks a second
/// redraw nothing.
final class SpokenSendQuietGate {
    /// How far above the room, as a share of the voice's recent range, counts as speaking.
    static let speakingShare = 0.35

    private var voice = VoiceLevelResponse()
    private var lastSample: TimeInterval?
    private var listening: AnyCancellable?
    private(set) var lastVoiceAt: TimeInterval = 0
    /// When the audio behind the newest live preview was taken. Previews are published after
    /// decoding, so their arrival says nothing about which speech they contain.
    private(set) var lastPreviewCapturedAt: TimeInterval = 0
    /// How many words the running countdown was armed with.
    private(set) var armedWords = 0
    /// A phrase whose countdown gave up waiting for recognition, by its word count: identical
    /// previews must not start it again and again.
    private(set) var setAsideWords: Int?

    var isListening: Bool {
        self.listening != nil
    }

    /// Whether every voice heard so far is in a live preview, the phrase's own last sound included.
    var recognitionCaughtUp: Bool {
        self.lastPreviewCapturedAt >= self.lastVoiceAt
    }

    /// Whether a phrase armed with this many words may start a countdown.
    func mayCountDown(armedWords: Int) -> Bool {
        self.setAsideWords.map { armedWords > $0 } ?? true
    }

    /// A new recording: a new room.
    func restart(at time: TimeInterval) {
        self.voice.reset()
        self.lastSample = nil
        self.lastVoiceAt = time
        self.lastPreviewCapturedAt = time
        self.armedWords = 0
        self.setAsideWords = nil
    }

    func listen(to levels: AnyPublisher<CGFloat, Never>) {
        guard self.listening == nil else { return }
        self.listening = levels
            .receive(on: RunLoop.main)
            .sink { [weak self] level in
                self?.observe(Double(level), at: ProcessInfo.processInfo.systemUptime)
            }
    }

    func stopListening() {
        self.listening = nil
    }

    /// A countdown starts; the room learned so far stays.
    func beginCountdown(armedWords: Int) {
        self.armedWords = armedWords
    }

    /// Recognition never caught up: put this phrase aside until the message grows.
    func setAside(armedWords: Int) {
        self.setAsideWords = armedWords
    }

    func notePreview(capturedAt time: TimeInterval) {
        self.lastPreviewCapturedAt = max(self.lastPreviewCapturedAt, time)
    }

    func observe(_ level: Double, at time: TimeInterval) {
        let dt = self.lastSample.map { min(max(time - $0, 0), 0.25) } ?? 0
        self.lastSample = time
        if self.voice.shown(level, dt: dt) >= Self.speakingShare {
            self.lastVoiceAt = time
        }
    }

    func remainingQuiet(now: TimeInterval) -> TimeInterval {
        SpokenSendParser.remainingSilence(since: self.lastVoiceAt, now: now)
    }
}

enum SpokenSendParser {
    static let immediateStopRequiredSilenceDuration: TimeInterval = 0.35
    /// If live previews don't catch up with the voice by then (they arrive at least every second),
    /// the countdown gives up rather than send words it never saw.
    static let longestWaitForRecognition: TimeInterval = 4

    static func remainingSilence(since lastActivity: TimeInterval, now: TimeInterval) -> TimeInterval {
        max(0, self.immediateStopRequiredSilenceDuration - (now - lastActivity))
    }

    static func shouldStopImmediately(
        _ text: String,
        phrase: String,
        spokenSendEnabled: Bool,
        armedText: String? = nil
    ) -> Bool {
        self.isArmed(text, armedText: armedText, phrase: phrase, enabled: spokenSendEnabled)
    }

    static func canCompleteImmediateStop(
        _ text: String,
        phrase: String,
        spokenSendEnabled: Bool,
        quietDuration: TimeInterval,
        recognitionCaughtUp: Bool = true,
        armedText: String? = nil
    ) -> Bool {
        quietDuration >= self.immediateStopRequiredSilenceDuration && recognitionCaughtUp &&
            self.shouldStopImmediately(
                text,
                phrase: phrase,
                spokenSendEnabled: spokenSendEnabled,
                armedText: armedText
            )
    }

    /// Streaming partials re-decode the same audio every few hundred milliseconds, so the trailing
    /// phrase can flip between "send it", "sent it" and "send" without the speaker saying anything new.
    /// Once armed, stay armed while a later partial has no more words than the armed transcript.
    static func isArmed(_ text: String, armedText: String?, phrase: String, enabled: Bool) -> Bool {
        guard enabled else { return false }
        if self.parse(text, phrase: phrase, enabled: true).shouldSend {
            return true
        }
        guard let armedText else { return false }
        return self.wordCount(text) <= self.wordCount(armedText)
    }

    /// Like `parse`, but when the send was already armed from streaming partials it also accepts
    /// a final transcript whose trailing words are a near miss of the phrase, such as "sent it".
    static func parseArmed(_ text: String, phrase: String, enabled: Bool, wasArmed: Bool) -> SpokenSendParseResult {
        let strict = self.parse(text, phrase: phrase, enabled: enabled)
        guard enabled, wasArmed, !strict.shouldSend, strict.text == text else { return strict }

        let phraseWords = self.words(phrase)
        let textWords = self.words(text)
        guard !phraseWords.isEmpty else { return strict }

        let normalizedPhrase = phraseWords.map { self.normalizeWord($0.text) }.joined()
        // Very short phrases have no room for a near miss ("end" must not pass as "send").
        let tolerance = normalizedPhrase.count >= 5 ? max(1, normalizedPhrase.count / 5) : 0
        guard tolerance > 0 else { return strict }

        // The phrase may come back merged ("sendit") or split, so try every tail length up to the phrase length.
        for tailLength in stride(from: min(phraseWords.count, textWords.count), through: 1, by: -1) {
            let tail = textWords.suffix(tailLength)
            let precedingWord = textWords.dropLast(tailLength).last
            if precedingWord.map({ self.normalizeWord($0.text) }) == "literal" { continue }

            let normalizedTail = tail.map { self.normalizeWord($0.text) }.joined()
            guard normalizedTail.first == normalizedPhrase.first,
                  self.editDistance(normalizedTail, normalizedPhrase) <= tolerance,
                  let firstTailWord = tail.first
            else { continue }

            let prefix = String(text[..<firstTailWord.range.lowerBound])
            return SpokenSendParseResult(text: self.polishCommandPrefix(prefix), shouldSend: true)
        }
        return strict
    }

    static func parse(_ text: String, phrase: String, enabled: Bool) -> SpokenSendParseResult {
        guard enabled else {
            return SpokenSendParseResult(text: text, shouldSend: false)
        }

        let phraseWords = phrase
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !phraseWords.isEmpty else {
            return SpokenSendParseResult(text: text, shouldSend: false)
        }

        let phrasePattern = phraseWords
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: #"\s+"#)
        let trailingPunctuation = #"[\s\p{P}]*$"#

        if let literalRegex = try? NSRegularExpression(
            pattern: #"(?i)(?<![\p{L}\p{N}_])literal\s+("# + phrasePattern + #")"# + trailingPunctuation
        ), let match = literalRegex.firstMatch(
            in: text,
            range: NSRange(text.startIndex..., in: text)
        ), match.range.location != NSNotFound,
        let wholeRange = Range(match.range, in: text),
        let phraseRange = Range(match.range(at: 1), in: text) {
            var output = text
            output.replaceSubrange(wholeRange, with: text[phraseRange])
            return SpokenSendParseResult(text: output, shouldSend: false)
        }

        guard let commandRegex = try? NSRegularExpression(
            pattern: #"(?i)(?<![\p{L}\p{N}_])("# +
                phrasePattern +
                #")(?:[\s\p{P}]+"# +
                phrasePattern +
                #")*"# +
                trailingPunctuation
        ), let match = commandRegex.firstMatch(
            in: text,
            range: NSRange(text.startIndex..., in: text)
        ), match.range.location != NSNotFound,
        let commandRange = Range(match.range, in: text),
        let firstPhraseRange = Range(match.range(at: 1), in: text)
        else {
            return SpokenSendParseResult(text: text, shouldSend: false)
        }

        var commandPrefix = String(text[..<commandRange.lowerBound])
        if let literalPrefixRegex = try? NSRegularExpression(
            pattern: #"(?i)(?<![\p{L}\p{N}_])literal\s*$"#
        ), let literalMatch = literalPrefixRegex.firstMatch(
            in: commandPrefix,
            range: NSRange(commandPrefix.startIndex..., in: commandPrefix)
        ), let literalRange = Range(literalMatch.range, in: commandPrefix) {
            commandPrefix.replaceSubrange(literalRange, with: text[firstPhraseRange])
        }

        let cleaned = Self.polishCommandPrefix(commandPrefix)
        return SpokenSendParseResult(text: cleaned, shouldSend: true)
    }

    private struct Word {
        let text: Substring
        let range: Range<String.Index>
    }

    private static func words(_ text: String) -> [Word] {
        var words: [Word] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
            let word = text[start..<index]
            if word.contains(where: { $0.isLetter || $0.isNumber }) {
                words.append(Word(text: word, range: start..<index))
            }
        }
        return words
    }

    static func wordCount(_ text: String) -> Int {
        self.words(text).count
    }

    private static func normalizeWord<S: StringProtocol>(_ word: S) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1]
            current.reserveCapacity(b.count + 1)
            for (j, cb) in b.enumerated() {
                let substitution = previous[j] + (ca == cb ? 0 : 1)
                current.append(min(previous[j + 1] + 1, current[j] + 1, substitution))
            }
            previous = current
        }
        return previous[b.count]
    }

    private static func polishCommandPrefix(_ text: String) -> String {
        var polished = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = polished.last, [",", ";", ":", "-", "–", "—"].contains(last) {
            polished.removeLast()
            while polished.last?.isWhitespace == true {
                polished.removeLast()
            }
        }

        guard let last = polished.last else {
            return polished
        }
        if [".", "?", "!", "…"].contains(last) {
            return polished
        }
        return polished + "."
    }
}
