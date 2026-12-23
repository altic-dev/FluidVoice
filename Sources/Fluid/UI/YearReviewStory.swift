import Foundation

/// Read the optional stores only when the user opens the recap. Never pass chat or meeting content to a scene.
struct ReviewExtras {
    var dictionary = 0
    var chats = 0
    var meetings = 0
    var meetingSeconds: TimeInterval = 0
    var files = 0
    var fileSeconds: TimeInterval = 0

    static func load(period: ReviewPeriod, meetings: [MeetingSession]) -> Self {
        self.summarize(
            period: period,
            meetings: meetings,
            files: FileTranscriptionHistoryStore.shared.entries,
            chats: ChatHistoryStore.shared.sessions,
            dictionary: SettingsStore.shared.customDictionaryEntries
        )
    }

    static func summarize(
        period: ReviewPeriod,
        meetings: [MeetingSession],
        files: [FileTranscriptionEntry],
        chats: [ChatSession],
        dictionary: [SettingsStore.CustomDictionaryEntry]
    ) -> Self {
        var result = Self()
        result.dictionary = Set(dictionary.map(\.id)).count
        result.chats = chats.filter { session in
            period.contains(session.createdAt) && session.messages.contains { $0.role == .user }
        }.count
        for session in meetings where session.state == .completed && period.contains(session.startedAt) {
            guard let end = session.endedAt, end > session.startedAt, end <= period.now else { continue }
            result.meetings += 1
            result.meetingSeconds += end.timeIntervalSince(session.startedAt)
        }
        for file in files where period.contains(file.timestamp) && file.duration.isFinite && file.duration > 0 {
            result.files += 1
            result.fileSeconds += file.duration
        }
        return result
    }
}

/// Picks one of the three lines written for each slide. The choice comes from a number saved
/// once on this Mac, so replays and exports always show the same line.
nonisolated struct ReviewLines {
    static let key = "yearReview.lineSeed"
    let seed: Int
    let year: Int

    static func saved(year: Int, defaults: UserDefaults = .standard) -> Self {
        if let seed = defaults.object(forKey: self.key) as? Int { return Self(seed: seed, year: year) }
        let seed = Int.random(in: 0..<1_000_000)
        defaults.set(seed, forKey: self.key)
        return Self(seed: seed, year: year)
    }

    /// Swift's Hasher changes on every launch, so use FNV-1a.
    func index(for kind: ReviewScene.Kind) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(self.seed).\(self.year).\(kind.rawValue)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return Int((hash >> 32) % 3)
    }
}

struct ReviewScene: Identifiable {
    enum Kind: String {
        case cover, privacy, words, time, apps, comparison, speech, cleanup, editor, dictionary, command
        case meetings, files, peak, streak, longest, singles, finale

        /// Drawn by `ReviewIllustration` on the larger stage.
        var illustrated: Bool {
            switch self {
            case .privacy, .words, .time, .apps, .cleanup, .dictionary, .meetings, .peak, .streak, .longest, .singles: true
            case .cover, .comparison, .speech, .editor, .command, .files, .finale: false
            }
        }

        enum TitleStyle {
            case text, number
            /// "42 meetings" reads better on two lines beside the wider art.
            case count
        }

        var titleStyle: TitleStyle {
            switch self {
            case .cover, .privacy, .apps, .speech, .editor: .text
            case .words, .time, .comparison, .cleanup, .command, .files, .peak, .finale: .number
            case .dictionary, .meetings, .streak, .longest, .singles: .count
            }
        }
    }

    struct Line {
        let title: String
        let detail: String
        let caption: String

        init(_ title: String, _ detail: String, _ caption: String) {
            self.title = title
            self.detail = detail
            self.caption = caption
        }
    }

    static let mostCandles = 60

    static func daytime(_ hour: Int) -> Bool {
        (6..<18).contains(hour)
    }

    let id: Kind
    let label: String
    let title: String
    let detail: String
    let caption: String
    let bars: [YearReview.App]
    /// The characters the finale brings back from this story, in order.
    var cast: [Kind] = []

    /// Always pass three lines: a slide keeps its position even when its numbers change the wording.
    init(_ id: Kind, _ label: String, _ lines: ReviewLines, _ options: [Line], bars: [YearReview.App] = []) {
        let line = options[lines.index(for: id) % options.count]
        self.id = id
        self.label = label
        self.title = line.title
        self.detail = line.detail
        self.caption = line.caption
        self.bars = bars
    }

