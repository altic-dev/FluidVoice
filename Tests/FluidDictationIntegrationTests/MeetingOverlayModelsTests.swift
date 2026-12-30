import AppKit
import CoreGraphics
@testable import FluidVoice_Debug
import Foundation
import SwiftUI
import XCTest

final class MeetingOverlayAudioLevelTests: XCTestCase {
    func testWaveformUsesTheLoudestRecentTrack() {
        let now = Date(timeIntervalSince1970: 100)
        var microphone = MeetingTrackHealth.waiting
        microphone.status = .healthy
        microphone.lastSampleAt = now
        var applicationAudio = microphone
        applicationAudio.level = 0.5
        var tracks: [MeetingAudioTrackKind: MeetingTrackHealth] = [.microphone: microphone, .applicationAudio: applicationAudio]

        XCTAssertEqual(MeetingOverlayAudioLevel.current(in: [:], at: now), 0)
        XCTAssertEqual(MeetingOverlayAudioLevel.current(in: tracks, at: now), 0.5)

        microphone.level = 0.75
        tracks[.microphone] = microphone
        XCTAssertEqual(MeetingOverlayAudioLevel.current(in: tracks, at: now), 0.75)

        microphone.level = 0.25
        microphone.lastSampleAt = now.addingTimeInterval(1)
        tracks[.microphone] = microphone
        XCTAssertEqual(MeetingOverlayAudioLevel.current(in: tracks, at: now.addingTimeInterval(1)), 0.25)
        XCTAssertEqual(MeetingOverlayAudioLevel.current(in: tracks, at: now.addingTimeInterval(2)), 0)
    }
}

final class MeetingOverlayGeometryTests: XCTestCase {
    private let pill = MeetingOverlayPresentation.pill.visibleSize
    private let captions = MeetingOverlayPresentation.captions.visibleSize
    private let screen = CGRect(x: 100, y: 50, width: 1440, height: 900)

    @MainActor
    func testCalendarExampleFitsTheRealPanelWithoutPresentingAMeeting() {
        let controller = MeetingDetectionPromptController.shared
        let episode = controller.request?.episodeID
        let starting = controller.isStarting
        let view = NSHostingView(rootView: MeetingDetectionPromptExample())

        XCTAssertEqual(view.fittingSize, MeetingDetectionPromptController.panelSize)
        XCTAssertEqual(controller.request?.episodeID, episode)
        XCTAssertEqual(controller.isStarting, starting)
    }

    func testClosingCaptionsReturnsThePillToItsSpotUnlessTheWindowWasMoved() {
        // Near the top edge, so the opened window is clamped well below the pill.
        let pill = MeetingOverlayVisibleAnchor(centerX: 700, bottomY: 900)
        let opened = MeetingOverlayGeometry.layout(
            anchor: pill, visibleSize: CGSize(width: 400, height: 480), padding: 0, screenVisible: self.screen
        ).visibleSurfaceFrame
        XCTAssertTrue(self.screen.contains(opened))
        XCTAssertLessThan(opened.minY, pill.bottomY)

        XCTAssertEqual(MeetingOverlayGeometry.collapsedAnchor(original: pill, openedFrame: opened, currentFrame: opened), pill)
        XCTAssertEqual(
            MeetingOverlayGeometry.collapsedAnchor(
                original: pill, openedFrame: opened, currentFrame: opened.offsetBy(dx: -120, dy: -60)
            ),
            MeetingOverlayVisibleAnchor(centerX: 580, bottomY: 840)
        )
    }

    @MainActor
    func testPillDismissButtonTakesClicksOnlyWhileShownAndStaysClearOfPause() {
        let padding = MeetingOverlayPadding.uniform(24)
        let dismiss = MeetingOverlayGeometry.pillDismissFrame(padding: padding)
        let size = CGSize(width: self.pill.width + 48, height: self.pill.height + 48)
        let panel = MeetingFloatingPanelFactory.make(
            size: size,
            resizable: false,
            content: AnyView(Button(action: {}, label: { Color.black }).buttonStyle(.plain)),
            overlayHitPadding: padding
        )
        guard let view = panel.contentView as? MeetingFloatingHostingView else { return XCTFail("unexpected content view") }
        view.layoutSubtreeIfNeeded()
        // Outside the pill itself, inside the button.
        let point = CGPoint(x: dismiss.midX, y: dismiss.midY)

        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(dismiss))
        XCTAssertNil(view.hitTest(point))
        view.overlayAccessoryFrame = dismiss
        XCTAssertNotNil(view.hitTest(point))
        XCTAssertNil(view.hitTest(CGPoint(x: size.width - 5, y: size.height - 5)))

