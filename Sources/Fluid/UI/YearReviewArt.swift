import SwiftUI

/// A strip of light like the homepage wave. Each line is a damped spring, excited a little
/// later than its left neighbour. Exported cards use the same geometry at rest.
struct ReviewLightWave: View, Animatable {
    let ink: Color
    var phase: Double = 1
    var animatableData: Double {
        get { self.phase }
        set { self.phase = newValue }
    }

    nonisolated static func response(phase: Double, position: Double) -> Double {
        guard phase < 1 else { return 1 }
        let t = max(0, phase * 1.6 - position * 0.46)
        return 1 - exp(-6 * t) * (cos(12 * t) + 0.5 * sin(12 * t))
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
                let response = Self.response(phase: self.phase, position: u)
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

struct ReviewCoverWave: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    @State private var revealed = false

    var body: some View {
        ReviewLightWave(ink: self.theme.look.text, phase: self.reduceMotion || self.revealed ? 1 : 0)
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
            .onAppear {
                withAnimation(self.reduceMotion ? nil : .linear(duration: 1.6)) { self.revealed = true }
            }
    }
}

/// A mixtape for the replay banner. The reels coast to rest after each interaction.
struct ReviewCassette: View {
    let year: Int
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
                ReviewLightWave(ink: self.ink, phase: self.revealed || self.reduceMotion ? 1 : 0)
                    .mask(LinearGradient(
                        colors: [.clear, .white, .white, .white],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .opacity(hover ? 0.9 : 0.64)
                    .animation(self.reduceMotion ? nil : .linear(duration: 1.6), value: self.revealed)

                ZStack {
                    self.tape
                        .compositingGroup()
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                        .rotationEffect(.degrees(hover ? -4 : -10))
                        .offset(y: hover ? -4 : 0)
                    Image(systemName: "sparkles").font(.system(size: 21)).offset(x: -108, y: -49)
                    Image(systemName: "sparkle").font(.system(size: 15)).offset(x: 113, y: 39)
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
    let scene: ReviewScene
    let review: YearReview
    let typingWPM: Int
    let weekdays: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.theme) private var theme
    let motion: ReviewMotion
    @State private var tilt = CGSize.zero
    private var look: AppTheme.Look {
        self.theme.look
    }

    private var canTilt: Bool {
        switch self.scene.id {
        case .words, .dictionary, .command, .files: !self.reduceMotion
        default: false
        }
    }

    var body: some View {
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(self.scene.bars.map { app in
                let amount = self.scene.id == .apps ? app.dictationCount : "\(Int(app.average.rounded())) words per dictation"
                return "\(app.name), \(amount)"
            }.joined(separator: ". "))
            .accessibilityHidden(self.scene.bars.isEmpty)
    }

    @ViewBuilder private var mark: some View {
        switch self.scene.id {
        case .cover, .finale:
            EmptyView()
        case .privacy:
            self.localReview
        case .words:
            ZStack {
                ForEach(0..<6) { index in
                    RoundedRectangle(cornerRadius: 9)
                        .fill(index == 5 ? self.look.primaryAction.body.top : self.look.sheet)
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(self.look.text.opacity(0.15)))
                        .overlay {
                            if index == 5 {
                                VStack {
                                    if self.review.words >= 550 {
                                        Text("ABOUT").font(.caption.bold())
                                        Text((self.review.words / 275).formatted()).font(.fluidSystem(size: 32, weight: .bold)).minimumScaleFactor(0.6)
                                        Text("pages")
                                    } else {
                                        Text("Chapter 1")
                                    }
                                }.foregroundStyle(self.look.primaryAction.label).padding(6)
                            }
                        }
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 4)
                        .rotationEffect(.degrees(Double(20 - 5 * index) * self.motion.spring(0.2 + Double(index) * 0.09)), anchor: .bottomLeading)
                }
            }.frame(width: 120, height: 154).offset(x: -16, y: -7)
        case .time:
            VStack(spacing: 22) {
                self.bar("Typing", StatsSnapshot.formatMinutes(self.review.words / self.typingWPM), 1)
                self.bar("Speaking", StatsSnapshot.formatMinutes(self.review.words / 150), Double(self.typingWPM) / 150)
            }
        case .apps, .comparison:
            VStack(spacing: 12) {
                ForEach(self.scene.bars) { app in
                    let rank = self.scene.id == .apps
                    let value = rank ? Double(app.sessions) : app.average
                    let maximum = rank ? Double(self.scene.bars.first?.sessions ?? 1) : self.scene.bars.last?.average ?? 1
                    let suffix = rank ? "" : (value.rounded() == 1 ? " word" : " words")
                    let position = rank ? self.scene.bars.firstIndex(where: { $0.sessions == app.sessions }).map { $0 + 1 } : nil
                    self.bar(app.name, Int(value.rounded()).formatted() + suffix, value / maximum, icon: true, rank: position)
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
        case .cleanup:
            VStack(spacing: 10) {
                Text("EXAMPLE").font(.caption.bold())
                Text(self.motion.time < 1.15 ? "lets eat grandma" : "Let’s eat, Grandma.")
                    .font(.title2.bold()).padding().background(self.look.highlightFill, in: RoundedRectangle(cornerRadius: 12))
                    .rotationEffect(.degrees(-5 * (1 - self.motion.spring(0.4))))
                    .offset(y: 10 * (1 - self.motion.spring(0.4)))
                Text(YearReview.percent(self.review.cleanups, of: self.review.count) + " of dictations")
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
        case .dictionary:
            VStack(spacing: 5) {
                ForEach(Array(["fluid voice", "Fluid Voice", "FluidVoice"].enumerated()), id: \.offset) { index, spelling in
                    let fan = self.motion.spring(0.25 + 0.18 * Double(index))
                    HStack {
                        Text(spelling)
                        Spacer()
                        if spelling == "FluidVoice" { Image(systemName: "checkmark").foregroundStyle(self.look.data).scaleEffect(self.motion.spring(1.35, damping: 0.57)) }
                    }
                    .padding(11).background(self.look.sheet, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(self.look.edge))
                    .rotationEffect(.degrees(Double(index - 1) * 3 * fan))
                    .offset(y: CGFloat(1 - index) * 40 * (1 - fan))
                }
                Text("Example spellings").font(.caption).padding(.top, 7)
            }.frame(width: 200)
        case .command:
            self.commandAssistant
        case .meetings:
            self.conversation
        case .files:
            self.documents
        case .peak:
            let hour = self.review.peakHour ?? 0
            ZStack {
                Circle().stroke(self.look.data)
                ForEach(0..<12) { tick in
                    Capsule().fill(self.look.data).frame(width: 3, height: 9).offset(y: -76).rotationEffect(.degrees(Double(tick * 30)))
                }
                Image(systemName: (6..<18).contains(hour) ? "sun.max" : "moon").offset(y: 42)
                Capsule().frame(width: 4, height: 62).offset(y: -31)
                Capsule().frame(width: 5, height: 43).offset(y: -21)
                    .rotationEffect(.degrees(-90 + Double(hour % 12 * 30 + 90) * self.motion.spring(0.32, damping: 0.83)))
            }.frame(width: 176, height: 176)
        case .streak:
            let run = self.weekdays ? self.review.weekdayBest : self.review.best
            let week = self.weekdays ? 5 : 7
            Grid(horizontalSpacing: 5, verticalSpacing: 8) {
                ForEach(0..<min(3, (run + week - 1) / week), id: \.self) { row in
                    GridRow {
                        ForEach(0..<min(week, run - row * week), id: \.self) { column in
                            let day = row * week + column
                            Text(String(day + 1)).font(.callout.bold()).frame(width: 31, height: 31)
                                .foregroundStyle(self.look.primaryAction.label).background(self.look.primaryAction.body.top, in: RoundedRectangle(cornerRadius: 7))
                                .scaleEffect(self.motion.spring(0.28 + Double(day) * 0.087, damping: 0.68))
                        }
                    }
                }
            }
        case .longest:
            ZStack {
                VStack { ForEach(0..<6) { row in self.wave(row * 4) } }.opacity(0.35)
                self.badge("trophy.fill", delay: 1.2).scaleEffect(1.48)
            }
        case .singles:
            HStack {
                Circle().frame(width: 18, height: 18)
                Capsule().frame(width: 18, height: 108).scaleEffect(y: self.motion.spring(0.42, damping: 0.62))
                Circle().frame(width: 18, height: 18)
            }.foregroundStyle(self.look.data)
        }
    }

    /// The Mac counts while the cloud naps. These bars are decorative.
    private var localReview: some View {
        let ink = self.look.text
        let screen = self.look.canvas
        let breath = sin(self.motion.time * .pi)
        return ZStack {
            VStack(spacing: 2) {
                HStack(alignment: .bottom, spacing: 7) {
                    ForEach(0..<7) { index in
                        let height = [19.0, 34, 26, 50, 42, 60, 72][index]
                        RoundedRectangle(cornerRadius: 4)
                            .fill(ink)
                            .frame(width: 11, height: height)
                            .scaleEffect(y: self.motion.spring(0.44 + Double(index) * 0.15), anchor: .bottom)
                    }
                }
                .frame(width: 166, height: 106)
                .background(screen, in: RoundedRectangle(cornerRadius: 9))
                .padding(5)
                .background(ink, in: RoundedRectangle(cornerRadius: 14))
                UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9)
                    .fill(ink).frame(width: 210, height: 10)
                    .overlay(alignment: .top) {
                        Capsule().fill(screen).frame(width: 34, height: 4)
                    }
            }
            .scaleEffect(self.motion.spring(0.08), anchor: .bottom)
            .offset(x: -13, y: 23)

            Image(systemName: "cloud.fill")
                .font(.system(size: 83))
                .foregroundStyle(ink)
                .shadow(color: screen, radius: 3, y: 3)
                .overlay {
                    HStack(spacing: 9) {
                        ForEach(0..<2) { _ in
                            Path { eye in
                                eye.move(to: .zero)
                                eye.addQuadCurve(to: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 5))
                            }
                            .stroke(screen, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .frame(width: 10, height: 3)
                        }
                    }.offset(y: 9)
                }
                .rotationEffect(.degrees(8))
                .scaleEffect(self.motion.spring(1.17, damping: 0.68))
                .offset(x: 54, y: -46 + 2 * breath)
            ForEach(0..<3) { index in
                let step = Double(index)
                Text("z").font(.fluidSystem(size: 14 + 4 * step, weight: .bold))
                    .rotationEffect(.degrees(-15 + 10 * step))
                    .scaleEffect(self.motion.spring(1.72 + step * 0.32))
                    .offset(x: 90 + 13 * step, y: -66 - 10 * step + 2 * breath)
            }
            self.sparkles(delay: 1.55).offset(x: -103, y: -53)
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

            self.badge("checkmark", delay: 2.66)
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
                Image(systemName: "chevron.right").font(.system(size: 30, weight: .bold))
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

    /// Two talkers trade the floor. Synthetic pulses keep the artwork independent of recordings.
    private var conversation: some View {
        ZStack {
            self.bubble(left: true, delay: 0.18).offset(x: -34, y: -41)
            self.bubble(left: false, delay: 0.83).offset(x: 34, y: 40)
            Image(systemName: "mic.slash.fill")
                .font(.system(size: 17, weight: .bold))
                .frame(width: 41, height: 41)
                .background(self.look.quietFill, in: Circle())
                .rotationEffect(.degrees(-12))
                .scaleEffect(self.motion.spring(2.2, damping: 0.56))
                .offset(x: -96, y: 37)
            self.sparkles(delay: 1.55).offset(x: 91, y: -38)
        }
    }

    private func bubble(left: Bool, delay: Double) -> some View {
        let fill = left ? self.look.primaryAction.body.top : self.look.sheet
        let ink = left ? self.look.primaryAction.label : self.look.text
        let speaking = sin(3.5 * self.motion.time) * (left ? 1 : -1)
        let bounce = self.motion.spring(delay, damping: 0.65)
        return HStack(spacing: 11) {
            Image(systemName: left ? "person.fill" : "person.crop.circle.fill")
                .font(.system(size: 22))
            self.wave(left ? 0 : 8, count: 17, level: 0.35 + 0.65 * max(0, speaking), ink: ink)
                .frame(width: 100, height: 40)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 15).padding(.vertical, 11)
        .background(fill, in: RoundedRectangle(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).stroke(self.look.edge))
        .background(alignment: left ? .bottomLeading : .bottomTrailing) {
            Circle().fill(ink.opacity(0.25)).frame(width: 9, height: 9).offset(y: 8)
        }
        .shadow(color: .black.opacity(0.12), radius: 6, y: 4)
        .rotationEffect(.degrees(left ? -5 : 5))
        .scaleEffect(bounce, anchor: left ? .bottomLeading : .bottomTrailing)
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
                                self.wave(0, count: 19).frame(width: 110, height: 42)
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
            self.badge("checkmark", delay: 2.5).offset(x: 84, y: 51)
        }
    }

    private func badge(_ symbol: String, delay: Double) -> some View {
        let pop = self.motion.spring(delay, damping: 0.6)
        return ZStack {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .bold))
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
            .font(.system(size: 22, weight: .medium))
            .scaleEffect(self.motion.spring(delay, damping: 0.48))
    }

    private func wave(_ seed: Int = 0, count: Int = 35, level: Double = 1, ink: Color? = nil) -> some View {
        Canvas { context, size in
            let pitch = size.width / Double(count)
            let width = pitch * 0.58
            let braking = min(1.2, max(0, self.motion.time - 4.75))
            let travel = min(self.motion.time, 4.75) + braking * (1 - braking / 2.4)
            for index in 0..<count {
                let phase = Double(index + seed)
                let pulse = phase + travel * 2.1
                let amplitude = abs(sin(pulse * 1.7) * cos(pulse * 0.18))
                let reveal = self.motion.spring(0.12 + phase * 0.019)
                let height = max(width, size.height * (0.09 + amplitude * level * 0.87 * reveal))
                let rect = CGRect(x: (Double(index) + 0.5) * pitch - width / 2, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(ink ?? self.look.data))
            }
        }
    }

    private func bar(_ title: String, _ value: String, _ fraction: Double, icon: Bool = false, rank: Int? = nil) -> some View {
        VStack(spacing: 4) {
            HStack {
                if let rank {
                    Text(String(rank)).monospacedDigit().foregroundStyle(self.look.secondaryText)
                }
                if icon { HistoryAppIcon(appName: title, size: 34) }
                Text(title).lineLimit(1)
                Spacer()
                Text(value).monospacedDigit().fixedSize()
            }
            Capsule().fill(self.look.quietFill).frame(height: 8)
                .overlay(alignment: .leading) {
                    Capsule().fill(self.look.data).scaleEffect(x: fraction * self.motion.ramp(0.22 + 0.14 * Double(rank ?? 0), 1.45 + 0.14 * Double(rank ?? 0)), y: 1, anchor: .leading)
                }
        }
    }
}
