import CoreGraphics
import Foundation

enum MeetingOverlayPreference: String, Codable, CaseIterable, Equatable {
    case pill
    case captions
}

nonisolated enum MeetingOverlayAudioLevel {
    /// Writers publish health about every 250 ms. Expire levels even if a source stops sending buffers.
    private static let sampleTimeout: TimeInterval = 0.75

    static func current(in trackHealth: [MeetingAudioTrackKind: MeetingTrackHealth], at now: Date) -> Float {
        trackHealth.values.reduce(0) { level, health in
            guard let lastSampleAt = health.lastSampleAt,
                  now.timeIntervalSince(lastSampleAt) < self.sampleTimeout
            else { return level }
            return max(level, health.level)
        }
    }
}

enum MeetingOverlayPresentation: Equatable {
    case pill
    case captions

    init(_ preference: MeetingOverlayPreference) {
        switch preference {
        case .pill:
            self = .pill
        case .captions:
            self = .captions
        }
    }

    var toggled: MeetingOverlayPresentation {
        switch self {
        case .pill:
            return .captions
        case .captions:
            return .pill
        }
    }

    /// Visible surface size for this presentation. Panel geometry and SwiftUI
    /// surface frames must both use this value; it is not the NSPanel frame.
    var visibleSize: CGSize {
        switch self {
        case .pill:
            return CGSize(width: 158, height: 36)
        case .captions:
            return CGSize(width: 420, height: 220)
        }
    }

    /// Canonical bottom footer height within the captions surface. Fixed so the footer never
    /// moves as caption content grows or shrinks.
    static let captionsFooterHeight: CGFloat = 35

    /// Persistent header row: FluidVoice mark, product name, collapse and stop controls.
    static let captionsControlsHeight: CGFloat = 38

    /// Canonical caption text viewport height: the remainder of the captions canvas above the
    /// footer. viewport + footer must equal `captions.visibleSize.height`.
    static let captionsViewportHeight: CGFloat = MeetingOverlayPresentation.captions.visibleSize.height
        - MeetingOverlayPresentation.captionsFooterHeight

    /// Canonical horizontal inset on both sides of the caption text content, inside the 420pt canvas.
    static let captionsHorizontalInset: CGFloat = 16

    /// Canonical inset above the caption text content, inside the caption viewport.
    static let captionsTopInset: CGFloat = 12

    /// Canonical inset below the caption text content, inside the caption viewport.
    static let captionsBottomInset: CGFloat = 7

    /// Caption text content width: the captions canvas width minus both horizontal insets.
    static let captionsContentWidth: CGFloat = MeetingOverlayPresentation.captions.visibleSize.width
        - (2 * MeetingOverlayPresentation.captionsHorizontalInset)

    /// Caption text content height: the viewport height minus the top and bottom insets. The live
    /// renderer selects complete recent lines within this rectangle; the empty state and safety
    /// clip use the same bounds so neither can consume the top or bottom inset.
    static let captionsContentHeight: CGFloat = MeetingOverlayPresentation.captionsViewportHeight
        - MeetingOverlayPresentation.captionsControlsHeight
        - MeetingOverlayPresentation.captionsTopInset
        - MeetingOverlayPresentation.captionsBottomInset
}

struct MeetingOverlayVisibleAnchor: Equatable {
    var centerX: CGFloat
    var bottomY: CGFloat
}

struct MeetingOverlayPadding: Equatable {
    var top: CGFloat
    var left: CGFloat
    var bottom: CGFloat
    var right: CGFloat

    static func uniform(_ value: CGFloat) -> MeetingOverlayPadding {
        MeetingOverlayPadding(top: value, left: value, bottom: value, right: value)
    }
}

struct MeetingOverlayLayout: Equatable {
    var panelFrame: CGRect
    var visibleSurfaceFrame: CGRect
}

enum MeetingRecordingLevelBarSpec {
    static let weights: [CGFloat] = [0.35, 0.55, 0.8, 0.6, 1.0, 0.7, 0.9, 0.5, 0.35]
    static let width: CGFloat = 2.5
    static let spacing: CGFloat = 2.5
    static let cornerRadius: CGFloat = 1.25
    static let minHeight: CGFloat = 3
    static let maxAmplitude: CGFloat = 18

