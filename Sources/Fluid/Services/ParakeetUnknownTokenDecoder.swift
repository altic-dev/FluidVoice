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

        var replacements = self.restoredLetters(in: parts)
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
        var introduction = [NLTag]()
        var directSpeech: Bool {
            introduction.contains(.verb)
        }
        var closing: (index: Int, kind: QuoteEnding)?
        var sentenceBreak = false

        func finishPair() {
            defer {
                opening = nil
                introduction = []
                closing = nil
                sentenceBreak = false
            }
            guard let start = opening, let pending = closing else { return }
            let stop = pending.index
            // "«ж»" and "«Ёж»" have identical IDs. Only prefer a lowercase
            // character when the preceding word explicitly names a letter.
            if stop == start + 1, parts[stop].count == 1,
               parts[stop].first?.isUppercase == true || Self.tags(in: parts[start], scheme: .lemma).last?.rawValue == "буква"
            {
                replacements[start] = begin
                replacements[stop] = end
                return
            }
            replacements[start] = begin + (replacements[start]?.uppercased() ?? "")
            replacements[stop] = pending.kind == .delimiter ? end : (replacements[stop] ?? "") + end
            if parts[start + 1].isEmpty {
                replacements[start + 1] = replacements[start + 1]?.uppercased()
            }
        }

        for i in parts.indices.dropLast() {
            let left = parts[i]
            let right = parts[i + 1]
            let atEnd = right.isEmpty || right.first?.isPunctuation == true
            let startsWord = right.first?.isLetter == true || right.first?.isNumber == true
            let atBoundary = i == 0 && left.isEmpty || left.last?.isWhitespace == true
            if left.contains("\n") { finishPair() }
            if replacements[i] != nil, startsWord {
                // A hyphen within a compound cannot move an existing opener.
                if opening != nil, left.unicodeScalars.last?.properties.generalCategory == .dashPunctuation,
                   left.dropLast().last?.isLetter == true { continue }
                if atBoundary, Self.startsSentence(after: left, restored: replacements[i - 1] != nil) {
                    replacements[i] = replacements[i]?.uppercased()
                    if directSpeech, closing == nil { continue }
                    sentenceBreak = opening != nil
                }
            }
            // In direct speech the next separate closing token can be several
            // words away. Skip intervening letters, but allow a new quoted title.
            if let start = opening, sentenceBreak || Self.containsSentenceBreak(left) {
                if directSpeech, replacements[i] != nil {
                    if replacements[start] == nil, closing == nil { continue }
                    sentenceBreak = true
                    if !atBoundary, !atEnd { continue }
                    // A question or exclamation mark precedes the closing
                    // quote. Otherwise a new title can start without a verb.
                    if i + 2 < parts.count, replacements[i + 1] == nil, right.last == "?" || right.last == "!" { continue }
                }
                let explicitEnd = replacements[i] == nil && (atEnd || right.first?.isWhitespace == true)
                if !directSpeech || !explicitEnd { finishPair() }
            }
            // A following verb favors a short title, but in direct speech
            // it can belong to the quote ("Он сказал: «Всё будет хорошо…»").
            if closing?.kind == .singleWordTitle, !directSpeech, replacements[i] != nil, Self.lexicalClasses(in: left).contains(.verb) {
                closing?.kind = .titleBeforeClause
            }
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
                        guard Self.separatesTitles(left) else { continue }
                        // A noun before the colon may be the listener. Keep
                        // a following predicate inside the same quotation.
                        if directSpeech, introduction.last != .noun || Self.lexicalClasses(in: right).contains(.verb) { continue }
                        if i > pending.index + 1 {
                            // A later word can end a multiword title ("«ВСЁ ЕЩЁ» и «ЁЛКИ»").
                            guard pending.kind == .singleWordTitle, replacements[i - 1] != nil,
                                  parts[i - 1].last?.isLetter == true, left.first?.isLetter != true else { continue }
                            closing = (i - 1, .wordFinalLetter)
                        }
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
                introduction = Self.introductionTags(left)
                continue
            }
            let endsWord = left.last?.isLetter == true || left.last?.isNumber == true || left.last?.isPunctuation == true
            guard let start = opening,
                  endsWord || left.isEmpty && replacements[i - 1] != nil,
                  atEnd || right.first?.isWhitespace == true else { continue }

            // SentencePiece can merge a quote and a letter. Require at least
            // one separate delimiter, since a colon can also introduce a list.
            if replacements[i] == nil {
                closing = (i, .delimiter)
                finishPair()
            } else if replacements[start] == nil,
                      closing?.kind != .delimiter, closing?.kind != .titleBeforeClause,
                      closing == nil || atEnd
            {
                if i == start + 1, self.isRussianWord(left),
                   left.first?.isLowercase == true || Self.lexicalClasses(in: left) == [.particle]
                {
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

    private static func containsSentenceBreak(_ text: String) -> Bool {
        // Exclude abbreviations such as "5 ч. вечера" and "г. Москве".
        text.range(of: #"[!?]\s|(?<!\s\p{L})\.\s+(?=\p{Lu}|\p{N})"#, options: .regularExpression) != nil
    }

    private static func startsSentence(after text: String, restored: Bool) -> Bool {
        // A short suffix of a restored word ("<unk>лку.") is not an abbreviation.
        if restored, text.drop(while: \.isLetter).trimmingCharacters(in: .whitespaces) == "." { return true }
        return text.range(of: #"(?:[!?]|\p{L}{4}\.)\s+$"#, options: .regularExpression) != nil
    }

    private static func introductionTags(_ prefix: String) -> [NLTag] {
        let text = prefix.trimmingCharacters(in: .whitespaces)
        guard text.last == ":", let clause = text.dropLast().split(whereSeparator: \.isPunctuation).last else { return [] }
        // Keep the colon as context for tagging the final word of the clause.
        return Self.lexicalClasses(in: String(clause) + ":")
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
            if words.count == 2 { return pair.contains(.verb) }
            let tags = Self.lexicalClasses(in: String(gap))
            // A conjunction may join two subjects inside a title or direct speech.
            if pair.first == .conjunction, tags.last == .verb,
               prefix.trimmingCharacters(in: .whitespaces).last == ":" || !Self.lexicalClasses(in: prefix).contains(.verb) { return false }
            return pair.contains(.verb) || tags.contains(.verb)
        }
        // In "про ёлку сняли фильм" the preposition ties the first
        // candidate to the preceding text. A verb and noun alone can
        // still be part of a title ("Ёжик увидел ночью ёлку").
        guard words.count == 2, pair.last == .noun,
              let previous = prefix.split(whereSeparator: \.isWhitespace).last,
              Self.lexicalClasses(in: String(previous)) == [.preposition] else { return false }
        return Self.lexicalClasses(in: String(words[0])) == [.verb]
    }

    private static func separatesTitles(_ separator: String) -> Bool {
        let text = separator.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        if text.allSatisfy(\.isPunctuation) { return true }
        let tags = Self.lexicalClasses(in: text)
        return tags == [.conjunction] || tags == [.conjunction, .noun] || tags == [.conjunction, .verb]
    }

    private static func lexicalClasses(in text: String) -> [NLTag] {
        self.tags(in: text, scheme: .lexicalClass)
    }

    private static func tags(in text: String, scheme: NLTagScheme) -> [NLTag] {
        guard text.contains(where: \.isLetter) else { return [] }
        let text = text.lowercased()
        let tagger = NLTagger(tagSchemes: [scheme])
        tagger.string = text
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.russian, range: range)
        return tagger.tags(in: range, unit: .word, scheme: scheme, options: [.omitWhitespace, .omitPunctuation]).compactMap(\.0)
    }

    private func isRussian(_ text: String) -> Bool {
        if NLLanguageRecognizer.dominantLanguage(for: text) == .russian { return true }
        // Language detection often misclassifies isolated titles. Limit the
        // spelling fallback to short phrases and require every word to match.
        let words = text.split(whereSeparator: { !$0.isLetter })
        return (1...3).contains(words.count) && words.allSatisfy { self.isRussianWord(String($0), allowName: true) }
    }

    private func restoredLetters(in parts: [String]) -> [Int: String] {
        var replacements = [Int: String]()
        var i = 0
        while i + 1 < parts.count {
            let start = i
            let prefix = String(parts[i].reversed().prefix(while: \.isLetter).reversed())
            let suffix = String(parts[i + 1].prefix(while: \.isLetter))
            i += 1
            guard !prefix.isEmpty || !suffix.isEmpty else { continue }

            // Validate all gaps inside a word together (e.g. "трёхколёсный").
            // A quote next to an internal gap must not complete a partial word.
            var fragments = [prefix, suffix]
            if prefix.isEmpty {
                if i + 1 < parts.count, suffix == parts[i], parts[i + 1].first?.isLetter == true { continue }
            } else if suffix.isEmpty {
                if start > 0, prefix == parts[start], parts[start - 1].last?.isLetter == true { continue }
            } else {
                while i + 1 < parts.count, parts[i].allSatisfy(\.isLetter), parts[i + 1].first?.isLetter == true {
                    fragments.append(String(parts[i + 1].prefix(while: \.isLetter)))
                    i += 1
                }
            }

            // A single leading capital can just be sentence case ("Её").
            let visible = fragments.joined()
            let uppercase = visible.allSatisfy(\.isUppercase)
                && (visible.count > 1 || prefix.isEmpty || Self.hasUppercaseContext(parts, at: start))
            guard uppercase || suffix.first?.isUppercase != true,
                  self.isRussianWord(fragments.joined(separator: self.letter), allowName: !prefix.isEmpty && !suffix.isEmpty) else { continue }
            let letter = uppercase ? self.letter.uppercased() : self.letter
            for index in start..<i {
                replacements[index] = letter
            }
        }
        return replacements
    }

    private static func hasUppercaseContext(_ parts: [String], at index: Int) -> Bool {
        // Look past a gap in the next word. Two isolated initials are
        // insufficient evidence of all caps ("Её Пётр" vs "ЕЁ ПЁТР").
        let words = parts[index...].prefix(3).joined().split(whereSeparator: { !$0.isLetter })
        return words.contains { $0.count > 1 } && words.allSatisfy { $0.allSatisfy(\.isUppercase) }
    }

    private func isRussianWord(_ word: String, allowName: Bool = false) -> Bool {
        guard word.unicodeScalars.allSatisfy(self.alphabet.contains) else { return false }
        let checker = NSSpellChecker.shared
        guard checker.availableLanguages.contains(Self.locale.identifier) else { return false }
        func matches(_ candidate: String) -> Bool {
            checker.checkSpelling(
                of: candidate,
                startingAt: 0,
                language: Self.locale.identifier,
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            ).location == NSNotFound
        }
        // The system dictionary requires capitals for some proper names,
        // but the spell checker can skip unknown words written in all caps.
        return matches(word.lowercased()) || (allowName && word.first?.isUppercase == true && matches(word.capitalized))
    }
}
#endif