        let pauseCenter = CGPoint(x: padding.left + self.pill.height / 2, y: padding.bottom + self.pill.height / 2)
        let distance = hypot(dismiss.midX - pauseCenter.x, dismiss.midY - pauseCenter.y)
        XCTAssertGreaterThan(distance, FluidActionSize.icon.height / 2 + dismiss.width / 2)
    }

    func testNewMeetingPillStartsAtScreenCenterAndDictationOffset() {
        let full = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let visible = CGRect(x: -1860, y: 250, width: 1860, height: 1000)
        let anchor = MeetingOverlayGeometry.initialPillAnchor(screenFrame: full, screenVisible: visible, bottomOffset: 40)
        XCTAssertEqual(anchor.centerX, full.midX) // A side Dock must not shift the center.
        XCTAssertEqual(anchor.bottomY, visible.minY + 40)
        let layout = MeetingOverlayGeometry.layout(anchor: anchor, visibleSize: self.pill, padding: 24, screenVisible: visible)
        XCTAssertEqual(layout.visibleSurfaceFrame.midX, full.midX)
        XCTAssertEqual(layout.visibleSurfaceFrame.minY, visible.minY + 40)
    }

    func testInitialPillOffsetStaysInsideVisibleScreen() {
        let low = MeetingOverlayGeometry.initialPillAnchor(screenFrame: self.screen, screenVisible: self.screen, bottomOffset: -500)
        let high = MeetingOverlayGeometry.initialPillAnchor(screenFrame: self.screen, screenVisible: self.screen, bottomOffset: 5000)
        XCTAssertEqual(low.bottomY, self.screen.minY + 10)
        XCTAssertEqual(high.bottomY, self.screen.maxY - self.pill.height - 40)
    }

    func testDraggedAnchorSurvivesLayoutButDoesNotBecomeNextMeetingDefault() {
        let dragged = MeetingOverlayVisibleAnchor(centerX: 300, bottomY: 450)
        let layout = MeetingOverlayGeometry.layout(anchor: dragged, visibleSize: self.pill, padding: 24, screenVisible: self.screen)
        XCTAssertEqual(layout.visibleSurfaceFrame.midX, dragged.centerX)
        XCTAssertEqual(layout.visibleSurfaceFrame.minY, dragged.bottomY)
        let next = MeetingOverlayGeometry.initialPillAnchor(screenFrame: self.screen, screenVisible: self.screen, bottomOffset: 30)
        XCTAssertEqual(next.centerX, self.screen.midX)
        XCTAssertEqual(next.bottomY, self.screen.minY + 30)
    }

    func testDraggedAnchorFollowsPointerAndLayoutKeepsPillOnScreen() {
        let start = MeetingOverlayVisibleAnchor(centerX: 300, bottomY: 450)
        let moved = MeetingOverlayGeometry.draggedAnchor(
            from: start,
            pointerStart: CGPoint(x: 310, y: 460),
            pointer: CGPoint(x: 350, y: 430)
        )
        XCTAssertEqual(moved, MeetingOverlayVisibleAnchor(centerX: 340, bottomY: 420))

        let offscreen = MeetingOverlayGeometry.draggedAnchor(
            from: start,
            pointerStart: .zero,
            pointer: CGPoint(x: -5000, y: -5000)
        )
        let layout = MeetingOverlayGeometry.layout(anchor: offscreen, visibleSize: self.pill, padding: 24, screenVisible: self.screen)
        XCTAssertEqual(layout.visibleSurfaceFrame.origin, self.screen.origin)
    }

    func testPillMinimizeTrajectoryExitsThroughBottomCenterWithBaseDuration() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let anchor = MeetingOverlayGeometry.initialPillAnchor(
            screenFrame: screenFrame,
            screenVisible: screenFrame,
            bottomOffset: 40
        )
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: self.pill,
            padding: 24,
            screenVisible: screenFrame
        )

        let trajectory = MeetingOverlayGeometry.pillMinimizeTrajectory(
            visibleSurfaceFrame: layout.visibleSurfaceFrame,
            screenFrame: screenFrame
        )

        XCTAssertEqual(trajectory.startCenter.x, screenFrame.midX, accuracy: 0.01)
        XCTAssertEqual(trajectory.endCenter.x, screenFrame.midX, accuracy: 0.01)
        XCTAssertEqual(trajectory.endCenter.y, screenFrame.minY - MeetingPillMinimizeTrajectory.exitDepth, accuracy: 0.01)
        XCTAssertEqual(trajectory.hideDuration, MeetingPillMinimizeTrajectory.baseHideDuration, accuracy: 0.001)
        XCTAssertEqual(
            trajectory.restoreDuration,
            trajectory.hideDuration + MeetingPillMinimizeTrajectory.restoreDurationDelta,
            accuracy: 0.001
        )
        XCTAssertEqual(trajectory.flightPanelFrame.minY, screenFrame.minY, accuracy: 0.01)
        XCTAssertTrue(trajectory.flightPanelFrame.contains(layout.visibleSurfaceFrame))

        let samples = trajectory.points(atArcLengthFractions: [0, 0.25, 0.5, 0.75, 1])
        for sample in samples {
            XCTAssertEqual(sample.x, screenFrame.midX, accuracy: 0.01)
        }
        for pair in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(pair.0.y, pair.1.y)
        }
    }

    func testPillMinimizeTrajectoryCurvesSmoothlyFromDraggedCornerAndAdaptsDuration() {
        let screenFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let anchor = MeetingOverlayVisibleAnchor(centerX: 220, bottomY: 1260)
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: self.pill,
            padding: 24,
            screenVisible: screenFrame
        )

        let trajectory = MeetingOverlayGeometry.pillMinimizeTrajectory(
            visibleSurfaceFrame: layout.visibleSurfaceFrame,
            screenFrame: screenFrame
        )

        XCTAssertEqual(trajectory.endCenter.x, screenFrame.midX, accuracy: 0.01)
        XCTAssertEqual(trajectory.endCenter.y, screenFrame.minY - MeetingPillMinimizeTrajectory.exitDepth, accuracy: 0.01)
        XCTAssertEqual(trajectory.control2.x, screenFrame.midX, accuracy: 0.01)
        XCTAssertGreaterThan(trajectory.hideDuration, MeetingPillMinimizeTrajectory.baseHideDuration)
        XCTAssertLessThanOrEqual(trajectory.hideDuration, MeetingPillMinimizeTrajectory.maxHideDuration)
        XCTAssertEqual(
            trajectory.restoreDuration,
            trajectory.hideDuration + MeetingPillMinimizeTrajectory.restoreDurationDelta,
            accuracy: 0.001
        )

        let samples = trajectory.points(atArcLengthFractions: [0, 0.25, 0.5, 0.75, 1])
        XCTAssertGreaterThan(samples[2].x, trajectory.startCenter.x)
        XCTAssertLessThan(samples[2].x, trajectory.endCenter.x)
        for pair in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThan(pair.0.y, pair.1.y)
        }

        let reversed = trajectory.reversed
        XCTAssertEqual(reversed.startCenter, trajectory.endCenter)
        XCTAssertEqual(reversed.endCenter, trajectory.startCenter)
        let forwardMid = trajectory.point(atArcLengthFraction: 0.5)
        let reverseMid = reversed.point(atArcLengthFraction: 0.5)
        XCTAssertEqual(forwardMid.x, reverseMid.x, accuracy: 0.5)
        XCTAssertEqual(forwardMid.y, reverseMid.y, accuracy: 0.5)
    }

    func testPillMinimizeTrajectoryClipsFlightPanelAtStackedMonitorBottomEdge() {
        let upperScreen = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let anchor = MeetingOverlayVisibleAnchor(centerX: 180, bottomY: 1120)
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: self.pill,
            padding: 24,
            screenVisible: upperScreen
        )

        let trajectory = MeetingOverlayGeometry.pillMinimizeTrajectory(
            visibleSurfaceFrame: layout.visibleSurfaceFrame,
            screenFrame: upperScreen
        )

        XCTAssertEqual(trajectory.flightPanelFrame.minY, upperScreen.minY, accuracy: 0.01)
        XCTAssertEqual(trajectory.endCenter.y, upperScreen.minY - MeetingPillMinimizeTrajectory.exitDepth, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(trajectory.control2.y, upperScreen.minY + 12)
        XCTAssertTrue(trajectory.flightPanelFrame.contains(layout.visibleSurfaceFrame))
    }

    func testMidFlightRestoreTrajectoryReturnsSmoothlyToRestingPill() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let anchor = MeetingOverlayVisibleAnchor(centerX: 1120, bottomY: 720)
        let layout = MeetingOverlayGeometry.layout(
            anchor: anchor,
            visibleSize: self.pill,
            padding: 24,
            screenVisible: screenFrame
        )
        let midFlightPoint = CGPoint(x: 920, y: 310)

        let restore = MeetingOverlayGeometry.pillRestoreTrajectory(
            from: midFlightPoint,
            to: layout.visibleSurfaceFrame,
            screenFrame: screenFrame
        )

        XCTAssertEqual(restore.startCenter, midFlightPoint)
        XCTAssertEqual(restore.endCenter.x, layout.visibleSurfaceFrame.midX, accuracy: 0.01)
        XCTAssertEqual(restore.endCenter.y, layout.visibleSurfaceFrame.midY, accuracy: 0.01)
        XCTAssertEqual(restore.flightPanelFrame.minY, screenFrame.minY, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(restore.restoreDuration, MeetingPillMinimizeTrajectory.minMidFlightRestoreDuration)
        XCTAssertLessThanOrEqual(
            restore.restoreDuration,
            MeetingPillMinimizeTrajectory.maxHideDuration + MeetingPillMinimizeTrajectory.restoreDurationDelta
        )
    }

    func testCanonicalPresentationVisibleSizes() {
        XCTAssertGreaterThan(self.captions.width, self.pill.width)
        XCTAssertGreaterThan(self.captions.height, self.pill.height)
        XCTAssertEqual(MeetingOverlayPresentation.pill.toggled.visibleSize, self.captions)
        XCTAssertEqual(MeetingOverlayPresentation.captions.toggled.visibleSize, self.pill)
    }

    func testCaptionsViewportAndFooterHeightsSumToCanvasHeight() {
        XCTAssertEqual(
            MeetingOverlayPresentation.captionsViewportHeight + MeetingOverlayPresentation.captionsFooterHeight,
            MeetingOverlayPresentation.captions.visibleSize.height
        )
        XCTAssertGreaterThan(MeetingOverlayPresentation.captionsViewportHeight, MeetingOverlayPresentation.captionsFooterHeight)
    }

    func testCaptionsContentInsetsSumToViewportAndCanvasWidth() {
        XCTAssertEqual(
            MeetingOverlayPresentation.captionsControlsHeight
                + MeetingOverlayPresentation.captionsTopInset
                + MeetingOverlayPresentation.captionsContentHeight
                + MeetingOverlayPresentation.captionsBottomInset,
            MeetingOverlayPresentation.captionsViewportHeight
        )
        XCTAssertEqual(
            MeetingOverlayPresentation.captionsContentWidth
                + (2 * MeetingOverlayPresentation.captionsHorizontalInset),
            MeetingOverlayPresentation.captions.visibleSize.width
        )
        XCTAssertGreaterThan(MeetingOverlayPresentation.captionsContentWidth, 0)
        XCTAssertGreaterThan(MeetingOverlayPresentation.captionsContentHeight, 0)
    }

    func testRollingCaptionLayoutUsesBoundedTextAndKeepsLatestGlyph() {
        let text = String(repeating: "older words ", count: 500) + "最新の字幕 مرحبا 👩🏽‍💻 é"
        let layout = MeetingRollingCaptionLayout.make(text)
        XCTAssertLessThanOrEqual(layout.attributedText.string.count, MeetingRollingCaptionLayout.maximumInputCharacters)
        XCTAssertNotNil(layout.layoutManager.textStorage)
        XCTAssertEqual(layout.selectedGlyphRange.upperBound, layout.layoutManager.numberOfGlyphs)
        XCTAssertEqual(
            MeetingRollingCaptionLayout.contentSize,
            CGSize(width: MeetingOverlayPresentation.captionsContentWidth, height: MeetingOverlayPresentation.captionsContentHeight)
        )
        XCTAssertTrue(CGRect(origin: .zero, size: MeetingRollingCaptionLayout.contentSize).contains(layout.inkBounds))
    }

    func testRollingCaptionLayoutHandlesShortUnicodeAndLongUnbrokenTokens() {
        for text in ["", "短い字幕", "שלום RTL 😀 cafe\u{301}", String(repeating: "x", count: 1200)] {
            let layout = MeetingRollingCaptionLayout.make(text)
            XCTAssertNotNil(layout.layoutManager.textStorage)
            XCTAssertTrue(layout.inkBounds.isEmpty || CGRect(origin: .zero, size: MeetingRollingCaptionLayout.contentSize).contains(layout.inkBounds))
        }
    }

    @MainActor
    func testCaptionHostingFrameNeverGrowsAcrossTextUpdates() {
        func content(_ text: String) -> some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: MeetingOverlayPresentation.captionsControlsHeight)
                Color.clear.frame(height: MeetingOverlayPresentation.captionsTopInset)
                MeetingRollingCaptionView(text: text)
                    .frame(
                        width: MeetingOverlayPresentation.captionsContentWidth,
                        height: MeetingOverlayPresentation.captionsContentHeight
                    )
                Color.clear.frame(height: MeetingOverlayPresentation.captionsBottomInset)
                Color.gray.frame(height: MeetingOverlayPresentation.captionsFooterHeight)
            }
            .frame(width: self.captions.width, height: self.captions.height)
        }
        let host = NSHostingView(rootView: content(""))
        host.frame = CGRect(origin: .zero, size: self.captions)
        for text in ["short", String(repeating: "caption growing 👩🏽‍💻 字幕 ", count: 500), "rewritten latest caption"] {
            host.rootView = content(text)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.frame.size, self.captions)
            XCTAssertEqual(host.fittingSize.width, self.captions.width, accuracy: 0.01)
            XCTAssertEqual(host.fittingSize.height, self.captions.height, accuracy: 0.01)
        }
    }

    func testSelectedRangeStartsAtAWholeLineAndDropsOlderLines() {
        let layout = MeetingRollingCaptionLayout.make(String(repeating: "Older words wrap into complete lines. ", count: 40) + "Newest words")
        var lineRanges: [NSRange] = []
        layout.layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.layoutManager.numberOfGlyphs)) { _, _, _, range, _ in
            lineRanges.append(range)
        }
        XCTAssertGreaterThan(layout.selectedGlyphRange.location, 0)
        XCTAssertTrue(lineRanges.contains { $0.location == layout.selectedGlyphRange.location })
        XCTAssertEqual(layout.selectedGlyphRange.upperBound, layout.layoutManager.numberOfGlyphs)
        XCTAssertLessThanOrEqual(layout.inkBounds.height, MeetingOverlayPresentation.captionsContentHeight)
        let cannotFit = MeetingRollingCaptionLayout.make("A full line", height: 1)
        XCTAssertEqual(cannotFit.selectedGlyphRange.length, 0, "Never fall back to a vertically clipped line")
    }

    func testUnclampedLayoutVisibleSurfaceMatchesCanonicalPresentationSize() {
        let padding = MeetingOverlayPadding.uniform(24)
        for presentation in [MeetingOverlayPresentation.pill, .captions] {
            let size = presentation.visibleSize
            let layout = MeetingOverlayGeometry.layout(
                anchor: MeetingOverlayVisibleAnchor(centerX: 820, bottomY: 114),
                visibleSize: size,
                padding: padding,
                screenVisible: self.screen
            )
            XCTAssertEqual(layout.visibleSurfaceFrame.size, size)
            XCTAssertEqual(
                layout.panelFrame.size,
                CGSize(
                    width: size.width + padding.left + padding.right,
                    height: size.height + padding.top + padding.bottom
                )
            )
        }
    }

    func testPillSizeAtUnclampedAnchorUsesUniformPadding() {
        let layout = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayVisibleAnchor(centerX: 820, bottomY: 114),
            visibleSize: self.pill,
            padding: 16,
            screenVisible: self.screen
        )
        XCTAssertEqual(layout.visibleSurfaceFrame, CGRect(x: 820 - self.pill.width / 2, y: 114, width: self.pill.width, height: self.pill.height))
        XCTAssertEqual(layout.panelFrame, layout.visibleSurfaceFrame.insetBy(dx: -16, dy: -16))
        XCTAssertTrue(self.screen.contains(layout.visibleSurfaceFrame))
    }

    func testCaptionsSizeUsesEdgeInsetsLikePadding() {
        let padding = MeetingOverlayPadding(top: 4, left: 8, bottom: 12, right: 16)
        let layout = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayVisibleAnchor(centerX: 820, bottomY: 114),
            visibleSize: self.captions,
            padding: padding,
            screenVisible: self.screen
        )
        let expectedVisible = CGRect(x: 820 - self.captions.width / 2, y: 114, width: self.captions.width, height: self.captions.height)
        XCTAssertEqual(layout.visibleSurfaceFrame, expectedVisible)
        XCTAssertEqual(layout.panelFrame, CGRect(
            x: expectedVisible.minX - padding.left,
            y: expectedVisible.minY - padding.bottom,
            width: expectedVisible.width + padding.left + padding.right,
            height: expectedVisible.height + padding.top + padding.bottom
        ))
        XCTAssertTrue(self.screen.contains(layout.visibleSurfaceFrame))
    }

    func testVisibleSurfaceIsClampedOnEveryScreenEdgeBeforePadding() {
        let padding = MeetingOverlayPadding(top: 10, left: 12, bottom: 14, right: 16)
        let cases: [(MeetingOverlayVisibleAnchor, CGSize, CGRect)] = [
            (MeetingOverlayVisibleAnchor(centerX: self.screen.minX, bottomY: 200), self.pill, CGRect(origin: CGPoint(x: self.screen.minX, y: 200), size: self.pill)),
            (
                MeetingOverlayVisibleAnchor(centerX: self.screen.maxX, bottomY: 200),
                self.pill,
                CGRect(origin: CGPoint(x: self.screen.maxX - self.pill.width, y: 200), size: self.pill)
            ),
            (
                MeetingOverlayVisibleAnchor(centerX: 820, bottomY: self.screen.minY - 40),
                self.pill,
                CGRect(origin: CGPoint(x: 820 - self.pill.width / 2, y: self.screen.minY), size: self.pill)
            ),
            (
                MeetingOverlayVisibleAnchor(centerX: 820, bottomY: self.screen.maxY),
                self.pill,
                CGRect(origin: CGPoint(x: 820 - self.pill.width / 2, y: self.screen.maxY - self.pill.height), size: self.pill)
            ),
            (
                MeetingOverlayVisibleAnchor(centerX: self.screen.minX, bottomY: self.screen.minY - 8),
                self.captions,
                CGRect(origin: CGPoint(x: self.screen.minX, y: self.screen.minY), size: self.captions)
            ),
            (
                MeetingOverlayVisibleAnchor(centerX: self.screen.maxX, bottomY: self.screen.maxY),
                self.captions,
                CGRect(origin: CGPoint(x: self.screen.maxX - self.captions.width, y: self.screen.maxY - self.captions.height), size: self.captions)
            ),
        ]

        for (anchor, size, expectedVisible) in cases {
            let layout = MeetingOverlayGeometry.layout(
                anchor: anchor,
                visibleSize: size,
                padding: padding,
                screenVisible: self.screen
            )
            XCTAssertEqual(layout.visibleSurfaceFrame, expectedVisible)
            XCTAssertTrue(self.screen.contains(layout.visibleSurfaceFrame))
            XCTAssertEqual(
                layout.panelFrame,
                CGRect(
                    x: expectedVisible.minX - padding.left,
                    y: expectedVisible.minY - padding.bottom,
                    width: expectedVisible.width + padding.left + padding.right,
                    height: expectedVisible.height + padding.top + padding.bottom
                )
            )
        }
    }

    func testUndersizedScreenShrinksVisibleSurfaceThenAddsPadding() {
        let tiny = CGRect(x: 40, y: 20, width: 100, height: 50)
        let padding: CGFloat = 18
        let layout = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayVisibleAnchor(centerX: 90, bottomY: 10),
            visibleSize: self.captions,
            padding: padding,
            screenVisible: tiny
        )
        XCTAssertEqual(layout.visibleSurfaceFrame, tiny)
        XCTAssertEqual(layout.panelFrame, CGRect(x: 22, y: 2, width: 136, height: 86))
        XCTAssertTrue(tiny.contains(layout.visibleSurfaceFrame))
        XCTAssertFalse(tiny.contains(layout.panelFrame))
    }

    func testTargetWiderAndTallerThanScreenPinsToOriginDeterministically() {
        let screen = CGRect(x: 12, y: 8, width: 200, height: 80)
        let layout = MeetingOverlayGeometry.layout(
            anchor: MeetingOverlayVisibleAnchor(centerX: 10_000, bottomY: 10_000),
            visibleSize: CGSize(width: 480, height: 132),
            padding: MeetingOverlayPadding(top: 1, left: 2, bottom: 3, right: 4),
            screenVisible: screen
        )
        XCTAssertEqual(layout.visibleSurfaceFrame, screen)
        XCTAssertEqual(layout.panelFrame, CGRect(x: 10, y: 5, width: 206, height: 84))
    }
}

