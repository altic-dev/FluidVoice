import AppKit
import SwiftUI

struct FluidScrollView<Content: View>: View {
    private let axes: Axis.Set
    private let showsIndicators: Bool
    private let content: Content

    init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.content = content()
    }

    var body: some View {
        ScrollView(self.axes, showsIndicators: self.showsIndicators) { self.content }
            .fluidSmallScrollbars()
    }
}

extension View {
    func fluidSmallScrollbars() -> some View {
        modifier(FluidSmallScrollbars())
    }
}

extension NSScrollView {
    func useFluidScrollbarSize() {
        let scrollers = [self.verticalScroller, self.horizontalScroller].compactMap { $0 }
        let regularScrollers = scrollers.filter { $0.controlSize != .small }
        guard !regularScrollers.isEmpty else { return }
        for scroller in regularScrollers {
            scroller.controlSize = .small
        }
        self.tile()
    }
}

private struct FluidSmallScrollbars: ViewModifier {
    @State private var scope = ScrollbarScope()

    func body(content: Content) -> some View {
        content
            .background { ScrollbarMarker(scope: self.scope, isStart: true).allowsHitTesting(false) }
            .overlay { ScrollbarMarker(scope: self.scope, isStart: false).allowsHitTesting(false) }
    }
}

private final class ScrollbarScope {
    weak var start: NSView?

    func sizeScrollView(before end: NSView) {
        guard let start = self.start, let window = end.window, start.window === window else { return }

        // The markers bracket this SwiftUI control in the native view tree, even when
        // it is nested in another scroll view or alongside one in the same panel.
        var branch = end
        while let parent = branch.superview {
            let siblings = parent.subviews
            if let startIndex = siblings.firstIndex(where: { start.isDescendant(of: $0) }),
               let endIndex = siblings.firstIndex(of: branch), startIndex < endIndex
            {
                for sibling in siblings[(startIndex + 1)..<endIndex] {
                    if let scrollView = self.firstScrollView(in: sibling) {
                        scrollView.useFluidScrollbarSize()
                        return
                    }
                }
                return
            }
            branch = parent
        }
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap { self.firstScrollView(in: $0) }.first
    }
}

private struct ScrollbarMarker: NSViewRepresentable {
    let scope: ScrollbarScope
    let isStart: Bool

    func makeNSView(context _: Context) -> MarkerView {
        let view = MarkerView(frame: .zero)
        if self.isStart {
            self.scope.start = view
        } else {
            view.scope = self.scope
        }
        return view
    }

    func updateNSView(_ view: MarkerView, context _: Context) {
        view.scheduleSizing()
    }

    final class MarkerView: NSView {
        weak var scope: ScrollbarScope?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            self.scheduleSizing()
        }

        func scheduleSizing() {
            guard self.scope != nil, self.window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scope?.sizeScrollView(before: self)
            }
        }
    }
}
