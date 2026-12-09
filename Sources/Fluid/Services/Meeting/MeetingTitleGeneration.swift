import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// A title written from the transcript, and the automatic name it replaced.
nonisolated struct MeetingGeneratedTitle: Codable, Equatable {
    var title: String
    var replacedTitle: String
    var replacedTitleBase: String
}

extension MeetingSession {
    /// Nobody has named this meeting yet: not the user, a calendar event, or an earlier generated title.
    nonisolated var canTakeGeneratedTitle: Bool {
        self.defaultTitleBase != nil && self.calendarLink == nil && self.generatedTitle == nil
    }

    /// A calendar event may still replace this title, as it replaces an automatic one.
    nonisolated var isShowingGeneratedTitle: Bool {
        self.generatedTitle.map { $0.title == self.title } ?? false
    }

    /// The automatic name a new recording like this one starts from.
    nonisolated var automaticTitleBase: String? {
        self.defaultTitleBase ?? (self.isShowingGeneratedTitle ? self.generatedTitle?.replacedTitleBase : nil)
    }

    /// Swaps the name the way a calendar link does, keeping the automatic name so it can come back.
    @discardableResult
    nonisolated mutating func applyGeneratedTitle(_ title: String) -> Bool {
        guard self.canTakeGeneratedTitle, let base = self.defaultTitleBase else { return false }
        self.generatedTitle = MeetingGeneratedTitle(title: title, replacedTitle: self.title, replacedTitleBase: base)
        self.title = title
        self.defaultTitleBase = nil
        self.updatedAt = Date()
        return true
    }
}

/// Returns the model's raw reply for these transcript lines, or throws when it cannot make one.
typealias MeetingTitleGenerator = @Sendable (_ transcriptLines: [String]) async throws -> String

