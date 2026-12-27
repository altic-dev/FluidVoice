import SwiftUI

extension View {
    /// While `label` is set, shows this view's own layout as gray blocks, so nothing moves when the
    /// real content arrives. VoiceOver reads only the label.
    @ViewBuilder
    func fluidPlaceholder(_ label: String?) -> some View {
        if let label {
            self.redacted(reason: .placeholder)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        } else {
            self
        }
    }
}
