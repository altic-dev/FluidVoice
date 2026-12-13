import SwiftUI

/// Secondary actions share the same pill and respect the surrounding native control size.
struct FluidOutlinedButtonStyle: ButtonStyle {
    var height: CGFloat? = nil
    var fillsWidth = false
    var foreground: Color? = nil
    var emphasized = false

    @Environment(\.controlSize) var controlSize

    private var controlHeight: CGFloat {
        if let height { return height }
        switch self.controlSize {
        case .mini: return 26
        case .small: return 30
        case .large, .extraLarge: return 40
        default: return FluidButtonSize.small.controlHeight
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        FluidActionStyle(minimumHeight: self.controlHeight, fillsWidth: self.fillsWidth, emphasized: self.emphasized, tone: self.foreground)
            .makeBody(configuration: configuration)
    }
}

extension View {
    func fluidOutlinedButton() -> some View {
        self.buttonStyle(FluidOutlinedButtonStyle())
    }
}
