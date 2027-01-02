import Foundation

enum FluidIntelligenceInvitation {
    static let dismissedKey = "FluidIntelligenceInvitationDismissed"
    static let usedKey = "HasUsedFluidIntelligence"

    static func shouldShow(available: Bool, dismissed: Bool, hasUsed: Bool) -> Bool {
        available && !dismissed && !hasUsed
    }

    static func recordSuccess(output: String, defaults: UserDefaults) {
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        defaults.set(true, forKey: self.usedKey)
    }
}
