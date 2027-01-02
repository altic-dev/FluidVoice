import AppKit
import Combine
import SwiftUI

/// Shared page geometry. Pane interiors and readable document columns retain their own layouts.
enum FluidPageLayout {
    static let inset: CGFloat = 20
    static let sectionSpacing: CGFloat = 20

    enum Width {
        case overview, standard, reading, form, expanding

        var maximum: CGFloat {
            switch self {
            case .expanding: .infinity
            case .overview: 1440
            case .standard: 1080
            case .reading: 880
            case .form: 720
            }
        }
    }
}

private struct FluidPageToolbarVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

/// A reference, so ending a prewarm doesn't invalidate the page that was just built.
@MainActor
final class FluidPagePrewarmState {
    private(set) var isPrewarming = false
    private var presentationActions: [() -> Void] = []

    func begin() {
        self.isPrewarming = true
    }

    /// A page shown mid-prewarm is already attached, so its appearance handlers won't run again.
    func end(presented: Bool) {
        guard self.isPrewarming else { return }
        self.isPrewarming = false
        let actions = self.presentationActions
        self.presentationActions = []
        if presented { actions.forEach { $0() } }
    }

    func whenPresented(_ action: @escaping () -> Void) {
        if self.isPrewarming {
            self.presentationActions.append(action)
        } else {
            action()
        }
    }
}

private struct FluidPagePrewarmStateKey: EnvironmentKey {
    static let defaultValue: FluidPagePrewarmState? = nil
}

private struct FluidPageToolbarPageKey: EnvironmentKey {
    static let defaultValue: SidebarItem? = nil
}

private struct FluidPageToolbarStoreKey: EnvironmentKey {
    static let defaultValue: FluidPageToolbarStore? = nil
}

extension EnvironmentValues {
    /// Set while a page is built ahead of its first visit; it must not start user-visible work.
    var fluidPagePrewarmState: FluidPagePrewarmState? {
        get { self[FluidPagePrewarmStateKey.self] }
        set { self[FluidPagePrewarmStateKey.self] = newValue }
    }

    var fluidPageToolbarPage: SidebarItem? {
        get { self[FluidPageToolbarPageKey.self] }
        set { self[FluidPageToolbarPageKey.self] = newValue }
    }

    var fluidPageToolbarStore: FluidPageToolbarStore? {
        get { self[FluidPageToolbarStoreKey.self] }
        set { self[FluidPageToolbarStoreKey.self] = newValue }
    }

    /// Hidden app content remains mounted behind Settings, but must not contribute actions.
    var fluidPageToolbarVisible: Bool {
        get { self[FluidPageToolbarVisibleKey.self] }
        set { self[FluidPageToolbarVisibleKey.self] = newValue }
    }
}

/// Cached pages sit in their own hosting views, whose `.toolbar` content can't reach the window.
/// Actions stay stored per page so the toolbar has them in the same update as a page switch.
@MainActor
final class FluidPageToolbarStore: ObservableObject {
    @Published private(set) var actions: [SidebarItem: AnyView] = [:]

    private var owners: [SidebarItem: UUID] = [:]

    func publish(_ actions: AnyView?, for page: SidebarItem, owner: UUID) {
        self.owners[page] = actions == nil ? nil : owner
        if actions != nil || self.actions[page] != nil {
            self.actions[page] = actions
        }
    }

    func scheduleRemoval(for page: SidebarItem, owner: UUID) {
        // dismantleNSView runs inside GraphHost.invalidate(). Publishing there
        // can reenter SwiftUI and abort the process with an exclusivity violation.
        DispatchQueue.main.async { [weak self] in
            // Reopening a page may already have installed a new anchor.
            guard let self, self.owners[page] == owner else { return }
            self.publish(nil, for: page, owner: owner)
        }
    }
}

struct FluidPageToolbarActions: View {
    @ObservedObject var store: FluidPageToolbarStore
    let page: SidebarItem

