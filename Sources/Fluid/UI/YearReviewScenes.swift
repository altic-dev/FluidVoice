import SwiftUI

/// Canvas helpers shared by the illustrated scenes. Everything is a function of the playback clock,
/// so pause, replay and exported images always agree.
struct ReviewPainter {
    var context: GraphicsContext
    let motion: ReviewMotion
    let ink: Color
    let paper: Color

    var t: Double {
        self.motion.time
    }

    func spring(_ delay: Double = 0, _ damping: Double = 0.76) -> Double {
        self.motion.spring(delay, damping: damping)
    }

    func ramp(_ start: Double, _ end: Double) -> Double {
        self.motion.ramp(start, end)
    }

    func tint(_ alpha: Double) -> Color {
        self.ink.opacity(min(1, max(0, alpha)))
    }

    /// Stable scatter for stars, windows and paper folds.
    static func noise(_ index: Int) -> Double {
        let value = sin(Double(index) * 127.1 + 3.7) * 43_758.5453
        return value - value.rounded(.down)
    }

    func at(
        _ x: Double,
        _ y: Double,
        turn: Double = 0,
        scale: Double = 1,
        stretch: CGSize = CGSize(width: 1, height: 1),
        opacity: Double = 1,
        _ draw: (ReviewPainter) -> Void
    ) {
        let sx = scale * stretch.width, sy = scale * stretch.height
        guard abs(sx) > 0.001, abs(sy) > 0.001, opacity > 0 else { return }
        var copy = self
        copy.context.translateBy(x: x, y: y)
        copy.context.rotate(by: .radians(turn))
        copy.context.scaleBy(x: sx, y: sy)
        copy.context.opacity *= min(1, opacity)
        draw(copy)
    }

    func clipped(to path: Path, _ draw: (ReviewPainter) -> Void) {
        var copy = self
        copy.context.clip(to: path)
        draw(copy)
    }

    func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ top: Double, _ bottom: Double? = nil) -> Path {
        let limit = max(0, min(w, h) / 2)
        let upper = min(top, limit), lower = min(bottom ?? top, limit)
        let radii = RectangleCornerRadii(topLeading: upper, bottomLeading: lower, bottomTrailing: lower, topTrailing: upper)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .circular)
            .path(in: CGRect(x: x, y: y, width: max(0, w), height: max(0, h)))
    }

    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ color: Color) {
        self.context.fill(self.rounded(x, y, w, h, radius), with: .color(color))
    }

    func frame(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ color: Color, _ line: Double) {
        self.context.stroke(self.rounded(x, y, w, h, radius), with: .color(color), lineWidth: line)
    }

    /// Hides whatever is behind before laying down a translucent tone.
    func solid(_ path: Path, _ alpha: Double) {
        self.context.fill(path, with: .color(self.paper))
        self.context.fill(path, with: .color(self.tint(alpha)))
    }

    func dot(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double? = nil, _ color: Color? = nil) {
        let height = ry ?? rx
        guard rx > 0, height > 0 else { return }
        let rect = CGRect(x: x - rx, y: y - height, width: rx * 2, height: height * 2)
        self.context.fill(Path(ellipseIn: rect), with: .color(color ?? self.ink))
    }

    func line(_ color: Color, _ width: Double, _ build: (inout Path) -> Void) {
        var path = Path()
        build(&path)
        self.context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    func shape(_ color: Color, _ build: (inout Path) -> Void) {
        var path = Path()
        build(&path)
        self.context.fill(path, with: .color(color))
    }

    func label(_ value: String, _ size: Double, _ weight: Font.Weight = .semibold, _ color: Color? = nil) -> GraphicsContext.ResolvedText {
        self.context.resolve(Text(verbatim: value).font(.fluidSystem(size: size, weight: weight)).foregroundStyle(color ?? self.ink))
    }

    func width(_ value: String, _ size: Double, _ weight: Font.Weight = .semibold) -> Double {
        self.label(value, size, weight).measure(in: CGSize(width: 2000, height: 200)).width
    }

    func say(
        _ value: String,
        _ x: Double,
        _ y: Double,
        _ size: Double,
        _ weight: Font.Weight = .semibold,
        color: Color? = nil,
        anchor: UnitPoint = .center,
        fitting limit: Double = .infinity
    ) {
        let text = self.label(value, size, weight, color)
        let width = text.measure(in: CGSize(width: 2000, height: 200)).width
        self.at(x, y, scale: min(1, limit / max(1, width))) { $0.context.draw(text, at: .zero, anchor: anchor) }
    }

    /// One line of light with the homepage falloff.
    func ray(_ x: Double, _ y: Double, _ reach: Double, _ alpha: Double = 1, _ width: Double = 3) {
        guard reach > 0.5, alpha > 0 else { return }
        let stops: [(Double, Double)] = [(0, 0), (0.34, 0.16), (0.46, 0.5), (0.5, 1), (0.55, 0.56), (0.71, 0.15), (1, 0)]
        let light = Gradient(stops: stops.map { .init(color: self.tint($0.1 * alpha), location: $0.0) })
        self.context.fill(
            Path(CGRect(x: x - width / 2, y: y - reach, width: width, height: reach * 2)),
            with: .linearGradient(light, startPoint: CGPoint(x: x, y: y - reach), endPoint: CGPoint(x: x, y: y + reach))
        )
    }

    func eyes(_ x: Double, _ y: Double, gap: Double, size: Double, look: Double = 0, shut: Bool = false) {
        for side in [-1.0, 1] {
            let center = x + side * gap / 2 + look
            if shut {
                self.line(self.paper, size * 0.45) { path in
                    path.move(to: CGPoint(x: center - size, y: y))
                    path.addQuadCurve(to: CGPoint(x: center + size, y: y), control: CGPoint(x: center, y: y + size * 0.9))
                }
            } else {
                self.dot(center, y, size * 0.62, size, self.paper)
            }
        }
    }

    func blinking(_ times: Double...) -> Bool {
        times.contains { self.t > $0 && self.t < $0 + 0.13 }
    }

    func chatter(_ seed: Double) -> Double {
        abs(sin(self.t * 8.3 + seed) * cos(self.t * 3.1 + seed * 2))
    }

    func voice(_ x: Double, _ y: Double, count: Int, pitch: Double, height: Double) {
        for index in 0..<count {
            let i = Double(index)
            let level = abs(sin((i + self.t * 2.1) * 1.7) * cos(i * 0.5 + self.t))
            let h = height * (0.12 + level * 0.88)
            self.box(x + (i - Double(count) / 2 + 0.5) * pitch - pitch * 0.29, y - h / 2, pitch * 0.58, h, pitch, self.ink)
        }
    }

    // MARK: - Characters

    func keycap(asleep: Bool) {
        self.box(-30, -26, 60, 58, 13, self.tint(0.4))
        self.box(-30, -32, 60, 56, 13, self.ink)
        self.frame(-22, -28, 44, 40, 9, self.paper, 1.6)
        self.eyes(0, -9, gap: 20, size: 6, shut: asleep)
        guard !asleep else { return }
        self.line(self.paper, 2) { path in
            path.move(to: CGPoint(x: -5, y: 2))
            path.addQuadCurve(to: CGPoint(x: 5, y: 2), control: CGPoint(x: 0, y: 6))
        }
    }

    func moon(_ r: Double) {
        self.at(0, 0, turn: -0.45) { p in
            p.shape(p.ink) { path in
                path.addArc(center: .zero, radius: r, startAngle: .radians(0.7), endAngle: .radians(2 * .pi - 0.7), clockwise: false)
                path.addArc(center: CGPoint(x: r * 0.55, y: 0), radius: r * 0.679, startAngle: .radians(-1.249), endAngle: .radians(1.249), clockwise: true)
                path.closeSubpath()
            }
        }
    }

    func sun(_ r: Double) {
        self.dot(0, 0, r)
        for index in 0..<12 {
            self.at(0, 0, turn: Double(index) * .pi / 6 + self.t * 0.15) { $0.box(-2, -r * 1.7, 4, r * 0.44, 2, $0.ink) }
        }
    }

    func person(y: Double = -2, scale: Double = 1, look: Double = 0, shut: Bool = false, mouth: Double = 0, tone: Double = 0.92) {
        self.at(0, y, scale: scale) { p in
            p.solid(p.rounded(-43, 30, 86, 70, 34, 0), tone * 0.55)
            p.solid(Path(ellipseIn: CGRect(x: -27, y: -30, width: 54, height: 60)), tone)
            p.eyes(0, -4, gap: 20, size: 4.6, look: look, shut: shut)
            if mouth > 0.04 {
                p.dot(look * 0.6, 13, 6 + mouth * 2, 1.5 + mouth * 7, p.paper)
            } else {
                p.box(-6 + look * 0.6, 12, 12, 2.6, 2, p.paper)
            }
        }
    }

    func mutedMic(_ x: Double, _ y: Double, _ r: Double) {
        self.dot(x, y, r + 2.5, nil, self.paper)
        self.dot(x, y, r)
        self.at(x, y, scale: r / 13) { p in
            p.box(-3.2, -8, 6.4, 10.5, 3.2, p.paper)
            p.line(p.paper, 1.7) { path in
                path.addArc(center: .zero, radius: 5.6, startAngle: .radians(0.15), endAngle: .radians(.pi - 0.15), clockwise: false)
                path.move(to: CGPoint(x: 0, y: 5.6))
                path.addLine(to: CGPoint(x: 0, y: 8.4))
            }
            for (color, width) in [(p.ink, 4.4), (p.paper, 1.9)] {
                p.line(color, width) { path in
                    path.move(to: CGPoint(x: -8, y: -8))
                    path.addLine(to: CGPoint(x: 8, y: 8))
                }
            }
        }
    }

    static let tile = CGSize(width: 164, height: 122)

    func callTile(edge: Double = 0.22, _ content: (ReviewPainter) -> Void) {
        let w = Self.tile.width, h = Self.tile.height
        let shape = self.rounded(-w / 2, -h / 2, w, h, 13)
        self.solid(shape, 0.09)
        self.clipped(to: shape, content)
        self.context.stroke(shape, with: .color(self.tint(edge)), lineWidth: edge > 0.5 ? 3 : 1.5)
    }
}

