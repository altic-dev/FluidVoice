import AppKit
import QuartzCore
import SwiftUI

/// Drives the Core Animation minimize/restore flight for the meeting recording pill inside a
/// stationary, click-through transparent NSPanel aligned to `screenFrame.minY`.
@MainActor
final class MeetingPillFlightAnimator {
    struct PresentationSnapshot {
        var center: CGPoint
        var size: CGSize
        var cornerRadius: CGFloat
        var waveformScale: CGFloat
        var controlsOpacity: Float
        var controlsScaleX: CGFloat
    }

    private static let frameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    private static let keyframeSteps = 96
    private static let borderLineWidth: CGFloat = 1.2
    private static let fullPillSize = MeetingOverlayPresentation.pill.visibleSize
    private static let fullCornerRadius: CGFloat = 18
    private static let collapsePhaseEnd: CGFloat = 0.42
    private static let restoreRisePhaseEnd: CGFloat = 0.30

    private static let minimizeMotionEase = CubicBezierEasing(x1: 0.42, y1: 0.0, x2: 0.88, y2: 0.25)
    private static let collapseEase = CubicBezierEasing(x1: 0.22, y1: 1.0, x2: 0.36, y2: 1.0)
    private static let easeOut = CubicBezierEasing(x1: 0.22, y1: 1.0, x2: 0.36, y2: 1.0)

    private var flightGeneration: UInt64 = 0
    private var panel: NSPanel?
    private var capsuleRoot: CALayer?
    private var shadowBaseLayer: CALayer?
    private var rimLayer: CAGradientLayer?
    private var innerFillLayer: CALayer?
    private var contentClipLayer: CALayer?
    private var controlsSnapshotLayer: CALayer?
    private var waveformContainerLayer: CALayer?
    private var waveformBarLayers: [CALayer] = []
    private var waveformTimer: Timer?
    private weak var activeCoordinator: MeetingSessionCoordinator?

    var isAnimating: Bool {
        self.panel != nil
    }

    func currentPresentationSnapshot() -> PresentationSnapshot? {
        guard let panel,
              let capsuleRoot,
              let shadowBaseLayer,
              let waveformContainerLayer,
              let controlsSnapshotLayer
        else {
            return nil
        }

        let rootPresentation = capsuleRoot.presentation() ?? capsuleRoot
        let basePresentation = shadowBaseLayer.presentation() ?? shadowBaseLayer
        let waveformPresentation = waveformContainerLayer.presentation() ?? waveformContainerLayer
        let controlsPresentation = controlsSnapshotLayer.presentation() ?? controlsSnapshotLayer

        let screenCenter = CGPoint(
            x: panel.frame.minX + rootPresentation.position.x,
            y: panel.frame.minY + rootPresentation.position.y
        )
        let size = basePresentation.bounds.size
        let waveformScale = max(0.5, waveformPresentation.transform.m11)
        let controlsScaleX = max(0.5, controlsPresentation.transform.m11)
        return PresentationSnapshot(
            center: screenCenter,
            size: size,
            cornerRadius: basePresentation.cornerRadius,
            waveformScale: waveformScale,
            controlsOpacity: controlsPresentation.opacity,
            controlsScaleX: controlsScaleX
        )
    }

    func flyMinimize(
        trajectory: MeetingPillMinimizeTrajectory,
        coordinator: MeetingSessionCoordinator,
        showDismissButton: Bool,
        backingScale: CGFloat,
        onPresented: () -> Void,
        onCompleted: @escaping @MainActor () -> Void
    ) {
        self.cancel()
        self.flightGeneration &+= 1
        let generation = self.flightGeneration

        let scale = max(backingScale, 1)
        let initialState = PresentationSnapshot(
            center: trajectory.startCenter,
            size: Self.fullPillSize,
            cornerRadius: Self.fullCornerRadius,
            waveformScale: 1,
            controlsOpacity: 1,
            controlsScaleX: 1
        )
        let panel = self.buildFlightPanel(
            frame: trajectory.flightPanelFrame,
            initialState: initialState,
            coordinator: coordinator,
            showDismissButton: showDismissButton,
            scale: scale
        )
        panel.orderFrontRegardless()
        onPresented()

        self.startWaveformPolling(coordinator: coordinator)
        self.runMinimizeAnimations(
            trajectory: trajectory,
            generation: generation,
            onCompleted: onCompleted
        )
    }

