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

    private func restoreQuotes(in parts: [String], replacements: inout [Int: String]) {
        guard let begin = Self.locale.quotationBeginDelimiter, let end = Self.locale.quotationEndDelimiter else { return }
        var opening: Int?
        var closing: Int?

        func finishPair() {
            defer {
                opening = nil
                closing = nil
            }
            guard let start = opening, let stop = closing else { return }
            // Prefer a complete lowercase word over appending a letter, as in «не» vs «неё».
            if replacements[stop] != nil {
                let word = String(parts[stop].reversed().prefix(while: \.isLetter).reversed())
                if word.first?.isLowercase == true, self.isRussianWord(word) {
                    replacements[stop] = nil
                }
            }
            replacements[start] = begin + (replacements[start]?.uppercased() ?? "")
            replacements[stop] = (replacements[stop] ?? "") + end
            if parts[start + 1].isEmpty {
                replacements[start + 1] = replacements[start + 1]?.uppercased()
            }
        }

        for i in parts.indices.dropLast() {
            let left = parts[i]
            let right = parts[i + 1]
            // Do not match an unfinished quote in a previous sentence.
            if opening != nil, left.range(of: #"[.!?]\s|\n"#, options: .regularExpression) != nil {
                finishPair()
            }
            if i == 0 && left.isEmpty || left.last?.isWhitespace == true,
               right.first?.isLetter == true || right.first?.isNumber == true || right.isEmpty
            {
                if closing != nil { finishPair() }
                if opening == nil || replacements[i] == nil { opening = i }
                continue
            }
            let endsWord = left.last?.isLetter == true || left.last?.isNumber == true || left.last?.isPunctuation == true
            guard let start = opening,
                  endsWord || left.isEmpty && replacements[i - 1] != nil,
                  right.isEmpty || right.first?.isWhitespace == true || right.first?.isPunctuation == true else { continue }

            // SentencePiece can merge a quote and a letter. Keep a possible
            // merged ending pending in case a separate closing token follows.
            if replacements[i] == nil {
                closing = i
                finishPair()
            } else if replacements[start] == nil, closing == nil {
                closing = i
            }
        }
        finishPair()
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