/// The new story art. Scenes share a 560 by 430 stage centred on the origin.
struct ReviewIllustration: View {
    let scene: ReviewScene
    let review: YearReview
    let typingWPM: Int
    let weekdays: Bool
    let motion: ReviewMotion
    @Environment(\.theme) private var theme

    static let stage = CGSize(width: 560, height: 430)

    var body: some View {
        GeometryReader { area in
            let scale = min(area.size.width / Self.stage.width, area.size.height / Self.stage.height)
            ZStack {
                Canvas { context, size in
                    var context = context
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    context.scaleBy(x: scale, y: scale)
                    self.draw(ReviewPainter(context: context, motion: self.motion, ink: self.theme.look.text, paper: self.theme.look.canvas))
                }
                if self.scene.id == .apps {
                    ForEach(Array(self.scene.bars.enumerated()), id: \.offset) { index, app in
                        // Cap and icon share a layer. Drawn apart, they separate while the fader moves.
                        HistoryAppIcon(appName: app.name, size: 38, standardRange: true)
                            .frame(width: 58, height: 46)
                            .background(self.theme.look.text.opacity(0.24), in: RoundedRectangle(cornerRadius: 11))
                            .background(self.theme.look.canvas, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(self.theme.look.text, lineWidth: 2))
                            .opacity(self.motion.ramp(0.15, 0.5))
                            .offset(x: self.channel(index) - 19, y: 70 - 200 * self.level(index))
                            .scaleEffect(scale)
                    }
                }
            }
        }
    }

    private func draw(_ p: ReviewPainter) {
        switch self.scene.id {
        case .privacy: self.privacy(p)
        case .words: self.words(p)
        case .time: self.time(p)
        case .apps: self.apps(p)
        case .cleanup: self.cleanup(p)
        case .dictionary: self.dictionary(p)
        case .meetings: self.meetings(p)
        case .peak: self.peak(p)
        case .streak: self.streak(p)
        case .longest: self.longest(p)
        case .singles: self.singles(p)
        default: break
        }
    }

    // MARK: - Privacy