    var body: some View {
        self.store.actions[self.page]
    }
}

final class FluidPageToolbarAnchorView: NSView {
    private var owner = UUID()
    weak var store: FluidPageToolbarStore?
    var page: SidebarItem?
    var actions: AnyView?
    private var isSyncScheduled = false

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func detach() {
        if let page { self.store?.scheduleRemoval(for: page, owner: self.owner) }
        self.owner = UUID()
        // A queued sync may still run while AppKit retains the old view.
        self.store = nil
        self.page = nil
        self.actions = nil
    }

    /// Publishing during a SwiftUI update would mutate state that the toolbar is reading.
    func scheduleSync() {
        guard !self.isSyncScheduled else { return }
        self.isSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isSyncScheduled = false
            guard let page = self.page else { return }
            self.store?.publish(self.actions, for: page, owner: self.owner)
        }
    }
}

private struct FluidPageToolbarAnchor: NSViewRepresentable {
    let store: FluidPageToolbarStore?
    let page: SidebarItem?
    let actions: AnyView?

    func makeNSView(context _: Context) -> FluidPageToolbarAnchorView {
        FluidPageToolbarAnchorView()
    }

    func updateNSView(_ view: FluidPageToolbarAnchorView, context _: Context) {
        if view.page != self.page || view.store !== self.store {
            view.detach()
        }
        view.store = self.store
        view.page = self.page
        view.actions = self.actions
        view.scheduleSync()
    }

    static func dismantleNSView(_ view: FluidPageToolbarAnchorView, coordinator _: ()) {
        view.detach()
    }
}

private struct FluidPageActions<Actions: View>: ViewModifier {
    @Environment(\.fluidPageToolbarStore) private var store
    @Environment(\.fluidPageToolbarPage) private var page
    let enabled: Bool
    let actions: Actions

    func body(content: Content) -> some View {
        content.background(FluidPageToolbarAnchor(
            store: self.store,
            page: self.page,
            actions: self.enabled ? AnyView(
                self.actions
                    .buttonStyle(.automatic)
                    .labelStyle(FluidToolbarLabelStyle())
            ) : nil
        ))
    }
}

private struct FluidBackBar: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, FluidPageLayout.inset)
                .padding(.top, FluidPageLayout.inset)
                .padding(.bottom, self.theme.metrics.spacing.md)
            FluidHairline()
        }
    }
}

private struct FluidPagePresented: ViewModifier {
    @Environment(\.fluidPagePrewarmState) private var prewarmState
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onAppear {
            if let prewarmState {
                prewarmState.whenPresented(self.action)
            } else {
                self.action()
            }
        }
    }
}

/// Match symbol geometry without replacing native macOS toolbar chrome or interaction.
private struct FluidToolbarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.fluidToolbarIcon()
    }
}

extension View {
    func fluidToolbarIcon() -> some View {
        self.font(.fluidSystem(size: 17, weight: .medium))
            .imageScale(.medium)
            .frame(width: 22, height: 22)
    }

    /// A page narrower than the window sits in its middle, so every page shares one center line.
    func fluidPageContent(width: FluidPageLayout.Width = .expanding) -> some View {
        self.padding(FluidPageLayout.inset)
            .frame(maxWidth: width.maximum, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    /// Keeps a detail page's back button above its scrolling content, over a hairline.
    func fluidBackBar() -> some View {
        self.modifier(FluidBackBar())
    }

    func fluidPageActions<Actions: View>(enabled: Bool = true, @ViewBuilder actions: () -> Actions) -> some View {
        self.modifier(FluidPageActions(enabled: enabled, actions: actions()))
    }

    /// Like `onAppear`, but skipped during a prewarm unless the page is shown before it ends.
    func onFluidPagePresented(perform action: @escaping () -> Void) -> some View {
        self.modifier(FluidPagePresented(action: action))
    }
}