    /// For slides where only the caption varies.
    init(_ id: Kind, _ label: String, _ lines: ReviewLines, _ title: String, _ detail: String, _ captions: [String], bars: [YearReview.App] = []) {
        self.init(id, label, lines, captions.map { Line(title, detail, $0) }, bars: bars)
    }
}

extension YearReview {
    /// About 275 words fill a paperback page.
    var pages: Int {
        self.words / 275
    }

    func longestRun(weekdays: Bool) -> Int {
        weekdays ? self.weekdayBest : self.best
    }

    func cover(_ lines: ReviewLines) -> ReviewScene {
        let amount = self.count >= 1000
            ? "About \((self.count / 100 * 100).formatted()) dictations, give or take."
            : "\(self.count.formatted()) dictations’ worth."
        return ReviewScene(.cover, "\(self.period.year) in review", lines, [
            .init("Your year\nout loud", "", "You talked. Your Mac kept count."),
            .init("Your year\nout loud", "", "Go on, hear yourself out."),
            .init("You had\na lot to say", "", amount),
        ])
    }

    func scenes(typingWPM: Int, weekdays: Bool, extras: ReviewExtras, lines: ReviewLines) -> [ReviewScene] {
        var scenes = [
            ReviewScene(.privacy, "Before we start", lines, [
                .init(
                    "This stays\nbetween us.",
                    "Your recap was made on this Mac, from FluidVoice data saved on this Mac.",
                    "The cloud asked to see it. We closed the blinds."
                ),
                .init(
                    "No cloud\nwas consulted.",
                    "Your recap was made on this Mac, from FluidVoice data saved on this Mac.",
                    "It has some feelings about that."
                ),
                .init(
                    "Your Mac did\nthe math.",
                    "Every stat in this story comes from FluidVoice data saved on this Mac.",
                    "It didn’t even ask for a calculator."
                ),
            ]),
            self.wordsScene(lines),
        ]
        let minutes = StatsSnapshot.savedMinutes(words: self.words, typingWPM: typingWPM)
        if minutes > 0 {
            let saved = StatsSnapshot.formatMinutes(minutes)
            scenes.append(ReviewScene(.time, "Estimated time saved", lines, [
                .init(saved, "you didn’t spend typing", "Your keyboard would like a head start next year."),
                .init(saved, "back in your pocket", "Spend it on something with no text fields."),
                .init(
                    saved,
                    "saved by talking",
                    minutes >= 60 ? "That’s \((minutes / 30).formatted()) half-hour meetings. Please don’t." : "A few minutes here and there add up."
                ),
            ]))
        }
        scenes += self.appScenes(lines)
        scenes += self.modelScenes(lines)
        scenes += Self.featureScenes(extras, lines)
        scenes += self.recordScenes(weekdays: weekdays, lines)
        var finale = ReviewScene(
            .finale,
            "Your year at a glance",
            lines,
            self.words.formatted(),
            "words, out loud, in \(self.period.year)",
            ["Same time next year? Bring your voice.", "No keyboards were harmed. One was bored.", "You’ve been a wonderful speaker."]
        )
        finale.cast = Array(ReviewCurtainCall.order.filter(scenes.map(\.id).contains).prefix(4))
        scenes.append(finale)
        return scenes
    }

    private func wordsScene(_ lines: ReviewLines) -> ReviewScene {
        let pages = self.pages
        let captions = if pages < 2 {
            [
                "Your first chapter is underway, and your hands did none of it.",
                "Every book starts somewhere. Yours started out loud.",
                "Not a novel yet. The plot could use some work.",
            ]
        } else {
            [
                "That’s about \(pages.formatted()) paperback pages, and your hands did none of it.",
                pages >= 100 ? "You wrote a book this year. By accident. Out loud." : "You wrote \(pages.formatted()) pages this year. By accident. Out loud.",
                "About \(pages.formatted()) pages. The plot could use some work.",
            ]
        }
        let detail = "words across \(self.count.formatted()) dictations"
        return ReviewScene(.words, "Your words", lines, self.words.formatted(), detail, captions)
    }