    private func privacy(_ p: ReviewPainter) {
        p.at(0, 0, scale: p.spring(0.1)) { p in
            let window = p.rounded(-172, -148, 344, 284, 20)
            p.context.fill(window, with: .color(p.tint(0.1)))
            p.context.stroke(window, with: .color(p.ink), lineWidth: 5)
            p.clipped(to: p.rounded(-164, -140, 328, 268, 13)) { p in
                for i in 0..<14 {
                    p.dot(-150 + ReviewPainter.noise(i) * 300, -130 + ReviewPainter.noise(i + 40) * 150, 1.6, nil, p.tint(0.5))
                }
                let y = 150 - 150 * p.spring(0.7, 0.6)
                for (x, dy, r) in [(-78.0, 22.0, 48.0), (-28, -14, 62), (42, -4, 54), (88, 28, 42)] {
                    p.dot(x, y + dy, r)
                }
                p.box(-122, y + 18, 252, 56, 28, p.ink)
                let look = p.t < 3 ? 9 * sin(p.ramp(1.3, 2.3) * .pi * 2) : 5 * sin(p.t * 1.6)
                p.eyes(2, y + 4, gap: 56, size: 13, look: look, shut: p.blinking(1.05, 4.5, 5.2))
                self.blinds(p)
            }
            p.box(-190, 134, 380, 16, 6, p.ink)
            let pull = 150 * p.spring(2.1)
            p.at(150, -140, turn: 0.12 * (1 - p.spring(2.2, 0.12))) { p in
                p.box(-1, 0, 2, pull, 0, p.ink)
                p.dot(0, pull, 6)
            }
        }
    }

    private func blinds(_ p: ReviewPainter) {
        let pry = p.spring(3.1, 0.5)
        for slat in 0..<13 {
            let landing = -140 + Double(slat) * 20.7 + 10
            let y = -190 + (landing + 190) * p.spring(2.15 + Double(12 - slat) * 0.035, 0.7)
            let fromEyes = Double(slat) - 6.5
            let bend = pry * (fromEyes < 0 ? -1 : 1) * max(0, 22 - abs(fromEyes) * 3.4)
            for (color, width) in [(p.paper, 22.0), (p.tint(0.3), 17.5), (p.tint(0.14), 2)] {
                p.line(color, width) { path in
                    path.move(to: CGPoint(x: -185, y: y))
                    path.addCurve(to: CGPoint(x: 2, y: y + bend), control1: CGPoint(x: -70, y: y), control2: CGPoint(x: -80, y: y + bend))
                    path.addCurve(to: CGPoint(x: 185, y: y), control1: CGPoint(x: 84, y: y + bend), control2: CGPoint(x: 74, y: y))
                }
            }
        }
    }

    // MARK: - Words

    private static let spines: [(width: Double, height: Double, tone: Double)] = [
        (26, 190, 0.9), (34, 222, 0.34), (20, 168, 0.62), (42, 205, 0.2), (28, 240, 0.78), (24, 182, 0.45),
        (52, 256, 1), (30, 212, 0.28), (22, 176, 0.7), (36, 228, 0.5), (27, 196, 0.85), (33, 218, 0.4),
    ]

    private func words(_ p: ReviewPainter) {
        let pages = self.review.words / 275
        var left = -232.0
        for (index, spine) in Self.spines.enumerated() {
            let delay = Double(index) * 0.11
            let grow = p.spring(0.75 + delay, 0.7)
            let width = 3 + (spine.width - 3) * grow
            let last = index == Self.spines.count - 1
            let center = left + spine.width / 2
            left += spine.width + 4
            if grow < 0.9 {
                p.ray(center, 128 - spine.height / 2, spine.height * 0.8 * p.spring(0.2 + delay, 0.62), 1 - grow)
            }
            let slide = last ? 36 * p.spring(2.5, 0.6) : 0
            let lean = last ? -0.23 * p.spring(2.5, 0.42) : 0
            p.at(center + slide + spine.width / 2, 128, turn: lean, opacity: grow) { p in
                let height = spine.height * (0.85 + 0.15 * grow)
                let edge = -spine.width / 2 - width / 2
                p.solid(p.rounded(edge, -height, width, height, 4), spine.tone)
                if index == 6 {
                    p.at(-spine.width / 2, -height / 2, turn: -.pi / 2, scale: max(0, grow)) { p in
                        p.say(pages >= 2 ? "\(pages.formatted()) pages" : "Chapter 1", 0, 0, 27, .bold, color: p.paper, fitting: 220)
                    }
                } else {
                    let trim = spine.tone > 0.55 ? p.paper : p.tint(0.55)
                    p.box(edge, -height + 18, width, 3, 0, trim)
                    p.box(edge, -height + 25, width, 1.5, 0, trim)
                    p.box(edge, -26, width, 3, 0, trim)
                }
            }
        }
        let shelf = p.spring(0.05)
        p.box(-252 * shelf, 128, 504 * shelf, 11, 3, p.ink)
        for side in [-1.0, 1] {
            p.box(side * 190 - 7, 139, 14, 28 * shelf, 0, p.tint(0.45))
        }
    }

    // MARK: - Time

    private func time(_ p: ReviewPainter) {
        let start = -218.0, finish = 212.0
        // Both lanes share one clock, so the keycap stops exactly as far along as typing would get.
        let share = min(1, Double(self.typingWPM) / 150)
        for lane in [-40.0, 122] {
            p.box(start - 20, lane, finish - start + 44, 3, 2, p.tint(0.28))
            for row in 0..<13 {
                for column in 0..<2 where (row + column).isMultiple(of: 2) {
                    p.box(finish + 2 + Double(column) * 8, lane - 101 + Double(row) * 8, 8, 8, 0, p.tint(0.8))
                }
            }
        }
        let head = start + (finish - start - 5) * p.ramp(0.4, 3.1)
        let calm = 1 - p.ramp(3.1, 4.4)
        for index in 0..<26 {
            let i = Double(index)
            let x = head - i * 8.6
            guard x > start - 14 else { break }
            let swing = 0.45 + 0.55 * abs(sin(i * 0.9 - p.t * 7 * calm))
            p.ray(x, -88, 62 * exp(-i / 11) * swing + 6, 1 - i / 34, 4)
        }
        let speaking = StatsSnapshot.formatMinutes(self.review.words / 150)
        let typing = StatsSnapshot.formatMinutes(self.review.words / max(1, self.typingWPM))
        p.say("Speaking, \(speaking)", start - 18, -168, 18, anchor: .leading)
        p.say("Typing, \(typing)", start - 18, -6, 18, anchor: .leading)

        let running = p.t > 0.4 && p.t < 3.1
        let progress = min(1, max(0, (p.t - 0.4) / 2.7))
        let hop = running ? abs(sin(progress * .pi * 7)) : 0
        let squash = running && hop < 0.15 ? 0.1 : 0
        let fall = p.spring(3.45, 0.5)
        let x = start + 20 + (finish - start) * share * progress + fall * 20
        p.at(x, 122 - hop * 30 - 37, turn: fall * .pi / 2, stretch: CGSize(width: 1.2 + squash, height: 1.2 - squash)) {
            $0.keycap(asleep: $0.t > 3.6)
        }
        guard p.t > 3.9 else { return }
        for index in 0..<3 {
            let i = Double(index)
            let y = 62 - i * 15 - 3 * sin(p.t * 2 + i)
            p.say("z", min(x + 50, 160) + i * 17, y, 15 + i * 4, .bold, color: p.tint(p.spring(3.9 + i * 0.25) * 0.9))
        }
    }