    func flyRestore(
        trajectory: MeetingPillMinimizeTrajectory,
        startingFrom snapshot: PresentationSnapshot?,
        coordinator: MeetingSessionCoordinator,
        backingScale: CGFloat,
        onCompleted: @escaping @MainActor () -> Void
    ) {
        self.cancel()
        self.flightGeneration &+= 1
        let generation = self.flightGeneration

        let scale = max(backingScale, 1)
        let initialState = snapshot ?? PresentationSnapshot(
            center: trajectory.startCenter,
            size: MeetingPillMinimizeTrajectory.tuckSize,
            cornerRadius: MeetingPillMinimizeTrajectory.tuckCornerRadius,
            waveformScale: 0.74,
            controlsOpacity: 0,
            controlsScaleX: 0.88
        )
        let panel = self.buildFlightPanel(
            frame: trajectory.flightPanelFrame,
            initialState: initialState,
            coordinator: coordinator,
            showDismissButton: false,
            scale: scale
        )
        panel.orderFrontRegardless()

        self.startWaveformPolling(coordinator: coordinator)
        self.runRestoreAnimations(
            trajectory: trajectory,
            initialState: initialState,
            isMidFlightReversal: snapshot != nil,
            generation: generation,
            onCompleted: onCompleted
        )
    }

    func cancel() {
        self.flightGeneration &+= 1
        self.waveformTimer?.invalidate()
        self.waveformTimer = nil
        self.activeCoordinator = nil
        if let panel {
            panel.orderOut(nil)
        }
        self.panel = nil
        self.capsuleRoot = nil
        self.shadowBaseLayer = nil
        self.rimLayer = nil
        self.innerFillLayer = nil
        self.contentClipLayer = nil
        self.controlsSnapshotLayer = nil
        self.waveformContainerLayer = nil
        self.waveformBarLayers = []
    }

    // MARK: - Panel & Layer Construction

    private func buildFlightPanel(
        frame: CGRect,
        initialState: PresentationSnapshot,
        coordinator: MeetingSessionCoordinator,
        showDismissButton: Bool,
        scale: CGFloat
    ) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Behind the macOS Dock (level 20) so the pill tucks cleanly underneath when the Dock is visible.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.sharingType = .none

        let contentView = NSView(frame: CGRect(origin: .zero, size: frame.size))
        contentView.wantsLayer = true
        contentView.layerContentsRedrawPolicy = .never
        panel.contentView = contentView

