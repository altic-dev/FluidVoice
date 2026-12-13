import SwiftUI

// Building blocks of the refined look (`AppTheme.Look`): the canvas and its sky, lit cards and
// keys, hairlines, page header and symbol tiles. Screens pass content only; colors, light and
// sizes come from the theme.

enum FluidActionRole {
    /// The one main action in a view.
    case primary
    /// Every other action.
    case secondary
}

enum FluidActionSize {
    /// Inside cards, rows and banners.
    case regular
    /// Pop-up and page footers.
    case large
}

/// Shared action geometry and feedback for buttons, action menus, and labels inside cards.
struct FluidActionStyle: ButtonStyle {
    var role: FluidActionRole = .secondary
    var size: FluidActionSize = .regular
    var minimumHeight: CGFloat?
    var circular = false
    var quiet = false
    var fillsWidth = false
    var emphasized = false
    var tone: Color?

    func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, style: self)
    }

    private struct ActionBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false
        let configuration: Configuration
        let style: FluidActionStyle

        var body: some View {
            let pressed = self.isEnabled && self.configuration.isPressed
            self.configuration.label
                .modifier(FluidActionPaint(style: self.style, isHovered: self.isEnabled && self.isHovered, isPressed: pressed, destructive: self.configuration.role == .destructive))
                .contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
                .scaleEffect(pressed && !self.reduceMotion ? 0.97 : 1)
                .opacity(self.isEnabled ? 1 : 0.4)
                .onHover { self.isHovered = $0 }
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: self.isHovered)
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
        }
    }
}

private struct FluidActionPaint: ViewModifier {
    @Environment(\.theme) private var theme
    let style: FluidActionStyle
    let isHovered: Bool
    let isPressed: Bool
    var destructive = false

    func body(content: Content) -> some View {
        let primary = self.style.role == .primary
        let action = primary ? self.theme.look.primaryAction : self.theme.look.secondaryAction
        let label = primary ? action.label : (self.style.tone ?? (self.destructive ? Color(nsColor: .systemRed) : action.label))
        let fill = primary ? (self.style.tone ?? action.body.top) : (self.style.emphasized ? self.theme.look.selection : action.body.top)
        let wash = action.label.opacity(self.isPressed ? 0.18 : self.isHovered ? 0.10 : 0)
        let large = self.style.size == .large
        let height = self.style.minimumHeight ?? (large ? FluidButtonSize.large.controlHeight : FluidButtonSize.small.controlHeight)
        content
            .font(.fluidSystem(size: large ? 14 : 13, weight: .medium))
            .tracking(-0.12)
            .lineLimit(1)
            .foregroundStyle(label)
            .padding(.horizontal, self.style.circular ? 0 : (large ? 18 : 14))
            .frame(minWidth: self.style.circular ? height : nil, maxWidth: self.style.fillsWidth ? .infinity : nil, minHeight: height)
            .background {
                Capsule().fill(self.style.quiet ? Color.clear : fill)
                    .overlay { Capsule().fill(wash) }
            }
    }
}

/// Whether the clickable card around a view is hovered or pressed.
struct FluidCardInteraction: Equatable {
    var isHovered = false
    var isPressed = false
}

private struct FluidCardInteractionKey: EnvironmentKey {
    static let defaultValue = FluidCardInteraction()
}

extension EnvironmentValues {
    var fluidCardInteraction: FluidCardInteraction {
        get { self[FluidCardInteractionKey.self] }
        set { self[FluidCardInteractionKey.self] = newValue }
    }
}

/// An action pill inside a clickable card. The whole card is the control, so the pill takes its
/// hover and press from the card instead of the pointer.
struct FluidActionLabel: View {
    @Environment(\.fluidCardInteraction) private var interaction
    let title: String
    var role: FluidActionRole = .secondary
    var size: FluidActionSize = .regular

    var body: some View {
        Text(self.title)
            .modifier(FluidActionPaint(style: FluidActionStyle(role: self.role, size: self.size), isHovered: self.interaction.isHovered, isPressed: self.interaction.isPressed))
            .accessibilityHidden(true)
    }
}

/// A whole card that is one button: the card surface with the shared hover and press fill over
/// all of it, a slight settle on press, and the keyboard-focus ring in the card's shape. Any
/// `FluidActionLabel` inside lights with it. Disabled cards show no hover. `isHighlighted` shows the
/// hover look without the pointer, for a card that marks keyboard focus that way.
struct FluidCardButtonStyle: ButtonStyle {
    var padding: CGFloat = 14
    var isHighlighted = false

