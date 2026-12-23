import Foundation

/// Where to cut long audio. Each cut depends only on the audio before it, so the pieces of a recording that is still
/// growing stay the same from one preview to the next.
nonisolated enum NanoAttentionSegmenter {
    static let sampleRate = 16_000
    /// The model reads up to 35 seconds at once.
    static let windowSamples = 30 * sampleRate
    static let searchSamples = 5 * sampleRate
    private static let frame = sampleRate / 10

    static func segments(_ samples: [Float]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        while samples.count - start > self.windowSamples {
            let end = start + self.windowSamples
            var cut = end
            var quietest = Float.greatestFiniteMagnitude
            for offset in stride(from: end - self.searchSamples, through: end - self.frame, by: self.frame / 2) {
                let energy = samples[offset..<offset + self.frame].reduce(0) { $0 + $1 * $1 }
                if energy < quietest {
                    quietest = energy
                    cut = offset + self.frame / 2
                }
            }
            ranges.append(start..<cut)
            start = cut
        }
        ranges.append(start..<samples.count)
        return ranges
    }

    /// Chinese and Japanese are written without spaces. With "auto" the language is only known from the text.
    static func join(_ texts: [String], language: String) -> String {
        let isUnspacedLanguage = language == "ja" || language == "zh"
        return texts.filter { !$0.isEmpty }.reduce(into: "") { joined, text in
            let before = joined.unicodeScalars.last { !".,!?:;\"'".unicodeScalars.contains($0) }
            if let before, let after = text.unicodeScalars.first,
               !isUnspacedLanguage, !(self.isUnspaced(before) && self.isUnspaced(after))
            {
                joined += " "
            }
            joined += text
        }
    }

    /// Han, kana, and the punctuation and full width forms written with them. Korean is spaced, so not Hangul.
    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x30ff, 0x31f0...0x31ff, 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0xff00...0xff9f,
             0x20000...0x2fa1f:
            true
        default:
            false
        }
    }
}

/// Greedy decoding can get stuck on non-speech audio (a mains hum, a fan) and write the same few words until it runs
/// out of room. This cuts such a loop down to one copy, and returns nothing if the text was only loops.
/// Real speech does not repeat a phrase this many times in a row.
nonisolated enum TranscriptLoopGuard {
    static let minRepeats = 12
    static let maxPhraseWords = 6
    private static let fillers: Set<String> = ["uh", "um"]

    static func clean(_ text: String) -> String {
        // A loop often strays into punctuation (", ,,, and,,"), so punctuation on its own joins the word before it.
        var words: [String] = []
        for piece in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            if !words.isEmpty, !piece.contains(where: { $0.isLetter || $0.isNumber }) {
                words[words.count - 1] += piece
            } else {
                words.append(piece)
            }
        }
        guard words.count >= self.minRepeats else { return text }
        let keys = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }

        var kept: [String] = []
        var spoken: [String] = []
        var looped: Set<String> = []
        var index = 0
        while index < words.count {
            var skipped = false
            for length in 1...self.maxPhraseWords {
                var repeats = 1
                while index + (repeats + 1) * length <= words.count,
                      keys[index..<index + length] == keys[index + repeats * length..<index + (repeats + 1) * length]
                {
                    repeats += 1
                }
                if repeats >= self.minRepeats {
                    kept.append(contentsOf: words[index..<index + length])
                    var next = index + repeats * length
                    // The decoder can run out of room part way through another copy, even part way through a word.
                    if words.count - next <= length,
                       zip(keys[next...], keys[index..<index + length]).allSatisfy({ $1.hasPrefix($0) })
                    {
                        next = words.count
                    }
                    looped.formUnion(keys[index..<index + length])
                    index = next
                    skipped = true
                    break
                }
            }
            if !skipped {
                kept.append(words[index])
                spoken.append(keys[index])
                index += 1
            }
        }

        if looped.isEmpty { return text }
        // Nothing but loops and stray fillers: there was nothing to transcribe.
        let isNoise = spoken.allSatisfy { looped.contains($0) || self.fillers.contains($0) }
        return isNoise ? "" : kept.joined(separator: " ")
    }
}