        guard let rootLayer = contentView.layer else {
            self.panel = panel
            return panel
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        rootLayer.backgroundColor = CGColor.clear
        rootLayer.masksToBounds = true
        rootLayer.contentsScale = scale

        let localStart = CGPoint(
            x: initialState.center.x - frame.minX,
            y: initialState.center.y - frame.minY
        )

        let capsuleRoot = CALayer()
        capsuleRoot.bounds = .zero
        capsuleRoot.position = localStart
        capsuleRoot.contentsScale = scale
        rootLayer.addSublayer(capsuleRoot)

        let outerBounds = CGRect(origin: .zero, size: initialState.size)
        let innerSize = Self.innerSize(for: initialState.size)
        let innerCornerRadius = Self.innerCornerRadius(for: initialState.cornerRadius)

        let shadowBaseLayer = CALayer()
        shadowBaseLayer.bounds = outerBounds
        shadowBaseLayer.position = .zero
        shadowBaseLayer.backgroundColor = CGColor.black
        shadowBaseLayer.cornerRadius = initialState.cornerRadius
        shadowBaseLayer.cornerCurve = .continuous
        shadowBaseLayer.masksToBounds = false
        shadowBaseLayer.shadowColor = CGColor.black
        shadowBaseLayer.shadowOpacity = 0.32
        shadowBaseLayer.shadowRadius = 10
        shadowBaseLayer.shadowOffset = CGSize(width: 0, height: -4)
        shadowBaseLayer.contentsScale = scale
        capsuleRoot.addSublayer(shadowBaseLayer)

        let rimLayer = CAGradientLayer()
        rimLayer.type = .conic
        // Match SwiftUI's top-down clockwise AngularGradient(angle: .degrees(0)).
        rimLayer.isGeometryFlipped = true
        rimLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        rimLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        let resolvedEnvironment = EnvironmentValues()
        rimLayer.colors = FluidOverlayAngularBorderStops.dictationPill.map {
            $0.color.resolve(in: resolvedEnvironment).cgColor
        }
        rimLayer.locations = FluidOverlayAngularBorderStops.dictationPill.map {
            NSNumber(value: Double($0.location))
        }
        rimLayer.bounds = outerBounds
        rimLayer.position = .zero
        rimLayer.cornerRadius = initialState.cornerRadius
        rimLayer.cornerCurve = .continuous
        rimLayer.masksToBounds = true
        rimLayer.contentsScale = scale
        capsuleRoot.addSublayer(rimLayer)

        let innerFillLayer = CALayer()
        innerFillLayer.bounds = CGRect(origin: .zero, size: innerSize)
        innerFillLayer.position = .zero
        innerFillLayer.backgroundColor = CGColor.black
        innerFillLayer.cornerRadius = innerCornerRadius
        innerFillLayer.cornerCurve = .continuous
        innerFillLayer.contentsScale = scale
        capsuleRoot.addSublayer(innerFillLayer)

        // Centered bounds keep sublayers at position (0, 0) mathematically centered while width/height animate.
        let contentClipLayer = CALayer()
        contentClipLayer.bounds = Self.centeredBounds(for: innerSize)
        contentClipLayer.position = .zero
        contentClipLayer.cornerRadius = innerCornerRadius
        contentClipLayer.cornerCurve = .continuous
        contentClipLayer.masksToBounds = true
        contentClipLayer.contentsScale = scale
        capsuleRoot.addSublayer(contentClipLayer)

        let controlsSnapshotLayer = CALayer()
        controlsSnapshotLayer.bounds = CGRect(origin: .zero, size: Self.fullPillSize)
        controlsSnapshotLayer.position = .zero
        controlsSnapshotLayer.contentsScale = scale
        controlsSnapshotLayer.contentsGravity = .resizeAspect
        controlsSnapshotLayer.contents = Self.renderControlsSnapshot(coordinator: coordinator, scale: scale)
        controlsSnapshotLayer.opacity = initialState.controlsOpacity
        controlsSnapshotLayer.transform = CATransform3DMakeScale(initialState.controlsScaleX, 1, 1)
        contentClipLayer.addSublayer(controlsSnapshotLayer)

        let waveformContainerLayer = CALayer()
        waveformContainerLayer.bounds = .zero
        waveformContainerLayer.position = .zero
        waveformContainerLayer.contentsScale = scale
        waveformContainerLayer.transform = CATransform3DMakeScale(
            initialState.waveformScale,
            initialState.waveformScale,
            1
        )
        contentClipLayer.addSublayer(waveformContainerLayer)

        let barColor = Self.waveformBarColor(isPaused: coordinator.isPaused)
        let barHeights = Self.currentBarHeights(for: coordinator)
        let totalWaveformWidth = CGFloat(MeetingRecordingLevelBarSpec.weights.count) * MeetingRecordingLevelBarSpec.width
            + CGFloat(MeetingRecordingLevelBarSpec.weights.count - 1) * MeetingRecordingLevelBarSpec.spacing
        let step = MeetingRecordingLevelBarSpec.width + MeetingRecordingLevelBarSpec.spacing
        var barLayers: [CALayer] = []
        barLayers.reserveCapacity(barHeights.count)
        for (index, height) in barHeights.enumerated() {
            let bar = CALayer()
            let x = -totalWaveformWidth / 2 + MeetingRecordingLevelBarSpec.width / 2 + CGFloat(index) * step
            bar.position = CGPoint(x: x, y: 0)
            bar.bounds = CGRect(x: 0, y: 0, width: MeetingRecordingLevelBarSpec.width, height: height)
            bar.cornerRadius = MeetingRecordingLevelBarSpec.cornerRadius
            bar.backgroundColor = barColor
            bar.contentsScale = scale
            waveformContainerLayer.addSublayer(bar)
            barLayers.append(bar)
        }

        if showDismissButton, let dismissImage = Self.renderDismissButtonSnapshot(scale: scale) {
            let dismissLayer = CALayer()
            let diameter = MeetingOverlayGeometry.pillDismissDiameter
            let overhang = MeetingOverlayGeometry.pillDismissOverhang
            let offsetX = -Self.fullPillSize.width / 2 - overhang + diameter / 2
            let offsetY = Self.fullPillSize.height / 2 + overhang - diameter / 2
            dismissLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            dismissLayer.position = CGPoint(x: localStart.x + offsetX, y: localStart.y + offsetY)
            dismissLayer.contents = dismissImage
            dismissLayer.contentsScale = scale
            rootLayer.addSublayer(dismissLayer)
            self.animateDismissButtonOut(dismissLayer)
        }

        CATransaction.commit()

        self.panel = panel
        self.capsuleRoot = capsuleRoot
        self.shadowBaseLayer = shadowBaseLayer
        self.rimLayer = rimLayer
        self.innerFillLayer = innerFillLayer
        self.contentClipLayer = contentClipLayer
        self.controlsSnapshotLayer = controlsSnapshotLayer
        self.waveformContainerLayer = waveformContainerLayer
        self.waveformBarLayers = barLayers
        return panel
    }

