import AppKit

/// Repeating tiles of flakes or motes drifting at several depths. Core Animation moves them outside
/// the app's process, so they never compete with dictation.
final class SeasonalParticlesView: NSView {
    struct Style {
        let image: CGImage?
        let rises: Bool
        let depths: [Depth]
    }

    struct Depth {
        let size: CGFloat
        /// Points per second.
        let speed: CGFloat
        let opacity: CGFloat
        /// Different at every depth, so the repeats never line up.
        let tile: CGSize
        let count: Int
    }

    var color: NSColor {
        didSet {
            guard self.color != oldValue else { return }
            self.applyColor()
        }
    }

    private let style: Style
    private var columns: [CAReplicatorLayer] = []
    private var rows: [CAReplicatorLayer] = []

    override var isFlipped: Bool {
        true
    }

    init(style: Style, color: NSColor) {
        self.style = style
        self.color = color
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.masksToBounds = true
        for depth in style.depths {
            let row = CAReplicatorLayer()
            row.instanceTransform = CATransform3DMakeTranslation(0, depth.tile.height, 0)
            for _ in 0..<depth.count {
                row.addSublayer(self.makeParticle(in: depth))
            }
            let column = CAReplicatorLayer()
            column.instanceTransform = CATransform3DMakeTranslation(depth.tile.width, 0, 0)
            column.addSublayer(row)
            column.add(self.drift(depth), forKey: "drift")
            column.add(Self.sway(depth), forKey: "sway")
            self.layer?.addSublayer(column)
            self.rows.append(row)
            self.columns.append(column)
        }
        self.applyColor()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, depth) in self.style.depths.enumerated() {
            // One tile above and to the left covers the drift and the sway.
            self.columns[index].position = CGPoint(x: -depth.tile.width, y: -depth.tile.height)
            self.columns[index].instanceCount = Int(ceil(self.bounds.width / depth.tile.width)) + 2
            self.rows[index].instanceCount = Int(ceil(self.bounds.height / depth.tile.height)) + 1
        }
        CATransaction.commit()
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, depth) in self.style.depths.enumerated() {
            self.rows[index].instanceColor = self.color.withAlphaComponent(depth.opacity).cgColor
        }
        CATransaction.commit()
    }

    private func makeParticle(in depth: Depth) -> CALayer {
        let particle = CALayer()
        let size = depth.size * .random(in: 0.8...1.2)
        particle.contents = self.style.image
        particle.minificationFilter = .trilinear
        // Keeps the arms crisp at this size.
        particle.minificationFilterBias = -1
        particle.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        particle.position = CGPoint(x: .random(in: 0..<depth.tile.width), y: .random(in: 0..<depth.tile.height))
        particle.setAffineTransform(CGAffineTransform(rotationAngle: .random(in: 0..<(.pi / 3))))
        particle.opacity = .random(in: 0.7...1)
        return particle
    }

    /// Moves exactly one tile, so the loop has no visible seam.
    private func drift(_ depth: Depth) -> CAAnimation {
        let drift = CABasicAnimation(keyPath: "transform.translation.y")
        drift.fromValue = self.style.rises ? depth.tile.height : 0
        drift.toValue = self.style.rises ? 0 : depth.tile.height
        drift.duration = depth.tile.height / depth.speed
        return Self.looping(drift)
    }

    private static func sway(_ depth: Depth) -> CAAnimation {
        let sway = CABasicAnimation(keyPath: "transform.translation.x")
        sway.fromValue = -depth.size * 4
        sway.toValue = depth.size * 4
        sway.duration = 180 / depth.speed
        sway.autoreverses = true
        sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return self.looping(sway)
    }

    private static func looping(_ animation: CABasicAnimation) -> CAAnimation {
        animation.repeatCount = .infinity
        // Cached pages leave the window and come back.
        animation.isRemovedOnCompletion = false
        return animation
    }
}

extension SeasonalParticlesView.Style {
    static let snow = Self(
        image: Self.flake,
        rises: false,
        depths: [
            .init(size: 2, speed: 18, opacity: 0.55, tile: CGSize(width: 520, height: 640), count: 14),
            .init(size: 2.5, speed: 23, opacity: 0.65, tile: CGSize(width: 610, height: 700), count: 14),
            .init(size: 3.5, speed: 29, opacity: 0.75, tile: CGSize(width: 570, height: 620), count: 10),
            .init(size: 4.5, speed: 36, opacity: 0.85, tile: CGSize(width: 690, height: 720), count: 9),
            .init(size: 6, speed: 44, opacity: 0.9, tile: CGSize(width: 760, height: 680), count: 7),
        ]
    )

    /// Dust lit by the sun: fewer and slower than snow.
    static let sunMotes = Self(
        image: Self.mote,
        rises: true,
        depths: [
            .init(size: 3, speed: 6, opacity: 0.45, tile: CGSize(width: 520, height: 640), count: 9),
            .init(size: 4.5, speed: 9, opacity: 0.55, tile: CGSize(width: 610, height: 700), count: 8),
            .init(size: 7, speed: 13, opacity: 0.6, tile: CGSize(width: 690, height: 620), count: 5),
            .init(size: 11, speed: 17, opacity: 0.4, tile: CGSize(width: 760, height: 720), count: 3),
        ]
    )

    /// A white six-armed snowflake, tinted by the layers above it. It is drawn only a few points wide,
    /// where side branches would fill the gaps and turn it back into a dot.
    private static let flake: CGImage? = {
        guard let context = Self.context(size: 64) else { return nil }
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(6)
        context.setLineCap(.round)
        context.translateBy(x: 32, y: 32)
        for _ in 0..<6 {
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: 0, y: 29))
            context.rotate(by: .pi / 3)
        }
        context.strokePath()
        return context.makeImage()
    }()

    /// A white dot with a soft edge, tinted like the flake.
    private static let mote: CGImage? = {
        guard let context = Self.context(size: 64),
              let gradient = CGGradient(
                  colorSpace: CGColorSpaceCreateDeviceRGB(),
                  colorComponents: [1, 1, 1, 1, 1, 1, 1, 0.8, 1, 1, 1, 0],
                  locations: [0, 0.35, 1],
                  count: 3
              )
        else { return nil }
        let center = CGPoint(x: 32, y: 32)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 32, options: [])
        return context.makeImage()
    }()

    private static func context(size: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}
