import AppKit
@testable import FluidVoice_Debug
import SwiftUI
import XCTest

@MainActor
final class SettingsSearchScrollTests: XCTestCase {
    private struct Page: View {
        let coordinator: SettingsSearchScrollCoordinator
        let targets: [SettingsSearchTarget]
        let match: SettingsSearchTarget?
        let request: Int
        var isRecording = false
        var heightAbove: CGFloat = 0

        var body: some View {
            SettingsPersistentScrollView(
                theme: .dark,
                colorScheme: .dark,
                searchScrollCoordinator: self.coordinator,
                searchScrollTarget: self.match,
                searchScrollRequest: self.request
            ) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: self.heightAbove)
                    ForEach(self.targets, id: \.self) { target in
                        Text(self.isRecording ? "Press shortcut" : "Record")
                            .frame(maxWidth: .infinity)
                            .frame(height: 300)
                            .settingsSearchTarget(target)
                    }
                }
                .environment(\.settingsSearchPresentation, self.match.map {
                    SettingsSearchPresentation(matchedTargets: [$0], primaryTarget: $0, scrollCoordinator: self.coordinator)
                })
            }
        }
    }

    private nonisolated static let shortcuts: [SettingsSearchTarget] = [
        .primaryDictationShortcuts, .commandModeShortcut, .editModeShortcut,
        .cancelRecordingShortcut, .pasteLastTranscriptionShortcut, .meetingRecordingShortcut,
    ]
    private nonisolated static let audio: [SettingsSearchTarget] = [
        .microphoneChanges, .outputDevice, .overlayPosition, .overlayStyle, .inputDevicePriority, .livePreview,
    ]

    private let coordinator = SettingsSearchScrollCoordinator()

    func testRedrawKeepsTheScrollPositionAfterRevealingAMatch() throws {
        let (window, host) = self.show(self.page(match: .commandModeShortcut, request: 1))
        defer { window.close() }
        let scroll = try XCTUnwrap(self.scrollView(in: host))
        XCTAssertEqual(scroll.documentVisibleRect.minY, 284, accuracy: 1)

        self.scroll(scroll, to: 900)
        for isRecording in [true, false] {
            host.rootView = self.page(match: .commandModeShortcut, request: 1, isRecording: isRecording)
            self.settle(host)
            XCTAssertEqual(scroll.documentVisibleRect.minY, 900, accuracy: 1)
        }
    }

    func testMatchStaysRevealedWhenContentAboveItGrows() throws {
        let (window, host) = self.show(self.page(match: .commandModeShortcut, request: 1))
        defer { window.close() }
        let scroll = try XCTUnwrap(self.scrollView(in: host))

        host.rootView = self.page(match: .commandModeShortcut, request: 1, heightAbove: 200)
        self.settle(host)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 484, accuracy: 1)

        self.scroll(scroll, to: 900)
        host.rootView = self.page(match: .commandModeShortcut, request: 1, heightAbove: 400)
        self.settle(host)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 900, accuracy: 1, "The user's scroll position wins")
    }

    func testRecreatedPageRevealsItsMatch() throws {
        let page = self.page(match: .commandModeShortcut, request: 1)
        let (window, host) = self.show(page)
        defer { window.close() }
        let original = try XCTUnwrap(self.scrollView(in: host))
        self.scroll(original, to: 900)

        let newHost = NSHostingView(rootView: page)
        window.contentView = newHost
        self.settle(newHost)
        let recreated = try XCTUnwrap(self.scrollView(in: newHost))
        XCTAssertFalse(recreated === original)
        XCTAssertEqual(recreated.documentVisibleRect.minY, 284, accuracy: 1)
    }

    func testNewRequestRevealsTheSameMatchAgain() throws {
        let (window, host) = self.show(self.page(match: .commandModeShortcut, request: 1))
        defer { window.close() }
        let scroll = try XCTUnwrap(self.scrollView(in: host))

        self.scroll(scroll, to: 900)
        host.rootView = self.page(match: .commandModeShortcut, request: 2)
        self.settle(host)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 284, accuracy: 1)
    }

    func testSearchRevealsAMatchInAnotherSection() throws {
        let (window, host) = self.show(self.page(match: nil, request: 0))
        defer { window.close() }
        let scroll = try XCTUnwrap(self.scrollView(in: host))

        host.rootView = self.page(targets: Self.audio, match: .inputDevicePriority, request: 1)
        self.settle(host)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 1184, accuracy: 1)
    }

    func testRequestWaitsForItsMatchToAppear() throws {
        let (window, host) = self.show(self.page(match: .inputDevicePriority, request: 1))
        defer { window.close() }
        let scroll = try XCTUnwrap(self.scrollView(in: host))
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)

        host.rootView = self.page(targets: Self.audio, match: .inputDevicePriority, request: 1)
        self.settle(host)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 1184, accuracy: 1)
    }

    private func page(
        targets: [SettingsSearchTarget] = SettingsSearchScrollTests.shortcuts,
        match: SettingsSearchTarget?,
        request: Int,
        isRecording: Bool = false,
        heightAbove: CGFloat = 0
    ) -> Page {
        Page(
            coordinator: self.coordinator,
            targets: targets,
            match: match,
            request: request,
            isRecording: isRecording,
            heightAbove: heightAbove
        )
    }

    private func show(_ page: Page) -> (NSWindow, NSHostingView<Page>) {
        let host = NSHostingView(rootView: page)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 650, height: 400),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.settle(host)
        return (window, host)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func scroll(_ scroll: NSScrollView, to y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}
