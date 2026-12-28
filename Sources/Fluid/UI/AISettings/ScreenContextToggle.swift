import SwiftUI

/// The on-screen context switch, on the card of a model trained to read the screen.
struct ScreenContextToggle: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Toggle("On-screen context", isOn: Binding(
            get: { self.settings.dictationScreenContextEnabled },
            set: { self.settings.dictationScreenContextEnabled = $0 }
        ))
        .fluidSwitch()
        .fluidText(.label)
    }
}