final class MeetingOverlayPresentationReducerTests: XCTestCase {
    func testNewSessionInitializesFromPreferenceAndDuplicateStartPreservesTemporaryState() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        let session = UUID()
        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertEqual(reducer.presentation, .pill)
        XCTAssertEqual(reducer.sessionID, session)

        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertEqual(reducer.presentation, .captions)
        XCTAssertEqual(reducer.preference, .pill)

        let next = UUID()
        reducer.apply(.recordingStarted(sessionID: next))
        XCTAssertEqual(reducer.sessionID, next)
        XCTAssertEqual(reducer.presentation, .pill)
    }

    func testDegradeAndRecoverPreservePresentation() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        let session = UUID()
        reducer.apply(.recordingStarted(sessionID: session))
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.recordingDegraded)
        reducer.apply(.recordingStateChanged)
        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertEqual(reducer.presentation, .captions)
        XCTAssertEqual(reducer.sessionID, session)
        XCTAssertEqual(reducer.preference, .pill)
    }

    func testMidMeetingPreferenceChangeAppliesToNextMeetingOnly() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        let first = UUID()
        reducer.apply(.recordingStarted(sessionID: first))
        reducer.apply(.toggleRequested)
        reducer.apply(.preferenceChanged(.captions))
        XCTAssertEqual(reducer.preference, .captions)
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.recordingStopped)
        XCTAssertNil(reducer.presentation)
        XCTAssertNil(reducer.sessionID)
        XCTAssertEqual(reducer.preference, .captions)

        let second = UUID()
        reducer.apply(.recordingStarted(sessionID: second))
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.preferenceChanged(.pill))
        XCTAssertEqual(reducer.preference, .pill)
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.recordingStopped)
        reducer.apply(.recordingStarted(sessionID: UUID()))
        XCTAssertEqual(reducer.presentation, .pill)
    }

    func testStopClearsSessionAndIgnoresToggleUntilNextStart() {
        var reducer = MeetingOverlayPresentationReducer(preference: .captions)
        reducer.apply(.toggleRequested)
        XCTAssertNil(reducer.presentation)

        let session = UUID()
        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertEqual(reducer.presentation, .captions)

        reducer.apply(.recordingStopped)
        reducer.apply(.recordingStopped)
        reducer.apply(.toggleRequested)
        reducer.apply(.recordingDegraded)
        reducer.apply(.recordingStateChanged)
        XCTAssertNil(reducer.presentation)
        XCTAssertNil(reducer.sessionID)

        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertEqual(reducer.presentation, .captions)
    }

    func testRapidTogglesAreDeterministic() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        reducer.apply(.recordingStarted(sessionID: UUID()))
        reducer.apply(.toggleRequested)
        reducer.apply(.toggleRequested)
        reducer.apply(.toggleRequested)
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .pill)
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .captions)
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .pill)
    }

    func testDismissedPillStaysHiddenThroughDegradeAndResetsForNextMeeting() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        let session = UUID()
        reducer.apply(.pillDismissed)
        XCTAssertFalse(reducer.isPillDismissed)

        reducer.apply(.recordingStarted(sessionID: session))
        reducer.apply(.pillDismissed)
        XCTAssertTrue(reducer.isPillDismissed)

        reducer.apply(.recordingDegraded)
        reducer.apply(.recordingStarted(sessionID: session))
        XCTAssertTrue(reducer.isPillDismissed)

        reducer.apply(.recordingStarted(sessionID: UUID()))
        XCTAssertFalse(reducer.isPillDismissed)

        reducer.apply(.pillDismissed)
        reducer.apply(.recordingStopped)
        XCTAssertFalse(reducer.isPillDismissed)
    }

    func testOpeningCaptionsClearsPillDismissal() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        reducer.apply(.recordingStarted(sessionID: UUID()))
        reducer.apply(.pillDismissed)
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .captions)
        XCTAssertFalse(reducer.isPillDismissed)

        reducer.apply(.pillDismissed)
        XCTAssertFalse(reducer.isPillDismissed)
    }

    func testRestoringDismissedPillBringsBackPillAndIgnoresOtherStates() {
        var reducer = MeetingOverlayPresentationReducer(preference: .pill)
        reducer.apply(.pillRestored)
        XCTAssertNil(reducer.presentation)
        XCTAssertFalse(reducer.isPillDismissed)

        reducer.apply(.recordingStarted(sessionID: UUID()))
        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .captions)
        reducer.apply(.pillRestored)
        XCTAssertEqual(reducer.presentation, .captions)
        XCTAssertFalse(reducer.isPillDismissed)

        reducer.apply(.toggleRequested)
        XCTAssertEqual(reducer.presentation, .pill)
        reducer.apply(.pillDismissed)
        XCTAssertTrue(reducer.isPillDismissed)

        reducer.apply(.pillRestored)
        XCTAssertEqual(reducer.presentation, .pill)
        XCTAssertFalse(reducer.isPillDismissed)
    }

    func testPreferenceRoundTripAndCaseIterable() throws {
        XCTAssertEqual(MeetingOverlayPreference.allCases, [.pill, .captions])
        for preference in MeetingOverlayPreference.allCases {
            let data = try JSONEncoder().encode(preference)
            let decoded = try JSONDecoder().decode(MeetingOverlayPreference.self, from: data)
            XCTAssertEqual(decoded, preference)
        }
    }
}

