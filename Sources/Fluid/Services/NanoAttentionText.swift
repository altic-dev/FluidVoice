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

    static func join(_ texts: [String], language: String) -> String {
        texts.filter { !$0.isEmpty }.joined(separator: language == "ja" || language == "zh" ? "" : " ")
    }
}

/// Greedy decoding can get stuck on non-speech audio (a mains hum, a fan) and write the same few words until it runs
/// out of room. This removes such a loop. Real speech does not repeat a phrase this many times in a row.
nonisolated enum TranscriptLoopGuard {
    static let minRepeats = 12
    static let maxPhraseWords = 6

    static func clean(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= self.minRepeats else { return text }
        let keys = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }

        var kept: [String] = []
        var dropped = 0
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
                    dropped += (repeats - 1) * length
                    index += repeats * length
                    skipped = true
                    break
                }
            }
            if !skipped {
                kept.append(words[index])
                index += 1
            }
        }

        if dropped == 0 { return text }
        // Almost everything was the loop: there was nothing to transcribe.
        return dropped * 5 >= words.count * 4 ? "" : kept.joined(separator: " ")
    }
}
