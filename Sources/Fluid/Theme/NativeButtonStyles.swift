import SwiftUI

enum FluidInteractionVisuals {
    static let hoverScale: CGFloat = 1.01
    static let pressedScale: CGFloat = 0.97
    static let hoverAnimation: Animation = .spring(response: 0.18, dampingFraction: 0.78)
    static let pressedAnimation: Animation = .spring(response: 0.2, dampingFraction: 0.8)

    static func scale(isPressed: Bool, isHovered: Bool) -> CGFloat {
        if isPressed { return self.pressedScale }
        return isHovered ? self.hoverScale : 1
    }
}

enum FluidButtonRole {
    case primary
    case secondary
    case glass
    case compact
    case accent
    case destructive
    case inline
}

enum FluidButtonSize: Equatable {
    case compact
    case small
    case medium
    case large

    var controlHeight: CGFloat {
        switch self {
        case .compact:
            return 34
        case .small:
            return 32
        case .medium:
            return 36
        case .large:
            return 44
        }
    }

    var accentCompact: Bool {
        self == .small || self == .compact
    }
}

extension View {
    @ViewBuilder
    func fluidButton(
        _ role: FluidButtonRole,
        size: FluidButtonSize = .medium,
        isRecording: Bool = false
    ) -> some View {
        switch role {
        case .primary:
            self.buttonStyle(PremiumButtonStyle(isRecording: isRecording, height: size.controlHeight))
        case .secondary:
            self.buttonStyle(SecondaryButtonStyle(height: size.controlHeight))
        case .glass:
            self.buttonStyle(GlassButtonStyle(height: size.controlHeight))
        case .compact:
            self.buttonStyle(CompactButtonStyle(height: size.controlHeight))
        case .accent:
            self.buttonStyle(AccentButtonStyle(compact: size.accentCompact))
        case .destructive:
            self.buttonStyle(AccentButtonStyle(compact: size.accentCompact, tone: Color(nsColor: .systemRed)))
        case .inline:
            self.buttonStyle(InlineButtonStyle())
        }
    }

    func fluidCompactButton(
        size: FluidButtonSize = .compact,
        isReady: Bool = false,
        foreground: Color? = nil,
        borderColor: Color? = nil
    ) -> some View {
        self.buttonStyle(CompactButtonStyle(
            isReady: isReady,
            foreground: foreground,
            borderColor: borderColor,
            height: size.controlHeight
        ))
    }
}

struct GlassButtonStyle: ButtonStyle {
    var height: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(minimumHeight: self.height).makeBody(configuration: configuration)
    }
}

struct PremiumButtonStyle: ButtonStyle {
    var isRecording: Bool = false
    var height: CGFloat = FluidButtonSize.large.controlHeight

    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(role: .primary, size: .large, minimumHeight: self.height, fillsWidth: true, tone: self.isRecording ? .red : nil)
            .makeBody(configuration: configuration)
    }
}

// MARK: - Secondary Button

struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 42

    func makeBody(configuration: Configuration) -> some View {
        FluidOutlinedButtonStyle(height: self.height, fillsWidth: true).makeBody(configuration: configuration)
    }
}

// MARK: - Compact Button

struct CompactButtonStyle: ButtonStyle {
    var isReady: Bool = false
    var foreground: Color? = nil
    var borderColor: Color? = nil

    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        FluidOutlinedButtonStyle(
            height: self.height,
            foreground: self.foreground,
            emphasized: self.isReady || self.borderColor != nil
        )
        .makeBody(configuration: configuration)
    }
}

// MARK: - Accent Filled Button (Solid accent background)

struct AccentButtonStyle: ButtonStyle {
    var compact: Bool = false
    var tone: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(role: .primary, size: self.compact ? .regular : .large, tone: self.tone).makeBody(configuration: configuration)
    }
}

struct InlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(quiet: true).makeBody(configuration: configuration)
    }
}

// MARK: - Switches and sliders

extension View {
    func fluidSwitch() -> some View {
        self.toggleStyle(FluidSwitchToggleStyle())
    }

    func fluidSlider() -> some View {
        self.modifier(FluidSliderAppearance())
    }
}

private struct FluidSliderAppearance: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.tint(self.theme.look.switchOn)
    }
}