@MainActor
final class MeetingMenuBarStartTests: XCTestCase {
    func testDisabledFluidMeetCannotReopenOverlaysOrCreateMeetingServices() {
        let original = UserDefaults.standard.object(forKey: "FluidMeetEnabled")
        defer { UserDefaults.standard.set(original, forKey: "FluidMeetEnabled") }
        let services = AppServices.shared
        SettingsStore.shared.fluidMeetEnabled = false
        let hadCoordinator = services.isMeetingSessionCoordinatorMaterialized
        let windows = NSApp.windows.count
        MeetingRecordingPillController.shared.expand()
        MeetingRecordingPillController.shared.restorePill()
        MeetingStillRecordingNudgeController.shared.present(sessionID: UUID())
        MeetingDetectionPromptController.shared.present(.init(
            episodeID: UUID(), bundleIdentifier: "us.zoom.xos", pid: 42, tier: .nativeTier1
        ))
        XCTAssertEqual(services.isMeetingSessionCoordinatorMaterialized, hadCoordinator)
        XCTAssertEqual(NSApp.windows.count, windows)
        XCTAssertNil(MeetingRecordingPillController.shared.currentOverlayFrame)
        XCTAssertFalse(MeetingStillRecordingNudgeController.shared.isPresented)
        XCTAssertNil(MeetingDetectionPromptController.shared.request)
    }

    func testDisabledFluidMeetIgnoresMenuStartWithoutNavigationOrError() async {
        let original = UserDefaults.standard.object(forKey: "FluidMeetEnabled")
        defer { UserDefaults.standard.set(original, forKey: "FluidMeetEnabled") }
        SettingsStore.shared.fluidMeetEnabled = false
        let manager = MenuBarManager()
        var called = false
        await manager.startMeetingRecordingInBackground { called = true }
        XCTAssertFalse(called)
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNil(manager.meetingStartError)
        XCTAssertNil(manager.requestedNavigationDestination)
    }

    func testRepeatedStartIsIgnoredAndNeverNavigates() async {
        let manager = MenuBarManager()
        var calls = 0
        await manager.startMeetingRecordingInBackground {
            calls += 1
            XCTAssertTrue(manager.meetingStartRequested)
            await manager.startMeetingRecordingInBackground { calls += 1 }
        }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNil(manager.meetingStartError)
        XCTAssertNil(manager.requestedNavigationDestination)
    }

    func testFailureClearsPendingStartAndAllowsRetryWithoutNavigation() async {
        let manager = MenuBarManager()
        await manager.startMeetingRecordingInBackground { throw MeetingCaptureError.microphoneUnavailable }
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNotNil(manager.meetingStartError)
        XCTAssertNil(manager.requestedNavigationDestination)
        var retried = false
        await manager.startMeetingRecordingInBackground { retried = true }
        XCTAssertTrue(retried)
        XCTAssertNil(manager.meetingStartError)
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNil(manager.requestedNavigationDestination)
    }

    func testAutomaticSourceUsesExactProcessAndWindow() throws {
        let configuration = try self.configuration(targetPID: 42, availablePID: 42)
        XCTAssertEqual(configuration.mode, .onlineCall)
        XCTAssertEqual(configuration.application?.processID, 42)
        XCTAssertEqual(configuration.application?.windowID, 123)
        XCTAssertEqual(configuration.microphone.coreAudioUID, "system-mic")
        XCTAssertEqual(configuration.microphone.role, .unknown)
    }

    func testStaleProcessCannotFallBackToAnotherApplication() {
        XCTAssertThrowsError(try self.configuration(targetPID: 42, availablePID: 43))
    }

    func testNoDetectedMeetingRequiresAnApplication() {
        XCTAssertThrowsError(try self.configuration(targetPID: nil, availablePID: 43))
    }

    func testInRoomModeIgnoresDetectedApplication() throws {
        let configuration = try self.configuration(targetPID: 42, availablePID: 42, mode: .inRoom)
        XCTAssertEqual(configuration.mode, .inRoom)
        XCTAssertNil(configuration.application)
    }

    private func configuration(
        targetPID: Int32?,
        availablePID: Int32,
        mode: MeetingCaptureMode = .onlineCall
    ) throws -> MeetingCaptureConfiguration {
        var defaults = MeetingRecordingDefaults.unconfigured
        defaults.mode = mode
        return try AppServices.menuBarMeetingConfiguration(
            defaults: defaults,
            target: targetPID.map { MeetingAutoDetector.ResolvedTarget(bundleIdentifier: "meeting.app", pid: $0, windowID: 123) },
            microphones: MeetingMicrophoneCatalogSnapshot(
                identities: [MeetingMicrophoneIdentity(captureDeviceID: "system-mic", coreAudioUID: "system-mic", displayName: "Microphone")],
                defaultCoreAudioUID: "system-mic"
            ),
            applications: [MeetingApplicationIdentity(bundleIdentifier: "meeting.app", processID: availablePID, displayName: "Meeting App")],
            preferredInputUID: nil
        )
    }
}

