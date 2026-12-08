import SwiftUI

struct MeetingCalendarChip: View {
    let link: MeetingCalendarLink?
    let choices: [MeetingCalendarEvent]
    let onChoose: (MeetingCalendarEvent) -> Void
    let onDecline: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        if self.link != nil || !self.choices.isEmpty {
            Menu {
                ForEach(self.choices) { event in
                    Button(event.title) { self.onChoose(event) }
                }
                if self.link != nil {
                    Button("Not this meeting", role: .destructive, action: self.onDecline)
                }
            } label: {
                Label(self.title, systemImage: "calendar")
                    .font(self.theme.typography.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("meeting-calendar-chip")
        }
    }

    private var title: String {
        self.link?.event.title ?? "Which meeting is this?"
    }
}

/// The people on the linked invite, written as one quiet line under the meeting details.
/// Shortens to "+N more" when the names don't fit; the overflow opens the full list.
struct MeetingInviteeLine: View {
    let event: MeetingCalendarEvent

    @Environment(\.theme) private var theme
    @State private var isShowingAll = false

    var body: some View {
        let names = self.names
        if !names.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.xs) {
                Image(systemName: "person.2")
                    .foregroundStyle(self.theme.palette.tertiaryText)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    ForEach(Self.visibleCounts(total: names.count), id: \.self) { count in
                        self.line(names, showing: count)
                    }
                }
            }
            .font(self.theme.typography.caption)
            .foregroundStyle(self.theme.palette.secondaryText)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Invited: \(ListFormatter.localizedString(byJoining: names))")
            .accessibilityIdentifier("meeting-invitee-line")
        }
    }

    /// The organizer leads, as the invite lists them; you are left out.
    private var names: [String] {
        let others = self.event.otherAttendees
        return (others.filter(\.isOrganizer) + others.filter { !$0.isOrganizer }).map(\.displayName)
    }

    /// Every name first, then fewer names with a "+N more" link, down to the count alone.
    static func visibleCounts(total: Int) -> [Int] {
        [total] + [4, 3, 2, 1].filter { $0 < total } + (total > 1 ? [0] : [])
    }

    private func line(_ names: [String], showing count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.xs) {
            if count > 0 {
                Text(names.prefix(count).joined(separator: ", "))
                    .lineLimit(1)
                    .fixedSize()
            }
            if count < names.count {
                Button(count == 0 ? "\(names.count) invited" : "+\(names.count - count) more") {
                    self.isShowingAll = true
                }
                .buttonStyle(.plain)
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.primaryText)
                .fixedSize()
                .help("Show everyone invited")
                .fluidPopover(isPresented: self.$isShowingAll, arrowEdge: .bottom) {
                    self.fullList(names)
                }
            }
        }
    }

    private func fullList(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text("Invited")
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.secondaryText)
            ScrollView {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                        Text(name)
                            .font(self.theme.typography.bodySmall)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
        }
        .padding(self.theme.metrics.spacing.md)
        .frame(width: 240)
    }
}
