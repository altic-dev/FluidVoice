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

/// Rich meeting metadata passed to title generation so ad-hoc or generically titled calls receive
/// Granola-quality titles with client, folder, and participant context.
nonisolated struct MeetingTitleContext: Equatable {
    var attendees: [String]
    var domains: [String]
    var folderNames: [String]
    var calendarTitle: String?
    var transcriptLines: [String]
}

extension MeetingSession {
    /// Nobody has named this meeting yet: not the user, a non-generic calendar event, or an earlier generated title.
    /// Generic calendar placeholders like "Meeting" or "Zoom Meeting" still qualify for AI naming while preserving `calendarTitle`.
    nonisolated var canTakeGeneratedTitle: Bool {
        guard self.generatedTitle == nil else { return false }
        if let link = self.calendarLink {
            guard self.title == link.event.title,
                  MeetingTitleGeneration.isGenericCalendarTitle(link.event.title)
            else { return false }
            return true
        }
        return self.defaultTitleBase != nil
    }

    /// A calendar event may still replace this title, as it replaces an automatic one.
    nonisolated var isShowingGeneratedTitle: Bool {
        self.generatedTitle.map { $0.title == self.title } ?? false
    }

    /// The automatic name a new recording like this one starts from.
    nonisolated var automaticTitleBase: String? {
        self.defaultTitleBase ?? (self.isShowingGeneratedTitle ? self.generatedTitle?.replacedTitleBase : nil)
    }

    /// Swaps the name the way a calendar link does, keeping the automatic or generic calendar name so it can come back.
    @discardableResult
    nonisolated mutating func applyGeneratedTitle(_ title: String) -> Bool {
        guard self.canTakeGeneratedTitle else { return false }
        if let link = self.calendarLink {
            if self.calendarTitle == nil {
                self.calendarTitle = link.event.title
            }
            self.generatedTitle = MeetingGeneratedTitle(
                title: title,
                replacedTitle: self.title,
                replacedTitleBase: link.event.title
            )
            self.title = title
            self.defaultTitleBase = nil
            self.updatedAt = Date()
            return true
        }
        guard let base = self.defaultTitleBase else { return false }
        self.generatedTitle = MeetingGeneratedTitle(title: title, replacedTitle: self.title, replacedTitleBase: base)
        self.title = title
        self.defaultTitleBase = nil
        self.updatedAt = Date()
        return true
    }
}

/// Returns the model's raw reply for these transcript lines, or throws when it cannot make one.
typealias MeetingTitleGenerator = @Sendable (_ transcriptLines: [String]) async throws -> String