    private func appScenes(_ lines: ReviewLines) -> [ReviewScene] {
        guard let top = self.apps.first else { return [] }
        let others = self.apps.dropFirst()
        let tied = others.first?.sessions == top.sessions
        let share = top.sessions * 100 < self.count ? "under 1%" : Self.percent(top.sessions, of: self.count)
        let label = self.apps.count == 1 ? "Your most-used app" : "Your top apps"
        let options: [ReviewScene.Line]
        if tied || top.sessions == 1 {
            let names = self.apps.prefix { $0.sessions == top.sessions }.map(\.name).joined(separator: " & ")
            let detail = tied ? "\(top.dictationCount) each" : "\(top.dictationCount), \(share) of your total"
            let captions = top.sessions == 1
                ? ["A cameo still counts.", "One line, well delivered.", "Blink and you’d miss it."]
                : ["A photo finish. You split the mic.", "Joint headliners. Nobody mention it.", "You refuse to pick a favorite."]
            options = captions.map { .init(names, detail, $0) }
        } else {
            let support = switch others.count {
            case 0: "No opening act required."
            case 1: "\(self.apps[1].name) was the opening act."
            default: "\(self.apps[1].name) opened. \(self.apps[2].name) carried the cables."
            }
            options = [
                .init(
                    top.name,
                    "got the most mic time: \(top.dictationCount), \(share) of your total",
                    others.isEmpty ? "You two had a lot to talk about." : "Everyone else was on backing vocals."
                ),
                .init(top.name, "was your headliner: \(top.dictationCount), \(share) of your total", support),
                .init(
                    top.name,
                    "heard from you \(top.sessions.formatted()) times, \(share) of your total",
                    top.name == "Slack" ? "Your keyboard has muted this channel." : "At this point it finishes your sentences."
                ),
            ]
        }
        var result = [ReviewScene(.apps, label, lines, options, bars: self.apps)]
        guard top.sessions >= 20, let other = others.filter({ $0.sessions >= 20 }).max(by: {
            abs(log($0.average / top.average)) < abs(log($1.average / top.average))
        }) else { return result }
        let pair = [top, other].sorted { $0.average < $1.average }
        let ratio = pair[1].average / pair[0].average
        guard ratio >= 2 else { return result }
        result.append(ReviewScene(
            .comparison,
            "Where you went long",
            lines,
            ratio.formatted(.number.precision(.fractionLength(0...1))) + "×",
            "as many words per dictation in \(pair[1].name) as in \(pair[0].name)",
            [
                "\(pair[0].name) got the trailer. \(pair[1].name) got the director’s cut.",
                "\(pair[0].name) got a postcard. \(pair[1].name) got the podcast.",
                "\(pair[0].name) got a nod. \(pair[1].name) got the whole story.",
            ],
            bars: pair
        ))
        return result
    }

    private func modelScenes(_ lines: ReviewLines) -> [ReviewScene] {
        var scenes: [ReviewScene] = []
        let speechName = self.speech.flatMap { SettingsStore.SpeechModel(rawValue: $0.id)?.displayName }
        if let speech = self.speech, let name = speechName {
            let captions = name.contains("Parakeet")
                ? ["Finally, a parakeet that writes things down.", "It repeats everything you say. For once, that’s the job.", "Will work for crackers."]
                : ["This one had a standing appointment.", "It hung on your every word. Literally.", "A very good listener. Professionally so."]
            let detail = "\(speech.count.formatted()) of \(speech.known.formatted()) known selections"
            scenes.append(ReviewScene(.speech, "Your speech model", lines, name, detail, captions))
        }
        guard self.cleanups >= 10 else { return scenes }
        let total = self.cleanups.formatted()
        let share = "\(Self.percent(self.cleanups, of: self.count)) of your total"
        scenes.append(ReviewScene(.cleanup, "AI cleanup", lines, [
            .init(total, "dictations got tidied up, \(share)", "In loving memory of every “um”."),
            .init(total, "dictations went in rough and came out clean, \(share)", "The ums were released back into the wild."),
            .init(total, "dictations cleaned up, \(share)", "You said “no wait”. It waited."),
        ]))
        if let editor = self.editor, let name = Self.editorName(editor.id) {
            let detail = "\(editor.count.formatted()) of \(total) AI cleanups"
            scenes.append(ReviewScene(.editor, "Your top cleanup model", lines, name, detail, [
                speechName.map { "\($0) took dictation. \(name) had the last word." } ?? "Your most frequent second opinion.",
                "It has seen all your first drafts. It will take them to the grave.",
                "Every writer needs an editor. Yours never sighs.",
            ]))
        }
        return scenes
    }

