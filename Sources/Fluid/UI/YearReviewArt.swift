import SwiftUI

/// A strip of light like the homepage wave. Each line is a damped spring, excited a little
/// later than its left neighbour. Exported cards use the same geometry at rest.
struct ReviewLightWave: View, Animatable {
    let ink: Color
    var phase: Double = 1
    /// When set, each word of the cover title strikes the strip instead of one passing pulse.
    var beats: ReviewMotion?
    var animatableData: Double {
        get { self.phase }
        set { self.phase = newValue }
    }

    nonisolated static func response(phase: Double, position: Double) -> Double {
        guard phase < 1 else { return 1 }
        let t = max(0, phase * 1.6 - position * 0.46)
        return 1 - exp(-6 * t) * (cos(12 * t) + 0.5 * sin(12 * t))
    }

    nonisolated static func struck(_ motion: ReviewMotion, position: Double) -> Double {
        let delay = abs(position - 0.5) * 0.9
        return zip(ReviewCover.beats, [0.12, 0.17, 0.25, 0.46]).reduce(0) { total, beat in
            total + beat.1 * motion.spring(beat.0 + delay, damping: 0.32)
        }
    }

    var body: some View {
        Canvas { context, size in
            let count = max(2, Int(size.width / 6))
            let pitch = size.width / CGFloat(count)
            let light = Gradient(stops: [
                .init(color: self.ink.opacity(0), location: 0),
                .init(color: self.ink.opacity(0.16), location: 0.34),
                .init(color: self.ink.opacity(0.47), location: 0.46),
                .init(color: self.ink, location: 0.5),
                .init(color: self.ink.opacity(0.56), location: 0.55),
                .init(color: self.ink.opacity(0.15), location: 0.71),
                .init(color: self.ink.opacity(0), location: 1),
            ])
            for i in 0..<count {
                let u = (Double(i) + 0.5) / Double(count)
                let response = self.beats.map { Self.struck($0, position: u) } ?? Self.response(phase: self.phase, position: u)
                let x = size.width * u
                let bend = 0.17 * sin(2.3 * .pi * u - 0.95) + 0.09 - 0.18 * u
                let center = size.height * (0.5 + bend * response)
                let spread = 0.23 + 0.12 * cos(3.1 * .pi * u - 2.2)
                let reach = min(size.height * (0.026 + spread * response), center, size.height - center)
                let start = CGPoint(x: x, y: center - reach)
                let end = CGPoint(x: x, y: center + reach)
                var ray = Path()
                ray.move(to: start)
                ray.addLine(to: end)
                let shade = GraphicsContext.Shading.linearGradient(light, startPoint: start, endPoint: end)
                context.opacity = 0.12
                context.stroke(ray, with: shade, lineWidth: pitch * 0.88)
                context.opacity = 1
                context.stroke(ray, with: shade, lineWidth: pitch * 0.36)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Each word of the title lands on the strip of light, harder every time.
struct ReviewCover: View {
    let scene: ReviewScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var clock = ReviewPlayback(length: Self.settled)

    nonisolated static let beats = [0.25, 0.7, 1.15, 1.7]
    /// The last word lands at 2.1 s and its ripple takes 1.6 s plus the travel time to settle.
    private static let settled = 4.2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !self.clock.running)) { _ in
            let time = self.clock.time(at: ProcessInfo.processInfo.systemUptime)
            let motion = ReviewMotion(time: self.reduceMotion ? ReviewPlayback.duration : time)
            ZStack {
                ReviewLightWave(ink: self.theme.look.text, beats: motion)
                    .frame(height: 210)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0.1),
                                .init(color: .clear, location: 0.26),
                                .init(color: .clear, location: 0.74),
                                .init(color: .white, location: 0.9),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .padding(.horizontal, -self.theme.metrics.spacing.xxl)
                VStack(spacing: 10) {
                    self.title(motion)
                    Text(self.scene.caption).fluidText(.subtitle).foregroundStyle(self.theme.look.secondaryText)
                        .opacity(motion.ramp(2.3, 2.8))
                }
                .multilineTextAlignment(.center)
                .containerRelativeFrame(.horizontal) { width, _ in min(340, max(215, width * 0.45)) }
            }
            .onChange(of: time >= Self.settled) { _, done in
                if done { self.clock.pause(at: ProcessInfo.processInfo.systemUptime) }
            }
        }
        .onAppear { self.clock.play(at: ProcessInfo.processInfo.systemUptime) }
        .onDisappear { self.clock.pause(at: ProcessInfo.processInfo.systemUptime) }
    }