    // MARK: - Apps

    private func channel(_ index: Int) -> Double {
        (Double(index) - Double(self.scene.bars.count - 1) / 2) * 158
    }

    private func level(_ index: Int) -> Double {
        let most = Double(max(1, self.scene.bars.first?.sessions ?? 1))
        return Double(self.scene.bars[index].sessions) / most * self.motion.spring(0.8 + Double(index) * 0.3, damping: 0.4)
    }

    private func apps(_ p: ReviewPainter) {
        for (index, app) in self.scene.bars.enumerated() {
            let i = Double(index)
            let rise = p.spring(0.1 + i * 0.1)
            let level = self.level(index)
            p.at(self.channel(index), 0, stretch: CGSize(width: 1, height: rise)) { p in
                p.box(-60, -172, 120, 278, 18, p.tint(0.07))
                p.frame(-60, -172, 120, 278, 18, p.tint(0.2), 1.5)
                p.box(-22, -148, 6, 226, 3, p.tint(0.3))
                let flicker = 0.93 + 0.07 * sin(p.t * 9 + i * 2) * (1 - p.ramp(5, 6))
                for step in 0..<16 {
                    let k = Double(step)
                    let lit = (k + 0.5) / 16 < level * flicker
                    p.box(22, 66 - k * 14.2, 20, 9, 3, p.tint(lit ? (step > 13 ? 1 : 0.35 + 0.045 * k) : 0.1))
                }
            }
            p.say(app.name, self.channel(index), 132, 21, color: p.tint(rise), fitting: 144)
            p.say(app.sessions.formatted(), self.channel(index), 159, 18, .medium, color: p.tint(rise * 0.65))
        }
    }

    // MARK: - Cleanup

    private struct Spoken {
        let word: String
        var cleaned: String?
        /// Where a filler word lands. Kept words have none.
        var landing: Double?
    }

    private static let spoken: [[Spoken]] = [
        [Spoken(word: "um", landing: -195), Spoken(word: "can", cleaned: "Can"), Spoken(word: "we"), Spoken(word: "uh", landing: 190)],
        [Spoken(word: "move"), Spoken(word: "lunch"), Spoken(word: "like", landing: 85)],
        [Spoken(word: "to"), Spoken(word: "no wait", landing: -65), Spoken(word: "Friday", cleaned: "Friday?")],
    ]

    private func cleanup(_ p: ReviewPainter) {
        let size = 44.0, gap = 15.0, floor = 146.0
        func centers(_ words: [String]) -> [Double] {
            let widths = words.map { p.width($0, size) }
            var x = -(widths.reduce(0, +) + gap * Double(words.count - 1)) / 2
            return widths.map { width in
                defer { x += width + gap }
                return x + width / 2
            }
        }
        var homes: [String: CGPoint] = [:]
        for (row, words) in [["Can", "we", "move"], ["lunch", "to", "Friday?"]].enumerated() {
            for (word, x) in zip(words, centers(words)) {
                homes[word] = CGPoint(x: x, y: -72 + Double(row) * 62)
            }
        }
        let close = p.spring(3, 0.68)
        let appear = p.ramp(0.1, 0.4)
        var falls: [(word: Spoken, from: CGPoint, landing: Double)] = []
        for (row, words) in Self.spoken.enumerated() {
            let y = -132 + Double(row) * 62
            for (word, x) in zip(words, centers(words.map(\.word))) {
                if let landing = word.landing {
                    falls.append((word, CGPoint(x: x, y: y), landing))
                } else if let home = homes[word.cleaned ?? word.word] {
                    let text = close > 0.5 ? word.cleaned ?? word.word : word.word
                    p.say(text, x + (home.x - x) * close, y + (home.y - y) * close, size, color: p.tint(appear))
                }
            }
        }
        for (index, fall) in falls.enumerated() {
            let drop = 1 + Double(index) * 0.36
            let height = floor - fall.from.y
            let shift = p.ramp(drop, drop + sqrt(2 * height / 900) + 0.5)
            let wobble = p.t < drop && p.t > drop - 0.3 ? 4 * sin(p.t * 60) : 0
            let x = fall.from.x + (fall.landing - fall.from.x) * shift + wobble
            let y = floor - Self.bounce(height: height, elapsed: p.t - drop)
            p.say(fall.word.word, x, y, size, color: p.tint(appear * (1 - 0.62 * p.ramp(drop, drop + 0.25))))
        }
        let ground = p.spring(0.1)
        p.box(-250 * ground, 174, 500 * ground, 3, 2, p.tint(0.3))
        p.say("Example", 0, 196, 15, .medium, color: p.tint(0.6 * appear))
    }

    /// Height above the floor for a dropped object that keeps 42% of its speed each bounce.
    private static func bounce(height: Double, elapsed: Double) -> Double {
        let gravity = 900.0
        guard elapsed > 0 else { return height }
        let landing = sqrt(2 * height / gravity)
        guard elapsed >= landing else { return height - gravity * elapsed * elapsed / 2 }
        var time = elapsed - landing
        var speed = gravity * landing * 0.42
        while speed > 30, time > 2 * speed / gravity {
            time -= 2 * speed / gravity
            speed *= 0.42
        }
        return speed > 30 ? speed * time - gravity * time * time / 2 : 0
    }

    // MARK: - Dictionary

