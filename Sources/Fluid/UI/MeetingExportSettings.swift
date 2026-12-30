import SwiftUI

/// One row per app that meetings can be exported to. Each opens to its own options.
struct MeetingExportSettings: View {
    @Environment(\.theme) private var theme

    var body: some View {
        FluidManagementGroup(title: "Meeting export") {
            Text("Save meetings to other apps automatically.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            FluidHairline()
            MeetingObsidianSettings()
        }
    }
}