    /// The hidden text sets the size, so words never move the layout as they land.
    private func title(_ motion: ReviewMotion) -> some View {
        self.titleText { _ in 1 }.hidden()
            .overlay {
                self.titleText { index in
                    let beat = index < Self.beats.count ? Self.beats[index] : 2.1
                    return motion.ramp(beat, beat + 0.15)
                }
                .offset(y: self.impact(motion))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(self.scene.title.replacingOccurrences(of: "\n", with: " "))
    }

    private func impact(_ motion: ReviewMotion) -> Double {
        Self.beats.enumerated().reduce(0) { total, beat in
            let since = motion.time - beat.element
            guard since > 0, since < 1 else { return total }
            return total + Double(beat.offset + 1) * 1.6 * exp(-7 * since) * cos(24 * since)
        }
    }

    private func titleText(_ opacity: (Int) -> Double) -> some View {
        var index = 0
        var text = AttributedString()
        for (row, line) in self.scene.title.split(separator: "\n").enumerated() {
            for (column, word) in line.split(separator: " ").enumerated() {
                let gap = column > 0 ? " " : (row > 0 ? "\n" : "")
                var piece = AttributedString(gap + word)
                piece.foregroundColor = self.theme.look.text.opacity(opacity(index))
                text += piece
                index += 1
            }
        }
        return Text(text).font(.fluidSystem(size: 61, weight: .semibold))
            .tracking(-2.2).lineLimit(2).minimumScaleFactor(0.55)
    }
}

/// A mixtape for the replay banner. The reels coast to rest after each interaction.
struct ReviewCassette: View {
    let year: Int
    var showsWave = true
    @Environment(\.theme) private var theme
    @Environment(\.fluidCardInteraction) private var interaction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    private var ink: Color {
        self.theme.look.text
    }

    private var paper: Color {
        self.theme.look.canvas
    }

    var body: some View {
        GeometryReader { area in
            let scale = min(1, area.size.width / 262)
            let hover = !self.reduceMotion && self.interaction.isHovered
            ZStack {
                if self.showsWave {
                    ReviewLightWave(ink: self.ink, phase: self.revealed || self.reduceMotion ? 1 : 0)
                        .mask(LinearGradient(
                            colors: [.clear, .white, .white, .white],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .opacity(hover ? 0.9 : 0.64)
                        .animation(self.reduceMotion ? nil : .linear(duration: 1.6), value: self.revealed)
                }

                ZStack {
                    self.tape
                        .compositingGroup()
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                        .rotationEffect(.degrees(hover ? -4 : -10))
                        .offset(y: hover ? -4 : 0)
                    Image(systemName: "sparkles").font(.fluidSystem(size: 21)).offset(x: -108, y: -49)
                    Image(systemName: "sparkle").font(.fluidSystem(size: 15)).offset(x: 113, y: 39)
                }
                .foregroundStyle(self.ink)
                .scaleEffect(scale * (hover ? 1.04 : 1))
                .animation(self.reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.72), value: hover)
            }
            .frame(width: area.size.width, height: area.size.height)
        }
        .onAppear { self.revealed = true }
        .accessibilityHidden(true)
    }

    private var tape: some View {
        VStack(spacing: 8) {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    self.stripes
                    Text(String(self.year))
                        .font(.fluidSystem(size: 26, weight: .black))
                        .tracking(-1.2)
                        .foregroundStyle(self.paper)
                        .fixedSize()
                    self.stripes
                }
                HStack(spacing: 8) {
                    self.reel
                    HStack(spacing: 5) {
                        ForEach(0..<9) { index in
                            Capsule().frame(width: 1, height: index.isMultiple(of: 4) ? 10 : 5)
                        }
                    }
                    .frame(width: 62, height: 14)
                    .background(self.ink.opacity(0.22), in: Capsule())
                    self.reel
                }
                .padding(4)
                .background(self.paper, in: Capsule())
            }
            .padding(.vertical, 6)
            .background(self.ink, in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 14) {
                ForEach(0..<4) { index in
                    let size: CGFloat = index == 0 || index == 3 ? 7 : 4
                    Circle().fill(self.ink).frame(width: size, height: size)
                }
            }
            .frame(width: 114, height: 16)
            .background(self.ink.opacity(0.18), in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
        }
        .padding([.top, .horizontal], 8)
        .frame(width: 188)
        .background(self.paper, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(self.ink.opacity(0.65), lineWidth: 1.5))
    }