@MainActor
final class MeetingHistorySnapshotTests: XCTestCase {
    private func session() -> MeetingSession {
        MeetingSession(
            configuration: MeetingCaptureConfiguration(mode: .inRoom, title: "History", microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")),
            timebase: MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
    }

    func testSavedCorrectionUpdatesOnlyItsMeetingWithoutDiskReload() async {
        let loader = HistorySnapshotLoader()
        let snapshot = MeetingHistorySnapshot { try await loader.load() }
        let original = self.session()
        let other = self.session()
        let initial = Task { await snapshot.refresh() }
        await loader.waitForCall(1)
        loader.finish(.success([original, other]))
        await initial.value
        var corrected = original
        corrected.title = "Corrected"
        snapshot.applySavedSession(corrected)
        XCTAssertEqual(snapshot.sessions, [corrected, other])
        XCTAssertEqual(loader.calls, 1, "publishing a saved correction performs no history read")
        snapshot.applySavedSession(original) // Undo uses the same publication path.
        XCTAssertEqual(snapshot.sessions, [original, other])
        XCTAssertEqual(loader.calls, 1)
    }

    func testRapidCorrectionsCannotBeOverwrittenByAnOlderHistoryRead() async {
        let loader = HistorySnapshotLoader()
        let snapshot = MeetingHistorySnapshot { try await loader.load() }
        let original = self.session()
        let initial = Task { await snapshot.refresh() }
        await loader.waitForCall(1)
        loader.finish(.success([original]))
        await initial.value
        let refresh = Task { await snapshot.refresh() }
        await loader.waitForCall(2)
        var first = original
        first.title = "First correction"
        snapshot.applySavedSession(first)
        var second = first
        second.title = "Second correction"
        snapshot.applySavedSession(second)
        XCTAssertEqual(snapshot.sessions, [second])
        loader.finish(.success([original]))
        await loader.waitForCall(3)
        XCTAssertEqual(snapshot.sessions, [second], "stale rows never replace the saved result")
        loader.finish(.failure(NSError(domain: "test", code: 1)))
        await refresh.value
        XCTAssertEqual(snapshot.sessions, [second], "refresh failure keeps the saved correction")
        XCTAssertEqual(loader.calls, 3, "rapid corrections coalesce into one follow-up read")
    }

    func testSavedSessionDuringInitialLoadIsNotLostOrDuplicated() async {
        let loader = HistorySnapshotLoader()
        let snapshot = MeetingHistorySnapshot { try await loader.load() }
        let saved = self.session()
        let initial = Task { await snapshot.refresh() }
        await loader.waitForCall(1)
        snapshot.applySavedSession(saved)
        snapshot.applySavedSession(saved)
        XCTAssertEqual(snapshot.sessions, [saved])
        loader.finish(.success([]))
        await loader.waitForCall(2)
        XCTAssertEqual(snapshot.sessions, [saved])
        loader.finish(.success([saved]))
        await initial.value
        XCTAssertEqual(snapshot.sessions, [saved])
        XCTAssertTrue(snapshot.hasLoaded)
    }

    func testSnapshotKeepsRowsDuringRefreshAndFailureThenRecovers() async {
        let loader = HistorySnapshotLoader()
        let snapshot = MeetingHistorySnapshot { try await loader.load() }
        XCTAssertFalse(snapshot.hasLoaded)
        XCTAssertEqual(loader.calls, 0)
        let original = self.session()
        let initial = Task { await snapshot.refresh() }
        await loader.waitForCall(1)
        loader.finish(.success([original]))
        await initial.value
        XCTAssertEqual(snapshot.sessions.map(\.id), [original.id])
        XCTAssertTrue(snapshot.hasLoaded)

        let refresh = Task { await snapshot.refresh() }
        await loader.waitForCall(2)
        XCTAssertEqual(snapshot.sessions.map(\.id), [original.id])
        XCTAssertTrue(snapshot.hasLoaded)
        loader.finish(.failure(NSError(domain: "test", code: 1)))
        await refresh.value
        XCTAssertEqual(snapshot.sessions.map(\.id), [original.id])
        XCTAssertNotNil(snapshot.errorMessage)

        let retry = Task { await snapshot.refresh() }
        await loader.waitForCall(3)
        loader.finish(.success([]))
        await retry.value
        XCTAssertTrue(snapshot.sessions.isEmpty)
        XCTAssertNil(snapshot.errorMessage)
    }

    func testRefreshDuringReadDoesNotPublishStaleRows() async {
        let loader = HistorySnapshotLoader()
        let snapshot = MeetingHistorySnapshot { try await loader.load() }
        let stale = self.session()
        let first = Task { await snapshot.refresh() }
        await loader.waitForCall(1)
        let secondStarted = self.expectation(description: "Second refresh registered")
        let second = Task {
            secondStarted.fulfill()
            await snapshot.refresh()
        }
        await self.fulfillment(of: [secondStarted], timeout: 2)
        loader.finish(.success([stale]))
        await loader.waitForCall(2)
        XCTAssertFalse(snapshot.hasLoaded)
        XCTAssertTrue(snapshot.sessions.isEmpty)
        loader.finish(.success([]))
        await first.value
        await second.value
        XCTAssertEqual(loader.calls, 2)
        XCTAssertTrue(snapshot.hasLoaded)
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }
}

@MainActor
final class MeetingCorrectionUndoRegistrationTests: XCTestCase {
    func testNativeUndoWalksCorrectionsAndStopsWithoutCreatingRedo() async {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registration = MeetingCorrectionUndoRegistration()
        defer { registration.detach() }
        var count = 0
        let calls = (0..<3).map { self.expectation(description: "Undo \($0)") }
        registration.refresh(manager: manager, sessionID: UUID(), isEnabled: true) {
            calls[count].fulfill()
            count += 1
            return count < 3
        }
        XCTAssertEqual(manager.undoActionName, "Meeting Correction")
        for call in calls {
            XCTAssertTrue(manager.canUndo)
            manager.undo()
            await self.fulfillment(of: [call], timeout: 2)
        }
        XCTAssertEqual(count, 3)
        XCTAssertFalse(manager.canUndo)
        XCTAssertFalse(manager.canRedo)
    }

    func testEditingAndLeavingOnlyRemoveMeetingUndoNotOtherTextUndo() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registration = MeetingCorrectionUndoRegistration()
        let other = NativeUndoCounter()
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: other) { $0.calls += 1 }
        manager.endUndoGrouping()
        let sessionID = UUID()
        var corrections = 0
        let action: @MainActor () async -> Bool = { corrections += 1; return false }
        registration.refresh(manager: manager, sessionID: sessionID, isEnabled: true, action: action)
        registration.refresh(manager: manager, sessionID: sessionID, isEnabled: false, action: action)
        manager.undo()
        XCTAssertEqual(other.calls, 1, "native text undo remains available while editing")
        XCTAssertEqual(corrections, 0)
        registration.refresh(manager: manager, sessionID: sessionID, isEnabled: true, action: action)
        registration.detach()
        XCTAssertFalse(manager.canUndo, "leaving the transcript cannot undo an invisible meeting")
    }

    func testFailedSaveKeepsNativeUndoAvailableForRetry() async {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registration = MeetingCorrectionUndoRegistration()
        defer { registration.detach() }
        let failed = self.expectation(description: "Failed save")
        let retried = self.expectation(description: "Retried save")
        var calls = 0
        registration.refresh(manager: manager, sessionID: UUID(), isEnabled: true) {
            calls += 1
            if calls == 1 { failed.fulfill(); return true }
            retried.fulfill()
            return false
        }
        manager.undo()
        await self.fulfillment(of: [failed], timeout: 2)
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        await self.fulfillment(of: [retried], timeout: 2)
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(manager.canUndo)
    }

    func testPendingSaveCannotRegisterUndoInAnotherMeeting() async {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registration = MeetingCorrectionUndoRegistration()
        defer { registration.detach() }
        let started = self.expectation(description: "First save started")
        let finished = self.expectation(description: "First save finished")
        let next = self.expectation(description: "Next meeting undone")
        var continuation: CheckedContinuation<Bool, Never>?
        registration.refresh(manager: manager, sessionID: UUID(), isEnabled: true) {
            let result = await withCheckedContinuation { continuation = $0; started.fulfill() }
            finished.fulfill()
            return result
        }
        manager.undo()
        await self.fulfillment(of: [started], timeout: 2)
        registration.refresh(manager: manager, sessionID: UUID(), isEnabled: true) { next.fulfill(); return false }
        continuation?.resume(returning: true)
        await self.fulfillment(of: [finished], timeout: 2)
        manager.undo()
        await self.fulfillment(of: [next], timeout: 2)
        XCTAssertFalse(manager.canUndo)
    }
}

@MainActor
private final class NativeUndoCounter {
    var calls = 0
}

@MainActor
private final class HistorySnapshotLoader {
    private(set) var calls = 0
    private var pending: CheckedContinuation<[MeetingSession], Error>?
    private var observer: (Int, CheckedContinuation<Void, Never>)?

    func load() async throws -> [MeetingSession] {
        try await withCheckedThrowingContinuation { continuation in
            self.pending = continuation
            self.calls += 1
            if let observer = self.observer, self.calls >= observer.0 {
                self.observer = nil
                observer.1.resume()
            }
        }
    }

    func waitForCall(_ count: Int) async {
        if self.calls >= count { return }
        await withCheckedContinuation { self.observer = (count, $0) }
    }

    func finish(_ result: Result<[MeetingSession], Error>) {
        let pending = self.pending
        self.pending = nil
        pending?.resume(with: result)
    }
}

@MainActor
extension MeetingMenuBarStartTests {
    func testMeetingShortcutIgnoresBusyStatesAndDuplicateStops() async {
        let previous = UserDefaults.standard.object(forKey: "FluidMeetEnabled")
        defer { UserDefaults.standard.set(previous, forKey: "FluidMeetEnabled") }
        SettingsStore.shared.fluidMeetEnabled = true
        let manager = MenuBarManager()
        let id = UUID()
        var starts = 0
        var stops = 0
        for state in [MeetingCoordinatorState.preparing(id), .stopping(id), .processing(id, .transcribing)] {
            manager.configureMeetingShortcutForTesting(state: state) { stops += 1 }
            await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        }
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(stops, 0)
        manager.configureMeetingShortcutForTesting(state: .recording(id)) { stops += 1 }
        await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(starts, 0)
        manager.configureMeetingShortcutForTesting(state: .completed(id)) { stops += 1 }
        await manager.toggleMeetingRecordingFromShortcut {
            starts += 1
            await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        }
        XCTAssertEqual(starts, 1)
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNil(manager.requestedNavigationDestination)
    }

