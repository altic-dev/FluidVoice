import SwiftUI

// Shared list pieces: selectable rows, chips, status labels, metric tiles and fact rows.
// Screens pass content only; every color, fill and size lives here or in AppTheme, so a
// redesign changes this file instead of each screen.

enum FluidInteractionVisuals {
    static let hoverScale: CGFloat = 1.01
    static let hoverAnimation: Animation = .spring(response: 0.18, dampingFraction: 0.78)

    /// One source for hover, press and selection fills on rows and soft controls.
    static func fill(_ palette: AppTheme.Palette, isSelected: Bool = false, isHovered: Bool = false, isPressed: Bool = false) -> Color {
        if isPressed { return palette.primaryText.opacity(0.10) }
        if isSelected { return palette.primaryText.opacity(0.08) }
        return palette.primaryText.opacity(isHovered ? 0.045 : 0)
    }
}

/// A selectable row, tile or segment: hover, press and selected fills over the whole hit area.
struct FluidSelectableRowStyle: ButtonStyle {
    let isSelected: Bool
    /// Rounds the fill for tiles and segments; list rows keep square edges.
    var cornerRadius: CGFloat = 0
    /// Rows span their container; tiles and segments keep their own width.
    var fillsWidth = true

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, isSelected: self.isSelected, cornerRadius: self.cornerRadius, fillsWidth: self.fillsWidth)
    }

    private struct RowBody: View {
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false
        let configuration: Configuration
        let isSelected: Bool
        let cornerRadius: CGFloat
        let fillsWidth: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
            self.configuration.label
                .frame(maxWidth: self.fillsWidth ? .infinity : nil, alignment: .leading)
                .background(FluidInteractionVisuals.fill(
                    self.theme.palette,
                    isSelected: self.isSelected,
                    isHovered: self.isHovered && self.isEnabled,
                    isPressed: self.configuration.isPressed
                ), in: shape)
                .contentShape(shape)
                .contentShape(
                    .focusEffect,
                    self.cornerRadius > 0 ? AnyShape(shape) : AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous).inset(by: 3))
                )
                .onHover { self.isHovered = $0 }
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: self.isHovered)
        }
    }
}

extension View {
    /// A selectable row. The whole row takes clicks; the keyboard-focus ring is rounded and inset
    /// instead of square. Tiles and segments pass a corner radius and keep their own width.
    func fluidSelectableRow(isSelected: Bool, cornerRadius: CGFloat = 0, fillsWidth: Bool = true) -> some View {
        self.buttonStyle(FluidSelectableRowStyle(isSelected: isSelected, cornerRadius: cornerRadius, fillsWidth: fillsWidth))
    }
}

enum FluidChipStyle {
    /// Positive mark, e.g. a supported language.
    case highlight
    /// Plain label.
    case neutral
    /// Outlined tag, e.g. "Recommended".
    case outlined
    /// Dashed outline for a softer suggestion, e.g. "Try first".
    case dashed
    /// In the theme's accent, for the one fact a reader must not miss, e.g. "On device".
    case accent
}

struct FluidChip: View {
    @Environment(\.theme) private var theme
    let text: String
    var systemImage: String?
    var style: FluidChipStyle = .neutral
    /// What the remove button is called, when the chip shows more than its name.
    var removeTitle: String?
    /// Adds a small remove button after the text.
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage).font(.fluidSystem(size: 9, weight: .bold))
            }
            Text(self.text)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.fluidSystem(size: 8, weight: .bold))
                        .foregroundStyle(self.theme.look.tertiaryText)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -4)
                .help(self.removeTitle ?? "Remove \(self.text)")
                .accessibilityLabel(self.removeTitle ?? "Remove \(self.text)")
            }
        }
        .font(.fluidSystem(size: 11.5, weight: self.style == .highlight || self.style == .neutral ? .regular : .medium))
        .tracking(-0.1)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .foregroundStyle(self.foreground)
        .background(self.fill, in: Capsule())
        .overlay {
            if self.style == .outlined || self.style == .dashed {
                Capsule().strokeBorder(
                    self.theme.look.text.opacity(0.28),
                    style: StrokeStyle(lineWidth: 1, dash: self.style == .dashed ? [3, 2] : [])
                )
            }
        }
    }

    private var foreground: Color {
        switch self.style {
        case .highlight: self.theme.look.highlightText
        case .neutral: self.theme.look.secondaryText
        case .outlined, .dashed: self.theme.look.text
        case .accent: self.theme.palette.accent
        }
    }

    private var fill: Color {
        switch self.style {
        case .highlight: self.theme.look.highlightFill
        case .neutral: self.theme.look.quietFill
        case .outlined, .dashed: .clear
        case .accent: self.theme.palette.accent.opacity(0.14)
        }
    }
}

