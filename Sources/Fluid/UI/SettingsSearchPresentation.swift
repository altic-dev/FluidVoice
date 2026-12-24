//
//  SettingsSearchPresentation.swift
//  fluid
//
//  Search highlighting and programmatic reveal support for Settings.
//

import AppKit
import SwiftUI

final class SettingsSearchScrollCoordinator {
    private final class WeakAnchor {
        weak var view: NSView?

        init(_ view: NSView) {
            self.view = view
        }
    }

    private weak var scrollView: NSScrollView?
    private var anchors: [SettingsSearchTarget: WeakAnchor] = [:]
    private var requestedTarget: SettingsSearchTarget?
    private var requestedID: Int?
    /// Where the current request left the page, or nil until its match is revealed. Views attach and
    /// register on every redraw, so once the page is anywhere else, the user's position wins.
    private var revealedOffset: CGFloat?

    func attach(_ scrollView: NSScrollView) {
        if self.scrollView !== scrollView {
            self.scrollView = scrollView
            self.revealedOffset = nil
        }
        self.scheduleRequestedScroll()
    }

    func register(_ view: NSView, for target: SettingsSearchTarget) {
        self.anchors[target] = WeakAnchor(view)
        if target == self.requestedTarget {
            self.scheduleRequestedScroll()
        }
    }

    func requestScroll(to target: SettingsSearchTarget?, requestID: Int) {
        guard self.requestedTarget != target || self.requestedID != requestID else { return }
        self.requestedTarget = target
        self.requestedID = requestID
        self.revealedOffset = nil
        self.scheduleRequestedScroll()
    }

    private func scheduleRequestedScroll() {
        DispatchQueue.main.async { [weak self] in
            self?.performRequestedScroll()
        }
    }

    private func performRequestedScroll() {
        guard let target = self.requestedTarget,
              let scrollView = self.scrollView,
              let documentView = scrollView.documentView,
              let anchorView = self.anchors[target]?.view,
              anchorView.window != nil
        else { return }

        let clipView = scrollView.contentView
        if let revealedOffset = self.revealedOffset, abs(clipView.bounds.origin.y - revealedOffset) > 0.5 { return }

        // Scroll the match to just below the toolbar. scrollToVisible ignores the
        // toolbar inset, which left matches hidden under the glass.
        let targetRect = anchorView.convert(anchorView.bounds, to: documentView)
        let topInset = scrollView.contentInsets.top
        let maxY = max(documentView.bounds.height - clipView.bounds.height + topInset, -topInset)
        let y = min(max(targetRect.minY - topInset - 16, -topInset), maxY)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clipView)
        self.revealedOffset = clipView.bounds.origin.y
    }
}

struct SettingsSearchPresentation {
    let matchedTargets: Set<SettingsSearchTarget>
    let primaryTarget: SettingsSearchTarget
    let scrollCoordinator: SettingsSearchScrollCoordinator
}

private struct SettingsSearchPresentationKey: EnvironmentKey {
    static let defaultValue: SettingsSearchPresentation? = nil
}

extension EnvironmentValues {
    var settingsSearchPresentation: SettingsSearchPresentation? {
        get { self[SettingsSearchPresentationKey.self] }
        set { self[SettingsSearchPresentationKey.self] = newValue }
    }
}

private struct SettingsSearchAnchor: NSViewRepresentable {
    let target: SettingsSearchTarget
    let scrollCoordinator: SettingsSearchScrollCoordinator

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        self.scrollCoordinator.register(view, for: self.target)
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        self.scrollCoordinator.register(view, for: self.target)
    }
}

private struct SettingsSearchTargetModifier: ViewModifier {
    let target: SettingsSearchTarget

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(\.settingsSearchPresentation) private var presentation
    @Environment(\.isInsideFluidSettingsGroup) private var isInsideGroup

    private var isMatched: Bool {
        self.presentation?.matchedTargets.contains(self.target) == true
    }

    private var isPrimary: Bool {
        self.presentation?.primaryTarget == self.target
    }

