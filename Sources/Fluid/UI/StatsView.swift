import SwiftUI

struct StatsView: View {
    @Binding var playingYear: Int?
    @ObservedObject private var historyStore = TranscriptionHistoryStore.shared
    @ObservedObject private var statsStore = StatsSnapshotStore.shared
    @ObservedObject private var invitation = YearReviewInvitation.shared
    @State private var presented = false
    @State private var statsOwner = UUID()
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme

    @State private var showShareSheet = false
    @State private var showWPMEditor: Bool = false
    @State private var editingWPM: String = ""
    private var stats: StatsSnapshot {
        (self.statsStore.snapshot ?? StatsSnapshot()).usingWeekdays(self.settings.weekendsDontBreakStreak)
    }

    var body: some View {
        ScrollViewReader { proxy in
            self.statsPage
                .onChange(of: self.readyRequest, initial: true) { _, request in
                    guard let request else { return }
                    let year = request.year
                    self.invitation.request = nil
                    guard self.stats.yearReview?.period.year == year else { return }
                    self.playingYear = year
                    AnalyticsService.shared.recordReview(.played(request.source))
                    proxy.scrollTo(year, anchor: .top)
                    self.invitation.consume(year: year)
                }
        }
        .onAppear { self.statsStore.activate(self.statsOwner) }
        .onFluidPagePresented { self.presented = true }
        .onDisappear {
            self.presented = false
            self.statsStore.deactivate(self.statsOwner)
        }
    }

    private var readyRequest: YearReviewRequest? {
        guard self.presented, self.historyStore.hasLoaded, !self.statsStore.isUpdating, self.statsStore.snapshot != nil else { return nil }
        return self.invitation.request
    }

    private var isLoading: Bool {
        self.statsStore.snapshot == nil
    }