    static func heights(for level: Float) -> [CGFloat] {
        self.weights.map { max(self.minHeight, CGFloat(level) * self.maxAmplitude * $0) }
    }
}

struct MeetingPillMinimizeTrajectory: Equatable {
    static let collapsedSize = CGSize(width: 60, height: 28)
    static let tuckSize = CGSize(width: 48, height: 24)
    static let collapsedCornerRadius: CGFloat = 14
    static let tuckCornerRadius: CGFloat = 12
    static let exitDepth: CGFloat = 28
    static let baseHideDuration: TimeInterval = 0.34
    static let maxHideDuration: TimeInterval = 0.52
    static let restoreDurationDelta: TimeInterval = 0.04
    static let minMidFlightRestoreDuration: TimeInterval = 0.24
    static let flightPanelMargin: CGFloat = 32

    private static let arcSampleSteps = 64

    /// Screen-coordinate centers along the cubic Bézier flight path.
    var startCenter: CGPoint
    var control1: CGPoint
    var control2: CGPoint
    var endCenter: CGPoint
    /// Stationary transparent flight panel frame, aligned at `screenFrame.minY` so the bottom bezel
    /// clips the exiting pill without bleeding onto a monitor stacked below.
    var flightPanelFrame: CGRect
    var arcLength: CGFloat
    var hideDuration: TimeInterval
    var restoreDuration: TimeInterval

    var reversed: MeetingPillMinimizeTrajectory {
        MeetingPillMinimizeTrajectory(
            startCenter: self.endCenter,
            control1: self.control2,
            control2: self.control1,
            endCenter: self.startCenter,
            flightPanelFrame: self.flightPanelFrame,
            arcLength: self.arcLength,
            hideDuration: self.hideDuration,
            restoreDuration: self.restoreDuration
        )
    }

    func point(at t: CGFloat) -> CGPoint {
        let clamped = min(max(t, 0), 1)
        let u = 1 - clamped
        let uu = u * u
        let tt = clamped * clamped
        return CGPoint(
            x: uu * u * self.startCenter.x
                + 3 * uu * clamped * self.control1.x
                + 3 * u * tt * self.control2.x
                + tt * clamped * self.endCenter.x,
            y: uu * u * self.startCenter.y
                + 3 * uu * clamped * self.control1.y
                + 3 * u * tt * self.control2.y
                + tt * clamped * self.endCenter.y
        )
    }

    /// Evaluates points parameterized by normalized arc length (0...1). Fractions slightly above 1
    /// extend linearly along the final tangent so damped-spring restore settles cleanly along the path.
    func points(atArcLengthFractions fractions: [CGFloat]) -> [CGPoint] {
        let table = self.cumulativeArcLengths(steps: Self.arcSampleSteps)
        let total = table.last ?? 0
        guard total > 0.001 else {
            return fractions.map { $0 >= 1 ? self.endCenter : self.startCenter }
        }
        let endTangent = self.normalizedEndTangent()
        return fractions.map { fraction in
            if fraction <= 0 { return self.startCenter }
            if fraction == 1 { return self.endCenter }
            if fraction > 1 {
                let overshoot = (fraction - 1) * total
                return CGPoint(
                    x: self.endCenter.x + endTangent.x * overshoot,
                    y: self.endCenter.y + endTangent.y * overshoot
                )
            }
            let target = fraction * total
            var low = 0
            var high = table.count - 1
            while low + 1 < high {
                let mid = (low + high) / 2
                if table[mid] <= target {
                    low = mid
                } else {
                    high = mid
                }
            }
            let segmentStart = table[low]
            let segmentLength = max(table[high] - segmentStart, 0.0001)
            let localFraction = (target - segmentStart) / segmentLength
            let t = (CGFloat(low) + localFraction) / CGFloat(Self.arcSampleSteps)
            return self.point(at: t)
        }
    }

    func point(atArcLengthFraction fraction: CGFloat) -> CGPoint {
        self.points(atArcLengthFractions: [fraction])[0]
    }

    private func cumulativeArcLengths(steps: Int) -> [CGFloat] {
        var lengths = [CGFloat](repeating: 0, count: steps + 1)
        var previous = self.startCenter
        var total: CGFloat = 0
        for step in 1...steps {
            let current = self.point(at: CGFloat(step) / CGFloat(steps))
            total += hypot(current.x - previous.x, current.y - previous.y)
            lengths[step] = total
            previous = current
        }
        return lengths
    }

