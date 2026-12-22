import Foundation

/// The review is available from December 15 until local midnight at the start of January 15.
nonisolated struct ReviewPeriod: Equatable {
    let year: Int
    let start: Date
    let end: Date
    let now: Date
    let isAvailable: Bool

    static var currentYear: Int? {
        let period = Self(now: Date(), calendar: .current)
        return period.isAvailable ? period.year : nil
    }

    init(now: Date, calendar: Calendar) {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let month = local.component(.month, from: now)
        let day = local.component(.day, from: now)
        let preview = month == 12 && day >= 15
        self.year = local.component(.year, from: now) - (preview ? 0 : 1)
        self.now = now
        guard let start = local.date(from: DateComponents(year: self.year, month: 1, day: 1)),
              let end = local.date(byAdding: .year, value: 1, to: start)
        else {
            self.start = now
            self.end = now
            self.isAvailable = false
            return
        }
        self.start = start
        self.end = end
        self.isAvailable = preview || (month == 1 && day < 15)
    }

    /// The same review up to `now`, or unchanged once `now` belongs to another review.
    func extended(to now: Date, calendar: Calendar) -> Self {
        let latest = Self(now: now, calendar: calendar)
        return latest.year == self.year ? latest : self
    }

    func contains(_ date: Date) -> Bool {
        date >= self.start && date < self.end && date <= self.now
    }

    var scope: String {
        self.now < self.end ? "Through \(self.now.formatted(.dateTime.month().day().year()))" : String(self.year)
    }
}

/// Aggregate alongside the all-time Stats pass. No transcripts, prompts, audio or dictionary strings escape it.
nonisolated struct YearReview: Equatable {
    struct App: Equatable, Identifiable {
        let name: String
        var sessions = 0
        var words = 0
        var id: String {
            self.name
        }

        var dictationCount: String {
            self.sessions == 1 ? "1 dictation" : "\(self.sessions.formatted()) dictations"
        }

        var average: Double {
            Double(self.words) / Double(self.sessions)
        }
    }

    struct Model: Equatable {
        let id: String
        let count: Int
        let known: Int

        init?(_ counts: [String: Int]) {
            guard let top = counts.max(by: { $0.value < $1.value }),
                  !counts.contains(where: { $0.key != top.key && $0.value == top.value }) else { return nil }
            self.id = top.key
            self.count = top.value
            self.known = counts.values.reduce(0, +)
        }
    }

    let period: ReviewPeriod
    var words = 0
    var count = 0
    var days = 0
    var best = 0
    var weekdayBest = 0
    var longest = 0
    var singles = 0
    var cleanups = 0
    var apps: [App] = []
    var speech: Model?
    var editor: Model?
    var peakHour: Int?
    var peakCount = 0

    var eligible: Bool {
        self.count >= 20 && self.days >= 5 && self.words > 0
    }

    struct Builder {
        var review: YearReview
        private var days = Set<Date>()
        private var apps: [String: App] = [:]
        private var speech: [String: Int] = [:]
        private var editors: [String: Int] = [:]
        private var hours = Array(repeating: 0, count: 24)

        init(period: ReviewPeriod) {
            self.review = YearReview(period: period)
        }

        mutating func record(_ entry: TranscriptionHistoryEntry, words: Int, day: Date, hour: Int) {
            guard words > 0, self.review.period.contains(entry.timestamp) else { return }
            self.review.words += words
            self.review.count += 1
            self.days.insert(day)
            self.hours[hour] += 1
            self.review.longest = max(self.review.longest, words)
            // Stats uses whitespace for word totals. Check linguistic boundaries before claiming a one-word take.
            if words == 1 {
                let text = entry.processedText
                var segments = 0
                text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, stop in
                    segments += 1
                    stop = segments > 1
                }
                if segments == 1 { self.review.singles += 1 }
            }
            let name = entry.appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name.lowercased() != "unknown" {
                self.apps[name, default: App(name: name)].sessions += 1
                self.apps[name]?.words += words
            }
            if let model = entry.audio?.model, !model.isEmpty { self.speech[model, default: 0] += 1 }
            if entry.wasAIProcessed, entry.aiProcessingError == nil {
                self.review.cleanups += 1
                if let model = entry.processingModel, !model.isEmpty { self.editors[model, default: 0] += 1 }
            }
        }

        mutating func finish(calendar: Calendar) throws -> YearReview? {
            self.review.days = self.days.count
            guard self.review.eligible else { return nil }
            let days = self.days.sorted(by: >)
            let today = calendar.startOfDay(for: self.review.period.now)
            self.review.best = try StatsSnapshot.streaks(days: days, today: today, calendar: calendar, weekdays: false).1
            self.review.weekdayBest = try StatsSnapshot.streaks(days: days, today: today, calendar: calendar, weekdays: true).1
            self.review.apps = Array(self.apps.values.sorted {
                $0.sessions == $1.sessions ? $0.name < $1.name : $0.sessions > $1.sessions
            }.prefix(3))
            if let model = Model(self.speech), model.known >= 20, model.known * 2 >= self.review.count {
                self.review.speech = model
            }
            if let model = Model(self.editors), model.count >= 10, model.count * 2 >= self.review.cleanups {
                self.review.editor = model
            }
            if let peak = self.hours.max(), peak >= 10, peak * 10 >= self.review.count,
               self.hours.firstIndex(of: peak) == self.hours.lastIndex(of: peak)
            {
                self.review.peakHour = self.hours.firstIndex(of: peak)
                self.review.peakCount = peak
            }
            return self.review
        }
    }
}