/// Returns the model's raw reply given full participant/client/folder + transcript context.
typealias MeetingTitleContextGenerator = @Sendable (_ context: MeetingTitleContext) async throws -> String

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
    /// Granola-style descriptive titles allow up to 10 substantive words and 80 characters.
    static let maximumWords = 10
    static let maximumCharacters = 80
    static let timeout: Duration = .seconds(30)

    /// Generic calendar invite titles that should be upgraded from transcript + attendee context.
    private static let genericCalendarTitles: Set<String> = [
        "meeting",
        "new meeting",
        "untitled",
        "untitled meeting",
        "call",
        "quick call",
        "phone call",
        "video call",
        "zoom meeting",
        "google meet",
        "teams meeting",
        "microsoft teams meeting",
        "webex meeting",
        "sync",
        "quick sync",
        "catch up",
        "catchup",
        "chat",
        "quick chat",
        "check in",
        "checkin",
        "audio recording",
        "recording",
        "busy",
        "hold",
    ]

    /// Generic speaker placeholder names excluded when building attendee context.
    private static let genericSpeakerPrefixes: [String] = [
        "speaker ", "unknown", "system audio", "microphone", "you", "me", "participant ", "caller ",
    ]

    private static let minorTitleCaseWords: Set<String> = [
        "a", "an", "and", "as", "at", "but", "by", "for", "from", "in", "nor",
        "of", "on", "or", "per", "the", "to", "vs", "via", "with",
    ]

    private static let preservedAcronyms: Set<String> = [
        "ai", "api", "aws", "b2b", "b2c", "ceo", "cfo", "cli", "crm", "cto", "erp",
        "gpu", "hipaa", "hr", "id", "ip", "it", "kpi", "llm", "mcp", "msa", "mvp",
        "nda", "ocr", "pdf", "poc", "pr", "qa", "qc", "rag", "roi", "rvt",
        "sdk", "sla", "sow", "sql", "sso", "svg", "ui", "url", "ux", "vc", "vp",
        "q1", "q2", "q3", "q4",
    ]

    /// True for placeholder invite titles like "Meeting" or "Zoom Meeting" that lack real topic context.
    static func isGenericCalendarTitle(_ title: String) -> Bool {
        let normalized = title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !normalized.isEmpty else { return true }
        return Self.genericCalendarTitles.contains(normalized)
    }

    /// Builds rich attendee, domain, client/folder, and transcript context for Granola-style naming.
    static func promptContext(for session: MeetingSession, folders: [MeetingFolder] = []) -> MeetingTitleContext {
        var attendeeNames: [String] = []
        var seenNames = Set<String>()

        func appendAttendee(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let lower = trimmed.lowercased()
            guard !Self.genericSpeakerPrefixes.contains(where: { lower == $0.trimmingCharacters(in: .whitespaces) || lower.hasPrefix($0) }) else {
                return
            }
            if seenNames.insert(lower).inserted {
                attendeeNames.append(trimmed)
            }
        }

        if let event = session.calendarLink?.event {
            for attendee in event.attendees where attendee.response != .declined {
                appendAttendee(attendee.displayName)
            }
        }
        for speaker in session.activeSpeakers {
            appendAttendee(speaker.displayName)
        }

        var domains: [String] = []
        var seenDomains = Set<String>()
        if let event = session.calendarLink?.event {
            for domain in event.attendees.compactMap(\.emailDomain) {
                let lower = domain.lowercased()
                if !MeetingFolderMatcher.ignoredEmailDomains.contains(lower), seenDomains.insert(lower).inserted {
                    domains.append(lower)
                }
            }
        }

        var folderNames: [String] = session.folderNames ?? []
        if folderNames.isEmpty, !folders.isEmpty {
            let matched = MeetingFolderMatcher.matchFolders(
                title: session.displayTitle,
                calendarTitle: session.calendarTitle ?? session.calendarLink?.event.title,
                attendeeDomains: domains,
                in: folders
            )
            folderNames = matched.map(\.name)
        }

        return MeetingTitleContext(
            attendees: attendeeNames,
            domains: domains,
            folderNames: folderNames,
            calendarTitle: session.calendarTitle ?? session.calendarLink?.event.title,
            transcriptLines: Self.transcriptLines(of: session)
        )
    }

    /// Formats the structured user prompt combining people, company domains, client/folder, and transcript excerpt.
    static func formatPrompt(context: MeetingTitleContext, excerptCharacterBudget: Int) -> String {
        var headerLines: [String] = []
        if !context.folderNames.isEmpty {
            headerLines.append("Client / Folder: \(context.folderNames.joined(separator: ", "))")
        }
        if !context.attendees.isEmpty {
            headerLines.append("Attendees / Speakers: \(context.attendees.joined(separator: ", "))")
        }
        if !context.domains.isEmpty {
            headerLines.append("Company Domains: \(context.domains.joined(separator: ", "))")
        }
        if let calendarTitle = context.calendarTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !calendarTitle.isEmpty,
           !Self.isGenericCalendarTitle(calendarTitle)
        {
            headerLines.append("Calendar Title: \(calendarTitle)")
        }
        let headerBlock = headerLines.isEmpty ? "" : (headerLines.joined(separator: "\n") + "\n\n")
        let excerptBudget = max(200, excerptCharacterBudget - headerBlock.count)
        let excerpt = Self.excerpt(context.transcriptLines, characterBudget: excerptBudget)
        return headerBlock + "Transcript excerpt:\n" + excerpt
    }

    /// Runs off the main actor using a simple transcript-lines generator (kept for tests & backward compatibility).
    @concurrent static func title(
        for session: MeetingSession,
        generate: @escaping MeetingTitleGenerator,
        timeout: Duration = Self.timeout
    ) async -> Outcome {
        let lines = self.transcriptLines(of: session)
        guard self.hasEnoughWords(lines) else { return .tooShort }
        let replacing = session.defaultTitleBase ?? session.calendarLink?.event.title
        do {
            let reply = try await self.withDeadline(timeout) { try await generate(lines) }
            guard let title = self.cleaned(reply, replacing: replacing) else {
                return .failed("unusable reply")
            }
            return .titled(title)
        } catch Failure.unavailable {
            return .unavailable
        } catch {
            return .failed(String(describing: error).prefix { $0 != "(" }.description)
        }
    }

    /// Runs off the main actor using full Granola-style attendee, domain, folder, and transcript context.
    @concurrent static func title(
        for session: MeetingSession,
        folders: [MeetingFolder] = [],
        generateContext: @escaping MeetingTitleContextGenerator,
        timeout: Duration = Self.timeout
    ) async -> Outcome {
        let context = Self.promptContext(for: session, folders: folders)
        guard self.hasEnoughWords(context.transcriptLines) else { return .tooShort }
        let replacing = session.defaultTitleBase ?? session.calendarLink?.event.title
        do {
            let reply = try await self.withDeadline(timeout) { try await generateContext(context) }
            guard let title = self.cleaned(reply, replacing: replacing, normalizeTitleCase: true) else {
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

    /// Converts lowercase or sentence-case titles into clean Granola-style Title Case while
    /// preserving brand camelCase (`FluidVoice`, `SwiftUI`) and acronyms (`SOW`, `API`, `QA`).
    static func toTitleCase(_ raw: String) -> String {
        let tokens = raw.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return raw }

        let separatorTokens: Set = ["—", "–", "-", ":", "|", "/", "&"]
        var result: [String] = []
        result.reserveCapacity(tokens.count)

        for (index, token) in tokens.enumerated() {
            if separatorTokens.contains(token) {
                result.append(token)
                continue
            }
            let isEdge = index == 0
                || index == tokens.count - 1
                || (index > 0 && ["—", "–", "-", ":", "|", "/"].contains(tokens[index - 1]))
            result.append(Self.titleCaseToken(token, forceCapitalize: isEdge))
        }
        return result.joined(separator: " ")
    }

    private static func titleCaseToken(_ token: String, forceCapitalize: Bool) -> String {
        // Handle hyphenated compounds like "follow-up" or "check-in" part by part.
        if token.contains("-"), !token.hasPrefix("-"), !token.hasSuffix("-") {
            let parts = token.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            return parts.enumerated().map { idx, part in
                Self.titleCaseSingleWord(part, forceCapitalize: forceCapitalize || idx == 0)
            }.joined(separator: "-")
        }
        return self.titleCaseSingleWord(token, forceCapitalize: forceCapitalize)
    }

    private static func titleCaseSingleWord(_ token: String, forceCapitalize: Bool) -> String {
        guard !token.isEmpty else { return token }
        let scalars = Array(token.unicodeScalars)
        guard let firstLetterIdx = scalars.firstIndex(where: { CharacterSet.alphanumerics.contains($0) }),
              let lastLetterIdx = scalars.lastIndex(where: { CharacterSet.alphanumerics.contains($0) })
        else {
            return token
        }

        let leading = String(String.UnicodeScalarView(scalars[..<firstLetterIdx]))
        let core = String(String.UnicodeScalarView(scalars[firstLetterIdx...lastLetterIdx]))
        let trailing = String(String.UnicodeScalarView(scalars[(lastLetterIdx + 1)...]))
        let lowerCore = core.lowercased()

        // Preserve known acronyms (e.g., SOW, API, QC, Q3).
        if Self.preservedAcronyms.contains(lowerCore) {
            return leading + lowerCore.uppercased() + trailing
        }
        // Preserve already-uppercase short acronyms (2–5 chars) like "API" or "SwiftUI"-style camelCase.
        let hasInteriorUppercase = core.dropFirst().contains { $0.isUppercase }
        if hasInteriorUppercase {
            return token
        }
        if !forceCapitalize, Self.minorTitleCaseWords.contains(lowerCore) {
            return leading + lowerCore + trailing
        }
        let capitalized = core.prefix(1).uppercased() + core.dropFirst().lowercased()
        return leading + capitalized + trailing
    }

    /// Counts substantive words (ignoring standalone connectors like `—`, `&`, `–`, `-`, `/`, `|`).
    static func substantiveWordCount(_ text: String) -> Int {
        text.split(separator: " ").filter { token in
            token.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        }.count
    }

    /// One line, no label, quotes or trailing period, at most `maximumWords` words and `maximumCharacters` chars.
    static func cleaned(
        _ reply: String,
        replacing defaultTitle: String?,
        normalizeTitleCase: Bool = false
    ) -> String? {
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
        guard !line.isEmpty, Self.substantiveWordCount(line) <= self.maximumWords else { return nil }
        if line.count > self.maximumCharacters {
            let limit = line.index(line.startIndex, offsetBy: self.maximumCharacters)
            let cut = line[..<limit].lastIndex(of: " ").map { line[..<$0] } ?? line[..<limit]
            line = String(cut).trimmingCharacters(in: CharacterSet(charactersIn: ",;:-–—").union(.whitespaces))
        }
        if let defaultTitle, line.compare(defaultTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            return nil
        }
        guard !line.isEmpty else { return nil }
        // Automatically upgrade all-lowercase replies (e.g., "portal migration tasks") or whenever Title Case is requested.
        let hasAnyUppercase = line.contains { $0.isUppercase }
        if normalizeTitleCase || !hasAnyUppercase {
            line = Self.toTitleCase(line)
        }
        return line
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
        let context = MeetingTitleContext(
            attendees: [],
            domains: [],
            folderNames: [],
            calendarTitle: nil,
            transcriptLines: lines
        )
        return try await Self.generateWithContext(context)
    }

    static let generateWithContext: MeetingTitleContextGenerator = { context in
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return try await Self.respond(to: context)
        }
        #endif
        throw MeetingTitleGeneration.Failure.unavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
extension AppleIntelligenceMeetingTitler {
    private nonisolated static let instructions = """
    You name recordings in a list of meetings like Granola. Read the context (client/folder, attendees, company domains) \
    and transcript excerpt, then reply with one crisp, descriptive title in Title Case (up to 10 words, max 80 characters). \
    When a client, project, or key pair of participants is clear, include them before an em-dash, e.g. \
    "Acme Corp — Q4 Portal Migration & API Rollout" or "Alex & Jordan — Weekly Engineering Sync". \
    Ignore greetings and small talk. Do not start with "Meeting" or "Call". Reply with the title only: no quotes, no period.
    """

    /// About 2,000 tokens covers the opening and several passages. More context adds latency, not a better title.
    private nonisolated static let excerptTokenLimit = 2000
    private nonisolated static let replyTokenLimit = 40
    /// Room for the prompt's own wrapping that the excerpt count does not include.
    private nonisolated static let promptOverheadTokens = 96

    private nonisolated static func respond(to context: MeetingTitleContext) async throws -> String {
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
                let prompt = MeetingTitleGeneration.formatPrompt(
                    context: context,
                    excerptCharacterBudget: limit * charactersPerToken
                )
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
        var budget = limit * 4
        while budget > 0 {
            let prompt = MeetingTitleGeneration.formatPrompt(context: context, excerptCharacterBudget: budget)
            let tokens = try await model.tokenCount(for: prompt)
            if tokens <= limit {
                return try await self.reply(to: prompt, model: model, instructions: instructions)
            }
            let next = budget * limit / max(tokens + 1, 1)
            budget = next < budget ? next : budget - 1
        }
        throw MeetingTitleGeneration.Failure.transcriptTooLong
    }

    private nonisolated static func reply(
        to prompt: String,
        model: SystemLanguageModel,
        instructions: Instructions
    ) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let response = try await session.respond(
            to: prompt,
            options: GenerationOptions(sampling: .greedy, maximumResponseTokens: self.replyTokenLimit)
        )
        return response.content
    }
}
#endif