nonisolated enum MeetingTitleGeneration {
    enum Failure: Error {
        case unavailable, timedOut, transcriptTooLong, unusableReply
    }

    enum Outcome: Equatable {
        case titled(String)
        /// Too few words to say what the meeting was about.
        case tooShort
        /// No model on this Mac: older macOS, Apple Intelligence off, or still downloading.
        case unavailable
        /// The reason is safe to log: it never contains meeting text.
        case failed(String)
    }

    /// Fewer words than this give the model nothing to name.
    static let minimumWords = 40
    /// The prompt asks for 3 to 6 words. A longer reply is a sentence, not a title.
    static let maximumWords = 7
    static let maximumCharacters = 60
    static let timeout: Duration = .seconds(30)

    /// Runs off the main actor. Any failure is a skip, so the meeting keeps its automatic name.
    @concurrent static func title(
        for session: MeetingSession,
        generate: @escaping MeetingTitleGenerator,
        timeout: Duration = Self.timeout
    ) async -> Outcome {
        let lines = self.transcriptLines(of: session)
        guard self.hasEnoughWords(lines) else { return .tooShort }
        do {
            let reply = try await self.withDeadline(timeout) { try await generate(lines) }
            guard let title = self.cleaned(reply, replacing: session.defaultTitleBase) else {
                return .failed("unusable reply")
            }
            return .titled(title)
        } catch Failure.unavailable {
            return .unavailable
        } catch {
            return .failed(String(describing: error).prefix { $0 != "(" }.description)
        }
    }

    /// Spoken text in time order. Echoed copies of the other side are left out, as in summaries.
    static func transcriptLines(of session: MeetingSession) -> [String] {
        session.transcriptSegments.filter { !$0.isEcho }
            .sorted { $0.start.seconds < $1.start.seconds }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func hasEnoughWords(_ lines: [String]) -> Bool {
        var count = 0
        for line in lines {
            line.enumerateSubstrings(in: line.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, stop in
                count += 1
                if count >= Self.minimumWords { stop = true }
            }
            if count >= Self.minimumWords { return true }
        }
        return false
    }

    /// The opening usually says what the meeting is for; evenly spaced passages from the rest
    /// catch the main topic when it opens with small talk. "…" marks the skipped parts.
    static func excerpt(_ lines: [String], characterBudget: Int, passages: Int = 4) -> String {
        let total = lines.reduce(0) { $0 + $1.count + 1 }
        guard total > characterBudget, characterBudget > 0, passages > 0 else { return lines.joined(separator: "\n") }
        let openingBudget = characterBudget * 2 / 5
        let passageBudget = (characterBudget - openingBudget) / passages
        // A long monologue can be one segment; split it so it cannot fill a whole part.
        let lines = self.pieces(lines, maximumLength: max(1, passageBudget - 1))
        let opening = self.take(lines, from: 0, budget: openingBudget)
        var parts = [opening.text]
        let rest = opening.next..<lines.count
        var earliest = opening.next
        for index in 0..<passages where !rest.isEmpty {
            // Each passage starts at the middle of its share of the rest.
            let start = max(earliest, rest.lowerBound + rest.count * (2 * index + 1) / (2 * passages))
            guard start < lines.count else { break }
            let passage = self.take(lines, from: start, budget: passageBudget)
            parts.append(passage.text)
            earliest = passage.next
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n…\n")
    }

    private static func pieces(_ lines: [String], maximumLength: Int) -> [String] {
        lines.flatMap { line -> [String] in
            var pieces: [String] = []
            var rest = Substring(line)
            while rest.count > maximumLength {
                let limit = rest.index(rest.startIndex, offsetBy: maximumLength)
                let space = rest[..<limit].lastIndex(of: " ").flatMap { $0 > rest.startIndex ? $0 : nil }
                let cut = space ?? limit
                pieces.append(String(rest[..<cut]))
                rest = rest[cut...].drop { $0 == " " }
            }
            if !rest.isEmpty { pieces.append(String(rest)) }
            return pieces
        }
    }

    private static func take(_ lines: [String], from start: Int, budget: Int) -> (text: String, next: Int) {
        var taken: [String] = []
        var used = 0
        var index = start
        while index < lines.count {
            let line = lines[index]
            if used + line.count + 1 > budget {
                // A single segment longer than the whole budget still contributes its start.
                if taken.isEmpty { taken.append(String(line.prefix(max(0, budget - 1)))); index += 1 }
                break
            }
            taken.append(line)
            used += line.count + 1
            index += 1
        }
        return (taken.joined(separator: "\n"), index)
    }

    /// One line, no label, quotes or trailing period, at most `maximumCharacters` cut at a word.
    static func cleaned(_ reply: String, replacing defaultTitle: String?) -> String? {
        var line = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if let colon = line.firstIndex(of: ":"),
           line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "title"
        {
            line = String(line[line.index(after: colon)...])
        }
        let markup = CharacterSet(charactersIn: "*_#`").union(.whitespaces)
        let quotePairs: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("«", "»"), ("「", "」"), ("『", "』")]
        var changed = true
        while changed {
            changed = false
            let trimmed = line.trimmingCharacters(in: markup)
            if trimmed != line { line = trimmed; changed = true }
            if let first = line.first, let last = line.last, line.count >= 2,
               quotePairs.contains(where: { $0 == (first, last) })
            {
                line = String(line.dropFirst().dropLast())
                changed = true
            }
            while let last = line.last, ".。．…,;:，；：".contains(last) {
                line.removeLast()
                changed = true
            }
        }
        line = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, line.split(separator: " ").count <= self.maximumWords else { return nil }
        if line.count > self.maximumCharacters {
            let limit = line.index(line.startIndex, offsetBy: self.maximumCharacters)
            let cut = line[..<limit].lastIndex(of: " ").map { line[..<$0] } ?? line[..<limit]
            line = String(cut).trimmingCharacters(in: CharacterSet(charactersIn: ",;:-–—").union(.whitespaces))
        }
        if let defaultTitle, line.compare(defaultTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return nil
        }
        return line.isEmpty ? nil : line
    }

    /// Cancels the work at the deadline. Like the app's other deadlines, it joins the work before returning.
    private static func withDeadline<T: Sendable>(
        _ timeout: Duration,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw Failure.timedOut }
            return result
        }
    }
}

