import SwiftUI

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
