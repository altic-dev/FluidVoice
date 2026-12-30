import Foundation

extension ASRService {
    static func applySpokenPunctuationFormatting(
        _ text: String,
        appName: String? = nil,
        bundleID: String? = nil,
        windowTitle: String? = nil
    ) -> String {
        let settings = SettingsStore.shared
        guard settings.autoConvertPunctuationEnabled else { return text }
        return SpokenPunctuationFormatter.apply(
            text,
            prefix: settings.punctuationDictionaryPrefix,
            rules: settings.punctuationDictionaryRules,
            actionRules: settings.spokenFormattingActionRules
        )
    }
}

private enum SpokenPunctuationFormatter {
    private enum Spacing {
        case rightAttached
        case leftAttached
        case noSpaceAround
        case spaceAround
        case toggleDoubleQuote
        case toggleSingleQuote
        case lineBreak
        case paragraphBreak
        case tab
        case singleSpace
    }

    private struct PhraseRule {
        let words: [String]
        let symbol: String
        let spacing: Spacing
    }

    private enum Token {
        case word(original: String, normalized: String)
        case text(String)

        var normalizedWord: String? {
            if case let .word(_, normalized) = self { return normalized }
            return nil
        }

        var text: String? {
            switch self {
            case let .word(original, _):
                return original
            case let .text(text):
                return text
            }
        }

        var isHorizontalWhitespaceText: Bool {
            guard case let .text(text) = self, !text.isEmpty else { return false }
            return text.allSatisfy(\.isHorizontalWhitespace)
        }
    }

    private enum OutputPart {
        case text(String)
        case punctuation(symbol: String, spacing: Spacing)

        var isHorizontalWhitespaceText: Bool {
            guard case let .text(text) = self, !text.isEmpty else { return false }
            return text.allSatisfy(\.isHorizontalWhitespace)
        }

        var isFormattingAction: Bool {
            guard case let .punctuation(_, spacing) = self else { return false }
            switch spacing {
            case .lineBreak, .paragraphBreak, .tab, .singleSpace:
                return true
            default:
                return false
            }
        }

        var startsNewLine: Bool {
            guard case let .punctuation(_, spacing) = self else { return false }
            return spacing == .lineBreak || spacing == .paragraphBreak
        }
    }

    static func apply(
        _ text: String,
        prefix: String,
        rules dictionaryRules: [SettingsStore.PunctuationDictionaryRule],
        actionRules: [SettingsStore.SpokenFormattingActionRule]
    ) -> String {
        guard !text.isEmpty,
              text.range(of: prefix, options: .caseInsensitive) != nil
        else { return text }

        let prefixWords = self.words(in: prefix)
        let phraseRules = self.makeRules(from: dictionaryRules) + self.makeActionRules(from: actionRules)
        guard !prefixWords.isEmpty, !phraseRules.isEmpty else { return text }

        let rulesByFirstWord = self.groupedRulesByFirstWord(for: phraseRules)
        let tokens = self.tokenize(text)
        guard tokens.contains(where: { $0.normalizedWord != nil }) else {
            return text
        }

        var output: [OutputPart] = []
        var index = 0
        while index < tokens.count {
            if let match = self.matchPrefixedRule(
                in: tokens,
                at: index,
                prefixWords: prefixWords,
                rulesByFirstWord: rulesByFirstWord
            ) {
                output.append(.punctuation(symbol: match.rule.symbol, spacing: match.rule.spacing))
                index = match.endIndex
            } else if let text = tokens[index].text {
                output.append(.text(text))
                index += 1
            } else {
                index += 1
            }
        }

        let withoutGeneratedCommas = self.removingGeneratedCommaNoise(from: output)
        return self.render(self.removingGeneratedSentencePunctuationBesideActions(from: withoutGeneratedCommas))
    }

    private static func groupedRulesByFirstWord(for rules: [PhraseRule]) -> [String: [PhraseRule]] {
        let grouped = Dictionary(grouping: rules) { $0.words.first ?? "" }
        return grouped.mapValues {
            $0.sorted {
                if $0.words.count != $1.words.count { return $0.words.count > $1.words.count }
                return $0.words.joined(separator: " ").count > $1.words.joined(separator: " ").count
            }
        }
    }

