import AppKit
import Combine
import SwiftUI

/// Apple Calendar access and the connect action, shared by Settings and the home page prompt.
@MainActor
final class MeetingCalendarConnection: ObservableObject {
    @Published private(set) var access: MeetingCalendarAccess = .notDetermined
    @Published private(set) var calendars: [MeetingCalendarSource] = []
    @Published private(set) var isConnecting = false
    @Published private(set) var hasLoaded = false

    private let provider: any MeetingCalendarProviding
    private let settings: SettingsStore

    init(provider: any MeetingCalendarProviding = EventKitMeetingCalendarProvider(), settings: SettingsStore = .shared) {
        self.provider = provider
        self.settings = settings
        // Reading the status is instant; waiting for `refresh` would show the switch off first.
        self.access = provider.access()
    }

    var isConnected: Bool {
        self.settings.meetingCalendarEnabled && self.access == .granted
    }

    func connect() async {
        guard !self.isConnecting else { return }
        self.isConnecting = true
        defer { self.isConnecting = false }
        let granted = (try? await self.provider.requestAccess()) ?? false
        self.settings.meetingCalendarEnabled = granted
        await self.refresh()
    }

    /// The user turned calendar matching on, but macOS no longer allows reading the calendar.
    var isBlockedByPermission: Bool {
        self.settings.meetingCalendarEnabled && self.access == .denied
    }

    /// Brings back the home page warning, even if it was dismissed before.
    func disconnect() {
        self.settings.meetingCalendarEnabled = false
        self.settings.meetingCalendarPromptDismissed = false
        self.objectWillChange.send()
    }

    func refresh() async {
        let provider = self.provider
        let snapshot = await Task.detached(priority: .utility) {
            (provider.access(), provider.calendars())
        }.value
        self.access = snapshot.0
        self.calendars = snapshot.1
        self.hasLoaded = true
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Shown while Apple Calendar is off or blocked. Dismissing lasts until the user next turns it off;
/// a calendar the user turned on but macOS blocks can't be dismissed.
struct MeetingCalendarConnectBanner: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject var connection: MeetingCalendarConnection
    @Environment(\.theme) private var theme

    static func isShown(connection: MeetingCalendarConnection, settings: SettingsStore = .shared) -> Bool {
        connection.hasLoaded && !connection.isConnected
            && (!settings.meetingCalendarPromptDismissed || connection.isBlockedByPermission)
    }

    var body: some View {
        if Self.isShown(connection: self.connection, settings: self.settings) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(self.theme.palette.warning)
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    Text("Apple Calendar isn't connected")
                        .font(self.theme.typography.bodyStrong)
                    Text(self.detail)
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if self.connection.access == .denied {
                        Button("Open Calendar Privacy Settings", systemImage: "arrow.up.right") {
                            self.connection.openPrivacySettings()
                        }
                        .meetingGlassAction()
                    } else {
                        Button("Connect Apple Calendar", systemImage: "calendar") {
                            Task { await self.connection.connect() }
                        }
                        .meetingGlassAction(prominent: true)
                        .disabled(self.connection.isConnecting)
                    }
                }
                Spacer(minLength: 0)
                if !self.connection.isBlockedByPermission {
                    Button {
                        self.settings.meetingCalendarPromptDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .meetingHoverFeedback()
                    .accessibilityLabel("Dismiss calendar prompt")
                }
            }
            .padding(self.theme.metrics.spacing.md)
            .fluidDropdownSurface()
            .accessibilityIdentifier("meeting-calendar-connect-banner")
        }
    }

    private var detail: String {
        if self.connection.access == .denied {
            return "Calendar access is off. Turn it on in Privacy settings."
        }
        return "Name meetings and speakers from your calendar."
    }
}