    private static let board = ["COOPERNETS", "KUBANETTES", "KUBERNETES"].map(Array.init)
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    private func dictionary(_ p: ReviewPainter) {
        for (index, guess) in ["cooper nets", "kuba nettes"].enumerated() {
            let beat = Double(index) * 1.3
            let y = -132 + Double(index) * 42
            p.at(0, y, opacity: p.spring(1.35 + beat)) { p in
                p.say(guess, 0, 0, 29, .medium, color: p.tint(0.5))
                let width = p.width(guess, 29, .medium) + 10
                p.box(-width / 2, 0, width * p.ramp(1.5 + beat, 1.9 + beat), 2.5, 0, p.tint(0.75))
            }
        }
        p.box(-262, -38, 524, 112, 18, p.tint(0.08))
        p.frame(-262, -38, 524, 112, 18, p.tint(0.22), 1.5)
        for column in 0..<Self.board[0].count {
            self.flap(p, column: column)
        }
        p.box(-250, 92, 500 * p.ramp(3.7, 4.3), 4, 2, p.ink)
        p.at(0, 134, scale: p.spring(4.3, 0.5)) { $0.say("Got it.", 0, 0, 24) }
        p.say("Example spelling", 0, 172, 15, .medium, color: p.tint(0.6 * p.ramp(0.1, 0.5)))
    }

    private func flap(_ p: ReviewPainter, column: Int) {
        let i = Double(column)
        var letter = Self.board[0][column]
        var turn = 0.0
        for (word, start) in [(1, 1.2 + i * 0.07), (2, 2.5 + i * 0.07)] {
            let progress = (p.t - start) / 0.62
            if progress >= 1 {
                letter = Self.board[word][column]
            } else if progress > 0 {
                let step = Int(progress * 6)
                let random = Int(ReviewPainter.noise(column * 9 + step + word * 50) * 26)
                letter = step > 4 ? Self.board[word][column] : Self.letters[random]
                turn = (progress * 6).truncatingRemainder(dividingBy: 1)
            }
        }
        p.at(-226 + i * 50.2, 18, scale: p.spring(0.1 + i * 0.04)) { p in
            p.solid(p.rounded(-23, -40, 46, 80, 7), 0.92)
            p.say(String(letter), 0, 0, 42, .bold, color: p.paper)
            if turn > 0 {
                p.box(-23, turn < 0.5 ? -40 : 0, 46, 40, 7, p.ink)
                let edge = 40 * abs(cos(turn * .pi))
                p.box(-23, turn < 0.5 ? -edge : 0, 46, edge, 5, p.tint(0.75))
            }
            p.box(-23, -1.2, 46, 2.4, 0, p.paper)
        }
    }

    // MARK: - Meetings

    /// Everyone hangs up except the person who has been talking on mute.
    private func meetings(_ p: ReviewPainter) {
        let tile = ReviewPainter.tile
        let heard = p.t < 2.9 ? 1 : 1 - p.ramp(2.9, 4.2)
        for index in 0..<41 {
            let i = Double(index)
            let u = (i - 20) / 20
            let level = 4 + 26 * abs(sin(i * 0.8 + p.t * 6) * cos(i * 0.37 + p.t * 2.3)) * heard * p.spring(0.5)
            p.ray(u * 246, 150, level * (1 - u * u * 0.45), heard > 0.02 ? 0.9 : 0.55, 3.6)
        }
        let guests: [(leaves: Double, draw: (ReviewPainter) -> Void)] = [
            (3.5, self.speaker), (3.05, self.forehead), (3.3, self.catOwner), (3.95, self.frozen), (.infinity, self.muted), (3.75, self.teaDrinker),
        ]
        for (index, guest) in guests.enumerated() where guest.leaves.isFinite {
            let x = Double(index % 3 - 1) * (tile.width + 12)
            let y = (index < 3 ? -1.0 : 1) * (tile.height + 12) / 2 - 44
            let exit = (p.t - guest.leaves) / 0.42
            guard exit < 1 else { continue }
            if exit <= 0 {
                let talking = index == 0 && p.t > 0.7 && p.t < 2.9
                p.at(x, y, scale: p.spring(0.05 + Double(index) * 0.09, 0.62)) { $0.callTile(edge: talking ? 0.95 : 0.22, guest.draw) }
            } else {
                // Like an old screen: collapse to a line, then to nothing.
                let fold = min(1, exit / 0.45)
                let shrink = max(0, (exit - 0.45) / 0.55)
                let height = tile.height * (1 - fold) + 3
                p.at(x, y, stretch: CGSize(width: 1 - shrink * shrink, height: 1)) { p in
                    p.box(-tile.width / 2, -height / 2, tile.width, height, 13, p.tint(0.2 + 0.8 * fold))
                }
            }
        }
        let zoom = p.spring(4.25, 0.68)
        let rest = (tile.height + 12) / 2
        p.at(0, rest - 44 - rest * zoom, scale: p.spring(0.41, 0.62) * (1 + 1.35 * zoom)) { $0.callTile(edge: 0.22 + 0.27 * zoom, self.muted) }
    }

    private func speaker(_ p: ReviewPainter) {
        p.person(look: 2 * sin(p.t * 1.5), shut: p.blinking(1.7), mouth: p.t < 2.9 ? 0.15 + 0.85 * p.chatter(1) : 0)
    }

    private func forehead(_ p: ReviewPainter) {
        p.person(y: 58 + 3 * sin(p.t * 1.3), scale: 1.9, look: 6 * sin(p.t * 1.1), shut: p.blinking(1.4, 2.7))
    }

    private func catOwner(_ p: ReviewPainter) {
        let x = -125 + 250 * p.ramp(0.9, 3.1)
        let step = sin(p.t * 13)
        p.person(look: max(-7, min(7, x * 0.12)))
        p.at(x, 0) { p in
            for (color, width) in [(p.paper, 13.0), (p.ink, 8)] {
                p.line(color, width) { path in
                    path.move(to: CGPoint(x: -28, y: 34))
                    path.addCurve(to: CGPoint(x: -46 + 4 * step, y: -20), control1: CGPoint(x: -48, y: 24), control2: CGPoint(x: -34, y: -4))
                }
            }
            p.box(-35, 23, 68, 30, 15, p.paper)
            p.dot(36, 22, 19, 17, p.paper)
            p.box(-32, 26, 62, 25, 13, p.ink)
            for (index, leg) in [-24.0, -14, 12, 22].enumerated() {
                p.box(leg + (index.isMultiple(of: 2) ? 3 : -3) * step, 42, 7, 24, 3, p.ink)
            }
            p.dot(36, 22, 16, 14)
            for side in [-1.0, 1] {
                p.shape(p.ink) { path in
                    path.move(to: CGPoint(x: 36 + side * 15, y: 20))
                    path.addLine(to: CGPoint(x: 36 + side * 13, y: -3))
                    path.addLine(to: CGPoint(x: 36 + side * 2, y: 11))
                    path.closeSubpath()
                }
            }
            p.eyes(38, 20, gap: 13, size: 3)
        }
    }