/// Why a title the user asked for was not made.
nonisolated enum MeetingTitleRequestError: LocalizedError, Equatable {
    case tooShort, unavailable, failed

    var errorDescription: String? {
        switch self {
        case .tooShort: "This meeting is too short to name."
        case .unavailable: "Turn on Apple Intelligence in System Settings to name meetings."
        case .failed: "Couldn't make a title. Try again."
        }
    }
}

// MARK: - Apple Intelligence

/// Apple's on-device model: free, nothing to download, and the transcript never leaves the Mac.
/// It exists from macOS 26; on macOS 15 meetings keep their automatic names.
nonisolated enum AppleIntelligenceMeetingTitler {
    /// This macOS has the model. Apple Intelligence may still be off; asking then explains how to turn it on.
    static var isSupported: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    static let generate: MeetingTitleGenerator = { lines in
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await Self.respond(to: lines)
        }
        #endif
        throw MeetingTitleGeneration.Failure.unavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
extension AppleIntelligenceMeetingTitler {
    private nonisolated static let instructions = """
    You name recordings in a list of meetings. Read the transcript excerpt and reply with a title of 3 to 6 words \
    that names the main topic discussed. Ignore greetings and small talk. Use sentence case and the language \
    of the transcript. Do not start with the word "Meeting". Reply with the title only: no quotes, no period.
    """

    /// About 2,000 tokens covers the opening and several passages. More context adds latency, not a better title.
    private nonisolated static let excerptTokenLimit = 2000
    private nonisolated static let replyTokenLimit = 32
    /// Room for the prompt's own wrapping that the excerpt count does not include.
    private nonisolated static let promptOverheadTokens = 64

    private nonisolated static func respond(to lines: [String]) async throws -> String {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard case .available = model.availability else { throw MeetingTitleGeneration.Failure.unavailable }
        let instructions = Instructions(self.instructions)
        guard #available(macOS 26.4, *) else {
            // Tokens can't be counted before macOS 26.4. Four characters a token fits most languages;
            // if the model says it doesn't fit, retry with the worst case of one token a character.
            let room = model.contextSize - self.instructions.count - self.replyTokenLimit - self.promptOverheadTokens
            let limit = min(self.excerptTokenLimit, room)
            guard limit > 0 else { throw MeetingTitleGeneration.Failure.transcriptTooLong }
            for charactersPerToken in [4, 1] {
                let prompt = "Transcript excerpt:\n"
                    + MeetingTitleGeneration.excerpt(lines, characterBudget: limit * charactersPerToken)
                do {
                    return try await self.reply(to: prompt, model: model, instructions: instructions)
                } catch LanguageModelSession.GenerationError.exceededContextWindowSize where charactersPerToken > 1 {
                    continue
                }
            }
            throw MeetingTitleGeneration.Failure.transcriptTooLong
        }
        let instructionTokens = try await model.tokenCount(for: instructions)
        let room = model.contextSize - instructionTokens - self.replyTokenLimit - self.promptOverheadTokens
        let limit = min(self.excerptTokenLimit, room)
        guard limit > 0 else { throw MeetingTitleGeneration.Failure.transcriptTooLong }
        // Start near four characters a token, then shrink to the measured count for other languages.
        var characterBudget = limit * 4
        for _ in 0..<4 {
            let prompt = "Transcript excerpt:\n" + MeetingTitleGeneration.excerpt(lines, characterBudget: characterBudget)
            let tokens = try await model.tokenCount(for: prompt)
            guard tokens > limit else { return try await self.reply(to: prompt, model: model, instructions: instructions) }
            characterBudget = characterBudget * limit / tokens * 9 / 10
        }
        throw MeetingTitleGeneration.Failure.transcriptTooLong
    }

    private nonisolated static func reply(
        to prompt: String,
        model: SystemLanguageModel,
        instructions: Instructions
    ) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: self.replyTokenLimit)
        return try await session.respond(to: prompt, options: options).content
    }
}
#endif