    private var stripes: some View {
        VStack(spacing: 2) {
            ForEach(0..<3) { _ in Rectangle().fill(self.paper).frame(height: 2) }
        }
    }

    private var reel: some View {
        ZStack {
            Circle().strokeBorder(self.ink, lineWidth: 3)
            ForEach(0..<6) { tooth in
                Rectangle().frame(width: 3, height: 5).offset(y: -8)
                    .rotationEffect(.degrees(Double(tooth) * 60))
            }
        }
        .frame(width: 25, height: 25)
        .rotationEffect(.degrees(self.interaction.isHovered && !self.reduceMotion ? 210 : 0))
        .animation(self.reduceMotion ? nil : .easeOut(duration: 1.1), value: self.interaction.isHovered)
    }
}

struct YearReviewArt: View {
    let slide: ReviewSlide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    let motion: ReviewMotion
    @State private var tilt = CGSize.zero

    private var scene: ReviewScene {
        self.slide.scene
    }

    private var review: YearReview {
        self.slide.review
    }

    private var look: AppTheme.Look {
        self.theme.look
    }

    private var canTilt: Bool {
        switch self.scene.id {
        case .command, .files: !self.reduceMotion
        default: false
        }
    }

    var body: some View {
        Group {
            if self.scene.id.illustrated {
                ReviewIllustration(slide: self.slide, motion: self.motion)
            } else {
                self.tiltingMark
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(self.scene.bars.map { app in
            let amount = self.scene.id == .apps ? app.dictationCount : "\(Int(app.average.rounded())) words per dictation"
            return "\(app.name), \(amount)"
        }.joined(separator: ". "))
        .accessibilityHidden(self.scene.bars.isEmpty)
    }

    private var tiltingMark: some View {
        self.mark
            .font(.fluidSystem(size: 16, weight: .bold))
            .frame(width: 252, height: 190)
            .rotation3DEffect(.degrees(self.canTilt ? -self.tilt.height : 0), axis: (x: 1, y: 0, z: 0))
            .rotation3DEffect(.degrees(self.canTilt ? self.tilt.width : 0), axis: (x: 0, y: 1, z: 0))
            .animation(self.reduceMotion ? nil : .spring(response: 0.52, dampingFraction: 0.74), value: self.tilt)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard self.canTilt else { return }
                switch phase {
                case let .active(point):
                    self.tilt = CGSize(width: (point.x - 126) / 16, height: (point.y - 95) / 14)
                case .ended:
                    self.tilt = .zero
                }
            }
    }

    @ViewBuilder private var mark: some View {
        switch self.scene.id {
        case .comparison:
            VStack(spacing: 12) {
                ForEach(self.scene.bars) { app in
                    let words = Int(app.average.rounded())
                    self.bar(app.name, "\(words.formatted()) \(words == 1 ? "word" : "words")", app.average / (self.scene.bars.last?.average ?? 1))
                }
            }
        case .speech:
            if let model = self.review.speech {
                ZStack {
                    Circle().stroke(self.look.quietFill, lineWidth: 13)
                    Circle().trim(from: 0, to: self.motion.ramp(0.2, 1.75) * Double(model.count) / Double(model.known))
                        .stroke(self.look.data, style: StrokeStyle(lineWidth: 13, lineCap: .round)).rotationEffect(.degrees(-90))
                    Text(YearReview.percent(model.count, of: model.known)).font(.fluidSystem(size: 35, weight: .bold))
                }.frame(width: 156, height: 156)
            }
        case .editor:
            VStack(spacing: 10) {
                if let id = self.review.speech?.id, let name = SettingsStore.SpeechModel(rawValue: id)?.displayName {
                    Text(name).lineLimit(1).minimumScaleFactor(0.6)
                }
                self.wave().frame(height: 54)
                Text(self.scene.title).lineLimit(1).minimumScaleFactor(0.6)
                Capsule().fill(self.look.data).frame(width: 124, height: 3).scaleEffect(x: self.motion.spring(1.1), anchor: .leading)
            }
        case .command:
            self.commandAssistant
        case .files:
            self.documents
        default:
            EmptyView()
        }
    }

    /// A voice reaches the terminal, then the little computer acknowledges the command.
    private var commandAssistant: some View {
        let arrive = self.motion.spring(0.08, damping: 0.66)
        let listen = self.motion.spring(0.7) - self.motion.spring(2.15)
        let nod = self.motion.ramp(2.5, 2.72) - self.motion.spring(2.72, damping: 0.5)
        let casing = self.look.text
        let screen = self.look.canvas
        return ZStack {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    self.terminalFace
                        .frame(width: 111, height: 84)
                        .background(screen, in: RoundedRectangle(cornerRadius: 17))
                    HStack {
                        Circle().frame(width: 6, height: 6)
                        Spacer()
                        Capsule().frame(width: 44, height: 5)
                    }.foregroundStyle(screen).frame(width: 97)
                }
                .padding(13)
                .background(casing, in: RoundedRectangle(cornerRadius: 21))
                RoundedRectangle(cornerRadius: 4).fill(casing.opacity(0.65))
                    .frame(width: 112, height: 10)
            }
            .rotationEffect(.degrees(-5 * listen + 3 * nod), anchor: .bottom)
            .scaleEffect(x: 1 + 0.07 * nod, y: 1 - 0.12 * nod, anchor: .bottom)
            .scaleEffect(arrive, anchor: .bottom)
            .offset(x: 6, y: 12)

            self.wave(count: 15, ink: casing)
                .frame(width: 74, height: 30)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(self.look.sheet, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(casing.opacity(0.5), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                .rotationEffect(.degrees(-9))
                .scaleEffect(self.motion.spring(0.54, damping: 0.61), anchor: .bottomTrailing)
                .offset(x: -67, y: -62)

            self.badge(delay: 2.66)
                .background {
                    Circle().fill(screen).frame(width: 72, height: 72)
                        .scaleEffect(self.motion.spring(2.66, damping: 0.6))
                }
                .scaleEffect(0.88).offset(x: 84, y: 47)
            self.sparkles(delay: 2.95).offset(x: 83, y: -60)
        }
    }

    private var terminalFace: some View {
        let smile = self.motion.ramp(1.92, 2.24)
        let wink = self.motion.ramp(3.5, 3.63) - self.motion.ramp(3.74, 3.9)
        return ZStack {
            HStack(alignment: .bottom, spacing: 5) {
                Image(systemName: "chevron.right").font(.fluidSystem(size: 30, weight: .bold))
                Capsule().frame(width: 23, height: 5)
                    .opacity(cos(self.motion.time * 10) > 0 ? 1 : 0)
            }
            .opacity(1 - smile)
            .scaleEffect(1 - 0.25 * smile)
            VStack(spacing: 9) {
                HStack(spacing: 28) {
                    Capsule().frame(width: 8, height: 18)
                    Capsule().frame(width: 8, height: 18)
                        .rotationEffect(.degrees(90 * wink))
                }
                Path { path in
                    path.move(to: .zero)
                    path.addQuadCurve(to: CGPoint(x: 34, y: 0), control: CGPoint(x: 17, y: 21))
                }
                .trim(from: 0, to: self.motion.ramp(2.12, 2.58))
                .stroke(style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .frame(width: 34, height: 11)
            }
            .opacity(smile)
            .scaleEffect(self.motion.spring(1.93, damping: 0.64))
        }.foregroundStyle(self.look.text)
    }

    private var documents: some View {
        ZStack {
            ForEach(0..<3) { sheet in
                let fan = self.motion.spring(0.2 + Double(sheet) * 0.1)
                RoundedRectangle(cornerRadius: 12)
                    .fill(self.look.sheet)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(self.look.text.opacity(0.16)))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 4)
                    .frame(width: 142, height: 158)
                    .overlay {
                        if sheet == 2 {
                            VStack(alignment: .leading, spacing: 8) {
                                self.wave(count: 19).frame(width: 110, height: 42)
                                ForEach(0..<6) { line in
                                    Capsule().frame(width: line == 5 ? 64 : 110, height: 5)
                                        .scaleEffect(x: self.motion.ramp(0.56 + Double(line) * 0.23, 1.04 + Double(line) * 0.23), anchor: .leading)
                                }
                            }
                        }
                    }
                    .rotationEffect(.degrees(Double(sheet - 1) * 9 * fan))
                    .offset(x: Double(sheet - 1) * 12 * fan)
            }
            self.badge(delay: 2.5).offset(x: 84, y: 51)
        }
    }