    func testMeetingShortcutCannotInterruptDictationAndFailureAllowsRetry() async throws {
        let previous = UserDefaults.standard.object(forKey: "FluidMeetEnabled")
        defer { UserDefaults.standard.set(previous, forKey: "FluidMeetEnabled") }
        SettingsStore.shared.fluidMeetEnabled = true
        let asr = ASRService()
        let manager = MenuBarManager()
        manager.configure(asrService: asr)
        let lease = try asr.acquireExclusiveActivity(.dictation)
        var starts = 0
        await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(asr.activeExclusiveActivity, .dictation)
        asr.releaseExclusiveActivity(lease)
        await manager.toggleMeetingRecordingFromShortcut { throw MeetingCaptureError.microphoneUnavailable }
        XCTAssertFalse(manager.meetingStartRequested)
        XCTAssertNotNil(manager.meetingStartError)
        await manager.toggleMeetingRecordingFromShortcut { starts += 1 }
        XCTAssertEqual(starts, 1)
        XCTAssertNil(manager.meetingStartError)
        XCTAssertNil(manager.requestedNavigationDestination)
    }
}

@MainActor
final class MeetingHeaderActionsTests: XCTestCase {
    private func session() -> MeetingSession {
        MeetingSession(
            configuration: MeetingCaptureConfiguration(mode: .inRoom, title: "Meeting", microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")),
            timebase: MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
    }

    private func actions(_ screen: MeetingScreen, isQuiescent: Bool = true, isSummaryRunning: Bool = false) -> MeetingHeaderActions {
        MeetingHeaderActions(screen: screen, isQuiescent: isQuiescent, isSummaryRunning: isSummaryRunning)
    }

    func testHomeOffersRecordingWithoutBackOrPlus() {
        let actions = self.actions(.home)
        XCTAssertFalse(actions.showsBack)
        XCTAssertFalse(actions.showsNewRecording)
        XCTAssertTrue(actions.canStartRecording)
        XCTAssertTrue(actions.showsSettings)
        XCTAssertFalse(self.actions(.home, isQuiescent: false).canStartRecording)
        XCTAssertFalse(self.actions(.home, isSummaryRunning: true).canStartRecording)
    }

    func testFinishedMeetingsShowBackAndPlusWhileSummaryBlocksThem() {
        for state in [MeetingTranscriptionCanvasState.result(self.session()), .failed(session: nil, message: "Failed")] {
            for summaryRunning in [false, true] {
                let actions = self.actions(.canvas(state), isSummaryRunning: summaryRunning)
                XCTAssertTrue(actions.showsBack)
                XCTAssertTrue(actions.showsNewRecording)
                XCTAssertEqual(actions.canGoBack, !summaryRunning)
                XCTAssertEqual(actions.canStartRecording, !summaryRunning)
                XCTAssertTrue(actions.showsSettings)
            }
        }
    }

    func testRecordingViewShowsBackUntilCaptureStarts() {
        let idle = self.actions(.canvas(.setup(isStarting: false, recentSession: nil)))
        XCTAssertTrue(idle.showsBack)
        XCTAssertFalse(idle.showsNewRecording)
        XCTAssertTrue(idle.showsSettings)

        let starting = self.actions(.canvas(.setup(isStarting: true, recentSession: nil)))
        XCTAssertFalse(starting.showsBack)
        XCTAssertFalse(starting.showsSettings)
    }

    func testActiveCaptureHidesNavigation() {
        let session = self.session()
        let states: [MeetingTranscriptionCanvasState] = [
            .recording(session: session, trackHealth: [:], liveTranscript: .empty),
            .stopping(session: session, trackHealth: [:], liveTranscript: .empty),
            .processing(session: session, stage: .transcribing),
        ]
        for state in states {
            let actions = self.actions(.canvas(state))
            XCTAssertFalse(actions.showsBack)
            XCTAssertFalse(actions.showsNewRecording)
            XCTAssertFalse(actions.canStartRecording)
            XCTAssertFalse(actions.showsSettings)
        }
    }

    func testIdleSetupIsHomeUnlessRecordingViewWasRequested() {
        let idle = MeetingTranscriptionCanvasState.setup(isStarting: false, recentSession: nil)
        guard case .home = MeetingScreen(route: .home, canvasState: idle) else { return XCTFail("Idle route should show home") }
        guard case .canvas(.setup) = MeetingScreen(route: .newRecording, canvasState: idle) else {
            return XCTFail("New recording route should show setup")
        }
    }

    func testCaptureAndFinishedSessionsOverrideHomeRoute() {
        let session = self.session()
        guard case .canvas(.setup) = MeetingScreen(route: .home, canvasState: .setup(isStarting: true, recentSession: nil)) else {
            return XCTFail("A starting capture must stay visible")
        }
        guard case .canvas(.result) = MeetingScreen(route: .home, canvasState: .result(session)) else {
            return XCTFail("A finished meeting must stay visible")
        }
        XCTAssertEqual(MeetingRoute.meeting(session.id).meetingID, session.id)
        XCTAssertNil(MeetingRoute.newRecording.meetingID)
    }
}

@MainActor
extension MeetingMenuBarStartTests {
    func testAutomaticCapturesComputerAudioWithoutARecognizedCall() throws {
        let config = try self.savedSourceConfiguration(defaults: .unconfigured, applications: [])
        XCTAssertEqual(config.mode, .systemAudio)
        XCTAssertNil(config.application)
        XCTAssertEqual(config.microphone.captureDeviceID, "mic")
    }

    func testSavedOnlineApplicationIsUsedWithoutAutomaticDetection() throws {
        var defaults = MeetingRecordingDefaults.unconfigured
        defaults.mode = .onlineCall
        defaults.isConfigured = true
        defaults.applicationBundleIdentifier = "us.zoom.xos"
        let app = MeetingApplicationIdentity(bundleIdentifier: "us.zoom.xos", processID: 42, displayName: "Zoom")
        let config = try self.savedSourceConfiguration(defaults: defaults, applications: [app])
        XCTAssertEqual(config.mode, .onlineCall)
        XCTAssertEqual(config.application?.bundleIdentifier, app.bundleIdentifier)
        XCTAssertEqual(config.application?.capturesAllInstances, true)
        XCTAssertEqual(config.platform?.identifier, app.bundleIdentifier)
    }

    func testUnavailableSavedApplicationCannotSilentlyBecomeMicrophoneOnly() {
        var defaults = MeetingRecordingDefaults.unconfigured
        defaults.mode = .onlineCall
        defaults.isConfigured = true
        defaults.applicationBundleIdentifier = "us.zoom.xos"
        XCTAssertThrowsError(try self.savedSourceConfiguration(defaults: defaults, applications: [
            MeetingApplicationIdentity(bundleIdentifier: "com.microsoft.teams2", processID: 43, displayName: "Teams"),
        ]))
    }

    func testSavedInRoomModeDoesNotCaptureASavedApplication() throws {
        var defaults = MeetingRecordingDefaults.unconfigured
        defaults.isConfigured = true
        defaults.mode = .inRoom
        defaults.applicationBundleIdentifier = "us.zoom.xos"
        let app = MeetingApplicationIdentity(bundleIdentifier: "us.zoom.xos", processID: 42, displayName: "Zoom")
        let config = try self.savedSourceConfiguration(defaults: defaults, applications: [app])
        XCTAssertEqual(config.mode, .inRoom)
        XCTAssertNil(config.application)
    }

    private func savedSourceConfiguration(
        defaults: MeetingRecordingDefaults,
        applications: [MeetingApplicationIdentity]
    ) throws -> MeetingCaptureConfiguration {
        try AppServices.menuBarMeetingConfiguration(
            defaults: defaults,
            target: nil,
            microphones: .init(identities: [.init(captureDeviceID: "mic", displayName: "Mic")], defaultCoreAudioUID: nil),
            applications: applications,
            preferredInputUID: nil
        )
    }
}

@MainActor
final class MeetingNotesModelTests: XCTestCase {
    private func session(notes: String? = nil) -> MeetingSession {
        var session = MeetingSession(
            configuration: MeetingCaptureConfiguration(
                mode: .inRoom,
                title: "Notes",
                microphone: MeetingMicrophoneIdentity(captureDeviceID: "mic", displayName: "Mic")
            ),
            timebase: MeetingTimebaseMetadata(startedHostTime: 0, machTimebaseNumerator: 1, machTimebaseDenominator: 1, firstPresentationTime: nil)
        )
        session.notes = notes
        return session
    }

    private func with(_ session: MeetingSession, notes: String?) -> MeetingSession {
        var copy = session
        copy.notes = notes
        return copy
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testTypingSavesOnceAfterThePause() async throws {
        var saves: [String] = []
        let model = MeetingNotesModel(debounce: .milliseconds(50)) { _, text in saves.append(text); return self.session(notes: text) }
        model.show(self.session())
        model.text = "a"; model.text = "ab"; model.text = "abc"
        try await self.waitUntil { !saves.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(saves, ["abc"])
    }

    func testFlushAndWaitSavesAPendingEditImmediately() async {
        var saves: [String] = []
        let model = MeetingNotesModel(debounce: .seconds(10)) { _, text in saves.append(text); return self.session(notes: text) }
        model.show(self.session())
        await model.flushAndWait()
        XCTAssertEqual(saves, [], "nothing unsaved, nothing to save")
        model.text = "last second"
        await model.flushAndWait()
        XCTAssertEqual(saves, ["last second"])
        await model.flushAndWait()
        XCTAssertEqual(saves, ["last second"], "already saved")
    }

    func testFlushAndWaitRetriesAFailedSave() async throws {
        var saves: [String] = []
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in
            saves.append(text)
            if saves.count == 1 { throw CocoaError(.fileWriteUnknown) }
            return self.session(notes: text)
        }
        model.show(self.session())
        model.text = "kept"
        try await self.waitUntil { model.saveError != nil }
        await model.flushAndWait()
        XCTAssertEqual(saves, ["kept", "kept"])
        XCTAssertNil(model.saveError)
    }

    func testSwitchingAwayAfterAFailedSaveKeepsTheEdit() async throws {
        var saves: [(MeetingSessionID, String)] = []
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { id, text in
            saves.append((id, text))
            if saves.count == 1 { throw CocoaError(.fileWriteUnknown) }
            return self.session(notes: text)
        }
        let first = self.session()
        model.show(first)
        model.text = "kept"
        try await self.waitUntil { model.saveError != nil }
        model.show(self.session(notes: "other"))
        try await self.waitUntil { saves.count == 2 }
        XCTAssertEqual(saves.map(\.0), [first.id, first.id])
        XCTAssertEqual(saves.map(\.1), ["kept", "kept"])
    }

    func testFlushAndWaitWaitsForASaveAlreadyInFlight() async throws {
        var gate: CheckedContinuation<Void, Never>?
        var finished = false
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in
            await withCheckedContinuation { gate = $0 }
            finished = true
            return self.session(notes: text)
        }
        model.show(self.session())
        model.text = "typed"
        try await self.waitUntil { gate != nil }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            gate?.resume()
        }
        await model.flushAndWait()
        XCTAssertTrue(finished, "callers rely on the coordinator's mutation gate being free afterwards")
    }

    func testShowingAnotherMeetingFlushesThePreviousOne() async throws {
        var saves: [(MeetingSessionID, String)] = []
        let model = MeetingNotesModel(debounce: .seconds(10)) { id, text in saves.append((id, text)); return self.session(notes: text) }
        let first = self.session()
        model.show(first)
        model.text = "unsaved"
        model.show(self.session(notes: "other"))
        try await self.waitUntil { !saves.isEmpty }
        XCTAssertEqual(saves.map(\.0), [first.id])
        XCTAssertEqual(saves.map(\.1), ["unsaved"])
        XCTAssertEqual(model.text, "other")
    }

    func testLoadingAMeetingDoesNotSave() async throws {
        var saveCount = 0
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in saveCount += 1; return self.session(notes: text) }
        model.show(self.session(notes: "existing"))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(saveCount, 0)
    }