    private var statsPage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: self.theme.metrics.spacing.lg) {
                // First, so the parts that load later never move today's numbers.
                self.todayHeaderCard

                if let review = self.stats.yearReview {
                    YearReviewView(review: review, playingYear: self.$playingYear)
                        .id(review.period.year)
                } else if self.isLoading, let year = ReviewPeriod.currentYear {
                    YearReviewPlaceholder(year: year)
                }

                Group {
                    StatsActivityView(snapshot: self.stats)

                    VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                        StatsSectionHeading(title: "All time", subtitle: "From your saved history")
                        self.allTimeCards
                    }

                    StatsHighlightsView(snapshot: self.stats)
                }
                .fluidPlaceholder(self.isLoading ? "Loading statistics" : nil)
            }
            .fluidPageContent(width: .overview)
        }
        .fluidCanvas()
        .fluidPageActions {
            Button("Share my stats", systemImage: "square.and.arrow.up") { self.showShareSheet = true }
                .disabled(self.isLoading)
                .help("Make an image of your stats to post or send")
        }
        .fluidPopup(isPresented: self.$showShareSheet, size: .fitted) {
            StatsShareSheet(content: self.shareContent) { self.showShareSheet = false }
        }
    }

    private var shareContent: StatsShareContent {
        StatsShareContent(
            totalWords: self.stats.totalWords,
            timeSaved: self.stats.formattedTimeSaved(typingWPM: self.settings.userTypingWPM),
            currentStreak: self.stats.currentStreak,
            totalTranscriptions: self.stats.totalTranscriptions,
            keystrokesSaved: self.stats.totalCharacters,
            aiPolishRate: self.stats.aiEnhancementRate,
            talkingWordsPerMinute: self.stats.talkingWordsPerMinute,
            biggestDayWords: self.stats.mostWordsInDay,
            longestDictationWords: self.stats.longestTranscriptionWords,
            activity: self.stats.dailyWordCounts(days: 30).map(\.words)
        )
    }

    // MARK: - Today Header

    private var todayHeaderCard: some View {
        let summary = self.historyStore.todaySummary
        return StatsTodayHero(
            words: summary.words,
            sessions: summary.transcriptions,
            savedMinutes: summary.timeSavedMinutes(typingWPM: self.settings.userTypingWPM),
            streak: self.isLoading ? nil : self.stats.currentStreak,
            // Seven blank days while loading, so the row of dots keeps its place.
            activity: self.isLoading
                ? (-6...0).map { (date: Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double($0) * 86_400), words: 0) }
                : self.stats.dailyWordCounts(days: 7)
        )
    }

    // MARK: - All time

    private var allTimeCards: some View {
        let gap = self.theme.metrics.spacing.lg
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: gap) {
                self.timeSavedCard.frame(minWidth: 220)
                self.keystrokesCard.frame(minWidth: 220)
                self.fluidIntelligenceCard.frame(minWidth: 220)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: gap) {
                self.timeSavedCard
                self.keystrokesCard
                self.fluidIntelligenceCard
            }
        }
    }

    private var timeSavedCard: some View {
        StatCard(
            title: "Estimated time saved",
            value: self.stats.formattedTimeSaved(typingWPM: self.settings.userTypingWPM),
            note: "Compared with typing at \(self.settings.userTypingWPM) WPM"
        )
        // Over the card, so the button doesn't make it taller than its neighbors.
        .overlay(alignment: .topTrailing) {
            Button("Change your typing speed", systemImage: "pencil") {
                self.editingWPM = "\(self.settings.userTypingWPM)"
                self.showWPMEditor = true
            }
            .labelStyle(.iconOnly)
            .fluidAction(size: .icon, quiet: true)
            .help("Change your typing speed")
            .padding(self.theme.metrics.spacing.sm)
        }
        .fluidPopover(isPresented: self.$showWPMEditor) {
            self.wpmEditorPopover
        }
    }

    private var wpmEditorPopover: some View {
        let look = self.theme.look
        return VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text("Your Typing Speed")
                .fluidText(.rowTitle)
                .foregroundStyle(look.text)

            HStack {
                FluidTextField("WPM", text: self.$editingWPM)
                    .frame(width: 60)
                    .multilineTextAlignment(.center)

                Text("words per minute")
                    .fluidText(.label)
                    .foregroundStyle(look.secondaryText)
            }

            Text("Average typing: 40 WPM\nProfessional: 65-75 WPM")
                .fluidText(.label)
                .foregroundStyle(look.tertiaryText)

            HStack(spacing: self.theme.metrics.spacing.sm) {
                Button("Cancel") {
                    self.showWPMEditor = false
                }
                .fluidAction()

                Button("Save") {
                    if let wpm = Int(editingWPM), wpm > 0 {
                        self.settings.userTypingWPM = wpm
                    }
                    self.showWPMEditor = false
                }
                .fluidAction(.primary)
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 220)
    }

    private var keystrokesCard: some View {
        StatCard(title: "Keystrokes saved", value: self.stats.totalCharacters.formatted(), note: "Characters dictated instead of typed")
    }

    private var fluidIntelligenceCard: some View {
        StatCard(title: "Words fixed", value: self.stats.fluidFixedWords.formatted(), note: "By Fluid Intelligence in Smart mode")
    }
}

/// One all-time number: what it counts on top, the number and a short note under it.
private struct StatCard: View {
    @Environment(\.theme) private var theme
    let title: String
    let value: String
    let note: String

    var body: some View {
        let look = self.theme.look
        FluidSurfaceCard(padding: self.theme.metrics.spacing.lg) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text(self.title)
                    .fluidText(.label)
                    .foregroundStyle(look.secondaryText)
                Text(self.value)
                    .fluidText(.metric)
                    .foregroundStyle(look.text)
                    .fluidMonospacedDigit()
                Text(self.note)
                    .fluidText(.label)
                    .foregroundStyle(look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

#Preview {
    StatsView(playingYear: .constant(nil))
        .frame(width: 600, height: 800)
        .environment(\.theme, AppTheme.dark)
}