    private func frozen(_ p: ReviewPainter) {
        let stuck = p.t > 1.5
        for strip in 0..<8 {
            let y = -61 + Double(strip) * 15.4
            let tear = stuck ? (ReviewPainter.noise(strip + 3) - 0.5) * 30 * (p.t < 1.75 ? 1.6 : 1) : 0
            p.clipped(to: Path(CGRect(x: -90, y: y, width: 180, height: 15.9))) { p in
                p.at(tear, 0) { $0.person(shut: stuck, mouth: stuck ? 0.7 : 0.1 + 0.6 * p.chatter(3), tone: stuck ? 0.6 : 0.92) }
            }
        }
        guard stuck else { return }
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4
            let lit = (index + Int(p.t * 10)) % 8
            p.dot(cos(angle) * 13, -2 + sin(angle) * 13, 3, nil, p.tint(0.4 + 0.6 * Double(lit) / 7))
        }
    }

    private func muted(_ p: ReviewPainter) {
        let noticed = p.t > 5.35
        let look = noticed ? 5 * sin((p.t - 5.35) * .pi / 0.65 * 1.5) : 2.5 * sin(p.t * 2.3)
        p.person(look: look, shut: p.blinking(2.2, 5.5), mouth: noticed ? 0 : 0.25 + 0.75 * p.chatter(4))
        if p.t < 4.7 {
            for side in [-1.0, 1] {
                let wave = sin(p.t * 7 + side)
                p.at(side * 58, 34 + 9 * wave, turn: side * 0.3 + 0.3 * wave) { p in
                    p.solid(Path(ellipseIn: CGRect(x: -9, y: -11, width: 18, height: 22)), 0.8)
                }
            }
        }
        p.mutedMic(ReviewPainter.tile.width / 2 - 21, ReviewPainter.tile.height / 2 - 21, 12)
    }

    private func teaDrinker(_ p: ReviewPainter) {
        let sip = p.ramp(1.1, 1.6) - p.ramp(2.3, 2.8)
        p.person(shut: sip > 0.6)
        p.at(30 - 22 * sip, 42 - 24 * sip, turn: -0.3 * sip) { p in
            for (color, width) in [(p.paper, 7.0), (p.ink, 4)] {
                p.line(color, width) { $0.addArc(center: CGPoint(x: 19, y: 2), radius: 10, startAngle: .radians(-1.4), endAngle: .radians(1.4), clockwise: false) }
            }
            p.context.fill(p.rounded(-21, -19, 42, 42, 4, 12), with: .color(p.paper))
            p.context.fill(p.rounded(-18, -16, 36, 36, 3, 10), with: .color(p.ink))
        }
        guard sip < 0.3 else { return }
        for index in 0..<3 {
            let i = Double(index)
            p.ray(22 + i * 8, 10 + 3 * sin(p.t * 3 + i), 13, 0.6 * (1 - sip * 3), 2.5)
        }
    }

    // MARK: - Peak hour

    private func peak(_ p: ReviewPainter) {
        let day = ReviewScene.daytime(self.review.peakHour ?? 0)
        let angle = .pi * (1.05 - 0.72 * p.ramp(0.3, 3.4))
        p.at(cos(angle) * 195, 70 - sin(angle) * 215) { p in
            if day { p.sun(27) } else { p.moon(31) }
        }
        if !day {
            for i in 0..<24 {
                let glow = (0.25 + 0.5 * ReviewPainter.noise(i + 5)) * p.ramp(0.8, 2) * (0.7 + 0.3 * sin(p.t * 3 + Double(i)))
                p.dot(-240 + ReviewPainter.noise(i) * 480, -185 + ReviewPainter.noise(i + 30) * 170, 1 + ReviewPainter.noise(i + 9), nil, p.tint(glow))
            }
        }
        for index in 0..<13 {
            self.tower(p, index: index)
        }
        p.box(-262, 140, 524, 4, 2, p.ink)
    }

    private func tower(_ p: ReviewPainter, index: Int) {
        let x = -247 + Double(index) * 38
        let height = (90 + ReviewPainter.noise(index + 2) * 130) * p.spring(0.1 + Double(index) * 0.06, 0.6)
        let top = 140 - height
        p.solid(p.rounded(x, top, 35, height, 5, 0), 0.13 + 0.1 * ReviewPainter.noise(index + 70))
        if index == 4 {
            let mast = 24 * p.spring(0.6)
            p.box(x + 16, top - mast, 3, mast, 0, p.tint(0.3))
        }
        let home = index == 7
        for row in 0..<max(0, Int(height / 24)) {
            for column in 0..<2 {
                let mine = home && row == 1 && column == 0
                let lit = p.t < 1.4 + ReviewPainter.noise(index * 31 + row * 7 + column) * 2.1
                p.box(x + 6 + Double(column) * 13, top + 10 + Double(row) * 22, 9, 12, 2, p.tint(mine ? 1 : (lit ? 0.8 : 0.07)))
            }
        }
        guard home else { return }
        let grow = p.spring(3.5, 0.5)
        for line in 0..<5 {
            let i = Double(line)
            p.ray(x + 11 + (i - 2) * 6, top + 8 - grow * 34, (10 + 15 * abs(sin(p.t * 4 + i * 1.3))) * grow, 1, 3.4)
        }
    }

    // MARK: - Streak

    private func streak(_ p: ReviewPainter) {
        let run = self.weekdays ? self.review.weekdayBest : self.review.best
        let base = p.spring(0.05, 0.55)
        p.at(0, 166, stretch: CGSize(width: 1, height: p.spring(0.2, 0.55))) { p in
            p.context.fill(p.rounded(-250, -74, 500, 74, 14, 6), with: .color(p.tint(0.92)))
            for index in 0..<13 {
                p.dot(-240 + Double(index) * 40, -72, 20, 13)
            }
            p.say(self.scene.title, 0, -26, 25, .bold, color: p.paper, fitting: 460)
        }
        p.box(-268 * base, 166, 536 * base, 8, 4, p.tint(0.35))
        guard run <= ReviewScene.mostCandles else {
            self.numberCandles(p, run: run)
            return
        }
        let pitch = min(60, 475 / Double(max(1, run)))
        let thickness = min(8, pitch * 0.5)
        for index in 0..<run {
            let i = Double(index)
            let x = (i - Double(run - 1) / 2) * pitch
            let wick = 56 + 7 * sin(i * 1.9)
            let grown = wick * p.spring(0.5 + i * 0.42 / Double(run), 0.6)
            p.solid(p.rounded(x - thickness / 2, 92 - grown, thickness, grown, 3), index.isMultiple(of: 2) ? 0.28 : 0.55)
            self.flame(p, x: x, y: 86 - wick, lit: 1 + i * 2.4 / Double(run), seed: i, scale: min(1, pitch / 18))
        }
    }

    /// Long streaks use the number candles from a birthday cake.
    private func numberCandles(_ p: ReviewPainter, run: Int) {
        let digits = Array(String(run))
        for (index, digit) in digits.enumerated() {
            let i = Double(index)
            let x = (i - Double(digits.count - 1) / 2) * 112
            p.at(x, 92, scale: p.spring(0.5 + i * 0.2, 0.6)) { p in
                p.say(String(digit), 0, -62, 150, .bold)
            }
            self.flame(p, x: x, y: -30, lit: 1.4 + i * 0.6, seed: i, scale: 1.7)
        }
    }

    private func flame(_ p: ReviewPainter, x: Double, y: Double, lit: Double, seed: Double, scale: Double) {
        guard p.t >= lit else { return }
        let catches = p.spring(lit, 0.28)
        let height = (17 * catches * (1 + 0.12 * sin(p.t * 8 + seed * 2.3)) + 22 * exp(-(p.t - lit) * 5)) * scale
        let half = 9 * catches * scale
        p.ray(x, y - height * 0.6, height * 2.6, 0.55, 9 * scale)
        p.shape(p.ink) { path in
            path.move(to: CGPoint(x: x, y: y - height * 1.5))
            path.addCurve(to: CGPoint(x: x, y: y + 2), control1: CGPoint(x: x + half, y: y - height * 0.5), control2: CGPoint(x: x + half * 0.66, y: y + 2))
            path.addCurve(to: CGPoint(x: x, y: y - height * 1.5), control1: CGPoint(x: x - half * 0.66, y: y + 2), control2: CGPoint(x: x - half, y: y - height * 0.5))
        }
    }

    // MARK: - Longest

    private func longest(_ p: ReviewPainter) {
        let printed = p.ramp(0.6, 5.1) * 560
        let top = -108.0, hang = 238.0
        let folds = max(0, (printed - hang) / 28)
        let whole = Int(folds)
        p.at(0, 0, scale: p.spring(0.05)) { p in
            if folds > 0 {
                for index in 0...whole {
                    let grow = index < whole ? 1 : folds - Double(whole)
                    let x = (index.isMultiple(of: 2) ? -1 : 1) * (14 + ReviewPainter.noise(index) * 20)
                    let width = (152 + ReviewPainter.noise(index + 4) * 34) * (index < whole ? 1 : 0.5 + 0.5 * grow)
                    let fold = p.rounded(x - width / 2, 130 - Double(index + 1) * 11, width, 14, 7)
                    p.solid(fold, index.isMultiple(of: 2) ? 0.9 : 0.72)
                    p.context.stroke(fold, with: .color(p.paper), lineWidth: 1.6)
                }
            }
            let pile = folds > 0 ? 132 - Double(min(whole + 1, 12)) * 11 : 132
            let length = min(printed, hang)
            let bottom = top + min(length, pile - top)
            let sway = 5 * sin(p.t * 2.2) * (1 - p.ramp(4.8, 5.8))
            let middle = (top + bottom) / 2
            var paper = Path()
            paper.move(to: CGPoint(x: -66, y: top))
            paper.addLine(to: CGPoint(x: 66, y: top))
            paper.addQuadCurve(to: CGPoint(x: 66, y: bottom), control: CGPoint(x: 66 + sway, y: middle))
            paper.addLine(to: CGPoint(x: -66, y: bottom))
            paper.addQuadCurve(to: CGPoint(x: -66, y: top), control: CGPoint(x: -66 + sway, y: middle))
            p.context.fill(paper, with: .color(p.ink))
            p.clipped(to: paper) { p in
                for row in 0..<34 {
                    let y = top + printed - 22 - Double(row) * 18
                    guard y > top - 10 else { break }
                    if y < bottom { p.box(-50 + sway * 0.5, y, 34 + ReviewPainter.noise(row + 6) * 64, 6, 3, p.paper) }
                }
            }
            self.recorder(p, printing: p.t > 0.6 && p.t < 5.1)
            p.box(-250, 132, 500, 4, 2, p.tint(0.4))
        }
    }

    private func recorder(_ p: ReviewPainter, printing: Bool) {
        p.at(printing ? 1.2 * sin(p.t * 70) : 0, 0) { p in
            let shell = p.rounded(-112, -176, 224, 78, 22)
            p.solid(shell, 0.2)
            p.context.stroke(shell, with: .color(p.ink), lineWidth: 3)
            p.box(-80, -111, 160, 7, 4, p.ink)
            p.voice(-34, -144, count: 15, pitch: 7.5, height: 34)
            p.dot(82, -144, 7, nil, p.tint(!printing || sin(p.t * 9) > 0 ? 1 : 0.25))
        }
    }

    // MARK: - Singles

    private func singles(_ p: ReviewPainter) {
        let open = p.ramp(0.7, 2.1)
        p.at(0, 0, opacity: p.spring(1.8)) { p in
            p.shape(p.tint(0.1)) { path in
                path.addLines([CGPoint(x: -26, y: -200), CGPoint(x: 26, y: -200), CGPoint(x: 118, y: 140), CGPoint(x: -118, y: 140)])
                path.closeSubpath()
            }
            p.dot(0, 140, 118, 20, p.tint(0.22))
        }
        p.at(0, 140, turn: 0.18 * (1 - p.spring(2.1, 0.18)), scale: p.spring(2.05, 0.6)) { p in
            p.dot(0, 0, 34, 8)
            p.box(-3, -128, 6, 128, 2, p.tint(0.8))
            p.at(0, -140, turn: 0.35) { p in
                p.box(-15, -38, 30, 50, 15, p.ink)
                for row in 0..<4 {
                    p.box(-15, -27 + Double(row) * 8, 30, 2, 0, p.paper)
                }
                p.box(-9, 12, 18, 14, 3, p.tint(0.6))
            }
        }
        p.at(26, -62, scale: p.spring(3, 0.45)) { p in
            p.shape(p.ink) { path in
                path.addLines([CGPoint(x: 14, y: -22), CGPoint(x: -6, y: 2), CGPoint(x: 38, y: -9)])
                path.closeSubpath()
            }
            p.box(0, -68, 112, 62, 24, p.ink)
            p.box(31, -43, 50 * p.spring(3.3), 12, 6, p.paper)
        }
        let cloth = Gradient(stops: [
            .init(color: p.tint(0.95), location: 0),
            .init(color: p.tint(0.5), location: 0.75),
            .init(color: p.tint(0.12), location: 1),
        ])
        for index in 0..<44 {
            let u = (Double(index) + 0.5) / 22 - 1
            let edge = abs(u)
            let x = (u < 0 ? -1 : 1) * (250 * edge * (1 - open) + (172 + 78 * edge) * open)
            let sway = 1.8 * sin(p.t * 1.6 + Double(index)) * (1 - open)
            p.context.fill(
                Path(CGRect(x: x - 2 + sway, y: -185, width: open > 0.5 ? 2.6 : 4.6, height: 331)),
                with: .linearGradient(cloth, startPoint: CGPoint(x: 0, y: -185), endPoint: CGPoint(x: 0, y: 146))
            )
        }
        for index in 0..<9 {
            p.dot(-224 + Double(index) * 56, -186, 30, 22)
        }
        p.box(-256, -206, 512, 18, 5, p.ink)
        p.box(-262, 144, 524, 4, 2, p.ink)
    }
}