    func testCleanEditorAdoptsNewerStoredNotesWithoutSaving() async throws {
        var saveCount = 0
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in saveCount += 1; return self.session(notes: text) }
        let session = self.session(notes: "old")
        model.show(session)
        model.show(self.with(session, notes: "newer"))
        XCTAssertEqual(model.text, "newer")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(saveCount, 0)
    }

    /// Unsaved edits win over a refresh that doesn't have them; a clean editor would adopt it instead.
    func testRefreshWithoutUnsavedEditsResavesThem() async throws {
        var saves: [String] = []
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in
            saves.append(text)
            if saves.count == 1 { throw CocoaError(.fileWriteUnknown) }
            return self.session(notes: text)
        }
        let session = self.session()
        model.show(session)
        model.text = "kept"
        try await self.waitUntil { model.saveError != nil }
        model.show(session)
        try await self.waitUntil { saves.count == 2 }
        XCTAssertEqual(saves, ["kept", "kept"])
        XCTAssertEqual(model.text, "kept")
        XCTAssertNil(model.saveError)
    }

    func testRefreshWithOnlyTrailingWhitespaceDifferenceDoesNotResave() async throws {
        var saveCount = 0
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in
            saveCount += 1
            return self.session(notes: MeetingSession.normalizedNotes(text))
        }
        let session = self.session(notes: "line")
        model.show(session)
        model.text = "line\n\n"
        try await self.waitUntil { saveCount == 1 }
        model.show(session)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(saveCount, 1, "normalized text already matches the stored notes")
        XCTAssertEqual(model.text, "line\n\n", "matching stored notes must not reload over the typed text")
    }

    func testBusyCoordinatorRetriesWithLatestText() async throws {
        var attempts: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        let model = MeetingNotesModel(debounce: .milliseconds(100), retryDelay: .milliseconds(10)) { _, text in
            attempts.append(text)
            if attempts.count == 1 {
                await withCheckedContinuation { gate = $0 }
                throw MeetingCoordinatorError.activityInProgress
            }
            return self.session(notes: text)
        }
        model.show(self.session())
        model.text = "x"
        try await self.waitUntil { gate != nil }
        model.text = "xy"
        gate?.resume()
        try await self.waitUntil { attempts.count == 2 }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(attempts, ["x", "xy"])
        XCTAssertNil(model.saveError)
    }

    func testBusySaveForAMeetingNoLongerShownStillLands() async throws {
        var attempts: [(MeetingSessionID, String)] = []
        let model = MeetingNotesModel(debounce: .seconds(10), retryDelay: .milliseconds(20)) { id, text in
            attempts.append((id, text))
            if attempts.count == 1 { throw MeetingCoordinatorError.activityInProgress }
            return self.session(notes: text)
        }
        let first = self.session()
        model.show(first)
        model.text = "first notes"
        model.show(self.session())
        try await self.waitUntil { attempts.count == 2 }
        XCTAssertEqual(attempts.map(\.0), [first.id, first.id])
        XCTAssertEqual(attempts.map(\.1), ["first notes", "first notes"])
    }

    func testReturningToAMeetingWhoseSaveIsBlockedKeepsTheNewerText() async throws {
        let meetingA = self.session(notes: "a0")
        var stored: [MeetingSessionID: String?] = [meetingA.id: "a0"]
        var savedToA: [String] = []
        var busy = true
        let model = MeetingNotesModel(debounce: .seconds(10), retryDelay: .milliseconds(20)) { id, text in
            if busy { throw MeetingCoordinatorError.activityInProgress }
            if id == meetingA.id { savedToA.append(text) }
            stored[id] = MeetingSession.normalizedNotes(text)
            return self.with(meetingA, notes: MeetingSession.normalizedNotes(text))
        }
        model.show(meetingA)
        model.text = "a1"
        model.show(self.session())
        try await Task.sleep(for: .milliseconds(30))
        // Back to A while its save is still refused: the store still says "a0".
        model.show(meetingA)
        XCTAssertEqual(model.text, "a1")
        busy = false
        try await self.waitUntil { stored[meetingA.id] == "a1" }
        model.show(self.with(meetingA, notes: "a1"))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(stored[meetingA.id], "a1")
        XCTAssertEqual(model.text, "a1")
        XCTAssertFalse(savedToA.contains("a0"), "older stored notes must never be written back")
    }

    func testReturningToAMeetingWhileItsSaveIsInFlightKeepsTheNewerText() async throws {
        let meetingA = self.session(notes: "a0")
        var gate: CheckedContinuation<Void, Never>?
        var savedToA: [String] = []
        let model = MeetingNotesModel(debounce: .seconds(10)) { id, text in
            if id == meetingA.id {
                savedToA.append(text)
                if savedToA.count == 1 { await withCheckedContinuation { gate = $0 } }
            }
            return self.with(meetingA, notes: MeetingSession.normalizedNotes(text))
        }
        model.show(meetingA)
        model.text = "a1"
        model.show(self.session())
        try await self.waitUntil { gate != nil }
        model.show(meetingA)
        XCTAssertEqual(model.text, "a1")
        gate?.resume()
        try await self.waitUntil { savedToA.count == 2 }
        model.show(self.with(meetingA, notes: "a1"))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(savedToA, ["a1", "a1"])
        XCTAssertEqual(model.text, "a1")
    }

    func testRefreshDuringAnInFlightSaveDoesNotSaveAgain() async throws {
        var saves: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        let model = MeetingNotesModel(debounce: .milliseconds(10)) { _, text in
            saves.append(text)
            await withCheckedContinuation { gate = $0 }
            return self.session(notes: text)
        }
        let session = self.session()
        model.show(session)
        model.text = "typed"
        try await self.waitUntil { gate != nil }
        model.show(session)
        try await Task.sleep(for: .milliseconds(50))
        gate?.resume()
        XCTAssertEqual(saves, ["typed"])
    }
}

final class MeetingMarkdownStylerTests: XCTestCase {
    private func styles(_ text: String, at range: NSRange) -> [MeetingMarkdownStyle] {
        MeetingMarkdownStyler.spans(in: text).filter { $0.range == range }.map(\.style)
    }

