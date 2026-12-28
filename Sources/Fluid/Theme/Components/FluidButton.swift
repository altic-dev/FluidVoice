import SwiftUI

// The app's one button. Pick a role for what it does and a size for where it sits; colors, height,
// hover, press, disabled and keyboard focus come from here and `AppTheme.Look`.

enum FluidActionRole {
    /// The one main action in a view.
    case primary
    /// Every other action.
    case secondary
    /// Deletes, resets or stops something: a secondary button with a red label. `Button(role: .destructive)`
    /// gets it without asking.
    case destructive
}

enum FluidActionSize {
    /// Inside cards, rows and banners.
    case regular
    /// Pop-up and page footers.
    case large
    /// A symbol alone, in a circle as tall as a regular button.
    case icon
    /// A symbol inside a chip.
    case chipIcon

    var height: CGFloat {
        switch self {
        case .regular, .icon: 32
        case .large: 44
        case .chipIcon: 16
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular, .icon: 13
        case .large: 14
        case .chipIcon: 8
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: 14
        case .large: 18
        case .icon, .chipIcon: 0
        }
    }
}

struct FluidActionStyle: ButtonStyle {
    var role: FluidActionRole = .secondary
    var size: FluidActionSize = .regular
    /// No fill until hovered. Ignored on a primary button.
    var quiet = false
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, style: self)
    }

    private struct ActionBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false
        let configuration: Configuration
        let style: FluidActionStyle

        private var resolvedStyle: FluidActionStyle {
            guard self.style.role == .secondary, self.configuration.role == .destructive else { return self.style }
            var style = self.style
            style.role = .destructive
            return style
        }

        var body: some View {
            let pressed = self.isEnabled && self.configuration.isPressed
            self.configuration.label
                .modifier(FluidActionPaint(style: self.resolvedStyle, isHovered: self.isEnabled && self.isHovered, isPressed: pressed))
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

    func body(content: Content) -> some View {
        let look = self.theme.look
        let isPrimary = self.style.role == .primary
        let action = isPrimary ? look.primaryAction : look.secondaryAction
        let size = self.style.size
        let wash = action.label.opacity(self.isPressed ? 0.18 : self.isHovered ? 0.10 : 0)
        content
            .font(.fluidSystem(size: size.fontSize, weight: .medium))
            .tracking(-0.12)
            .lineLimit(1)
            .foregroundStyle(self.style.role == .destructive ? look.destructive : action.label)
            .padding(.horizontal, size.horizontalPadding)
            .frame(minWidth: size.horizontalPadding == 0 ? size.height : nil, maxWidth: self.style.fillsWidth ? .infinity : nil, minHeight: size.height)
            .background {
                Capsule().fill(self.style.quiet && !isPrimary ? Color.clear : action.body.top)
                    .overlay { Capsule().fill(wash) }
            }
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

/// The one way to close a pop-up, panel or notice.
struct FluidCloseButton: View {
    var title = "Close"
    var size = FluidActionSize.icon
    let action: () -> Void

    var body: some View {
        Button(action: self.action) {
            Image(systemName: "xmark")
        }
        .fluidAction(size: self.size, quiet: true)
        .help(self.title)
        .accessibilityLabel(self.title)
    }
}

/// The label of a copy button. It turns into a tick once copied and keeps its width while it does.
struct FluidCopyLabel: View {
    var title: String?
    let isCopied: Bool

    var body: some View {
        ZStack {
            self.label(self.title, symbol: "doc.on.doc").opacity(self.isCopied ? 0 : 1)
            self.label(self.title == nil ? nil : "Copied", symbol: "checkmark").opacity(self.isCopied ? 1 : 0)
        }
    }

    @ViewBuilder
    private func label(_ title: String?, symbol: String) -> some View {
        if let title {
            Label(title, systemImage: symbol)
        } else {
            Image(systemName: symbol)
        }
    }
}

/// Copies something and shows a tick for a moment. Without a title it is an icon button.
struct FluidCopyButton: View {
    /// What gets copied, for the tooltip and VoiceOver.
    let help: String
    var title: String?
    var size = FluidActionSize.regular
    var quiet = false
    /// Returns whether the clipboard took it.
    let copy: () -> Bool
    @State private var isCopied = false
    @State private var copyCount = 0

    var body: some View {
        Button {
            self.isCopied = self.copy()
            self.copyCount += 1
        } label: {
            FluidCopyLabel(title: self.title, isCopied: self.isCopied)
        }
        .fluidAction(size: self.title == nil ? .icon : self.size, quiet: self.quiet)
        .help(self.isCopied ? "Copied" : self.help)
        .accessibilityLabel(self.isCopied ? "Copied" : self.help)
        .task(id: self.copyCount) {
            guard self.isCopied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self.isCopied = false
        }
    }
}

extension View {
    /// Styles a button or a button-style menu. The label keeps its full width next to longer text;
    /// `fillsWidth` stretches it across its container instead.
    func fluidAction(
        _ role: FluidActionRole = .secondary,
        size: FluidActionSize = .regular,
        quiet: Bool = false,
        fillsWidth: Bool = false
    ) -> some View {
        self.buttonStyle(FluidActionStyle(role: role, size: size, quiet: quiet, fillsWidth: fillsWidth))
            .fixedSize(horizontal: !fillsWidth, vertical: false)
    }

    /// A menu that looks like a secondary button.
    func fluidActionMenu(size: FluidActionSize = .regular) -> some View {
        self.menuStyle(.button)
            .menuIndicator(.hidden)
            .fluidAction(size: size)
    }
}
