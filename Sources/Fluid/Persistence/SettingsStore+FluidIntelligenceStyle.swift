import Combine
import Foundation

/// The cleanup styles Fluid Intelligence's context models (Splash, Ripple) were trained on. The raw value is the
/// style line Fluid Intelligence sends with a dictation; Standard sends none.
nonisolated enum FluidIntelligenceStyle: String, CaseIterable, Identifiable, Sendable {
    case standard
    case lightTouch = "light cleanup"
    case prose = "fewer lists"
    case structured = "more lists and paragraphs"

    var id: String {
        self.rawValue
    }
}

extension SettingsStore {
    /// The Fluid Intelligence bridge reads this key on every dictation. Models not trained on styles ignore it.
    static let fluidIntelligenceStyleKey = "FluidIntelligenceDictationStyle"

    var fluidIntelligenceStyle: FluidIntelligenceStyle {
        get {
            UserDefaults.standard.string(forKey: Self.fluidIntelligenceStyleKey)
                .flatMap(FluidIntelligenceStyle.init(rawValue:)) ?? .standard
        }
        set {
            self.objectWillChange.send()
            if newValue == .standard {
                UserDefaults.standard.removeObject(forKey: Self.fluidIntelligenceStyleKey)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: Self.fluidIntelligenceStyleKey)
            }
        }
    }
}