    func testHeadingStylesLineAndDimsHashes() {
        let spans = MeetingMarkdownStyler.spans(in: "## Budget")
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 0, length: 9), style: .heading(level: 2))))
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 0, length: 2), style: .marker)))
    }

    func testBoldItalicCodeAndLink() {
        let text = "a **b** *c* `d` [e](https://x.y)"
        XCTAssertTrue(self.styles(text, at: NSRange(location: 2, length: 5)).contains(.bold))
        XCTAssertTrue(self.styles(text, at: NSRange(location: 8, length: 3)).contains(.italic))
        XCTAssertTrue(self.styles(text, at: NSRange(location: 12, length: 3)).contains(.code))
        XCTAssertTrue(self.styles(text, at: NSRange(location: 17, length: 1)).contains(.link))
        XCTAssertFalse(MeetingMarkdownStyler.spans(in: "**b**").contains { $0.style == .italic }, "bold must not also read as italic")
    }

    func testNoEmphasisInsideInlineCode() {
        XCTAssertFalse(MeetingMarkdownStyler.spans(in: "`**x**`").contains { $0.style == .bold })
    }

    func testTasksAndDoneTasks() {
        let text = "- [ ] open\n- [x] done"
        let spans = MeetingMarkdownStyler.spans(in: text)
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 0, length: 5), style: .taskBox(isDone: false))))
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 11, length: 5), style: .taskBox(isDone: true))))
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 17, length: 4), style: .done)))
    }

    func testNothingIsStyledInsideFencedCode() {
        let text = "```\n# not a heading **x**\n```\n# heading"
        let spans = MeetingMarkdownStyler.spans(in: text)
        XCTAssertFalse(spans.contains { $0.style == .heading(level: 1) && $0.range.location < 26 })
        XCTAssertFalse(spans.contains { $0.style == .bold })
        XCTAssertTrue(spans.contains { $0.style == .heading(level: 1) && $0.range.location == 30 })
    }

    func testReturnContinuesAndEndsLists() {
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- item"), .insert("\n- "))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "  * item"), .insert("\n  * "))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "3. item"), .insert("\n4. "))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "9223372036854775807. item"), MeetingMarkdownLists.ReturnAction.none)
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "99999999999999999999. item"), MeetingMarkdownLists.ReturnAction.none)
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- [x] done"), .insert("\n- [ ] "))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- "), .endList(removeLength: 2))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- [ ] "), .endList(removeLength: 6))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- [ ]"), .endList(removeLength: 5))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- [x]"), .endList(removeLength: 5))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "  - [ ]"), .endList(removeLength: 7))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "- [ ]x"), .insert("\n- "))
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "plain"), MeetingMarkdownLists.ReturnAction.none)
        XCTAssertEqual(MeetingMarkdownLists.returnAction(forLine: "**bold** text"), MeetingMarkdownLists.ReturnAction.none)
    }

    func testToggleTask() {
        XCTAssertEqual(MeetingMarkdownLists.toggledTask("- [ ] a"), "- [x] a")
        XCTAssertEqual(MeetingMarkdownLists.toggledTask("  * [X] a"), "  * [ ] a")
        XCTAssertEqual(MeetingMarkdownLists.toggledTask("- [ ]"), "- [x]")
        XCTAssertNil(MeetingMarkdownLists.toggledTask("- a"))
    }

    func testBareTaskBoxIsStyled() {
        XCTAssertTrue(MeetingMarkdownStyler.spans(in: "- [ ]").contains(.init(range: NSRange(location: 0, length: 5), style: .taskBox(isDone: false))))
    }

    func testOneLineFenceDoesNotSwallowTheRest() {
        let spans = MeetingMarkdownStyler.spans(in: "```js x```\n# after")
        XCTAssertTrue(spans.contains(.init(range: NSRange(location: 11, length: 7), style: .heading(level: 1))))
    }

    func testBoldContainingCodeStaysBold() {
        let text = "**see `x` here**"
        XCTAssertTrue(self.styles(text, at: NSRange(location: 0, length: 16)).contains(.bold))
        XCTAssertTrue(self.styles(text, at: NSRange(location: 6, length: 3)).contains(.code))
    }

    func testOffsetsAreUTF16AndCRLFLinesSplit() {
        XCTAssertTrue(self.styles("😀 **b**", at: NSRange(location: 3, length: 5)).contains(.bold))
        let headings = MeetingMarkdownStyler.spans(in: "# a\r\n# b").filter { $0.style == .heading(level: 1) }.map(\.range)
        XCTAssertEqual(headings, [NSRange(location: 0, length: 3), NSRange(location: 5, length: 3)])
    }

    func testStylingLongNotesIsFast() {
        let text = Array(repeating: "## Heading\n- [ ] task with **bold** and `code` [l](u)\n> quote", count: 400).joined(separator: "\n")
        let start = Date()
        _ = MeetingMarkdownStyler.spans(in: text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.25, "styling runs on every keystroke")
    }
}

@MainActor
final class MeetingMarkdownEditorTests: XCTestCase {
    private func makeEditor(_ text: String = "") -> (MeetingNotesTextView, MeetingMarkdownEditor.Coordinator) {
        let coordinator = MeetingMarkdownEditor.Coordinator(text: .constant(""))
        coordinator.undoManager.groupsByEvent = false
        let textView = MeetingNotesTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.isRichText = false
        textView.allowsUndo = true
        textView.delegate = coordinator
        coordinator.load(text, documentID: UUID(), into: textView)
        return (textView, coordinator)
    }

    /// Runs one edit as its own undo step, like a separate user action.
    private func step(_ coordinator: MeetingMarkdownEditor.Coordinator, _ edit: () -> Void) {
        coordinator.undoManager.beginUndoGrouping()
        edit()
        coordinator.undoManager.endUndoGrouping()
    }

    private func assertMatchesFullRestyle(_ textView: MeetingNotesTextView, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let reference = MeetingNotesTextView(frame: textView.frame)
        reference.string = textView.string
        reference.restyleAll()
        guard let actual = textView.textStorage, let expected = reference.textStorage else {
            return XCTFail("\(label): no text storage", file: file, line: line)
        }
        XCTAssertEqual(actual.string, expected.string, label, file: file, line: line)
        for index in 0..<actual.length {
            for key in [NSAttributedString.Key.font, .foregroundColor, .backgroundColor, .strikethroughStyle] {
                let lhs = actual.attribute(key, at: index, effectiveRange: nil) as? NSObject
                let rhs = expected.attribute(key, at: index, effectiveRange: nil) as? NSObject
                guard lhs != rhs else { continue }
                XCTFail("\(label): \(key.rawValue) differs at \(index) in \(actual.string.debugDescription)", file: file, line: line)
                return
            }
        }
    }

    func testIncrementalRestyleMatchesAFullRestyle() {
        let (textView, coordinator) = self.makeEditor("# Plan\n- one\nplain **bold**\ncode later\nend")
        self.assertMatchesFullRestyle(textView, "load")

        self.step(coordinator) {
            textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            textView.insertText("\n## Typed *heading* with `code`", replacementRange: textView.selectedRange())
        }
        self.assertMatchesFullRestyle(textView, "type a paragraph")

        let codeLine = (textView.string as NSString).range(of: "code later").location
        self.step(coordinator) { textView.insertText("```\n", replacementRange: NSRange(location: codeLine, length: 0)) }
        self.assertMatchesFullRestyle(textView, "open a fence")

        let end = (textView.string as NSString).range(of: "\nend").location
        self.step(coordinator) { textView.insertText("\n```", replacementRange: NSRange(location: end, length: 0)) }
        self.assertMatchesFullRestyle(textView, "close the fence")

        let secondLine = (textView.string as NSString).range(of: "- one").location
        self.step(coordinator) {
            textView.setSelectedRange(NSRange(location: secondLine, length: 0))
            textView.deleteBackward(nil)
        }
        self.assertMatchesFullRestyle(textView, "join paragraphs")

        self.step(coordinator) {
            textView.insertText("> pasted\n- [x] done task\n### three", replacementRange: NSRange(location: 2, length: 0))
        }
        self.assertMatchesFullRestyle(textView, "multi-line paste")

        let beforeUndo = textView.string
        coordinator.undoManager.undo()
        XCTAssertNotEqual(textView.string, beforeUndo)
        self.assertMatchesFullRestyle(textView, "undo")
        coordinator.undoManager.redo()
        XCTAssertEqual(textView.string, beforeUndo)
        self.assertMatchesFullRestyle(textView, "redo")
    }

    func testLoadingAnotherMeetingWithTheSameTextClearsUndo() {
        let (textView, coordinator) = self.makeEditor("hello")
        self.step(coordinator) { textView.insertText("!", replacementRange: NSRange(location: 5, length: 0)) }
        XCTAssertTrue(coordinator.undoManager.canUndo)

        coordinator.load("hello!", documentID: UUID(), into: textView)
        XCTAssertFalse(coordinator.undoManager.canUndo, "undo must not reach into the previous meeting")
        XCTAssertEqual(textView.string, "hello!")
    }

    func testReturnInsideACodeBlockDoesNotContinueTheList() {
        let (textView, coordinator) = self.makeEditor("```\n- item\n```")
        textView.setSelectedRange(NSRange(location: 10, length: 0))
        XCTAssertFalse(coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))

        coordinator.load("- item", documentID: UUID(), into: textView)
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        var handled = false
        self.step(coordinator) { handled = coordinator.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) }
        XCTAssertTrue(handled)
        XCTAssertEqual(textView.string, "- item\n- ")
    }
}
