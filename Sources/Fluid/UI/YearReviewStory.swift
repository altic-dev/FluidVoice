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

struct ReviewScene: Identifiable {
    enum Kind {
        case cover, privacy, words, time, apps, comparison, speech, cleanup, editor, dictionary, command
        case meetings, files, peak, streak, longest, singles, finale
    }

    let id: Kind
    let label: String
    let title: String
    let detail: String
    let caption: String
    let bars: [YearReview.App]

    init(_ id: Kind, _ label: String, _ title: String, _ detail: String, _ caption: String, bars: [YearReview.App] = []) {
        self.id = id
        self.label = label
        self.title = title
        self.detail = detail
        self.caption = caption
        self.bars = bars
    }
}

extension YearReview {
    var cover: ReviewScene {
        ReviewScene(
            .cover,
            "\(self.period.year) in review",
            "Your year\nout loud",
            "",
            "Your keyboard would like a word."
        )
    }

    func scenes(typingWPM: Int, weekdays: Bool, extras: ReviewExtras) -> [ReviewScene] {
        let minutes = StatsSnapshot.savedMinutes(words: self.words, typingWPM: typingWPM)
        let pages = self.words / 275
        let pageCopy = pages >= 2 ? "That’s about \(pages.formatted()) paperback pages." : "Your first chapter is underway."
        var scenes = [
            ReviewScene(
                .privacy,
                "Before we start",
                "Your Mac did\nthe math.",
                "Every stat in this story comes from FluidVoice data saved on this Mac.",
                "The cloud slept through the whole thing."
            ),
            ReviewScene(
                .words,
                "Your words",
                self.words.formatted(),
                "words across \(self.count.formatted()) dictations",
                pages >= 100 ? pageCopy + " All you need now is a plot." : pageCopy
            ),
        ]
        if minutes > 0 {
            let joke = minutes >= 60 ? "Enough for \((minutes / 30).formatted()) half-hour meetings. Please don’t." : "A few minutes here and there add up."
            scenes.append(ReviewScene(
                .time,
                "Estimated time saved",
                StatsSnapshot.formatMinutes(minutes),
                "you could spend away from the keyboard",
                joke
            ))
        }
        scenes += self.appScenes
        let speechName = self.speech.flatMap { SettingsStore.SpeechModel(rawValue: $0.id)?.displayName }
        if let speech = self.speech, let name = speechName {
            let joke = name.contains("Parakeet") ? "Finally, a parakeet that writes things down." : "This one had a standing appointment."
            scenes.append(ReviewScene(
                .speech,
                "Your speech model",
                name,
                "\(speech.count.formatted()) of \(speech.known.formatted()) known selections",
                joke
            ))
        }
        if self.cleanups >= 10 {
            scenes.append(ReviewScene(
                .cleanup,
                "AI post-processing",
                self.cleanups.formatted(),
                "dictations went through AI cleanup",
                "That’s \(Self.percent(self.cleanups, of: self.count)) of your dictations. Your commas had backup."
            ))
            if let editor = self.editor, let name = Self.editorName(editor.id) {
                let joke = speechName.map { "\($0) took dictation. \(name) had the last word." } ?? "Your most frequent second opinion."
                scenes.append(ReviewScene(
                    .editor,
                    "Your top cleanup model",
                    name,
                    "\(editor.count.formatted()) of \(self.cleanups.formatted()) AI cleanups",
                    joke
                ))
            }
        }
        if extras.dictionary >= 3 {
            scenes.append(ReviewScene(
                .dictionary,
                "Custom dictionary",
                "\(extras.dictionary.formatted()) entries",
                "in your custom dictionary today",
                "You gave FluidVoice a spelling lesson. It took notes."
            ))
        }
        if extras.chats >= 2 {
            scenes.append(ReviewScene(
                .command,
                "Command Mode",
                "\(extras.chats.formatted()) chats",
                "you started in Command Mode",
                "Your Mac got promoted from stenographer to assistant."
            ))
        }
        if extras.meetings >= 2 {
            scenes.append(ReviewScene(
                .meetings,
                "FluidMeet",
                "\(extras.meetings.formatted()) meetings",
                "spanning \(StatsSnapshot.formatMinutes(Int(extras.meetingSeconds / 60))) in FluidMeet",
                "That’s a lot of people checking if you can hear them."
            ))
        }
        if extras.files >= 2 {
            scenes.append(ReviewScene(
                .files,
                "File transcription",
                "\(extras.files.formatted()) files",
                "\(StatsSnapshot.formatMinutes(Int(extras.fileSeconds / 60))) of audio turned into text",
                "The rewind button finally got a day off."
            ))
        }
        if let hour = self.peakHour {
            let time = DateFormatter()
            time.dateFormat = "h a"
            // The histogram already uses local wall-clock hours.
            time.timeZone = .gmt
            func label(_ h: Int) -> String {
                time.string(from: Date(timeIntervalSinceReferenceDate: Double(h % 24) * 3600))
            }
            let joke = hour >= 21 || hour < 5 ? "Your brain saw “Do Not Disturb” and took it personally." :
                (hour < 10 ? "The mic was up before the coffee." : "Your mic had a regular appointment.")
            scenes.append(ReviewScene(
                .peak,
                "Your busiest hour",
                label(hour),
                "to \(label(hour + 1)), with \(self.peakCount.formatted()) dictations",
                joke
            ))
        }
        let run = weekdays ? self.weekdayBest : self.best
        if run >= 7 {
            scenes.append(ReviewScene(
                .streak,
                "Your longest streak",
                "\(run) \(weekdays ? "weekdays" : "days")",
                "in a row, out of \(self.days) active days",
                run >= 21 ? "By week three, the mic knew your order." : "Your mic knew you’d be back."
            ))
        }
        if self.longest >= 300 {
            scenes.append(ReviewScene(
                .longest,
                "Your longest dictation",
                "\(self.longest.formatted()) words",
                "in a single take",
                "At some point, “one quick thing” became a keynote."
            ))
            if self.singles >= 5 {
                scenes.append(ReviewScene(
                    .singles,
                    "Meanwhile…",
                    "\(self.singles.formatted()) times",
                    "you dictated just one word",
                    "A whole microphone. One word. Respect."
                ))
            }
        }
        scenes.append(ReviewScene(
            .finale,
            "Your year at a glance",
            self.words.formatted(),
            "words dictated in \(self.period.year)",
            "Your keyboard would like to renew this arrangement."
        ))
        return scenes
    }