/// A short status that tells one item apart from its neighbours, e.g. "In use" on one row of a list.
struct FluidStatusLabel: View {
    @Environment(\.theme) private var theme
    let text: String

    var body: some View {
        Text(self.text)
            .fluidText(.label)
            .foregroundStyle(self.theme.look.highlightText)
            .lineLimit(1)
    }
}

/// A problem the user should know about or act on. The outlined triangle marks it, never a color.
struct FluidWarningLabel: View {
    @Environment(\.theme) private var theme
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Label(self.text, systemImage: "exclamationmark.triangle")
            .fluidText(.label)
            .foregroundStyle(self.theme.look.text)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One key of a keyboard shortcut. `isActive` marks it while the app listens for the key.
struct FluidKeycap: View {
    @Environment(\.theme) private var theme
    let text: String
    var isActive = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(self.text)
            .font(self.theme.typography.bodySmall.weight(.medium))
            .foregroundStyle(self.theme.look.text)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 22)
            .background(self.theme.look.text.opacity(self.isActive ? 0.2 : 0.1), in: shape)
            .overlay(shape.strokeBorder(self.theme.look.text.opacity(self.isActive ? 0.6 : 0.08), lineWidth: self.isActive ? 1 : 0.5))
    }
}

/// "Label ……… value" with a hairline above, for detail panels.
struct FluidFactRow<Value: View>: View {
    @Environment(\.theme) private var theme
    let label: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.md) {
            Text(self.label).foregroundStyle(self.theme.look.secondaryText)
            Spacer(minLength: self.theme.metrics.spacing.sm)
            self.value().multilineTextAlignment(.trailing).foregroundStyle(self.theme.look.text)
        }
        .fluidText(.body)
        .padding(.vertical, self.theme.metrics.spacing.sm)
        .overlay(alignment: .top) { FluidHairline() }
    }
}

extension FluidFactRow where Value == Text {
    init(label: String, value: String) {
        self.label = label
        self.value = { Text(value) }
    }
}

/// A full-width information band with an optional trailing action, placed under a header.
struct FluidNoticeBanner<Accessory: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let message: String
    var systemImage = "info.circle"
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
            Image(systemName: self.systemImage)
                .foregroundStyle(self.theme.look.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(self.title).fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
                Text(self.message)
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: self.theme.metrics.spacing.sm)
            self.accessory()
        }
        .padding(.horizontal, self.theme.metrics.spacing.xl)
        .padding(.vertical, self.theme.metrics.spacing.sm + 2)
        .background(self.theme.look.surface)
        .overlay(alignment: .bottom) { FluidHairline() }
    }
}

/// Wraps chips onto as many lines as they need.
struct FluidChipFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + self.spacing
                lineHeight = 0
            }
            x += size.width + self.spacing
            maxX = max(maxX, x - self.spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + self.spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + self.spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// A tab in a row of tabs: secondary text that lifts on hover, the selected one in full text with a line under it.
struct FluidTabButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TabBody(configuration: configuration, isSelected: self.isSelected)
    }

    private struct TabBody: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            let look = self.theme.look
            let highlighted = self.isEnabled && (self.isHovered || self.configuration.isPressed)
            self.configuration.label
                .fluidText(.rowTitle)
                .foregroundStyle(self.isSelected || highlighted ? look.text : look.secondaryText)
                .padding(.horizontal, self.theme.metrics.spacing.sm)
                .padding(.vertical, self.theme.metrics.spacing.xs)
                .background {
                    Capsule()
                        .fill(FluidInteractionVisuals.fill(self.theme.palette, isHovered: highlighted, isPressed: self.configuration.isPressed))
                        .allowsHitTesting(false)
                }
                .contentShape(Capsule())
                .padding(.bottom, self.theme.metrics.spacing.sm)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(look.text)
                        .frame(height: 2)
                        .opacity(self.isSelected ? 1 : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onHover { self.isHovered = $0 }
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        }
    }
}