    private func normalizedEndTangent() -> CGPoint {
        var dx = self.endCenter.x - self.control2.x
        var dy = self.endCenter.y - self.control2.y
        var length = hypot(dx, dy)
        if length < 0.001 {
            dx = self.endCenter.x - self.startCenter.x
            dy = self.endCenter.y - self.startCenter.y
            length = hypot(dx, dy)
        }
        guard length > 0.001 else { return .zero }
        return CGPoint(x: dx / length, y: dy / length)
    }

    static func measureArcLength(
        start: CGPoint,
        control1: CGPoint,
        control2: CGPoint,
        end: CGPoint,
        steps: Int = MeetingPillMinimizeTrajectory.arcSampleSteps
    ) -> CGFloat {
        let probe = MeetingPillMinimizeTrajectory(
            startCenter: start,
            control1: control1,
            control2: control2,
            endCenter: end,
            flightPanelFrame: .zero,
            arcLength: 0,
            hideDuration: 0,
            restoreDuration: 0
        )
        return probe.cumulativeArcLengths(steps: steps).last ?? 0
    }
}

enum MeetingOverlayGeometry {
    static let pillDismissDiameter: CGFloat = 20
    /// How far the dismiss button reaches past the pill's top-left corner, clear of the pause button.
    static let pillDismissOverhang: CGFloat = 12
    private static let baselineMinimizeDistance: CGFloat = 140
    private static let minimizeDurationPerExtraPoint: Double = 0.00_016

    /// Dismiss button in panel coordinates, with the origin at the bottom left.
    static func pillDismissFrame(padding: MeetingOverlayPadding) -> CGRect {
        let pillTop = padding.bottom + MeetingOverlayPresentation.pill.visibleSize.height
        return CGRect(
            x: padding.left - self.pillDismissOverhang,
            y: pillTop + self.pillDismissOverhang - self.pillDismissDiameter,
            width: self.pillDismissDiameter,
            height: self.pillDismissDiameter
        )
    }

    /// Match bottom dictation placement without changing its position or saved settings.
    static func initialPillAnchor(
        screenFrame: CGRect,
        screenVisible: CGRect,
        bottomOffset: CGFloat
    ) -> MeetingOverlayVisibleAnchor {
        let minY = screenVisible.minY + 10
        let maxY = screenVisible.maxY - MeetingOverlayPresentation.pill.visibleSize.height - 40
        return MeetingOverlayVisibleAnchor(
            centerX: screenFrame.midX,
            bottomY: max(min(screenVisible.minY + bottomOffset, maxY), minY)
        )
    }

    static func draggedAnchor(
        from start: MeetingOverlayVisibleAnchor,
        pointerStart: CGPoint,
        pointer: CGPoint
    ) -> MeetingOverlayVisibleAnchor {
        MeetingOverlayVisibleAnchor(
            centerX: start.centerX + pointer.x - pointerStart.x,
            bottomY: start.bottomY + pointer.y - pointerStart.y
        )
    }

    /// Where the pill returns when captions close: its old spot, shifted by however far the window was moved.
    static func collapsedAnchor(
        original: MeetingOverlayVisibleAnchor,
        openedFrame: CGRect,
        currentFrame: CGRect
    ) -> MeetingOverlayVisibleAnchor {
        MeetingOverlayVisibleAnchor(
            centerX: original.centerX + currentFrame.midX - openedFrame.midX,
            bottomY: original.bottomY + currentFrame.minY - openedFrame.minY
        )
    }

    static func layout(
        anchor: MeetingOverlayVisibleAnchor,
        visibleSize: CGSize,
        padding: CGFloat,
        screenVisible: CGRect
    ) -> MeetingOverlayLayout {
        self.layout(
            anchor: anchor,
            visibleSize: visibleSize,
            padding: .uniform(padding),
            screenVisible: screenVisible
        )
    }

