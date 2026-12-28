import Foundation

/// Plain text for `meet live`. A turn can run for minutes before it is final, so words are written as
/// they are recognized. Output is only ever appended, which works in a terminal and in a pipe alike.
nonisolated struct FluidServeLivePrinter {
    /// When both sides talk at once, one line is kept going until it pauses or the other has waited this long.
    static let pause: TimeInterval = 1
    static let longestWait: TimeInterval = 3

    private struct Turn {
        var id: String
        var speaker: String
        var start: TimeInterval
        var text = ""
        var printed = ""
        var isFinal = false
        var waitingSince: TimeInterval?

        /// Recognized text normally only grows. If earlier words were revised, carry on after as many
        /// words as were printed: a printed word cannot be taken back, and stopping would hide the rest.
        var unprinted: String {
            if self.text.hasPrefix(self.printed) { return String(self.text.dropFirst(self.printed.count)) }
            let rest = self.text.split(separator: " ").dropFirst(self.printed.split(separator: " ").count)
            return rest.isEmpty ? "" : " " + rest.joined(separator: " ")
        }
    }

    private var turns: [Turn] = []
    private var currentID: String?
    private var lastPrint: TimeInterval = 0

    mutating func update(id: String, speaker: String, start: TimeInterval, text: String, isFinal: Bool, now: TimeInterval) -> String {
        let index = self.turns.firstIndex { $0.id == id } ?? {
            self.turns.append(Turn(id: id, speaker: speaker, start: start))
            return self.turns.count - 1
        }()
        self.turns[index].text = text
        self.turns[index].isFinal = isFinal
        if self.turns[index].waitingSince == nil, !self.turns[index].unprinted.isEmpty {
            self.turns[index].waitingSince = now
        }
        return self.advance(now: now)
    }

    mutating func discard(id: String, now: TimeInterval) -> String {
        let output = self.currentID == id ? self.closeLine() : ""
        self.turns.removeAll { $0.id == id }
        return output + self.advance(now: now)
    }

    /// Writes whatever may be written now. Called on a timer too, so held text is not stuck.
    mutating func advance(now: TimeInterval) -> String {
        var output = ""
        while true {
            if let index = self.turns.firstIndex(where: { $0.id == self.currentID }) {
                let text = self.turns[index].unprinted
                if !text.isEmpty {
                    output += text
                    self.turns[index].printed = self.turns[index].text
                    self.lastPrint = now
                }
                self.turns[index].waitingSince = nil
                if self.turns[index].isFinal {
                    self.turns.remove(at: index)
                } else {
                    let longestWait = self.turns.compactMap(\.waitingSince).map { now - $0 }.max()
                    guard let longestWait, now - self.lastPrint >= Self.pause || longestWait >= Self.longestWait else { return output }
                }
                output += self.closeLine()
            }
            self.turns.removeAll { $0.isFinal && $0.unprinted.isEmpty }
            guard let next = self.turns.first(where: { $0.waitingSince != nil }) else { return output }
            self.currentID = next.id
            output += "[\(FluidServeMeetings.timestampText(next.start))] \(next.speaker): "
            if !next.printed.isEmpty { output += "…" }
        }
    }

    /// Writes everything still held and ends the line.
    mutating func finish(now: TimeInterval) -> String {
        for index in self.turns.indices {
            self.turns[index].isFinal = true
        }
        return self.advance(now: now) + self.closeLine()
    }

    /// Ends the line being written, if any. The turn continues on a new line when it has more to say.
    mutating func closeLine() -> String {
        defer { self.currentID = nil }
        return self.currentID == nil ? "" : "\n"
    }
}