/// The system switch always draws a white knob, which disappears on the light track dark mode
/// needs for "on" to stand out, so the look draws its own.
struct FluidSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwitchBody(configuration: configuration)
    }

    private struct SwitchBody: View {
        @Environment(\.labelsVisibility) private var labelsVisibility
        let configuration: ToggleStyle.Configuration

        var body: some View {
            Button {
                self.configuration.isOn.toggle()
            } label: {
                HStack(spacing: 8) {
                    if self.labelsVisibility != .hidden {
                        self.configuration.label
                    }
                    FluidSwitchTrack(isOn: self.configuration.isOn)
                }
            }
            .buttonStyle(FluidSwitchButtonStyle())
            .accessibilityRepresentation {
                Toggle(isOn: self.configuration.$isOn) { self.configuration.label }
                    .toggleStyle(.switch)
            }
        }
    }
}

private struct FluidSwitchButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(self.isEnabled ? 1 : 0.5)
            .contentShape(Rectangle())
            .contentShape(.focusEffect, Capsule())
    }
}

private struct FluidSwitchTrack: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isOn: Bool

    var body: some View {
        let look = self.theme.look
        Capsule()
            .fill(self.isOn ? look.switchOn : look.switchOff)
            .frame(width: 32, height: 18)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(self.isOn ? look.switchOnKnob : look.switchOffKnob)
                    .frame(width: 14, height: 14)
                    .offset(x: self.isOn ? 16 : 2)
            }
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.isOn)
    }
}

struct GlassToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToggleBody(configuration: configuration)
    }

    private struct ToggleBody: View {
        @Environment(\.theme) private var theme
        let configuration: ToggleStyle.Configuration

        var body: some View {
            HStack {
                self.configuration.label
                    .foregroundStyle(self.theme.palette.primaryText)

                Spacer()

                Toggle("", isOn: self.configuration.$isOn)
                    .fluidSwitch()
                    .labelsHidden()
            }
        }
    }
}

// MARK: - Native Form Row Style

struct FormRowStyle: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let row = self.theme.metrics.formRow
        let shape = RoundedRectangle(cornerRadius: row.cornerRadius, style: .continuous)

        content
            .padding(.horizontal, row.horizontalPadding)
            .padding(.vertical, row.verticalPadding)
            .background(
                shape
                    .fill(self.theme.look.card.top)
                    .overlay(
                        shape.stroke(self.theme.look.edge, lineWidth: 1)
                    )
            )
    }
}

// MARK: - Searchable Picker Chrome

struct SearchablePickerControlChrome: ViewModifier {
    static let horizontalPadding: CGFloat = 12
    @Environment(\.theme) private var theme
    let width: CGFloat?
    let height: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(width: self.width, alignment: .leading)
            .frame(maxWidth: self.width == nil ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, self.height == nil ? 9 : 0)
            .frame(height: self.height)
            .fluidDropdownSurface()
    }
}

struct SearchablePickerSearchFieldChrome: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let picker = self.theme.metrics.pickerControl
        let shape = RoundedRectangle(cornerRadius: picker.cornerRadius, style: .continuous)

        content
            .padding(self.theme.metrics.spacing.sm)
            .background(
                shape
                    .fill(self.theme.palette.contentBackground)
                    .overlay(
                        shape.stroke(self.theme.palette.cardBorder.opacity(picker.searchBorderOpacity), lineWidth: 1)
                    )
            )
    }
}

extension View {
    func formRowStyle() -> some View {
        modifier(FormRowStyle())
    }

    func searchablePickerControlChrome(
        width: CGFloat? = nil,
        height: CGFloat? = nil
    ) -> some View {
        modifier(SearchablePickerControlChrome(
            width: width,
            height: height
        ))
    }

    func searchablePickerSearchFieldChrome() -> some View {
        modifier(SearchablePickerSearchFieldChrome())
    }

    func searchablePickerSelectedRowBackground(isSelected: Bool) -> some View {
        modifier(SearchablePickerSelectedRowBackground(isSelected: isSelected))
    }
}

private struct SearchablePickerSelectedRowBackground: ViewModifier {
    @Environment(\.theme) private var theme
    let isSelected: Bool

    func body(content: Content) -> some View {
        content.background(
            self.isSelected
                ? self.theme.palette.accent.opacity(self.theme.metrics.pickerControl.selectedRowOpacity)
                : Color.clear
        )
    }
}

// MARK: - Square Icon Button Style (no horizontal padding, fixed square)

struct SquareIconButtonStyle: ButtonStyle {
    var foreground: Color? = nil
    var borderColor: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(minimumHeight: 24, circular: true, emphasized: self.borderColor != nil, tone: self.foreground).makeBody(configuration: configuration)
    }
}
