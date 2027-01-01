import Combine
import SwiftUI

struct YearReviewView: View {
    let review: YearReview
    @Environment(\.theme) private var theme
    @AppStorage("yearReview.collapsed") private var collapsed = 0
    @Binding var playingYear: Int?

    var body: some View {
        Group {
            if self.collapsed == self.review.period.year {
                ReviewBanner(review: self.review, play: self.start)
            } else {
                self.intro
            }
        }
        .onChange(of: self.playingYear) { previous, current in
            if previous == self.review.period.year, current == nil {
                self.collapsed = self.review.period.year
            }
        }
    }

    private var intro: some View {
        let cover = self.review.cover(.saved(year: self.review.period.year))
        let look = self.theme.look
        return FluidSurfaceCard(padding: self.theme.metrics.spacing.xxl) {
            VStack(spacing: 12) {
                HStack {
                    Text(cover.label).fluidText(.sectionLabel)
                    Spacer()
                    FluidCloseButton(action: self.close)
                }.foregroundStyle(look.secondaryText)
                ReviewCover(scene: cover)
                Text(self.review.period.scope)
                    .fluidText(.label).foregroundStyle(look.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                FluidHairline()
                Button("Play my year", systemImage: "play.fill", action: self.start)
                    .fluidAction(.primary, size: .large).help("Play in this window")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.foregroundStyle(look.text)
    }

    private func start() {
        self.playingYear = self.review.period.year
        AnalyticsService.shared.recordReview(.played(.stats))
        YearReviewInvitation.shared.consume(year: self.review.period.year)
    }

    private func close() {
        self.collapsed = self.review.period.year
        YearReviewInvitation.shared.consume(year: self.review.period.year)
    }
}

/// Holds the review's place while its stats load, so the page below doesn't jump.
struct YearReviewPlaceholder: View {
    let year: Int
    @AppStorage("yearReview.collapsed") private var collapsed = 0

    var body: some View {
        FluidSurfaceCard(padding: 0) {
            // The heights of `ReviewBanner` and of the full introduction.
            Color.clear.frame(height: self.collapsed == self.year ? 164 : 403)
        }
        .accessibilityHidden(true)
    }
}

private struct ReviewBanner: View {
    let review: YearReview
    let play: () -> Void
    @Environment(\.theme) private var theme

    private var teaser: String {
        "\(self.review.days.formatted()) days on the mic. What made the cut?"
    }

    var body: some View {
        Button(action: self.play) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your year out loud")
                        .font(.fluidSystem(size: 34, weight: .medium, design: .serif))
                        .tracking(-0.9)
                        .foregroundStyle(self.theme.look.text)
                    Text(self.teaser)
                        .font(.fluidSystem(size: 14))
                        .foregroundStyle(self.theme.look.secondaryText)
                    FluidActionLabel(title: "Play my year", role: .primary, size: .large).padding(.top, 12)
                }
                .fixedSize()
                .padding(24)
                ReviewCassette(year: self.review.period.year)
                    .frame(height: 164)
            }
            .clipShape(RoundedRectangle(cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius, style: .continuous))
        }
        .fluidCardButton(padding: 0)
        .accessibilityLabel("Play my year, \(String(self.review.period.year)). \(self.teaser)")
    }
}

/// The one-row invitation on Home. The full banner lives in Stats.
struct ReviewHomeBanner: View {
    let year: Int
    let play: () -> Void
    let dismiss: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: self.play) {
            HStack(spacing: 14) {
                ReviewCassette(year: self.year, showsWave: false).frame(width: 104, height: 60)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your year out loud").fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
                    Text("Play your \(String(self.year)) highlights.")
                        .fluidText(.body).foregroundStyle(self.theme.look.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 12).padding(.trailing, 52).padding(.vertical, 6)
        }
        .fluidCardButton(padding: 0)
        .overlay(alignment: .trailing) {
            Button("Dismiss", systemImage: "xmark", action: self.dismiss)
                .labelStyle(.iconOnly).fluidAction(size: .icon, quiet: true)
                .help("Hide this from Home. It stays in Stats.")
                .padding(.trailing, 14)
        }
    }
}

struct ReviewWindowContent: View {
    let year: Int
    let meetingHistory: MeetingHistorySnapshot
    let close: () -> Void
    @ObservedObject private var stats = StatsSnapshotStore.shared
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            self.theme.look.canvas.ignoresSafeArea()
            if let review = self.stats.snapshot?.yearReview, review.period.year == self.year {
                ReviewPlayer(review: review, meetingHistory: self.meetingHistory, close: self.close)
            } else {
                Color.clear.onAppear(perform: self.close)
            }
        }
    }
}