    // MARK: - Animations

    private func runMinimizeAnimations(
        trajectory: MeetingPillMinimizeTrajectory,
        generation: UInt64,
        onCompleted: @escaping @MainActor () -> Void
    ) {
        guard let capsuleRoot,
              let shadowBaseLayer,
              let rimLayer,
              let innerFillLayer,
              let contentClipLayer,
              let controlsSnapshotLayer,
              let waveformContainerLayer
        else {
            onCompleted()
            return
        }

        let duration = trajectory.hideDuration
        let steps = Self.keyframeSteps
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }

        let arcFractions: [CGFloat] = (0...steps).map { step in
            let u = CGFloat(step) / CGFloat(steps)
            return step == steps ? 1 : Self.minimizeMotionEase.value(at: u)
        }
        let localPositions = trajectory.points(atArcLengthFractions: arcFractions).map { point in
            CGPoint(
                x: point.x - trajectory.flightPanelFrame.minX,
                y: point.y - trajectory.flightPanelFrame.minY
            )
        }

        var outerBoundsValues: [NSValue] = []
        var innerBoundsValues: [NSValue] = []
        var centeredInnerBoundsValues: [NSValue] = []
        var outerRadiusValues: [NSNumber] = []
        var innerRadiusValues: [NSNumber] = []
        var waveformTransformValues: [NSValue] = []
        outerBoundsValues.reserveCapacity(steps + 1)
        innerBoundsValues.reserveCapacity(steps + 1)
        centeredInnerBoundsValues.reserveCapacity(steps + 1)
        outerRadiusValues.reserveCapacity(steps + 1)
        innerRadiusValues.reserveCapacity(steps + 1)
        waveformTransformValues.reserveCapacity(steps + 1)

        for step in 0...steps {
            let u = CGFloat(step) / CGFloat(steps)
            let size: CGSize
            let radius: CGFloat
            let waveformScale: CGFloat
            if u <= Self.collapsePhaseEnd {
                let progress = Self.collapseEase.value(at: u / Self.collapsePhaseEnd)
                size = Self.lerp(Self.fullPillSize, MeetingPillMinimizeTrajectory.collapsedSize, progress)
                radius = Self.lerp(Self.fullCornerRadius, MeetingPillMinimizeTrajectory.collapsedCornerRadius, progress)
                waveformScale = Self.lerp(1.0, 0.86, progress)
            } else {
                let localU = (u - Self.collapsePhaseEnd) / (1 - Self.collapsePhaseEnd)
                let progress = step == steps ? 1 : Self.minimizeMotionEase.value(at: localU)
                size = Self.lerp(MeetingPillMinimizeTrajectory.collapsedSize, MeetingPillMinimizeTrajectory.tuckSize, progress)
                radius = Self.lerp(
                    MeetingPillMinimizeTrajectory.collapsedCornerRadius,
                    MeetingPillMinimizeTrajectory.tuckCornerRadius,
                    progress
                )
                waveformScale = Self.lerp(0.86, 0.74, progress)
            }
            let innerSize = Self.innerSize(for: size)
            outerBoundsValues.append(NSValue(rect: CGRect(origin: .zero, size: size)))
            innerBoundsValues.append(NSValue(rect: CGRect(origin: .zero, size: innerSize)))
            centeredInnerBoundsValues.append(NSValue(rect: Self.centeredBounds(for: innerSize)))
            outerRadiusValues.append(NSNumber(value: Double(radius)))
            innerRadiusValues.append(NSNumber(value: Double(Self.innerCornerRadius(for: radius))))
            waveformTransformValues.append(NSValue(caTransform3D: CATransform3DMakeScale(waveformScale, waveformScale, 1)))
        }

