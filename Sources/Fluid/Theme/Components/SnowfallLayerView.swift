import AppKit

/// Repeating tiles of flakes drifting down at several depths. Core Animation moves them outside
/// the app's process, so snow never competes with dictation.
final class SnowfallLayerView: NSView {
    private struct Depth {
        let flakeSize: CGFloat
        /// Points per second.
        let speed: CGFloat
        let opacity: CGFloat
        /// Different at every depth, so the repeats never line up.
        let tile: CGSize
        let flakes: Int
    }

    private static let depths = [
        Depth(flakeSize: 2, speed: 18, opacity: 0.55, tile: CGSize(width: 520, height: 640), flakes: 14),
        Depth(flakeSize: 2.5, speed: 23, opacity: 0.65, tile: CGSize(width: 610, height: 700), flakes: 14),
        Depth(flakeSize: 3.5, speed: 29, opacity: 0.75, tile: CGSize(width: 570, height: 620), flakes: 10),
        Depth(flakeSize: 4.5, speed: 36, opacity: 0.85, tile: CGSize(width: 690, height: 720), flakes: 9),
        Depth(flakeSize: 6, speed: 44, opacity: 0.9, tile: CGSize(width: 760, height: 680), flakes: 7),
    ]

    var color: NSColor {
        didSet {
            guard self.color != oldValue else { return }
            self.applyColor()
        }
    }

    private var columns: [CAReplicatorLayer] = []
    private var rows: [CAReplicatorLayer] = []

    override var isFlipped: Bool {
        true
    }

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.masksToBounds = true
        for depth in Self.depths {
            let row = CAReplicatorLayer()
            row.instanceTransform = CATransform3DMakeTranslation(0, depth.tile.height, 0)
            for _ in 0..<depth.flakes {
                row.addSublayer(Self.makeFlake(in: depth))
            }
            let column = CAReplicatorLayer()
            column.instanceTransform = CATransform3DMakeTranslation(depth.tile.width, 0, 0)
            column.addSublayer(row)
            column.add(Self.fall(depth), forKey: "fall")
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
        for (index, depth) in Self.depths.enumerated() {
            // One tile above and to the left covers the fall and the sway.
            self.columns[index].position = CGPoint(x: -depth.tile.width, y: -depth.tile.height)
            self.columns[index].instanceCount = Int(ceil(self.bounds.width / depth.tile.width)) + 2
            self.rows[index].instanceCount = Int(ceil(self.bounds.height / depth.tile.height)) + 1
        }
        CATransaction.commit()
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, depth) in Self.depths.enumerated() {
            self.rows[index].instanceColor = self.color.withAlphaComponent(depth.opacity).cgColor
        }
        CATransaction.commit()
    }

    private static func makeFlake(in depth: Depth) -> CALayer {
        let flake = CALayer()
        let size = depth.flakeSize * .random(in: 0.8...1.2)
        flake.contents = self.flakeImage
        flake.minificationFilter = .trilinear
        // Keeps the arms crisp at this size.
        flake.minificationFilterBias = -1
        flake.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        flake.position = CGPoint(x: .random(in: 0..<depth.tile.width), y: .random(in: 0..<depth.tile.height))
        flake.setAffineTransform(CGAffineTransform(rotationAngle: .random(in: 0..<(.pi / 3))))
        flake.opacity = .random(in: 0.7...1)
        return flake
    }

    /// Moves exactly one tile, so the loop has no visible seam.
    private static func fall(_ depth: Depth) -> CAAnimation {
        let fall = CABasicAnimation(keyPath: "transform.translation.y")
        fall.fromValue = 0
        fall.toValue = depth.tile.height
        fall.duration = depth.tile.height / depth.speed
        return self.looping(fall)
    }

    private static func sway(_ depth: Depth) -> CAAnimation {
        let sway = CABasicAnimation(keyPath: "transform.translation.x")
        sway.fromValue = -depth.flakeSize * 4
        sway.toValue = depth.flakeSize * 4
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

    /// A white six-armed snowflake, tinted by the layers above it. It is drawn only a few points wide,
    /// where side branches would fill the gaps and turn it back into a dot.
    private static let flakeImage: CGImage? = {
        let size = 64
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.setLineWidth(6)
        context.setLineCap(.round)
        context.translateBy(x: CGFloat(size / 2), y: CGFloat(size / 2))
        for _ in 0..<6 {
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: 0, y: 29))
            context.rotate(by: .pi / 3)
        }
        context.strokePath()
        return context.makeImage()
    }()
}