    private func badge(delay: Double) -> some View {
        let pop = self.motion.spring(delay, damping: 0.6)
        return ZStack {
            Image(systemName: "checkmark")
                .font(.fluidSystem(size: 28, weight: .bold))
                .foregroundStyle(self.look.primaryAction.label)
                .frame(width: 65, height: 65)
                .background(self.look.primaryAction.body.top, in: Circle())
                .overlay(Circle().stroke(self.look.primaryAction.label.opacity(0.4)).padding(4))
                .rotationEffect(.degrees(-30 + 40 * pop))
                .scaleEffect(pop)
            self.sparkles(delay: delay + 0.2).offset(x: 31, y: -35)
        }
    }

    private func sparkles(delay: Double) -> some View {
        Image(systemName: "sparkles")
            .font(.fluidSystem(size: 22, weight: .medium))
            .scaleEffect(self.motion.spring(delay, damping: 0.48))
    }

    private func wave(count: Int = 35, ink: Color? = nil) -> some View {
        Canvas { context, size in
            let pitch = size.width / Double(count)
            let width = pitch * 0.58
            let braking = min(1.2, max(0, self.motion.time - 4.75))
            let travel = min(self.motion.time, 4.75) + braking * (1 - braking / 2.4)
            for index in 0..<count {
                let phase = Double(index)
                let pulse = phase + travel * 2.1
                let amplitude = abs(sin(pulse * 1.7) * cos(pulse * 0.18))
                let reveal = self.motion.spring(0.12 + phase * 0.019)
                let height = max(width, size.height * (0.09 + amplitude * 0.87 * reveal))
                let rect = CGRect(x: (Double(index) + 0.5) * pitch - width / 2, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(ink ?? self.look.data))
            }
        }
    }

    private func bar(_ title: String, _ value: String, _ fraction: Double) -> some View {
        VStack(spacing: 4) {
            HStack {
                HistoryAppIcon(appName: title, size: 34, standardRange: true)
                Text(title).lineLimit(1)
                Spacer()
                Text(value).fluidMonospacedDigit().fixedSize()
            }
            Capsule().fill(self.look.quietFill).frame(height: 8)
                .overlay(alignment: .leading) {
                    Capsule().fill(self.look.data).scaleEffect(x: fraction * self.motion.ramp(0.22, 1.45), y: 1, anchor: .leading)
                }
        }
    }
}