        let positionAnimation = Self.keyframeAnimation(
            keyPath: "position",
            values: localPositions.map { NSValue(point: $0) },
            keyTimes: keyTimes,
            duration: duration
        )
        let outerBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: outerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let innerBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: innerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let centeredBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: centeredInnerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let outerRadiusAnimation = Self.keyframeAnimation(
            keyPath: "cornerRadius",
            values: outerRadiusValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let innerRadiusAnimation = Self.keyframeAnimation(
            keyPath: "cornerRadius",
            values: innerRadiusValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let waveformScaleAnimation = Self.keyframeAnimation(
            keyPath: "transform",
            values: waveformTransformValues,
            keyTimes: keyTimes,
            duration: duration
        )

        let controlsDuration = min(0.095, duration * 0.35)
        let controlsFade = Self.basicAnimation(
            keyPath: "opacity",
            from: Float(1),
            to: Float(0),
            duration: controlsDuration,
            timingFunction: CAMediaTimingFunction(name: .easeIn)
        )
        let controlsPullIn = Self.basicAnimation(
            keyPath: "transform",
            from: NSValue(caTransform3D: CATransform3DIdentity),
            to: NSValue(caTransform3D: CATransform3DMakeScale(0.84, 0.94, 1)),
            duration: controlsDuration,
            timingFunction: CAMediaTimingFunction(name: .easeIn)
        )

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.flightGeneration == generation else { return }
                self.cancel()
                onCompleted()
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let finalPos = localPositions.last {
            capsuleRoot.position = finalPos
        }
        let finalOuter = CGRect(origin: .zero, size: MeetingPillMinimizeTrajectory.tuckSize)
        let finalInnerSize = Self.innerSize(for: MeetingPillMinimizeTrajectory.tuckSize)
        let finalInnerRadius = Self.innerCornerRadius(for: MeetingPillMinimizeTrajectory.tuckCornerRadius)
        shadowBaseLayer.bounds = finalOuter
        shadowBaseLayer.cornerRadius = MeetingPillMinimizeTrajectory.tuckCornerRadius
        rimLayer.bounds = finalOuter
        rimLayer.cornerRadius = MeetingPillMinimizeTrajectory.tuckCornerRadius
        innerFillLayer.bounds = CGRect(origin: .zero, size: finalInnerSize)
        innerFillLayer.cornerRadius = finalInnerRadius
        contentClipLayer.bounds = Self.centeredBounds(for: finalInnerSize)
        contentClipLayer.cornerRadius = finalInnerRadius
        waveformContainerLayer.transform = CATransform3DMakeScale(0.74, 0.74, 1)
        controlsSnapshotLayer.opacity = 0
        controlsSnapshotLayer.transform = CATransform3DMakeScale(0.84, 0.94, 1)
        CATransaction.commit()

        capsuleRoot.add(positionAnimation, forKey: "flightPosition")
        shadowBaseLayer.add(outerBoundsAnimation, forKey: "flightBounds")
        shadowBaseLayer.add(outerRadiusAnimation, forKey: "flightRadius")
        rimLayer.add(outerBoundsAnimation, forKey: "flightBounds")
        rimLayer.add(outerRadiusAnimation, forKey: "flightRadius")
        innerFillLayer.add(innerBoundsAnimation, forKey: "flightBounds")
        innerFillLayer.add(innerRadiusAnimation, forKey: "flightRadius")
        contentClipLayer.add(centeredBoundsAnimation, forKey: "flightBounds")
        contentClipLayer.add(innerRadiusAnimation, forKey: "flightRadius")
        waveformContainerLayer.add(waveformScaleAnimation, forKey: "flightScale")
        controlsSnapshotLayer.add(controlsFade, forKey: "flightControlsOpacity")
        controlsSnapshotLayer.add(controlsPullIn, forKey: "flightControlsScale")

        CATransaction.commit()
    }

    private func runRestoreAnimations(
        trajectory: MeetingPillMinimizeTrajectory,
        initialState: PresentationSnapshot,
        isMidFlightReversal: Bool,
        generation: UInt64,
        onCompleted: @escaping @MainActor () -> Void
    ) {
        guard let capsuleRoot,
              let shadowBaseLayer,
              let rimLayer,
              let innerFillLayer,
              let contentClipLayer,
              let controlsSnapshotLayer,
              let waveformContainerLayer
        else {
            onCompleted()
            return
        }

        let duration = trajectory.restoreDuration
        let steps = Self.keyframeSteps
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let durationScale = max(0.75, duration / 0.38)
        let motionSpring = DampedSpringEasing(response: 0.32 * durationScale, dampingFraction: 0.86)
        let bloomSpring = DampedSpringEasing(response: 0.28 * durationScale, dampingFraction: 0.86)

        let arcFractions: [CGFloat] = (0...steps).map { step in
            if step == 0 { return 0 }
            if step == steps { return 1 }
            let t = (Double(step) / Double(steps)) * duration
            return motionSpring.value(at: t)
        }
        let localPositions = trajectory.points(atArcLengthFractions: arcFractions).map { point in
            CGPoint(
                x: point.x - trajectory.flightPanelFrame.minX,
                y: point.y - trajectory.flightPanelFrame.minY
            )
        }

        var outerBoundsValues: [NSValue] = []
        var innerBoundsValues: [NSValue] = []
        var centeredInnerBoundsValues: [NSValue] = []
        var outerRadiusValues: [NSNumber] = []
        var innerRadiusValues: [NSNumber] = []
        var waveformTransformValues: [NSValue] = []
        var controlsOpacityValues: [NSNumber] = []
        var controlsTransformValues: [NSValue] = []
        outerBoundsValues.reserveCapacity(steps + 1)
        innerBoundsValues.reserveCapacity(steps + 1)
        centeredInnerBoundsValues.reserveCapacity(steps + 1)
        outerRadiusValues.reserveCapacity(steps + 1)
        innerRadiusValues.reserveCapacity(steps + 1)
        waveformTransformValues.reserveCapacity(steps + 1)
        controlsOpacityValues.reserveCapacity(steps + 1)
        controlsTransformValues.reserveCapacity(steps + 1)

        let revealStart: CGFloat = isMidFlightReversal ? 0.22 : 0.58
        let revealEnd: CGFloat = isMidFlightReversal ? 0.84 : 0.94

        for step in 0...steps {
            let u = CGFloat(step) / CGFloat(steps)
            let size: CGSize
            let radius: CGFloat
            let waveformScale: CGFloat

            if isMidFlightReversal {
                let progress = step == steps ? 1 : motionSpring.value(at: Double(u) * duration)
                size = Self.lerp(initialState.size, Self.fullPillSize, progress)
                radius = Self.lerp(initialState.cornerRadius, Self.fullCornerRadius, progress)
                waveformScale = Self.lerp(initialState.waveformScale, 1.0, progress)
            } else if u <= Self.restoreRisePhaseEnd {
                let progress = Self.easeOut.value(at: u / Self.restoreRisePhaseEnd)
                size = Self.lerp(initialState.size, MeetingPillMinimizeTrajectory.collapsedSize, progress)
                radius = Self.lerp(initialState.cornerRadius, MeetingPillMinimizeTrajectory.collapsedCornerRadius, progress)
                waveformScale = Self.lerp(initialState.waveformScale, 0.86, progress)
            } else {
                let bloomElapsed = Double(u - Self.restoreRisePhaseEnd) * duration
                let progress = step == steps ? 1 : bloomSpring.value(at: bloomElapsed)
                size = Self.lerp(MeetingPillMinimizeTrajectory.collapsedSize, Self.fullPillSize, progress)
                radius = Self.lerp(MeetingPillMinimizeTrajectory.collapsedCornerRadius, Self.fullCornerRadius, progress)
                waveformScale = Self.lerp(0.86, 1.0, progress)
            }

            let clampedSize = CGSize(width: max(12, size.width), height: max(12, size.height))
            let clampedRadius = max(0, min(radius, clampedSize.height / 2))
            let innerSize = Self.innerSize(for: clampedSize)
            outerBoundsValues.append(NSValue(rect: CGRect(origin: .zero, size: clampedSize)))
            innerBoundsValues.append(NSValue(rect: CGRect(origin: .zero, size: innerSize)))
            centeredInnerBoundsValues.append(NSValue(rect: Self.centeredBounds(for: innerSize)))
            outerRadiusValues.append(NSNumber(value: Double(clampedRadius)))
            innerRadiusValues.append(NSNumber(value: Double(Self.innerCornerRadius(for: clampedRadius))))
            waveformTransformValues.append(NSValue(caTransform3D: CATransform3DMakeScale(waveformScale, waveformScale, 1)))

            let revealProgress: CGFloat
            if u <= revealStart {
                revealProgress = 0
            } else if u >= revealEnd {
                revealProgress = 1
            } else {
                revealProgress = Self.easeOut.value(at: (u - revealStart) / (revealEnd - revealStart))
            }
            let opacity = Float(Self.lerp(CGFloat(initialState.controlsOpacity), 1, revealProgress))
            let scaleX = Self.lerp(initialState.controlsScaleX, 1, revealProgress)
            controlsOpacityValues.append(NSNumber(value: opacity))
            controlsTransformValues.append(NSValue(caTransform3D: CATransform3DMakeScale(scaleX, 1, 1)))
        }

        let positionAnimation = Self.keyframeAnimation(
            keyPath: "position",
            values: localPositions.map { NSValue(point: $0) },
            keyTimes: keyTimes,
            duration: duration
        )
        let outerBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: outerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let innerBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: innerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let centeredBoundsAnimation = Self.keyframeAnimation(
            keyPath: "bounds",
            values: centeredInnerBoundsValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let outerRadiusAnimation = Self.keyframeAnimation(
            keyPath: "cornerRadius",
            values: outerRadiusValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let innerRadiusAnimation = Self.keyframeAnimation(
            keyPath: "cornerRadius",
            values: innerRadiusValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let waveformScaleAnimation = Self.keyframeAnimation(
            keyPath: "transform",
            values: waveformTransformValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let controlsOpacityAnimation = Self.keyframeAnimation(
            keyPath: "opacity",
            values: controlsOpacityValues,
            keyTimes: keyTimes,
            duration: duration
        )
        let controlsTransformAnimation = Self.keyframeAnimation(
            keyPath: "transform",
            values: controlsTransformValues,
            keyTimes: keyTimes,
            duration: duration
        )

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.flightGeneration == generation else { return }
                // Let the controller show the live SwiftUI pill before we hide the flight panel.
                onCompleted()
                self.cancel()
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let finalPos = localPositions.last {
            capsuleRoot.position = finalPos
        }
        let finalOuter = CGRect(origin: .zero, size: Self.fullPillSize)
        let finalInnerSize = Self.innerSize(for: Self.fullPillSize)
        let finalInnerRadius = Self.innerCornerRadius(for: Self.fullCornerRadius)
        shadowBaseLayer.bounds = finalOuter
        shadowBaseLayer.cornerRadius = Self.fullCornerRadius
        rimLayer.bounds = finalOuter
        rimLayer.cornerRadius = Self.fullCornerRadius
        innerFillLayer.bounds = CGRect(origin: .zero, size: finalInnerSize)
        innerFillLayer.cornerRadius = finalInnerRadius
        contentClipLayer.bounds = Self.centeredBounds(for: finalInnerSize)
        contentClipLayer.cornerRadius = finalInnerRadius
        waveformContainerLayer.transform = CATransform3DIdentity
        controlsSnapshotLayer.opacity = 1
        controlsSnapshotLayer.transform = CATransform3DIdentity
        CATransaction.commit()

        capsuleRoot.add(positionAnimation, forKey: "flightPosition")
        shadowBaseLayer.add(outerBoundsAnimation, forKey: "flightBounds")
        shadowBaseLayer.add(outerRadiusAnimation, forKey: "flightRadius")
        rimLayer.add(outerBoundsAnimation, forKey: "flightBounds")
        rimLayer.add(outerRadiusAnimation, forKey: "flightRadius")
        innerFillLayer.add(innerBoundsAnimation, forKey: "flightBounds")
        innerFillLayer.add(innerRadiusAnimation, forKey: "flightRadius")
        contentClipLayer.add(centeredBoundsAnimation, forKey: "flightBounds")
        contentClipLayer.add(innerRadiusAnimation, forKey: "flightRadius")
        waveformContainerLayer.add(waveformScaleAnimation, forKey: "flightScale")
        controlsSnapshotLayer.add(controlsOpacityAnimation, forKey: "flightControlsOpacity")
        controlsSnapshotLayer.add(controlsTransformAnimation, forKey: "flightControlsScale")

        CATransaction.commit()
    }

    private func animateDismissButtonOut(_ layer: CALayer) {
        let fade = Self.basicAnimation(
            keyPath: "opacity",
            from: Float(1),
            to: Float(0),
            duration: 0.04,
            timingFunction: CAMediaTimingFunction(name: .easeOut)
        )
        let scale = Self.basicAnimation(
            keyPath: "transform",
            from: NSValue(caTransform3D: CATransform3DIdentity),
            to: NSValue(caTransform3D: CATransform3DMakeScale(0.85, 0.85, 1)),
            duration: 0.04,
            timingFunction: CAMediaTimingFunction(name: .easeOut)
        )
        layer.opacity = 0
        layer.transform = CATransform3DMakeScale(0.85, 0.85, 1)
        layer.add(fade, forKey: "dismissFade")
        layer.add(scale, forKey: "dismissScale")
    }

    // MARK: - Live Waveform Updates

    private func startWaveformPolling(coordinator: MeetingSessionCoordinator) {
        self.activeCoordinator = coordinator
        self.waveformTimer?.invalidate()
        self.waveformTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshWaveformBars()
            }
        }
    }

    private func refreshWaveformBars() {
        guard let coordinator = self.activeCoordinator, !self.waveformBarLayers.isEmpty else { return }
        let heights = Self.currentBarHeights(for: coordinator)
        let color = Self.waveformBarColor(isPaused: coordinator.isPaused)

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (layer, height) in zip(self.waveformBarLayers, heights) {
            layer.bounds = CGRect(x: 0, y: 0, width: MeetingRecordingLevelBarSpec.width, height: height)
            layer.backgroundColor = color
        }
        CATransaction.commit()
    }

    // MARK: - Snapshots & Visual Helpers

    private static func renderControlsSnapshot(coordinator: MeetingSessionCoordinator, scale: CGFloat) -> CGImage? {
        let view = AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
            MeetingOverlayControlBar(coordinator: coordinator) {
                Color.clear
            }
            .frame(width: Self.fullPillSize.width, height: Self.fullPillSize.height)
            .meetingOverlayDarkTheme()
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = max(scale, 2)
        return renderer.cgImage
    }

    private static func renderDismissButtonSnapshot(scale: CGFloat) -> CGImage? {
        let diameter = MeetingOverlayGeometry.pillDismissDiameter
        let view = AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
            Button(action: {}) {
                Image(systemName: "minus")
            }
            .fluidAction(size: .chipIcon, quiet: true)
            .frame(width: diameter, height: diameter)
            .background(FluidOverlaySurface(
                cornerRadius: diameter / 2,
                border: .staticAngular(angle: .degrees(0), lineWidth: 1),
                shadow: nil
            ))
            .meetingOverlayDarkTheme()
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = max(scale, 2)
        return renderer.cgImage
    }

    private static func currentBarHeights(for coordinator: MeetingSessionCoordinator) -> [CGFloat] {
        let level: Float = coordinator.isPaused
            ? 0
            : MeetingOverlayAudioLevel.current(in: coordinator.trackHealth, at: .now)
        return MeetingRecordingLevelBarSpec.heights(for: level)
    }

    private static func waveformBarColor(isPaused: Bool) -> CGColor {
        var resolved = NSColor(SettingsStore.shared.accentColor).cgColor
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            resolved = isPaused
                ? NSColor.tertiaryLabelColor.cgColor
                : NSColor(SettingsStore.shared.accentColor).cgColor
        }
        return resolved
    }

    private static func innerSize(for outer: CGSize) -> CGSize {
        let inset = Self.borderLineWidth * 2
        return CGSize(width: max(0, outer.width - inset), height: max(0, outer.height - inset))
    }

    private static func innerCornerRadius(for outer: CGFloat) -> CGFloat {
        max(0, outer - self.borderLineWidth)
    }

    private static func centeredBounds(for size: CGSize) -> CGRect {
        CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }

    private static func keyframeAnimation(
        keyPath: String,
        values: [Any],
        keyTimes: [NSNumber],
        duration: TimeInterval
    ) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = keyTimes
        animation.calculationMode = .linear
        animation.duration = duration
        animation.preferredFrameRateRange = Self.frameRateRange
        return animation
    }

    private static func basicAnimation(
        keyPath: String,
        from: Any,
        to: Any,
        duration: TimeInterval,
        timingFunction: CAMediaTimingFunction
    ) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timingFunction
        animation.preferredFrameRateRange = Self.frameRateRange
        return animation
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private static func lerp(_ a: CGSize, _ b: CGSize, _ t: CGFloat) -> CGSize {
        CGSize(width: self.lerp(a.width, b.width, t), height: self.lerp(a.height, b.height, t))
    }
}

private struct CubicBezierEasing {
    let x1: CGFloat
    let y1: CGFloat
    let x2: CGFloat
    let y2: CGFloat

