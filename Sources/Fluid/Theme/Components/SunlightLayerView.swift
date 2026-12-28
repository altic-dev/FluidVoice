import AppKit
import SwiftUI

/// A sun in the top right corner with a bright solar disc and slowly sweeping rays. The rays are
/// pre-rendered images that Core Animation turns outside the app's process, so sunlight never
/// competes with dictation.
final class SunlightLayerView: NSView {
    var sun: AppTheme.Look.Sun {
        didSet {
            guard self.sun != oldValue else { return }
            self.applySun()
        }
    }

    private let wash = CAGradientLayer()
    private let disc = CAGradientLayer()
    /// Two ray sets turning in the same direction at different speeds so beams gently swell and shift.
    private let primaryRays = CALayer()
    private let secondaryRays = CALayer()
    /// Tints the white ray images.
    private let tint = CAReplicatorLayer()

    override var isFlipped: Bool {
        true
    }

    init(sun: AppTheme.Look.Sun) {
        self.sun = sun
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.masksToBounds = true

        self.configureRadial(self.wash, locations: [0, 0.28, 0.65, 1])
        self.layer?.addSublayer(self.wash)

        self.tint.instanceCount = 1
        let raySpecs: [(layer: CALayer, image: CGImage?, seconds: CFTimeInterval)] = [
            (self.primaryRays, Self.primaryRayImage, 180),
            (self.secondaryRays, Self.secondaryRayImage, 290),
        ]
        for spec in raySpecs {
            spec.layer.contents = spec.image
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.byValue = 2 * Double.pi
            spin.duration = spec.seconds
            spin.repeatCount = .infinity
            // Cached pages leave the window and come back.
            spin.isRemovedOnCompletion = false
            spec.layer.add(spin, forKey: "spin")
            self.tint.addSublayer(spec.layer)
        }
        self.layer?.addSublayer(self.tint)

        self.configureRadial(self.disc, locations: [0, 0.56, 0.72, 0.84, 1])
        self.layer?.addSublayer(self.disc)

        self.applySun()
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
        let rayRadius = min(max(max(self.bounds.width * 0.72, self.bounds.height * 0.9), 440), 1150)
        let discRadius = min(max(min(self.bounds.width * 0.095, self.bounds.height * 0.16), 44), 88)
        let discOuter = discRadius * 1.38
        let corner = CGPoint(x: self.bounds.maxX - 6, y: 6)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.tint.frame = self.bounds
        let sized: [(CALayer, CGFloat)] = [
            (self.wash, rayRadius),
            (self.primaryRays, rayRadius),
            (self.secondaryRays, rayRadius * 0.84),
            (self.disc, discOuter),
        ]
        for (layer, radius) in sized {
            layer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            layer.position = corner
        }
        CATransaction.commit()
    }

    private func configureRadial(_ layer: CAGradientLayer, locations: [NSNumber]) {
        layer.type = .radial
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        layer.locations = locations
    }

    private func applySun() {
        let color = NSColor(self.sun.color)
        let core = NSColor(self.sun.core)
        let rim = NSColor(self.sun.rim)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.wash.colors = [1, 0.42, 0.12, 0].map {
            color.withAlphaComponent(self.sun.washOpacity * $0).cgColor
        }
        self.tint.instanceColor = color.cgColor
        self.primaryRays.opacity = Float(self.sun.primaryRayOpacity)
        self.secondaryRays.opacity = Float(self.sun.secondaryRayOpacity)
        self.disc.colors = [
            core.withAlphaComponent(0.98).cgColor,
            rim.withAlphaComponent(0.94).cgColor,
            color.withAlphaComponent(0.63).cgColor,
            color.withAlphaComponent(0.15).cgColor,
            color.withAlphaComponent(0).cgColor,
        ]
        CATransaction.commit()
    }

    /// 14 sculpted beams with gentle angular variation around the circle.
    private static let primaryRayImage: CGImage? = SunlightLayerView.makeRayImage(size: 512) { angle, distance in
        let lobe = pow(0.5 + 0.5 * cos(angle * 14), 3.2)
        let vary = 0.72 + 0.28 * sin(angle * 5 + 0.6)
        let inner = min(1, max(0, (distance - 0.06) / 0.1))
        let outer = pow(1 - distance, 1.55)
        return lobe * vary * inner * outer
    }

    /// 9 broader offset beams layered underneath so sunlight shifts organically.
    private static let secondaryRayImage: CGImage? = SunlightLayerView.makeRayImage(size: 384) { angle, distance in
        let lobe = pow(0.5 + 0.5 * cos(angle * 9 + 1.1), 2.4)
        let inner = min(1, max(0, (distance - 0.08) / 0.12))
        let outer = pow(1 - distance, 1.85)
        return lobe * inner * outer
    }

    /// Premultiplied white rays from the center, fading out toward the edge.
    private static func makeRayImage(size: Int, alpha alphaAt: (Double, Double) -> Double) -> CGImage? {
        let center = Double(size - 1) / 2
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x) - center
                let dy = Double(y) - center
                let distance = (dx * dx + dy * dy).squareRoot() / center
                guard distance < 1 else { continue }
                let value = min(1, max(0, alphaAt(atan2(dy, dx), distance)))
                let alpha = UInt8(255 * value)
                let start = (y * size + x) * 4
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
    }
}