    private var appScenes: [ReviewScene] {
        guard let top = self.apps.first else { return [] }
        let tied = self.apps.dropFirst().first?.sessions == top.sessions
        let names = self.apps.prefix { $0.sessions == top.sessions }.map(\.name).joined(separator: " & ")
        let share = top.sessions * 100 < self.count ? "under 1%" : Self.percent(top.sessions, of: self.count)
        let detail = tied ? "\(top.dictationCount) each" : "\(top.dictationCount), \(share) of your total"
        let joke: String
        if top.sessions == 1 {
            joke = "A cameo still counts."
        } else if tied {
            joke = "A photo finish. You split the mic."
        } else {
            joke = top.name == "Slack" ? "Your keyboard has muted this channel." : "You two had a lot to talk about."
        }
        var result = [ReviewScene(
            .apps,
            self.apps.count == 1 ? "Your most-used app" : "Your top apps",
            names,
            detail,
            joke,
            bars: self.apps
        )]
        guard top.sessions >= 20, let other = self.apps.dropFirst().filter({ $0.sessions >= 20 }).max(by: {
            abs(log($0.average / top.average)) < abs(log($1.average / top.average))
        }) else { return result }
        let pair = [top, other].sorted { $0.average < $1.average }
        let ratio = pair[1].average / pair[0].average
        guard ratio >= 2 else { return result }
        result.append(ReviewScene(
            .comparison,
            "Where you went long",
            ratio.formatted(.number.precision(.fractionLength(0...1))) + "×",
            "as many words per dictation in \(pair[1].name) as in \(pair[0].name)",
            "\(pair[0].name) got the trailer. \(pair[1].name) got the director’s cut.",
            bars: pair
        ))
        return result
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