/// The characters from this person's own story walk back on for a bow.
struct ReviewCurtainCall: View {
    let cast: [ReviewScene.Kind]
    let peakHour: Int?
    let motion: ReviewMotion
    @Environment(\.theme) private var theme

    private static let order: [ReviewScene.Kind] = [.words, .privacy, .time, .cleanup, .meetings, .peak, .longest]

    var body: some View {
        Canvas { context, size in
            let p = ReviewPainter(context: context, motion: self.motion, ink: self.theme.look.text, paper: self.theme.look.canvas)
            let count = max(2, Int(size.width / 9))
            for index in 0..<count {
                let u = (Double(index) + 0.5) / Double(count)
                let level = p.spring(0.1 + abs(u - 0.5), 0.45)
                let reach = size.height * (0.12 + 0.3 * abs(sin(u * 9 + p.t * 0.6))) * level
                p.ray(size.width * u, size.height * (0.6 + 0.08 * sin(u * 7 + p.t * 0.8)), reach, 0.4, 2)
            }
            let players = Self.order.filter(self.cast.contains)
            let spacing = 104.0
            let scale = min(1, size.width / (spacing * 7), size.height / 118)
            let floor = size.height - 6
            let bow = p.spring(3.4, 0.7) - p.spring(4.5, 0.6)
            for (index, player) in players.enumerated() {
                let i = Double(index)
                let enter = 0.9 + i * 0.17
                let cheer = p.t - 4.7 - i * 0.1
                let hop = cheer > 0 && cheer < 0.45 ? max(0, sin(cheer * .pi * 2.2)) * 14 : 0
                let x = size.width / 2 + (i - Double(players.count - 1) / 2) * spacing * scale
                let y = floor + size.height * (1 - p.spring(enter, 0.5)) - hop * scale
                p.at(x, y, turn: 0.34 * bow, scale: scale, opacity: p.ramp(enter, enter + 0.2)) { self.draw(player, $0) }
            }
            let half = spacing * scale * Double(players.count) / 2
            p.box(size.width / 2 - half, floor + 2, half * 2, 3, 0, p.tint(0.5))
        }
        .accessibilityHidden(true)
    }