    private static func makeRules(from dictionaryRules: [SettingsStore.PunctuationDictionaryRule]) -> [PhraseRule] {
        dictionaryRules.flatMap { rule in
            self.rules(
                symbol: rule.symbol,
                spacing: self.spacing(for: rule),
                phrases: rule.aliases
            )
        }
    }

    private static func makeActionRules(
        from actionRules: [SettingsStore.SpokenFormattingActionRule]
    ) -> [PhraseRule] {
        actionRules.flatMap { rule -> [PhraseRule] in
            guard rule.isEnabled, !rule.aliases.isEmpty else { return [] }
            let spacing: Spacing
            switch rule.action {
            case .newLine: spacing = .lineBreak
            case .newParagraph: spacing = .paragraphBreak
            case .tab: spacing = .tab
            case .space: spacing = .singleSpace
            }
            return self.rules(
                symbol: rule.action.output,
                spacing: spacing,
                phrases: rule.aliases
            )
        }
    }

    private static func spacing(for rule: SettingsStore.PunctuationDictionaryRule) -> Spacing {
        let aliases = Set(rule.aliases)

        switch rule.symbol {
        case ".":
            return aliases.contains("dot") ? .noSpaceAround : .rightAttached
        case ",", "?", "!", ":", ";", "...", ")", "]", "}", ">", "%":
            return .rightAttached
        case "(", "[", "{", "<", "$":
            return .leftAttached
        case "+", "=", "&", "—", "–":
            return .spaceAround
        case "-":
            return aliases.contains("dash") || aliases.contains("minus sign") ? .spaceAround : .noSpaceAround
        case "\"":
            if aliases.contains(where: { $0.hasPrefix("open ") || $0.hasPrefix("opening ") }) {
                return .leftAttached
            }
            if aliases.contains(where: { $0.hasPrefix("close ") || $0.hasPrefix("closing ") }) {
                return .rightAttached
            }
            return .toggleDoubleQuote
        case "'":
            return aliases.contains("apostrophe") ? .noSpaceAround : .toggleSingleQuote
        default:
            return .noSpaceAround
        }
    }

