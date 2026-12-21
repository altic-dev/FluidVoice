import AppKit
import Combine
import EventKit
import SwiftUI

/// Apple Calendar access and the connect action, shared by Settings and the home page prompt.
@MainActor
final class MeetingCalendarConnection: ObservableObject {
    static let shared = MeetingCalendarConnection()
    private var refreshGeneration = 0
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
        self.refreshGeneration &+= 1
        let generation = self.refreshGeneration
        let provider = self.provider
        let snapshot = await Task.detached(priority: .utility) {
            (provider.access(), provider.calendars())
        }.value
        guard generation == self.refreshGeneration else { return }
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

    @State private var showsProviders = false

    static func isShown(connection: MeetingCalendarConnection, settings: SettingsStore = .shared) -> Bool {
        connection.hasLoaded && !connection.isConnected
            && (!settings.meetingCalendarPromptDismissed || connection.isBlockedByPermission)
    }

    var body: some View {
        if self.connection.isConnected {
            MeetingNextCalendarCard(excluded: self.settings.meetingCalendarDisabledIDs)
        } else if Self.isShown(connection: self.connection, settings: self.settings) {
            MeetingCalendarCard(title: "Next meeting", detail: "See your next meeting and match recordings to invites.") {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Button("Connect") { self.showsProviders = true }
                        .fluidGlassAction()
                        .accessibilityHint("Choose a calendar provider")
                    if !self.connection.isBlockedByPermission {
                        Button { self.settings.meetingCalendarPromptDismissed = true } label: {
                            Image(systemName: "xmark")
                        }
                        .fluidGlassAction(circular: true, quiet: true)
                        .accessibilityLabel("Dismiss calendar prompt")
                        .help("Dismiss calendar prompt")
                    }
                }
            }
            .accessibilityIdentifier("meeting-calendar-connect-banner")
            .sheet(isPresented: self.$showsProviders) {
                MeetingCalendarProviderSheet(connection: self.connection)
            }
        }
    }
}