    private static func featureScenes(_ extras: ReviewExtras, _ lines: ReviewLines) -> [ReviewScene] {
        var scenes: [ReviewScene] = []
        if extras.dictionary >= 3 {
            let title = "\(extras.dictionary.formatted()) entries"
            scenes.append(ReviewScene(.dictionary, "Custom dictionary", lines, title, "in your dictionary today", [
                "You corrected it once. It never brought it up again.",
                "Somewhere, a spelling bee is nervous.",
                "Your coworkers’ names have never been safer.",
            ]))
        }
        if extras.chats >= 2 {
            scenes.append(ReviewScene(.command, "Command Mode", lines, "\(extras.chats.formatted()) chats", "you started in Command Mode", [
                "Your Mac got promoted from stenographer to assistant.",
                "You talked to your computer. This time it listened.",
                "It takes orders now. Be nice to it.",
            ]))
        }
        if extras.meetings >= 2 {
            let detail = "spanning \(StatsSnapshot.formatMinutes(Int(extras.meetingSeconds / 60))) in FluidMeet"
            scenes.append(ReviewScene(.meetings, "FluidMeet", lines, "\(extras.meetings.formatted()) meetings", detail, [
                "At least one of them could have been a dictation.",
                "A lot of tea went cold for this.",
                "“You’re on mute” not included.",
            ]))
        }
        if extras.files >= 2 {
            let detail = "\(StatsSnapshot.formatMinutes(Int(extras.fileSeconds / 60))) of audio turned into text"
            scenes.append(ReviewScene(.files, "File transcription", lines, "\(extras.files.formatted()) files", detail, [
                "The rewind button finally got a day off.",
                "All of it written down. None of it rewound.",
                "Nobody had to press pause and type.",
            ]))
        }
        return scenes
    }

    private func recordScenes(weekdays: Bool, _ lines: ReviewLines) -> [ReviewScene] {
        var scenes: [ReviewScene] = []
        if let hour = self.peakHour { scenes.append(self.peakScene(hour, lines)) }
        let run = self.longestRun(weekdays: weekdays)
        if run >= 7 {
            let title = "\(run) \(weekdays ? "weekdays" : "days")"
            scenes.append(ReviewScene(.streak, "Your longest streak", lines, title, "in a row, out of \(self.days) active days", [
                run <= ReviewScene.mostCandles ? "One candle for each day. Nobody breathe." : "One candle for each day was a fire hazard.",
                run >= (weekdays ? 15 : 21) ? "By week three, the mic knew your order." : "Your mic knew you’d be back.",
                "Your voice asked for a tea. It got a cake.",
            ]))
        }
        guard self.longest >= 300 else { return scenes }
        let words = "\(self.longest.formatted()) words"
        scenes.append(ReviewScene(.longest, "Your longest dictation", lines, [
            .init(words, "in a single take", "“Quick note,” you said."),
            .init(words, "in one go", "Somewhere in there, you presumably took a breath."),
            .init(words, "in a single take", "The printer has asked for a break."),
        ]))
        if self.singles >= 5 {
            let times = "\(self.singles.formatted()) times"
            scenes.append(ReviewScene(.singles, "Meanwhile…", lines, [
                .init(times, "you dictated just one word", "We don’t know which one. We hope it was “no”."),
                .init(times, "you said one word and left the stage", "The critics called it “brief”."),
                .init(times, "you dictated just one word", "A whole microphone. One word. Respect."),
            ]))
        }
        return scenes
    }

    private func peakScene(_ hour: Int, _ lines: ReviewLines) -> ReviewScene {
        let time = DateFormatter()
        time.dateFormat = "h a"
        // The histogram already uses local wall-clock hours.
        time.timeZone = .gmt
        func label(_ h: Int) -> String {
            time.string(from: Date(timeIntervalSinceReferenceDate: Double(h % 24) * 3600))
        }
        let captions = if hour >= 21 || hour < 5 {
            ["Everyone else went to bed. You had notes.", "The neighbors know your roadmap.", "The moon has started taking minutes."]
        } else if hour < 10 {
            ["The mic was up before the coffee.", "The birds had competition.", "Good morning to you and your microphone."]
        } else {
            ["Your mic had a regular appointment.", "Prime time, by your own schedule.", "Some people take a break around now. You took dictation."]
        }
        let detail = "to \(label(hour + 1)), with \(self.peakCount.formatted()) dictations"
        return ReviewScene(.peak, "Your busiest hour", lines, label(hour), detail, captions)
    }

    static func percent(_ count: Int, of total: Int) -> String {
        (Double(count) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
    }

    /// Only display recognized names. Custom IDs can contain private endpoint or deployment names.
    private static func editorName(_ id: String) -> String? {
        switch id {
        case "fluid-1.1-splash": return "Splash"
        case "fluid-1.1-ripple": return "Ripple"
        case "fluid-1-pico-96k-dflash": return "Fluid 1 Pico"
        case "fluid-1-mini-96k-dflash": return "Fluid 1 Mini"
        case "fluid-1": return "Fluid 1"
        default:
            return ModelRepository.builtInProviderIDs.contains { ModelRepository.shared.defaultModels(for: $0).contains(id) } ? id : nil
        }
    }
}
