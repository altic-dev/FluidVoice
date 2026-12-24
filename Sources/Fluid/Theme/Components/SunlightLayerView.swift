import AppKit

/// A sun in the top right corner with slowly turning rays. The rays are one image that Core Animation
/// turns outside the app's process, so sunlight never competes with dictation.
final class SunlightLayerView: NSView {
    var color: NSColor {
        didSet {
            guard self.color != oldValue else { return }
            self.applyColor()
        }
    }

    private let glow = CAGradientLayer()
    /// Two sets turning opposite ways, so the light shimmers instead of spinning like a wheel.
    private let rays = [CALayer(), CALayer()]
    /// Tints the white ray image.
    private let tint = CAReplicatorLayer()

    override var isFlipped: Bool {
        true
    }

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.masksToBounds = true

        self.glow.type = .radial
        self.glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.glow.endPoint = CGPoint(x: 1, y: 1)
        self.glow.locations = [0, 0.12, 0.4, 1]
        self.layer?.addSublayer(self.glow)

        self.tint.instanceCount = 1
        for (ray, turn) in zip(self.rays, [(angle: 2 * Double.pi, seconds: 260.0), (angle: -2 * Double.pi, seconds: 340.0)]) {
            ray.contents = Self.rayImage
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = turn.angle
            spin.duration = turn.seconds
            spin.repeatCount = .infinity
            // Cached pages leave the window and come back.
            spin.isRemovedOnCompletion = false
            ray.add(spin, forKey: "spin")
            self.tint.addSublayer(ray)
        }
        self.layer?.addSublayer(self.tint)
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
        // Grows with the window, within limits that keep it a corner sun at any width.
        let radius = min(max(self.bounds.width * 0.6, 420), 1100)
        let corner = CGPoint(x: self.bounds.maxX, y: 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.tint.frame = self.bounds
        for layer in [self.glow] + self.rays {
            layer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            layer.position = corner
        }
        CATransaction.commit()
    }

    private func applyColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.glow.colors = [0.55, 0.28, 0.1, 0].map { self.color.withAlphaComponent($0).cgColor }
        self.tint.instanceColor = self.color.withAlphaComponent(0.2).cgColor
        CATransaction.commit()
    }

    /// White rays from the center, fading out toward the edge.
    private static let rayImage: CGImage? = {
        let size = 512
        let center = Double(size - 1) / 2
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x) - center
                let dy = Double(y) - center
                let distance = (dx * dx + dy * dy).squareRoot() / center
                guard distance < 1 else { continue }
                let angle = atan2(dy, dx)
                // Whole-number waves of different counts, so rays vary in width and still meet around the circle.
                let wave = (sin(angle * 9) + sin(angle * 14 + 1) + sin(angle * 23 + 2)) / 3
                let fade = (1 - distance) * (1 - distance)
                let alpha = UInt8(255 * max(0, wave) * fade)
                let start = (y * size + x) * 4
                // Premultiplied white.
                pixels.replaceSubrange(start..<(start + 4), with: repeatElement(alpha, count: 4))
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }()
}