struct MeetingCalendarProviderSheet: View {
    @ObservedObject var connection: MeetingCalendarConnection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var connectionFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack {
                Text("Connect a calendar")
                    .fluidText(.detailTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { self.dismiss() } label: { Image(systemName: "xmark") }
                    .fluidGlassAction(circular: true, quiet: true)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close calendar chooser")
                    .help("Close")
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text("Example meeting prompt")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                MeetingDetectionPromptExample()
            }

            FluidSettingsGroup {
                FluidSettingsRow(
                    title: "Apple Calendar",
                    icon: Image("AppleCalendar"),
                    description: self.connection.access == .denied ? "Allow calendar access in macOS Privacy settings." : nil,
                    error: self.connectionFailed ? "Couldn’t connect. Try again." : nil
                ) {
                    Button(self.appleActionTitle) { self.chooseApple() }
                        .fluidGlassAction(prominent: true)
                        .disabled(self.connection.isConnecting)
                        .accessibilityHint("Connect Apple Calendar on this Mac")
                }
                self.upcomingProvider("Google Calendar", icon: Image("GoogleCalendar"))
                self.upcomingProvider("Outlook", icon: Image("MicrosoftOutlook"))
            }
        }
        .frame(width: MeetingDetectionPromptController.panelSize.width)
        .padding(self.theme.metrics.spacing.xl)
        .fixedSize(horizontal: false, vertical: true)
        .background(self.theme.look.sheet)
    }

    private func upcomingProvider(_ name: String, icon: Image) -> some View {
        FluidSettingsRow(title: name, icon: icon) {
            Text("Coming soon").fluidText(.label).foregroundStyle(self.theme.look.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private var appleActionTitle: String {
        if self.connection.isConnecting { return "Connecting…" }
        return self.connection.access == .denied ? "Open Settings" : "Connect"
    }

    private func chooseApple() {
        self.connectionFailed = false
        if self.connection.access == .denied {
            self.connection.openPrivacySettings()
            return
        }
        Task {
            await self.connection.connect()
            if self.connection.isConnected {
                self.dismiss()
            } else {
                self.connectionFailed = self.connection.access != .denied
            }
        }
    }
}

/// Keep the EventKit store alive while this view is open to receive changes from Calendar.
private actor NextMeetingReader {
    private lazy var store = EKEventStore()

    func read(from now: Date, until end: Date, excluding ids: Set<String>) -> MeetingInviteSummary? {
        guard !Task.isCancelled else { return nil }
        return EventKitMeetingCalendarProvider.next(in: self.store, from: now, until: end, excluding: ids)
    }
}

private struct MeetingNextCalendarCard: View {
    let excluded: Set<String>
    @State private var reader = NextMeetingReader()
    @State private var invite: MeetingInviteSummary?
    @State private var loadedFor: Request?
    /// The day the card was last read, so "Tomorrow" turns into "Today" at midnight.
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var revision = 0

    private struct Request: Equatable {
        let excluded: Set<String>
        let revision: Int
    }

    var body: some View {
        MeetingNextMeetingContent(invite: self.invite, today: self.today, isLoading: self.loadedFor?.excluded != self.excluded)
            .onReceive(
                NotificationCenter.default.publisher(for: .EKEventStoreChanged)
                    .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                    .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            ) { _ in self.revision &+= 1 }
            .task(id: Request(excluded: self.excluded, revision: self.revision)) {
                let calendar = Calendar.current
                let now = Date()
                let day = calendar.startOfDay(for: now)
                guard let end = calendar.date(byAdding: .day, value: 7, to: day),
                      let midnight = calendar.date(byAdding: .day, value: 1, to: day) else { return }
                let next = await self.reader.read(from: now, until: end, excluding: self.excluded)
                guard !Task.isCancelled else { return }
                self.invite = next
                self.today = day
                self.loadedFor = Request(excluded: self.excluded, revision: self.revision)
                let nextChange = min(midnight, next?.start ?? midnight)
                do {
                    try await Task.sleep(for: .seconds(max(0, nextChange.timeIntervalSinceNow)))
                    try Task.checkCancellation()
                    self.revision &+= 1
                } catch {}
            }
    }
}

struct MeetingNextMeetingContent: View {
    let invite: MeetingInviteSummary?
    let today: Date
    let isLoading: Bool

    var body: some View {
        MeetingCalendarCard(title: self.title, detail: self.detail)
            .accessibilityElement(children: .combine)
    }

    private var title: String {
        if self.isLoading { return "Next meeting" }
        return self.invite?.title ?? "No upcoming meetings"
    }

    private var detail: String {
        if self.isLoading { return "Checking your calendar…" }
        guard let invite else { return "Nothing scheduled in the next seven days." }
        let time = (invite.start..<invite.end).formatted(date: .omitted, time: .shortened)
        return "Next meeting · \(Self.dayLabel(for: invite.start, today: self.today)), \(time)"
    }

    /// Meetings are at most six days away, so a weekday alone is never ambiguous.
    static func dayLabel(for date: Date, today: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: today) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
    }
}

/// Shaped like the meeting rows below it: a tile, a title, and one quiet line. Every state is the
/// same height, so the list doesn't jump when the calendar loads.
private struct MeetingCalendarCard<Accessory: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.theme) private var theme

    var body: some View {
        FluidSurfaceCard(padding: self.theme.metrics.spacing.md) {
            HStack(spacing: self.theme.metrics.spacing.md) {
                FluidGlyphTile(systemImage: "calendar", size: 36)
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    Text(self.title)
                        .fluidText(.rowTitle)
                        .foregroundStyle(self.theme.look.text)
                        .lineLimit(2)
                        .help(self.title)
                    Text(self.detail)
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                self.accessory()
            }
        }
    }
}

private extension MeetingCalendarCard where Accessory == EmptyView {
    init(title: String, detail: String) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}