    private func draw(_ player: ReviewScene.Kind, _ p: ReviewPainter) {
        switch player {
        case .words:
            p.at(0, -46, scale: 0.8) { p in
                p.box(-26, -58, 52, 116, 5, p.ink)
                p.box(-26, -44, 52, 3, 0, p.paper)
                p.box(-26, 40, 52, 3, 0, p.paper)
                p.eyes(0, -8, gap: 20, size: 5.5, shut: p.blinking(3, 5.2))
            }
        case .privacy:
            p.at(0, -34, scale: 0.42) { p in
                for (x, y, r) in [(-78.0, 22.0, 48.0), (-28, -14, 62), (42, -4, 54), (88, 28, 42)] {
                    p.dot(x, y, r)
                }
                p.box(-122, 18, 252, 56, 28, p.ink)
                p.eyes(2, 8, gap: 56, size: 13, shut: p.blinking(2.6, 5))
            }
        case .time:
            p.at(0, -32) { $0.keycap(asleep: $0.blinking(2.8, 5.4)) }
        case .cleanup:
            p.say("um", 0, -24, 50, .bold)
        case .meetings:
            p.at(0, -38, scale: 0.56) { p in
                p.callTile(edge: 0.6) { p in
                    p.person(shut: p.blinking(3, 5.1), mouth: 0.2 + 0.7 * p.chatter(4))
                    p.mutedMic(ReviewPainter.tile.width / 2 - 23, ReviewPainter.tile.height / 2 - 23, 15)
                }
            }
        case .peak:
            p.at(0, -46) { p in
                if ReviewScene.daytime(self.peakHour ?? 0) { p.sun(24) } else { p.moon(34) }
            }
        case .longest:
            p.context.fill(p.rounded(-24, -92, 48, 92, 6, 0), with: .color(p.ink))
            for (row, width) in [30.0, 22, 28, 14].enumerated() {
                p.box(-15, -44 + Double(row) * 10, width, 4, 2, p.paper)
            }
            p.eyes(0, -66, gap: 18, size: 5, shut: p.blinking(3.1, 5.3))
        default:
            break
        }
    }
}