    func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration, padding: self.padding, isHighlighted: self.isHighlighted)
    }

    private struct CardBody: View {
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false
        let configuration: Configuration
        let padding: CGFloat
        let isHighlighted: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius, style: .continuous)
            let interaction = FluidCardInteraction(
                isHovered: (self.isHovered || self.isHighlighted) && self.isEnabled,
                isPressed: self.configuration.isPressed && self.isEnabled
            )
            let wash = FluidInteractionVisuals.fill(self.theme.palette, isHovered: interaction.isHovered, isPressed: interaction.isPressed)
            self.configuration.label
                .environment(\.fluidCardInteraction, interaction)
                .padding(self.padding)
                .fluidLit(self.theme.look.card, in: shape, isPressed: interaction.isPressed, wash: wash)
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .scaleEffect(interaction.isPressed && !self.reduceMotion ? 0.99 : 1)
                .onHover { self.isHovered = $0 }
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: interaction.isHovered)
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.08), value: interaction.isPressed)
        }
    }
}

extension View {
    func fluidAction(_ role: FluidActionRole = .secondary, size: FluidActionSize = .regular) -> some View {
        self.buttonStyle(FluidActionStyle(role: role, size: size))
    }

    /// Makes a whole card one button. Put a `FluidActionLabel` inside to name the action.
    func fluidCardButton(padding: CGFloat = 14, isHighlighted: Bool = false) -> some View {
        self.buttonStyle(FluidCardButtonStyle(padding: padding, isHighlighted: isHighlighted))
    }

    /// Paints the shared page background, including under the toolbar.
    func fluidCanvas() -> some View {
        self.modifier(FluidCanvas())
    }

    /// The one card a page leads with: a thin accent outline with a faint glow just outside it.
    /// `dash` follows a dashed edge such as a drop zone; `isEmphasized` brightens it while that
    /// card is being acted on (a file dragged over it); `isField` keeps it flat on a search box or
    /// text field. Off when `isOn` is false.
    func fluidLeadGlow(
        cornerRadius: CGFloat = FluidSurfaceCard<EmptyView>.cornerRadius,
        dash: [CGFloat] = [],
        isEmphasized: Bool = false,
        isField: Bool = false,
        isOn: Bool = true
    ) -> some View {
        self.modifier(FluidLeadGlow(cornerRadius: cornerRadius, dash: dash, isEmphasized: isEmphasized, isField: isField, isOn: isOn))
    }

    /// A two-tone fill lit from above with a brighter top edge and a shadow, behind this view.
    /// `wash` tints the fill for hover or press without touching the content.
    func fluidLit<S: InsettableShape>(
        _ lit: AppTheme.Look.Lit,
        in shape: S,
        isPressed: Bool = false,
        wash: Color = .clear
    ) -> some View {
        self.modifier(FluidLitBackground(lit: lit, shape: shape, isPressed: isPressed, wash: wash))
    }
}

private struct FluidLitBackground<S: InsettableShape>: ViewModifier {
    let lit: AppTheme.Look.Lit
    let shape: S
    let isPressed: Bool
    let wash: Color