    func value(at x: CGFloat) -> CGFloat {
        let clamped = min(max(x, 0), 1)
        if clamped == 0 || clamped == 1 { return clamped }

        var t = clamped
        for _ in 0..<6 {
            let err = self.sample(self.x1, self.x2, at: t) - clamped
            if abs(err) < 0.0001 { break }
            let derivative = self.derivative(self.x1, self.x2, at: t)
            if abs(derivative) < 0.00_001 { break }
            t = min(max(t - err / derivative, 0), 1)
        }
        return self.sample(self.y1, self.y2, at: t)
    }

    private func sample(_ p1: CGFloat, _ p2: CGFloat, at t: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    private func derivative(_ p1: CGFloat, _ p2: CGFloat, at t: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * p1 + 6 * u * t * (p2 - p1) + 3 * t * t * (1 - p2)
    }
}

private struct DampedSpringEasing {
    let response: Double
    let dampingFraction: Double

    func value(at time: TimeInterval) -> CGFloat {
        guard time > 0, self.response > 0 else { return 0 }
        let omega0 = (2 * Double.pi) / self.response
        let zeta = min(max(self.dampingFraction, 0.05), 0.999)
        let sqrtTerm = sqrt(1 - zeta * zeta)
        let omegaD = omega0 * sqrtTerm
        let decay = exp(-zeta * omega0 * time)
        let oscillation = cos(omegaD * time) + (zeta / sqrtTerm) * sin(omegaD * time)
        return CGFloat(1 - decay * oscillation)
    }
}