    static func layout(
        anchor: MeetingOverlayVisibleAnchor,
        visibleSize: CGSize,
        padding: MeetingOverlayPadding,
        screenVisible: CGRect
    ) -> MeetingOverlayLayout {
        let visible = self.clampedVisibleSurface(
            proposedOrigin: CGPoint(
                x: anchor.centerX - visibleSize.width / 2,
                y: anchor.bottomY
            ),
            proposedSize: visibleSize,
            screenVisible: screenVisible
        )
        let panel = CGRect(
            x: visible.minX - padding.left,
            y: visible.minY - padding.bottom,
            width: visible.width + padding.left + padding.right,
            height: visible.height + padding.top + padding.bottom
        )
        return MeetingOverlayLayout(panelFrame: panel, visibleSurfaceFrame: visible)
    }

    static func pillMinimizeTrajectory(
        visibleSurfaceFrame: CGRect,
        screenFrame: CGRect
    ) -> MeetingPillMinimizeTrajectory {
        let startCenter = CGPoint(x: visibleSurfaceFrame.midX, y: visibleSurfaceFrame.midY)
        let endCenter = CGPoint(
            x: screenFrame.midX,
            y: screenFrame.minY - MeetingPillMinimizeTrajectory.exitDepth
        )
        let dx = endCenter.x - startCenter.x
        let dy = endCenter.y - startCenter.y

        let control1: CGPoint
        let control2: CGPoint
        if abs(dx) < 2 {
            control1 = CGPoint(x: startCenter.x, y: startCenter.y + dy * 0.35)
            control2 = CGPoint(x: endCenter.x, y: endCenter.y - dy * 0.25)
        } else {
            control1 = CGPoint(x: startCenter.x + dx * 0.28, y: startCenter.y + dy * 0.14)
            let desiredControl2Y = max(screenFrame.minY + 12, endCenter.y - dy * 0.42)
            let lowY = min(startCenter.y, endCenter.y)
            let highY = max(startCenter.y, endCenter.y)
            let boundedControl2Y = min(max(desiredControl2Y, lowY), highY)
            // Keep vertical motion monotonic downward so low corner drags glide above the edge before tucking.
            let monotonicControl2Y = startCenter.y >= endCenter.y
                ? min(boundedControl2Y, control1.y)
                : max(boundedControl2Y, control1.y)
            control2 = CGPoint(x: endCenter.x, y: monotonicControl2Y)
        }

        let arcLength = MeetingPillMinimizeTrajectory.measureArcLength(
            start: startCenter,
            control1: control1,
            control2: control2,
            end: endCenter
        )
        let extraDistance = max(0, arcLength - self.baselineMinimizeDistance)
        let hideDuration = min(
            MeetingPillMinimizeTrajectory.maxHideDuration,
            MeetingPillMinimizeTrajectory.baseHideDuration + Double(extraDistance) * self.minimizeDurationPerExtraPoint
        )
        let restoreDuration = hideDuration + MeetingPillMinimizeTrajectory.restoreDurationDelta
        let flightPanelFrame = self.flightPanelFrame(
            points: [startCenter, control1, control2, endCenter],
            pillSize: visibleSurfaceFrame.size,
            screenFrame: screenFrame
        )
        return MeetingPillMinimizeTrajectory(
            startCenter: startCenter,
            control1: control1,
            control2: control2,
            endCenter: endCenter,
            flightPanelFrame: flightPanelFrame,
            arcLength: arcLength,
            hideDuration: hideDuration,
            restoreDuration: restoreDuration
        )
    }