    func body(content: Content) -> some View {
        content
            .background {
                self.shape
                    .fill(LinearGradient(colors: [self.lit.top, self.lit.bottom], startPoint: .top, endPoint: .bottom))
                    .overlay(self.shape.fill(self.wash))
                    .shadow(color: self.isPressed ? .clear : self.lit.shadow, radius: self.lit.shadowRadius, y: self.lit.shadowY)
            }
            .overlay {
                self.shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [self.isPressed ? self.lit.edgeBottom : self.lit.edgeTop, self.lit.edgeBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

private struct FluidLeadGlow: ViewModifier {
    @Environment(\.theme) private var theme
    let cornerRadius: CGFloat
    let dash: [CGFloat]
    let isEmphasized: Bool
    let isField: Bool
    let isOn: Bool

    func body(content: Content) -> some View {
        let accent = self.theme.palette.accent
        let glow = self.isField ? self.theme.look.fieldGlow : self.theme.look.glow
        let rim = self.isEmphasized ? 1 : glow.rim
        let halo = self.isEmphasized ? min(1, glow.halo * 1.6) : glow.halo
        let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
        let line = StrokeStyle(lineWidth: glow.width, dash: self.dash)
        content
            .background {
                if self.isOn {
                    shape.stroke(accent.opacity(halo), style: StrokeStyle(lineWidth: 2, dash: self.dash))
                        .blur(radius: glow.spread)
                        // The mask reaches past the card so the blur is never cut off.
                        .mask { Rectangle().fill(Self.fade(Color.white, glow.haloFade)).padding(-glow.spread * 3) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if self.isOn {
                    ZStack {
                        shape.strokeBorder(Self.fade(accent.opacity(rim), glow.rimFade), style: line)
                        if glow.shine > 0 {
                            shape.strokeBorder(Self.fade(Color.white.opacity(glow.shine), AppTheme.Look.Glow.shineFade), style: line)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    /// `color` down the card, at each stop's share of its strength.
    private static func fade(_ color: Color, _ stops: [AppTheme.Look.Glow.Stop]) -> LinearGradient {
        LinearGradient(
            stops: stops.map { Gradient.Stop(color: color.opacity($0.share), location: $0.at) },
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct FluidCanvas: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            self.theme.look.canvas.ignoresSafeArea().allowsHitTesting(false)
        }
    }
}

struct FluidSurfaceCard<Content: View>: View {
    static var cornerRadius: CGFloat {
        14
    }

    /// Inner padding of an ordinary card; rows inside a padding-less card inset by the same amount.
    static var standardPadding: CGFloat {
        14
    }

    @Environment(\.theme) private var theme
    var padding: CGFloat = Self.standardPadding
    @ViewBuilder let content: () -> Content

    var body: some View {
        self.content()
            .padding(self.padding)
            .fluidLit(
                self.theme.look.card,
                in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            )
    }
}

/// A neutral progress track. Callers name the measurement for accessibility.
struct FluidProgressBar: View {
    @Environment(\.theme) private var theme
    let fraction: Double
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            let filled = geometry.size.width * min(1, max(0, self.fraction.isFinite ? self.fraction : 0))
            Capsule()
                .fill(self.theme.look.quietFill)
                .overlay(alignment: .leading) {
                    Capsule().fill(self.theme.look.data).frame(width: filled)
                }
        }
        .frame(height: self.height)
    }
}

/// A one-point line between rows or sections.
struct FluidHairline: View {
    @Environment(\.theme) private var theme
    var axis: Axis = .horizontal

    var body: some View {
        Rectangle()
            .fill(self.theme.look.divider)
            .frame(width: self.axis == .vertical ? 1 : nil, height: self.axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}

/// A search box inside a page or list: a quiet grey field with a clear button once there is text.
/// Keyboard focus shows as the field chrome's edge, not the system ring.
struct FluidSearchField: View {
    @Environment(\.theme) private var theme
    @Binding var text: String
    let placeholder: String
    /// Spoken instead of the placeholder when the placeholder alone is too short.
    var accessibilityLabel: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        let look = self.theme.look
        HStack(spacing: self.theme.metrics.spacing.xs + 2) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(look.tertiaryText)
                .accessibilityHidden(true)
            TextField(self.placeholder, text: self.$text)
                .textFieldStyle(.plain)
                .foregroundStyle(look.text)
                .focused(self.$isFocused)
                .accessibilityLabel(self.accessibilityLabel ?? self.placeholder)
            if !self.text.isEmpty {
                Button { self.text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .fluidGlassAction(circular: true, quiet: true)
                .accessibilityLabel("Clear search")
            }
        }
        .fluidText(.body)
        .padding(.leading, self.theme.metrics.spacing.sm + 2)
        .frame(height: 32)
        .fluidFieldChrome(isFocused: self.isFocused, padding: 0)
    }
}

/// The row right above a list: search on the left, the page's actions on the right. The toolbar
/// already names the page, so the row never repeats the name; the count lives in the search box.
struct FluidListHeader<Actions: View>: View {
    @Environment(\.theme) private var theme
    @Binding var searchText: String
    /// How many items the list holds before searching.
    let total: Int
    let itemName: String
    let itemsName: String
    var searchAccessibilityLabel: String?
    /// The search box is where this page starts, so it carries the page's one glow.
    var searchLeads = false
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            // Nothing to search in an empty list.
            if !self.isEmpty {
                FluidSearchField(text: self.$searchText, placeholder: self.placeholder, accessibilityLabel: self.searchAccessibilityLabel)
                    .fluidLeadGlow(cornerRadius: self.theme.metrics.corners.md, isField: true, isOn: self.searchLeads)
            } else {
                Spacer(minLength: 0)
            }
            self.actions()
                .fixedSize()
        }
        // A hidden search box must not keep filtering the next items to arrive.
        .onChange(of: self.isEmpty) { _, isEmpty in
            if isEmpty { self.searchText = "" }
        }
    }

    private var isEmpty: Bool {
        self.total < 1
    }

    private var placeholder: String {
        guard !self.isEmpty else { return "Search \(self.itemsName)" }
        return "Search \(self.total.formatted()) \(self.total == 1 ? self.itemName : self.itemsName)"
    }
}

/// A row inside a card that opens another page: its name, one line about it, and a chevron.
/// The whole row is the button. Stack rows in `FluidSurfaceCard(padding: 0)` with
/// `FluidNavigationRow.separator()` between them.
struct FluidNavigationRow: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String
    let action: () -> Void

    /// Rows inset like an ordinary card, so their text lines up with the cards beside them.
    private static var inset: CGFloat {
        FluidSurfaceCard<EmptyView>.standardPadding
    }

    /// Starts and ends where the rows' text does.
    static func separator() -> some View {
        FluidHairline().padding(.horizontal, self.inset)
    }

    var body: some View {
        let spacing = self.theme.metrics.spacing
        Button(action: self.action) {
            HStack(spacing: spacing.md) {
                VStack(alignment: .leading, spacing: spacing.xs) {
                    Text(self.title)
                        .fluidText(.rowTitle)
                        .foregroundStyle(self.theme.look.text)
                        .lineLimit(1)
                    Text(self.detail)
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.tertiaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Self.inset)
            .padding(.vertical, spacing.lg)
            .contentShape(Rectangle())
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius)
        .accessibilityHint(self.detail)
    }
}

/// The look's input surface with a neutral keyboard-focus border.
private struct FluidFieldChrome: ViewModifier {
    @Environment(\.theme) private var theme
    let isFocused: Bool
    let padding: CGFloat?

    func body(content: Content) -> some View {
        let look = self.theme.look
        let shape = RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
        content
            .padding(self.padding ?? self.theme.metrics.spacing.md)
            .background(look.field, in: shape)
            .overlay(shape.strokeBorder(self.isFocused ? look.tertiaryText : look.fieldEdge, lineWidth: 1).allowsHitTesting(false))
    }
}

extension View {
    /// A page that scrolls its own list: the list sits on a card, the same surface as the cards on
    /// Speech & AI, capped at `width` and centered, with the page color around it.
    func fluidPageColumn(_ width: FluidPageLayout.Width) -> some View {
        self.modifier(FluidPageColumn(width: width))
    }
}

private struct FluidPageColumn: ViewModifier {
    @Environment(\.theme) private var theme
    let width: FluidPageLayout.Width

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FluidSurfaceCard<EmptyView>.cornerRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Rows and their hover fills scroll under the card's rounded corners, not past them.
            .clipShape(shape)
            .fluidLit(self.theme.look.card, in: shape)
            .frame(maxWidth: self.width.maximum)
            .padding(FluidPageLayout.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension View {
    /// Puts a text field or editor on the look's input surface. `padding` defaults to the
    /// theme's medium spacing; pass 0 when the content lays out its own insets.
    func fluidFieldChrome(isFocused: Bool, padding: CGFloat? = nil) -> some View {
        self.modifier(FluidFieldChrome(isFocused: isFocused, padding: padding))
    }
}

/// A symbol on a neutral rounded tile.
struct FluidGlyphTile: View {
    @Environment(\.theme) private var theme
    let systemImage: String
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: self.systemImage)
            .font(.fluidSystem(size: self.size * 0.48, weight: .medium))
            .foregroundStyle(self.theme.look.tileGlyph)
            .frame(width: self.size, height: self.size)
            .background(self.theme.look.quietFill, in: RoundedRectangle(cornerRadius: self.size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Page headline, optionally with one line under it. The toolbar already shows the page name,
/// so the headline is a sentence about the page, like the Dashboard greeting, never the name again.
struct FluidPageHeader: View {
    @Environment(\.theme) private var theme
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(self.title)
                .fluidText(.pageTitle)
                .foregroundStyle(self.theme.look.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .fluidText(.subtitle)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
        }
    }
}

extension View {
    /// A sheet opens with nothing focused, as `fluidPopover` does. With keyboard navigation on, AppKit
    /// would otherwise ring the first button in the system accent color; Tab still moves focus in.
    func fluidOpensWithoutFocus() -> some View {
        self.background(FluidInitialFocusClearer())
    }
}

private struct FluidInitialFocusClearer: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        ClearingView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    final class ClearingView: NSView {
        private var keyObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            self.stopObserving()
            guard let window = self.window else { return }
            if window.isKeyWindow {
                Self.clearFocus(in: window)
                return
            }
            // A sheet becomes key after it joins its window; AppKit picks the first control then.
            self.keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.stopObserving()
                    Self.clearFocus(in: window)
                }
            }
        }

        override func removeFromSuperview() {
            self.stopObserving()
            super.removeFromSuperview()
        }

        private func stopObserving() {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            self.keyObserver = nil
        }

        /// A text field keeps focus so typing works at once; anything else gives it up.
        private static func clearFocus(in window: NSWindow) {
            DispatchQueue.main.async { [weak window] in
                guard let window, !(window.firstResponder is NSText), !(window.firstResponder is NSTextField) else { return }
                window.makeFirstResponder(nil)
            }
        }
    }
}
