#if arch(arm64)
import AppKit
import FluidAudio
import NaturalLanguage

/// Parakeet v3 emits the same ID for out-of-vocabulary letters and punctuation.
/// Only infer a missing Russian letter when the loaded vocabulary lacks exactly one
/// case pair and the completed word passes the system spelling check.
nonisolated struct ParakeetUnknownTokenDecoder {
    private static let locale = Locale(identifier: "ru")
    static let unknown = "<unk>"
    private let unknownID: Int
    private let alphabet: CharacterSet
    private let letter: String

    init?(vocabulary: [Int: String]) {
        guard let id = vocabulary.first(where: { $0.value == Self.unknown })?.key,
              let alphabet = Self.locale.exemplarCharacterSet else { return nil }
        let missing = alphabet.subtracting(CharacterSet(charactersIn: vocabulary.values.joined()))
        guard !missing.isEmpty,
              let scalar = (0...0xffff).lazy.compactMap(Unicode.Scalar.init).first(where: missing.contains) else { return nil }
        let letter = String(scalar).lowercased()
        guard missing == CharacterSet(charactersIn: letter + letter.uppercased()) else { return nil }
        self.unknownID = id
        self.alphabet = alphabet
        self.letter = letter
    }

    @concurrent func decode(_ result: ASRResult) async -> ASRResult {
        // Never reconstruct text that vocabulary rescoring has already changed.
        guard var tokens = result.tokenTimings,
              tokens.map(\.token).joined().trimmingCharacters(in: .whitespaces) == result.text else { return result }
        let indices = tokens.indices.filter { tokens[$0].tokenId == self.unknownID && tokens[$0].token == Self.unknown }
        let parts = result.text.components(separatedBy: Self.unknown)
        guard !indices.isEmpty, indices.count == parts.count - 1 else { return result }

        var replacements = [Int: String]()
        for i in indices.indices where self.completesWord(left: parts[i], right: parts[i + 1]) {
            replacements[i] = self.letter
        }
        self.restoreQuotes(in: parts, replacements: &replacements)
        guard !replacements.isEmpty else { return result }
        for (offset, piece) in replacements {
            let index = indices[offset]
            let old = tokens[index]
            tokens[index] = TokenTiming(
                token: piece,
                tokenId: old.tokenId,
                startTime: old.startTime,
                endTime: old.endTime,
                confidence: old.confidence
            )
        }
        let text = tokens.map(\.token).joined().trimmingCharacters(in: .whitespaces)
        guard self.isRussian(text) else { return result }
        return ASRResult(
            text: text,
            confidence: result.confidence,
            duration: result.duration,
            processingTime: result.processingTime,
            tokenTimings: tokens,
            performanceMetrics: result.performanceMetrics,
            ctcDetectedTerms: result.ctcDetectedTerms,
            ctcAppliedTerms: result.ctcAppliedTerms
        )
    }

    private enum QuoteEnding {
        case delimiter
        case singleWordTitle
        case titleBeforeClause
        case wordFinalLetter
    }

    private func restoreQuotes(in parts: [String], replacements: inout [Int: String]) {
        guard let begin = Self.locale.quotationBeginDelimiter, let end = Self.locale.quotationEndDelimiter else { return }
        var opening: Int?
        var closing: (index: Int, kind: QuoteEnding)?

        func finishPair() {
            defer {
                opening = nil
                closing = nil
            }
            guard let start = opening, let pending = closing else { return }
            let stop = pending.index
            replacements[start] = begin + (replacements[start]?.uppercased() ?? "")
            replacements[stop] = pending.kind == .delimiter ? end : self.letter + end
            if parts[start + 1].isEmpty {
                replacements[start + 1] = replacements[start + 1]?.uppercased()
            }
        }

        for i in parts.indices.dropLast() {
            let left = parts[i]
            let right = parts[i + 1]
            // A period inside an abbreviation (e.g. "5 ч. вечера" or "г. Москве")
            // does not separate the opening and closing tokens.
            if opening != nil, left.range(of: #"\n|[!?]\s|(?<!\s\p{L})\.\s+(?=\p{Lu}|\p{N}|$)"#, options: .regularExpression) != nil {
                finishPair()
            }
            // A following verb favors a short title, but in direct speech
            // it can belong to the quote ("Он сказал: «Всё будет хорошо…»").
            if closing?.kind == .singleWordTitle, replacements[i] != nil, let start = opening,
               !Self.introducesDirectSpeech(parts[start]), Self.lexicalClasses(in: left).contains(.verb)
            {
                closing?.kind = .titleBeforeClause
            }
            let startsWord = right.first?.isLetter == true || right.first?.isNumber == true
            let atBoundary = i == 0 && left.isEmpty || left.last?.isWhitespace == true
            let afterPunctuation = left.last?.isPunctuation == true && startsWord
            if atBoundary && (startsWord || right.isEmpty) || afterPunctuation {
                if let pending = closing, replacements[i] != nil {
                    switch pending.kind {
                    case .wordFinalLetter:
                        closing = nil
                        continue
                    case .singleWordTitle, .titleBeforeClause:
                        // Keep the title ending as a fallback. An explicit closer
                        // can still extend the quote across both restored letters.
                        guard i == pending.index + 1, Self.separatesTitles(left) else { continue }
                    case .delimiter:
                        break
                    }
                }
                if closing != nil { finishPair() }
                if let start = opening, replacements[i] != nil {
                    // Only a tentative letter can yield to a later merged opener.
                    guard replacements[start] != nil, afterPunctuation || Self.startsNewClause(left, after: parts[start]) else { continue }
                }
                opening = i
                continue
            }
            let endsWord = left.last?.isLetter == true || left.last?.isNumber == true || left.last?.isPunctuation == true
            guard let start = opening,
                  endsWord || left.isEmpty && replacements[i - 1] != nil,
                  right.isEmpty || right.first?.isWhitespace == true || right.first?.isPunctuation == true else { continue }

            // SentencePiece can merge a quote and a letter. Keep a possible
            // merged ending pending in case a separate closing token follows.
            if replacements[i] == nil {
                closing = (i, .delimiter)
                finishPair()
            } else if replacements[start] == nil, closing?.kind != .delimiter, closing?.kind != .titleBeforeClause,
                      closing == nil || right.isEmpty || right.first?.isPunctuation == true
            {
                if i == start + 1, left.first?.isLowercase == true, self.isRussianWord(left) {
                    closing = (i, .delimiter)
                } else if i == start + 1, left.first?.isUppercase == true, left.allSatisfy(\.isLetter) {
                    closing = (i, .singleWordTitle)
                } else {
                    closing = (i, .wordFinalLetter)
                }
            }
        }
        finishPair()
    }

    private static func introducesDirectSpeech(_ prefix: String) -> Bool {
        let text = prefix.trimmingCharacters(in: .whitespaces)
        guard text.last == ":", let word = text.dropLast().split(whereSeparator: \.isWhitespace).last else { return false }
        return Self.lexicalClasses(in: word.lowercased()) == [.verb]
    }

    private static func startsNewClause(_ text: String, after prefix: String) -> Bool {
        // Skip the previous word's suffix. A verb alone can connect two
        // words in one title (e.g. "Ёжик увидел ёлку").
        let gap = text.drop(while: \.isLetter)
        let words = gap.split(whereSeparator: { !$0.isLetter })
        guard words.count >= 2 else { return false }
        // Check the leading pair separately because a trailing noun can
        // obscure the verb's tag in phrases like "и включил фильм".
        let pair = Self.lexicalClasses(in: words.prefix(2).joined(separator: " "))
        if gap.first?.isPunctuation == true || pair.first == .conjunction {
            return pair.contains(.verb) || (words.count > 2 && Self.lexicalClasses(in: String(gap)).contains(.verb))
        }
        // In "про ёлку сняли фильм" the preposition ties the first
        // candidate to the preceding text. A verb and noun alone can
        // still be part of a title ("Ёжик увидел ночью ёлку").
        guard words.count == 2, pair.last == .noun,
              let previous = prefix.split(whereSeparator: \.isWhitespace).last,
              Self.lexicalClasses(in: previous.lowercased()) == [.preposition] else { return false }
        return Self.lexicalClasses(in: String(words[0])) == [.verb]
    }

    private static func separatesTitles(_ separator: String) -> Bool {
        let text = separator.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        if text.allSatisfy(\.isPunctuation) { return true }
        return text.allSatisfy(\.isLetter) && Self.lexicalClasses(in: text).contains(.conjunction)
    }

    private static func lexicalClasses(in text: String) -> [NLTag] {
        guard text.contains(where: \.isLetter) else { return [] }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.russian, range: range)
        return tagger.tags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]).compactMap(\.0)
    }

    private func isRussian(_ text: String) -> Bool {
        if NLLanguageRecognizer.dominantLanguage(for: text) == .russian { return true }
        // Language detection often misclassifies isolated titles. Limit the
        // spelling fallback to short phrases and require every word to match.
        let words = text.split(whereSeparator: { !$0.isLetter })
        return (1...3).contains(words.count) && words.allSatisfy { self.isRussianWord(String($0)) }
    }

    private func completesWord(left: String, right: String) -> Bool {
        let prefix = left.reversed().prefix(while: \.isLetter).reversed()
        let suffix = right.prefix(while: \.isLetter)
        guard !prefix.isEmpty || !suffix.isEmpty, suffix.first?.isUppercase != true else { return false }
        return self.isRussianWord(String(prefix) + self.letter + suffix)
    }

    private func isRussianWord(_ word: String) -> Bool {
        guard word.unicodeScalars.allSatisfy(self.alphabet.contains) else { return false }
        let checker = NSSpellChecker.shared
        return checker.availableLanguages.contains(Self.locale.identifier) && checker.checkSpelling(
            of: word.lowercased(),
            startingAt: 0,
            language: Self.locale.identifier,
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        ).location == NSNotFound
    }
}
#endif
