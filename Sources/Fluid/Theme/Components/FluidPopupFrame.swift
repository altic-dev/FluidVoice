import Combine
import SwiftUI

extension View {
    /// Shows `content` in its own pop-up window. It doesn't inherit this view's environment,
    /// so pass in the theme and objects it needs.
    func fluidPopup<Content: View>(
        isPresented: Binding<Bool>,
        dismissesOnOutsideClick: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        self.modifier(FluidPopupRegistration(isOpen: isPresented.wrappedValue))
            .background(FluidPopupPresenter(
                isPresented: isPresented,
                dismissesOnOutsideClick: dismissesOnOutsideClick,
                content: { AnyView(content()) }
            ))
    }

    func fluidPopup<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        let isPresented = Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )
        return self.fluidPopup(isPresented: isPresented) {
            if let value = item.wrappedValue {
                content(value).id(value.id)
            }
        }
    }
}

/// Counts the pop-ups that are open, so the main window can keep itself big enough for them.
/// The main window owns one and reads `isAnyOpen` for its minimum size.
@MainActor
final class FluidPopupPresence: ObservableObject {
    @Published private(set) var openCount = 0

    var isAnyOpen: Bool {
        self.openCount > 0
    }

    func opened() {
        self.openCount += 1
    }

    func closed() {
        self.openCount = max(0, self.openCount - 1)
    }
}

private struct FluidPopupPresenceKey: EnvironmentKey {
    static let defaultValue: FluidPopupPresence? = nil
}

extension EnvironmentValues {
    var fluidPopupPresence: FluidPopupPresence? {
        get { self[FluidPopupPresenceKey.self] }
        set { self[FluidPopupPresenceKey.self] = newValue }
    }
}

/// Reports one pop-up as open or closed exactly once per change, including when its presenter
/// leaves the screen while it is open.
private struct FluidPopupRegistration: ViewModifier {
    @Environment(\.fluidPopupPresence) private var presence
    @State private var isRegistered = false
    let isOpen: Bool

    func body(content: Content) -> some View {
        content
            .onAppear { self.sync(self.isOpen) }
            .onChange(of: self.isOpen) { _, isOpen in self.sync(isOpen) }
            .onDisappear { self.sync(false) }
    }

    private func sync(_ isOpen: Bool) {
        guard isOpen != self.isRegistered else { return }
        self.isRegistered = isOpen
        if isOpen { self.presence?.opened() } else { self.presence?.closed() }
    }
}
