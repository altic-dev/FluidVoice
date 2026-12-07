import SwiftUI
import UniformTypeIdentifiers

struct MeetingCalendarSettings: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var connection = MeetingCalendarConnection.shared
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var draggedCalendarID: String?
    @State private var isConfirmingDisconnect = false

    var body: some View {
        FluidManagementGroup(title: "Calendar") {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.lg) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    Text("Connect Apple Calendar")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.theme.palette.primaryText)
                    Text("Names recordings after the meeting you joined and suggests speaker names from the invite. Read on this Mac; FluidVoice never changes your calendar.")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Connect Apple Calendar", isOn: Binding(
                    get: { self.connection.isConnected },
                    set: { isOn in
                        if isOn {
                            Task { await self.connection.connect() }
                        } else {
                            self.isConfirmingDisconnect = true
                        }
                    }
                ))
                .labelsHidden()
                .fluidSwitch()
                .fixedSize()
                .disabled(self.connection.isConnecting)
            }
            if self.connection.access == .denied {
                Button("Open Calendar Privacy Settings") { self.connection.openPrivacySettings() }
                    .meetingGlassAction()
            }
            if self.connection.isConnected, !self.connection.calendars.isEmpty {
                self.calendarList
            }
        }
        .task { await self.connection.refresh() }
        .alert("Disconnect Apple Calendar?", isPresented: self.$isConfirmingDisconnect) {
            Button("Disconnect", role: .destructive) { self.connection.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("New recordings won't be named after your meetings or get speaker names from invites. Recordings already linked keep their meeting.")
        }
    }

    private var calendarList: some View {
        let calendars = self.rankedCalendars
        let allOff = calendars.allSatisfy { self.settings.meetingCalendarDisabledIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            VStack(spacing: 0) {
                ForEach(Array(calendars.enumerated()), id: \.element.id) { index, calendar in
                    if index > 0 {
                        Divider().opacity(0.55)
                    }
                    self.row(calendar, rank: index + 1, count: calendars.count)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(self.theme.palette.cardBackground.opacity(self.colorScheme == .light ? 0.72 : 0.52))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(self.theme.palette.cardBorder.opacity(0.7), lineWidth: 1)
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if allOff {
                Label("All calendars are off, so recordings won't be linked to meetings.", systemImage: "exclamationmark.triangle.fill")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Drag to reorder. When two meetings match the call equally, the calendar higher in this list wins.")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rankedCalendars: [MeetingCalendarSource] {
        MeetingCalendarSource.ranked(self.connection.calendars, order: self.settings.meetingCalendarOrder)
    }

    private func row(_ calendar: MeetingCalendarSource, rank: Int, count: Int) -> some View {
        let isOn = !self.settings.meetingCalendarDisabledIDs.contains(calendar.id)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.fluidSystem(size: 11, weight: .semibold))
                .foregroundStyle(self.theme.palette.tertiaryText.opacity(0.72))
                .frame(width: 18, height: 30)
                .contentShape(Rectangle())
                .onDrag {
                    self.draggedCalendarID = calendar.id
                    return NSItemProvider(object: calendar.id as NSString)
                }
                .accessibilityHidden(true)

            Text("\(rank).")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.theme.palette.secondaryText)
                .monospacedDigit()
                .frame(width: 22, alignment: .trailing)

            VStack(alignment: .leading, spacing: 1) {
                Text(calendar.title)
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(isOn ? self.theme.palette.primaryText : self.theme.palette.secondaryText)
                Text(calendar.accountTitle)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
            .lineLimit(1)
            .truncationMode(.middle)

            Spacer(minLength: 8)

            if !isOn {
                Text("Not matched")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize()
            }
            Toggle("Use \(calendar.title)", isOn: self.binding(for: calendar))
                .fluidSwitch()
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
        .onDrop(
            of: [UTType.plainText.identifier],
            delegate: CalendarOrderDropDelegate(
                targetID: calendar.id,
                draggedID: self.$draggedCalendarID,
                reorderAnimation: self.accessibilityReduceMotion ? nil : .easeInOut(duration: 0.16),
                ids: { self.rankedCalendars.map(\.id) },
                save: { self.settings.meetingCalendarOrder = $0 }
            )
        )
        .contextMenu {
            Button("Move Up") { self.move(calendar, by: -1) }
                .disabled(rank == 1)
            Button("Move Down") { self.move(calendar, by: 1) }
                .disabled(rank == count)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rank \(rank), \(calendar.title), \(calendar.accountTitle)")
        .accessibilityAction(named: "Move up") { self.move(calendar, by: -1) }
        .accessibilityAction(named: "Move down") { self.move(calendar, by: 1) }
    }

    private func move(_ calendar: MeetingCalendarSource, by offset: Int) {
        var ids = self.rankedCalendars.map(\.id)
        guard let index = ids.firstIndex(of: calendar.id), ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
        self.settings.meetingCalendarOrder = ids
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

/// Reorders live as the drag passes each row, like the microphone priority list.
private struct CalendarOrderDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggedID: String?
    let reorderAnimation: Animation?
    let ids: () -> [String]
    let save: ([String]) -> Void

    func validateDrop(info _: DropInfo) -> Bool {
        self.draggedID != nil
    }

    func dropEntered(info _: DropInfo) {
        guard let draggedID, draggedID != self.targetID else { return }
        var ids = self.ids()
        guard let source = ids.firstIndex(of: draggedID), let target = ids.firstIndex(of: self.targetID) else { return }
        ids.move(fromOffsets: IndexSet(integer: source), toOffset: target > source ? target + 1 : target)
        withAnimation(self.reorderAnimation) { self.save(ids) }
    }

    func dropUpdated(info _: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info _: DropInfo) -> Bool {
        self.draggedID = nil
        return true
    }
}