    /// A row on a group's card fills its own bounds; anything else gets a ring just outside it.
    private var showsRing: Bool {
        self.isMatched && !self.isInsideGroup
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if self.isMatched {
                        RoundedRectangle(cornerRadius: self.isInsideGroup ? 0 : 8, style: .continuous)
                            .fill(self.theme.look.text.opacity(self.isPrimary ? 0.08 : 0.04))
                            .padding(self.isInsideGroup ? 0 : -6)
                    }

                    if let presentation {
                        SettingsSearchAnchor(
                            target: self.target,
                            scrollCoordinator: presentation.scrollCoordinator
                        )
                    }
                }
            }
            .overlay {
                if self.showsRing {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            self.theme.look.text.opacity(self.isPrimary ? 0.6 : 0.3),
                            lineWidth: self.isPrimary ? 1.5 : 1
                        )
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
            .animation(
                self.accessibilityReduceMotion ? nil : .easeOut(duration: 0.16),
                value: self.isMatched
            )
            .accessibilityHint(self.isMatched ? "Matches Settings search" : "")
    }
}

extension View {
    func settingsSearchTarget(_ target: SettingsSearchTarget) -> some View {
        modifier(SettingsSearchTargetModifier(target: target))
    }
}

final class SettingsPersistentScroller: NSScroller {
    /// Pinned settings above the scroll view share its document column.
    static let gutterWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    override static var isCompatibleWithOverlayScrollers: Bool {
        false
    }
}

struct SettingsPersistentScrollView<Content: View>: View {
    private let theme: AppTheme
    private let colorScheme: ColorScheme
    private let searchScrollCoordinator: SettingsSearchScrollCoordinator
    private let searchScrollTarget: SettingsSearchTarget?
    private let searchScrollRequest: Int
    private let content: Content

    init(
        theme: AppTheme,
        colorScheme: ColorScheme,
        searchScrollCoordinator: SettingsSearchScrollCoordinator,
        searchScrollTarget: SettingsSearchTarget?,
        searchScrollRequest: Int,
        @ViewBuilder content: () -> Content
    ) {
        self.theme = theme
        self.colorScheme = colorScheme
        self.searchScrollCoordinator = searchScrollCoordinator
        self.searchScrollTarget = searchScrollTarget
        self.searchScrollRequest = searchScrollRequest
        self.content = content()
    }

    var body: some View {
        GeometryReader { viewport in
            // AppKit asks the document for its ideal height without proposing a width.
            // Give SwiftUI the real column width so wrapped rows are counted at their full height.
            let width = max(0, viewport.size.width - SettingsPersistentScroller.gutterWidth)
            SettingsScrollHost(
                hostedContent: AnyView(
                    self.content
                        .frame(width: width, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .appTheme(self.theme)
                        .environment(\.colorScheme, self.colorScheme)
                ),
                searchScrollCoordinator: self.searchScrollCoordinator,
                searchScrollTarget: self.searchScrollTarget,
                searchScrollRequest: self.searchScrollRequest
            )
        }
    }
}

private struct SettingsScrollHost: NSViewRepresentable {
    let hostedContent: AnyView
    let searchScrollCoordinator: SettingsSearchScrollCoordinator
    let searchScrollTarget: SettingsSearchTarget?
    let searchScrollRequest: Int

    func makeNSView(context _: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        // SwiftUI already keeps this view below the toolbar. Left on, AppKit adds a second
        // toolbar-height inset on macOS 26 and paints its blurred edge effect in the gap.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.scrollerInsets = NSEdgeInsetsZero
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .legacy
        scrollView.verticalScroller = SettingsPersistentScroller()
        scrollView.verticalScroller?.isHidden = false
        scrollView.verticalScroller?.alphaValue = 1
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none

        let hostingView = NSHostingView(rootView: self.hostedContent)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.required, for: .vertical)

        scrollView.documentView = hostingView
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            hostingView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])

        self.updateSearchScrolling(for: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context _: Context) {
        (scrollView.documentView as? NSHostingView<AnyView>)?.rootView = self.hostedContent
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .legacy
        if !(scrollView.verticalScroller is SettingsPersistentScroller) {
            scrollView.verticalScroller = SettingsPersistentScroller()
        }
        scrollView.verticalScroller?.isHidden = false
        scrollView.verticalScroller?.alphaValue = 1
        self.updateSearchScrolling(for: scrollView)
    }

    private func updateSearchScrolling(for scrollView: NSScrollView) {
        self.searchScrollCoordinator.attach(scrollView)
        self.searchScrollCoordinator.requestScroll(
            to: self.searchScrollTarget,
            requestID: self.searchScrollRequest
        )
    }
}