    static func pillRestoreTrajectory(
        from currentCenter: CGPoint,
        to restingVisibleFrame: CGRect,
        screenFrame: CGRect
    ) -> MeetingPillMinimizeTrajectory {
        let endCenter = CGPoint(x: restingVisibleFrame.midX, y: restingVisibleFrame.midY)
        let dx = endCenter.x - currentCenter.x
        let dy = endCenter.y - currentCenter.y
        let control1 = CGPoint(x: currentCenter.x + dx * 0.25, y: currentCenter.y + dy * 0.55)
        let control2 = CGPoint(x: endCenter.x - dx * 0.20, y: endCenter.y - dy * 0.15)

        let arcLength = MeetingPillMinimizeTrajectory.measureArcLength(
            start: currentCenter,
            control1: control1,
            control2: control2,
            end: endCenter
        )
        let maxRestoreDuration = MeetingPillMinimizeTrajectory.maxHideDuration
            + MeetingPillMinimizeTrajectory.restoreDurationDelta
        let restoreDuration = min(
            maxRestoreDuration,
            max(
                MeetingPillMinimizeTrajectory.minMidFlightRestoreDuration,
                MeetingPillMinimizeTrajectory.minMidFlightRestoreDuration + Double(arcLength) * 0.00_022
            )
        )
        let flightPanelFrame = self.flightPanelFrame(
            points: [currentCenter, control1, control2, endCenter],
            pillSize: restingVisibleFrame.size,
            screenFrame: screenFrame
        )
        return MeetingPillMinimizeTrajectory(
            startCenter: currentCenter,
            control1: control1,
            control2: control2,
            endCenter: endCenter,
            flightPanelFrame: flightPanelFrame,
            arcLength: arcLength,
            hideDuration: max(MeetingPillMinimizeTrajectory.baseHideDuration, restoreDuration - MeetingPillMinimizeTrajectory.restoreDurationDelta),
            restoreDuration: restoreDuration
        )
    }

    private static func flightPanelFrame(
        points: [CGPoint],
        pillSize: CGSize,
        screenFrame: CGRect
    ) -> CGRect {
        let halfW = pillSize.width / 2 + MeetingPillMinimizeTrajectory.flightPanelMargin
        let halfH = pillSize.height / 2 + MeetingPillMinimizeTrajectory.flightPanelMargin
        let minX = (points.map(\.x).min() ?? screenFrame.midX) - halfW
        let maxX = (points.map(\.x).max() ?? screenFrame.midX) + halfW
        let minY = screenFrame.minY
        let maxY = max(minY + 1, (points.map(\.y).max() ?? minY) + halfH)
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: maxY - minY)
    }

    private static func clampedVisibleSurface(
        proposedOrigin: CGPoint,
        proposedSize: CGSize,
        screenVisible: CGRect
    ) -> CGRect {
        let width = min(max(proposedSize.width, 0), max(screenVisible.width, 0))
        let height = min(max(proposedSize.height, 0), max(screenVisible.height, 0))
        let minX = screenVisible.minX
        let maxX = screenVisible.maxX - width
        let minY = screenVisible.minY
        let maxY = screenVisible.maxY - height
        let x = min(max(proposedOrigin.x, minX), max(minX, maxX))
        let y = min(max(proposedOrigin.y, minY), max(minY, maxY))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

enum MeetingOverlayPresentationEvent: Equatable {
    case recordingStarted(sessionID: UUID)
    case recordingStateChanged
    case recordingDegraded
    case recordingStopped
    case preferenceChanged(MeetingOverlayPreference)
    case toggleRequested
    case pillDismissed
    case pillRestored
}

struct MeetingOverlayPresentationReducer: Equatable {
    private(set) var preference: MeetingOverlayPreference
    private(set) var presentation: MeetingOverlayPresentation?
    private(set) var sessionID: UUID?
    /// Lasts for the current meeting only; recording continues while the pill is hidden.
    private(set) var isPillDismissed: Bool

    init(preference: MeetingOverlayPreference = .pill) {
        self.preference = preference
        self.presentation = nil
        self.sessionID = nil
        self.isPillDismissed = false
    }

    mutating func apply(_ event: MeetingOverlayPresentationEvent) {
        switch event {
        case let .recordingStarted(sessionID):
            guard self.sessionID != sessionID else { return }
            self.sessionID = sessionID
            self.presentation = MeetingOverlayPresentation(self.preference)
            self.isPillDismissed = false
        case .recordingStateChanged, .recordingDegraded:
            break
        case .recordingStopped:
            self.sessionID = nil
            self.presentation = nil
            self.isPillDismissed = false
        case let .preferenceChanged(preference):
            self.preference = preference
        case .toggleRequested:
            guard self.sessionID != nil, let presentation else { return }
            self.presentation = presentation.toggled
            self.isPillDismissed = false
        case .pillDismissed:
            guard self.sessionID != nil, self.presentation == .pill else { return }
            self.isPillDismissed = true
        case .pillRestored:
            guard self.sessionID != nil, self.isPillDismissed else { return }
            self.isPillDismissed = false
            self.presentation = .pill
        }
    }
}