    private static func words(in phrase: String) -> [String] {
        phrase
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func rules(
        symbol: String,
        spacing: Spacing,
        phrases: [String]
    ) -> [PhraseRule] {
        phrases.compactMap { phrase in
            let words = phrase
                .split(separator: " ")
                .map { String($0).lowercased() }
                .filter { !$0.isEmpty }
            guard !words.isEmpty else { return nil }
            return PhraseRule(
                words: words,
                symbol: symbol,
                spacing: spacing
            )
        }
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var isBuildingWord = false

        func flushCurrent() {
            guard !current.isEmpty else { return }
            if isBuildingWord {
                tokens.append(.word(original: current, normalized: current.lowercased()))
            } else {
                tokens.append(.text(current))
            }
            current = ""
        }

        for character in text {
            let isWord = character.isPunctuationPhraseWordCharacter
            if current.isEmpty {
                current.append(character)
                isBuildingWord = isWord
            } else if isWord == isBuildingWord {
                current.append(character)
            } else {
                flushCurrent()
                current.append(character)
                isBuildingWord = isWord
            }
        }
        flushCurrent()
        return tokens
    }

    private static func matchPrefixedRule(
        in tokens: [Token],
        at index: Int,
        prefixWords: [String],
        rulesByFirstWord: [String: [PhraseRule]]
    ) -> (rule: PhraseRule, endIndex: Int)? {
        guard let aliasIndex = self.indexAfterPrefix(prefixWords, in: tokens, at: index) else {
            return nil
        }
        return self.matchRule(
            in: tokens,
            at: aliasIndex,
            rulesByFirstWord: rulesByFirstWord
        )
    }

    private static func indexAfterPrefix(
        _ prefixWords: [String],
        in tokens: [Token],
        at index: Int
    ) -> Int? {
        guard !prefixWords.isEmpty else { return nil }

        var cursor = index
        for (wordIndex, prefixWord) in prefixWords.enumerated() {
            if wordIndex > 0 {
                guard cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText else {
                    return nil
                }
                while cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText {
                    cursor += 1
                }
            }

            guard cursor < tokens.count, tokens[cursor].normalizedWord == prefixWord else {
                return nil
            }
            cursor += 1
        }

        guard cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText else {
            return nil
        }
        while cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText {
            cursor += 1
        }
        return cursor < tokens.count ? cursor : nil
    }

    private static func matchRule(
        in tokens: [Token],
        at index: Int,
        rulesByFirstWord: [String: [PhraseRule]]
    ) -> (rule: PhraseRule, endIndex: Int)? {
        guard let firstWord = tokens[index].normalizedWord,
              let candidates = rulesByFirstWord[firstWord]
        else {
            return nil
        }

        for rule in candidates {
            var cursor = index
            var matched = true
            for (wordIndex, expectedWord) in rule.words.enumerated() {
                if wordIndex > 0 {
                    guard cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText else {
                        matched = false
                        break
                    }
                    while cursor < tokens.count, tokens[cursor].isHorizontalWhitespaceText {
                        cursor += 1
                    }
                }
                guard cursor < tokens.count, tokens[cursor].normalizedWord == expectedWord else {
                    matched = false
                    break
                }
                cursor += 1
            }
            if matched {
                return (rule, cursor)
            }
        }

        return nil
    }

    private static func removingGeneratedCommaNoise(from parts: [OutputPart]) -> [OutputPart] {
        guard parts.contains(where: { part in
            if case let .punctuation(symbol, _) = part { return symbol == "," }
            return false
        }) else {
            return parts
        }

        var result: [OutputPart] = []
        for index in parts.indices {
            if case let .punctuation(symbol, _) = parts[index],
               symbol == ",",
               self.shouldRemoveGeneratedComma(at: index, in: parts)
            {
                continue
            }
            result.append(parts[index])
        }
        return result
    }

    private static func removingGeneratedSentencePunctuationBesideActions(from parts: [OutputPart]) -> [OutputPart] {
        var cleaned = parts
        for index in cleaned.indices where cleaned[index].isFormattingAction {
            if index > cleaned.startIndex, case let .text(text) = cleaned[index - 1] {
                cleaned[index - 1] = .text(self.removingTrailingGeneratedPeriod(from: text))
            }
            if index + 1 < cleaned.endIndex, case let .text(text) = cleaned[index + 1] {
                cleaned[index + 1] = .text(
                    self.removingLeadingGeneratedPunctuation(
                        from: text,
                        includesComma: cleaned[index].startsNewLine
                    )
                )
            }
        }
        return cleaned
    }

    private static func removingTrailingGeneratedPeriod(from text: String) -> String {
        var cleaned = text
        while cleaned.last?.isHorizontalWhitespace == true {
            cleaned.removeLast()
        }
        guard cleaned.last == "." else { return text }
        let periodIndex = cleaned.index(before: cleaned.endIndex)
        guard periodIndex == cleaned.startIndex || cleaned[cleaned.index(before: periodIndex)] != "." else {
            return text
        }
        cleaned.removeLast()
        return cleaned
    }

    private static func removingLeadingGeneratedPunctuation(from text: String, includesComma: Bool) -> String {
        var punctuationIndex = text.startIndex
        while punctuationIndex < text.endIndex, text[punctuationIndex].isHorizontalWhitespace {
            punctuationIndex = text.index(after: punctuationIndex)
        }
        guard punctuationIndex < text.endIndex else { return text }
        let punctuation = text[punctuationIndex]
        guard punctuation == "." || (includesComma && punctuation == ",") else { return text }

        let afterPunctuation = text.index(after: punctuationIndex)
        guard afterPunctuation == text.endIndex || text[afterPunctuation] != punctuation else { return text }

        var remainderStart = afterPunctuation
        while remainderStart < text.endIndex, text[remainderStart].isHorizontalWhitespace {
            remainderStart = text.index(after: remainderStart)
        }
        return String(text[remainderStart...])
    }

    private static func shouldRemoveGeneratedComma(at index: Int, in parts: [OutputPart]) -> Bool {
        let previous = self.significantPart(before: index, in: parts)
        let next = self.significantPart(after: index, in: parts)

        if self.isGeneratedPunctuationPair(previous, next) {
            return true
        }

        if case let .some(.punctuation(symbol, _)) = next,
           symbol == "%",
           self.partEndsWithASCIIDigit(previous)
        {
            return true
        }

        return false
    }

    private static func significantPart(before index: Int, in parts: [OutputPart]) -> OutputPart? {
        guard index > 0 else { return nil }
        var cursor = index - 1
        while cursor >= 0 {
            if !parts[cursor].isHorizontalWhitespaceText {
                return parts[cursor]
            }
            if cursor == 0 { break }
            cursor -= 1
        }
        return nil
    }

    private static func significantPart(after index: Int, in parts: [OutputPart]) -> OutputPart? {
        var cursor = index + 1
        while cursor < parts.count {
            if !parts[cursor].isHorizontalWhitespaceText {
                return parts[cursor]
            }
            cursor += 1
        }
        return nil
    }

    private static func isGeneratedPunctuationPair(_ previous: OutputPart?, _ next: OutputPart?) -> Bool {
        guard case let .punctuation(previousSymbol, _) = previous,
              case let .punctuation(nextSymbol, _) = next,
              let previousCharacter = previousSymbol.first,
              let nextCharacter = nextSymbol.first
        else {
            return false
        }
        return self.punctuationPairCommaCleanupCharacters.contains(previousCharacter) &&
            self.punctuationPairCommaCleanupCharacters.contains(nextCharacter)
    }

    private static func partEndsWithASCIIDigit(_ part: OutputPart?) -> Bool {
        guard case let .text(text) = part else { return false }
        return text.last?.isASCIIDigit == true
    }

    private static func render(_ parts: [OutputPart]) -> String {
        var result = ""
        var index = 0
        var shouldOpenDoubleQuote = true
        var shouldOpenSingleQuote = true

        while index < parts.count {
            switch parts[index] {
            case let .text(text):
                result += text
                index += 1

            case let .punctuation(symbol, spacing):
                let resolvedSpacing: Spacing
                switch spacing {
                case .toggleDoubleQuote:
                    resolvedSpacing = shouldOpenDoubleQuote ? .leftAttached : .rightAttached
                    shouldOpenDoubleQuote.toggle()
                case .toggleSingleQuote:
                    resolvedSpacing = shouldOpenSingleQuote ? .leftAttached : .rightAttached
                    shouldOpenSingleQuote.toggle()
                default:
                    resolvedSpacing = spacing
                }

                switch resolvedSpacing {
                case .rightAttached:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += symbol
                    index += 1
                case .leftAttached:
                    result += symbol
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .noSpaceAround:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += symbol
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .spaceAround:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    if !result.isEmpty, result.last?.isNewline != true {
                        result += " "
                    }
                    result += symbol
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                    if self.hasFollowingNonWhitespacePart(in: parts, from: index) {
                        result += " "
                    }
                case .lineBreak:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += "\n"
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .paragraphBreak:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += "\n\n"
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .tab:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += "\t"
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .singleSpace:
                    self.removeTrailingHorizontalWhitespace(from: &result)
                    result += " "
                    index = self.indexSkippingWhitespace(after: index, in: parts)
                case .toggleDoubleQuote, .toggleSingleQuote:
                    index += 1
                }
            }
        }

        return result
    }

    private static func removeTrailingHorizontalWhitespace(from text: inout String) {
        while text.last?.isHorizontalWhitespace == true {
            text.removeLast()
        }
    }

    private static func indexSkippingWhitespace(after index: Int, in parts: [OutputPart]) -> Int {
        var nextIndex = index + 1
        while nextIndex < parts.count {
            guard case let .text(text) = parts[nextIndex], text.allSatisfy(\.isHorizontalWhitespace) else {
                break
            }
            nextIndex += 1
        }
        return nextIndex
    }

    private static func hasFollowingNonWhitespacePart(in parts: [OutputPart], from index: Int) -> Bool {
        guard index < parts.count else { return false }
        for part in parts[index...] {
            switch part {
            case let .text(text):
                if text.contains(where: { !$0.isHorizontalWhitespace }) {
                    return true
                }
            case .punctuation:
                return true
            }
        }
        return false
    }

    private static let punctuationPairCommaCleanupCharacters = Set<Character>(
        ["+", "=", "%", "-", "—", "–", "/", "\\", "@", "#", "$", "&", "*", "_", "|", "~", "^", "<", ">", "(", ")", "[", "]", "{", "}", "\"", "'", "`", ".", "?", "!", ":", ";"]
    )
}

private extension Character {
    var isPunctuationPhraseWordCharacter: Bool {
        self.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    var isHorizontalWhitespace: Bool {
        self.unicodeScalars.allSatisfy { CharacterSet.whitespaces.contains($0) }
    }

    var isASCIIDigit: Bool {
        guard self.unicodeScalars.count == 1, let scalar = self.unicodeScalars.first else { return false }
        return (48...57).contains(scalar.value)
    }
}
