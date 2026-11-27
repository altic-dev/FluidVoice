import SwiftUI

struct MeetingCalendarSettings: View {
    @ObservedObject private var settings = SettingsStore.shared
    @StateObject private var connection = MeetingCalendarConnection()
    @Environment(\.theme) private var theme

    var body: some View {
        FluidManagementGroup(title: "Calendar") {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Toggle("Connect Apple Calendar", isOn: Binding(
                    get: { self.connection.isConnected },
                    set: { isOn in
                        if isOn {
                            Task { await self.connection.connect() }
                        } else {
                            self.connection.disconnect()
                        }
                    }
                ))
                .toggleStyle(.switch)
                .disabled(self.connection.isConnecting)
                Text("Names recordings after the meeting you joined and suggests speaker names from the invite. Read on this Mac; FluidVoice never changes your calendar.")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if self.connection.access == .denied {
                Button("Open Calendar Privacy Settings") { self.connection.openPrivacySettings() }
                    .meetingGlassAction()
            }
            if self.connection.isConnected, !self.connection.calendars.isEmpty {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    ForEach(self.connection.calendars) { calendar in
                        Toggle("\(calendar.title) (\(calendar.accountTitle))", isOn: self.binding(for: calendar))
                    }
                }
            }
        }
        .task { await self.connection.refresh() }
    }

    private func binding(for calendar: MeetingCalendarSource) -> Binding<Bool> {
        Binding(
            get: { !self.settings.meetingCalendarDisabledIDs.contains(calendar.id) },
            set: { isOn in
                var disabled = self.settings.meetingCalendarDisabledIDs
                if isOn { disabled.remove(calendar.id) } else { disabled.insert(calendar.id) }
                self.settings.meetingCalendarDisabledIDs = disabled
            }
        )
    }
}