private struct ReviewPlayer: View {
    let review: YearReview
    @ObservedObject var meetingHistory: MeetingHistorySnapshot
    let close: () -> Void
    @State private var selection = ReviewScene.Kind.privacy
    @State private var extras: ReviewExtras?
    @State private var finished = false

    var body: some View {
        ZStack {
            if let extras {
                self.player(extras)
            } else {
                HStack {
                    ProgressView("Preparing your highlights…")
                    Button("Cancel", action: self.close).fluidAction()
                }.frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .task {
            if !self.meetingHistory.hasLoaded { await self.meetingHistory.refresh() }
            if !Task.isCancelled { self.loadExtras() }
        }
        .onReceive(SettingsStore.shared.objectWillChange.receive(on: DispatchQueue.main)) { _ in self.reload() }
        .onReceive(ChatHistoryStore.shared.$sessions.dropFirst().receive(on: DispatchQueue.main)) { _ in self.reload() }
        .onReceive(FileTranscriptionHistoryStore.shared.$entries.dropFirst().receive(on: DispatchQueue.main)) { _ in self.reload() }
        .onReceive(self.meetingHistory.$sessions.dropFirst().receive(on: DispatchQueue.main)) { _ in self.reload() }
        .onChange(of: self.review) { _, _ in self.reload() }
        .onChange(of: self.selection) { _, slide in
            guard slide == .finale, !self.finished else { return }
            self.finished = true
            AnalyticsService.shared.recordReview(.finished)
        }
        .onDisappear {
            if self.extras != nil { AnalyticsService.shared.recordReview(.closed(self.selection)) }
        }
    }

    private func loadExtras() {
        // The Stats snapshot can be hours old, and only new dictations refresh it.
        let period = self.review.period.extended(to: Date(), calendar: .current)
        self.extras = ReviewExtras.load(period: period, meetings: self.meetingHistory.sessions)
    }

    private func reload() {
        if self.extras != nil { self.loadExtras() }
    }

    private func player(_ extras: ReviewExtras) -> some View {
        let settings = SettingsStore.shared
        let scenes = self.review.scenes(
            typingWPM: settings.userTypingWPM,
            weekdays: settings.weekendsDontBreakStreak,
            extras: extras,
            lines: .saved(year: self.review.period.year)
        )
        let index = scenes.firstIndex { $0.id == self.selection } ?? 0
        let scene = scenes[index]
        return ReviewStage(
            slide: ReviewSlide(
                scene: scene,
                review: self.review,
                typingWPM: settings.userTypingWPM,
                weekdays: settings.weekendsDontBreakStreak
            ),
            position: index,
            total: scenes.count,
            close: self.close,
            navigate: { offset in
                let target = index + offset
                guard scenes.indices.contains(target) else { return }
                self.selection = scenes[target].id
            }
        )
        .id(scene.id)
        .onChange(of: scenes.map(\.id), initial: true) { _, ids in
            if !ids.contains(self.selection) { self.selection = .privacy }
        }
    }
}

/// Each scene has a fresh identity and clock. Only the current scene renders on the timeline.
private struct ReviewStage: View {
    let slide: ReviewSlide
    let position: Int
    let total: Int
    let close: () -> Void
    let navigate: (Int) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var active
    @State private var clock = ReviewPlayback()
    @State private var paused = false
    @State private var export: ReviewSlide?
    @FocusState private var focused: Bool

    private var last: Bool {
        self.slide.scene.id == .finale
    }

    private var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    var body: some View {
        GeometryReader { geometry in
            // Keep playback controls readable on a large external display.
            let scale = max(1, min(geometry.size.width / 1550, geometry.size.height / 900))
            let width = geometry.size.width / scale
            let height = geometry.size.height / scale
            let inset = max(24, min(width, height) * 0.06)
            VStack(spacing: 18) {
                self.animated { time in
                    self.progress(fraction: time / ReviewPlayback.duration)
                        .onChange(of: time >= ReviewPlayback.duration) { _, ended in
                            if ended { self.clock.pause(at: self.now) }
                        }
                }
                self.header
                self.art
                self.footer
            }
            .padding(.horizontal, inset)
            .padding(.vertical, inset * 0.72)
            .frame(width: width, height: height)
            .scaleEffect(scale, anchor: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(self.theme.look.text)
        .background(self.theme.look.canvas.ignoresSafeArea())
        .buttonStyle(.plain)
        .focusable().focused(self.$focused).focusEffectDisabled()
        .onAppear {
            self.focused = true
            if !self.paused { self.clock.play(at: self.now) }
        }
        .onChange(of: self.active) { _, _ in self.updatePlayback() }
        .onChange(of: self.export?.id) { _, _ in self.updatePlayback() }
        .sheet(item: self.$export, onDismiss: { self.focused = true }) { export in
            YearReviewShareSheet(slide: export)
        }
        .onKeyPress(.leftArrow) { self.navigate(-1); return .handled }
        .onKeyPress(.rightArrow) { self.navigate(1); return .handled }
        .onKeyPress(.escape) { self.close(); return .handled }
        .onKeyPress(.space) { self.toggle(); return .handled }
    }

    private func updatePlayback() {
        if self.active == .inactive || self.paused || self.export != nil {
            self.clock.pause(at: self.now)
        } else {
            self.clock.play(at: self.now)
        }
    }

    private func animated(@ViewBuilder _ content: @escaping (TimeInterval) -> some View) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !self.clock.running)) { _ in
            content(self.clock.time(at: self.now))
        }
    }

    private var art: some View {
        self.animated { time in
            GeometryReader { area in
                let scale = min(area.size.width / 750, area.size.height / 330)
                ReviewSceneBody(slide: self.slide, motion: ReviewMotion(time: self.reduceMotion ? ReviewPlayback.duration : time))
                    .frame(width: 750, height: 330)
                    .scaleEffect(scale)
                    .frame(width: area.size.width, height: area.size.height)
            }
        }
    }

    private func progress(fraction: Double) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<self.total, id: \.self) { step in
                FluidProgressBar(fraction: step == self.position ? fraction : (step < self.position ? 1 : 0), height: 4)
            }
        }.accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 18) {
            Text(self.slide.scene.label).font(.fluidSystem(size: 17, weight: .semibold))
            Text("\(self.position + 1) / \(self.total)").fluidMonospacedDigit()
                .foregroundStyle(self.theme.look.secondaryText)
            Spacer()
            if !self.last {
                Button("Share", systemImage: "square.and.arrow.up", action: self.share)
                    .fluidAction().help("Preview and share this slide")
            }
            let label = self.clock.finished ? "Replay highlight" : (self.paused ? "Resume" : "Pause")
            let icon = self.clock.finished ? "arrow.counterclockwise" : (self.paused ? "play.fill" : "pause.fill")
            Button(label, systemImage: icon, action: self.toggle)
                .labelStyle(.iconOnly).fluidAction(size: .icon, quiet: true).help(label)
            Button("Close", systemImage: "xmark", action: self.close)
                .labelStyle(.iconOnly).fluidAction(size: .icon, quiet: true).help("Exit story (Esc)")
        }.font(.fluidSystem(size: 17, weight: .medium))
    }

    private var footer: some View {
        VStack(spacing: 20) {
            Text(self.slide.review.period.scope)
                .font(.fluidSystem(size: 14)).foregroundStyle(self.theme.look.secondaryText)
                .frame(maxWidth: .infinity, alignment: .trailing)
            FluidHairline()
            HStack(spacing: 18) {
                Button("Previous", systemImage: "chevron.left") { self.navigate(-1) }
                    .fluidAction(size: .large).disabled(self.position == 0)
                Spacer()
                if self.last {
                    Button("Replay my year", systemImage: "arrow.counterclockwise") { self.navigate(-self.position) }
                        .fluidAction(size: .large)
                    Button("Share my year", systemImage: "square.and.arrow.up", action: self.share)
                        .fluidAction(.primary, size: .large).help("Preview and share this slide")
                } else {
                    Button { self.navigate(1) } label: {
                        HStack(spacing: 10) {
                            Text("Next")
                            Image(systemName: "chevron.right").font(.fluidSystem(.caption).bold())
                        }.frame(minWidth: 78)
                    }
                    .fluidAction(self.clock.finished ? .primary : .secondary, size: .large)
                    .scaleEffect(self.clock.finished && !self.reduceMotion ? 1.08 : 1, anchor: .trailing)
                    .animation(self.reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.7), value: self.clock.finished)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func share() {
        self.export = self.slide
        AnalyticsService.shared.recordReview(.shareOpened(self.slide.scene.id))
    }

    private func toggle() {
        if self.clock.finished {
            self.clock = ReviewPlayback()
            self.paused = false
        } else {
            self.paused.toggle()
        }
        if self.paused {
            self.clock.pause(at: self.now)
        } else {
            self.clock.play(at: self.now)
        }
    }
}

struct ReviewSceneBody: View {
    let slide: ReviewSlide
    let motion: ReviewMotion
    var portrait = false
    @Environment(\.theme) private var theme

    private var scene: ReviewScene {
        self.slide.scene
    }

    var body: some View {
        Group {
            if self.scene.id == .finale {
                self.finale
            } else if self.portrait {
                VStack(spacing: 42) {
                    self.headline
                    if self.scene.id.illustrated {
                        self.art.frame(height: 380)
                    } else {
                        self.art.frame(height: 300).scaleEffect(1.5)
                    }
                    self.caption
                }.multilineTextAlignment(.center)
            } else {
                HStack(spacing: 34) {
                    self.textColumn.accessibilityElement(children: .combine)
                    if self.scene.id.illustrated {
                        self.art.frame(width: 400)
                    } else {
                        self.art
                            .scaleEffect(1.16)
                            .frame(width: 296, height: 230)
                            .offset(y: 22 * (1 - self.motion.spring(0.15)))
                            .opacity(self.motion.ramp(0.08, 0.45))
                    }
                }
            }
        }
        .opacity(self.motion.ramp(0, 0.22))
    }

    private var art: some View {
        YearReviewArt(slide: self.slide, motion: self.motion)
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 19) {
            self.headline
            self.caption
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: some View {
        let style = self.scene.id.titleStyle
        let numeric = style != .text
        let stacked = style == .count && !self.portrait
        let size: CGFloat = numeric ? (stacked ? 66 : 80) : 49
        return VStack(alignment: self.portrait ? .center : .leading, spacing: 6) {
            Group {
                if self.scene.id == .words {
                    Text(Int((Double(self.slide.review.words) * self.motion.ramp(0.1, 1.35)).rounded()).formatted())
                        .accessibilityLabel(self.scene.title)
                } else {
                    Text(self.scene.title)
                }
            }
            .font(.fluidSystem(size: size, weight: .semibold))
            .tracking(numeric ? -3 : -1.6)
            .lineLimit(numeric && !stacked ? 1 : 2).minimumScaleFactor(0.38)
            Text(self.scene.detail).font(.fluidSystem(size: self.portrait ? 24 : 19, weight: .medium))
                .opacity(self.motion.ramp(0.3, 0.72))
        }
        .offset(y: (1 - self.motion.spring()) * 16)
    }

    private var caption: some View {
        Text(self.scene.caption)
            .font(.fluidSystem(size: self.portrait ? 22 : 16))
            .foregroundStyle(self.theme.look.secondaryText)
            .offset(y: (1 - self.motion.spring(1.55)) * 8)
            .opacity(self.motion.ramp(1.55, 2.05))
    }

    private var finale: some View {
        let cast = ReviewCurtainCall(cast: self.scene.cast, peakHour: self.slide.review.peakHour, motion: self.motion)
        return VStack(spacing: self.portrait ? 64 : 34) {
            if self.portrait {
                VStack(spacing: 24) {
                    self.headline
                    self.caption
                }.multilineTextAlignment(.center)
                cast.frame(height: 150)
            } else {
                HStack(spacing: 34) {
                    self.textColumn
                    cast.frame(width: 340, height: 110)
                }
            }
            self.totals
        }
    }

    private var totals: some View {
        let alignment: HorizontalAlignment = self.portrait ? .center : .leading
        return HStack(spacing: 0) {
            ForEach(Array(ReviewTotals(review: self.slide.review, typingWPM: self.slide.typingWPM).metrics.enumerated()), id: \.offset) { index, metric in
                let delay = 0.55 + 0.16 * Double(index)
                VStack(alignment: alignment, spacing: 3) {
                    Text(metric.1).font(.fluidSystem(size: 24, weight: .medium))
                    Text(metric.0).font(.fluidSystem(size: 14)).foregroundStyle(self.theme.look.secondaryText)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: self.portrait ? .center : .leading)
                .offset(y: (1 - self.motion.spring(delay)) * 16)
                .opacity(self.motion.ramp(delay, delay + 0.3))
                .accessibilityElement(children: .combine)
            }
        }
    }
}
