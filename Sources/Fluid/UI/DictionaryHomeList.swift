import SwiftUI

struct DictionaryHomeActions {
    let addWord: () -> Void
    let edit: (SettingsStore.CustomDictionaryEntry) -> Void
    let delete: (SettingsStore.CustomDictionaryEntry) -> Void
    let importDictionary: () -> Void
    let exportDictionary: () -> Void
    let openCustomWords: () -> Void
}

/// The dictionary landing page: saved words at a glance, with adding a word one click away.
struct DictionaryHomeList<CustomWords: View>: View {
    let entries: [SettingsStore.CustomDictionaryEntry]
    let notice: String?
    let actions: DictionaryHomeActions
    @Binding var isCustomWordsPresented: Bool
    @ViewBuilder let customWords: () -> CustomWords

    @State private var searchText = ""
    @State private var pendingDeletion: SettingsStore.CustomDictionaryEntry?
    @State private var isMoreMenuPresented = false
    @State private var isScrolling = false

    @Environment(\.theme) private var theme

    /// Row highlights extend past the text so it lines up with the header.
    private var rowOutset: CGFloat {
        self.theme.metrics.spacing.md
    }

    private var filteredEntries: [SettingsStore.CustomDictionaryEntry] {
        let query = self.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? self.entries : self.entries.filter { entry in
            entry.replacement.localizedCaseInsensitiveContains(query) ||
                entry.triggers.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return matches.sorted { $0.replacement.localizedCaseInsensitiveCompare($1.replacement) == .orderedAscending }
    }

    private var groupedEntries: [(key: String, entries: [SettingsStore.CustomDictionaryEntry])] {
        var order: [String] = []
        var buckets: [String: [SettingsStore.CustomDictionaryEntry]] = [:]
        for entry in self.filteredEntries {
            let key = Self.sectionKey(for: entry.replacement)
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)
            }
            buckets[key]?.append(entry)
        }
        return order.map { (key: $0, entries: buckets[$0] ?? []) }
    }

    private static func sectionKey(for word: String) -> String {
        guard let first = word.trimmingCharacters(in: .whitespacesAndNewlines).first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    var body: some View {
        VStack(spacing: 0) {
            self.header
            self.content
        }
        .frame(maxWidth: FluidPageLayout.Width.reading.maximum)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .fluidCanvas()
        .alert("Remove word?", isPresented: Binding(
            get: { self.pendingDeletion != nil },
            set: { if !$0 { self.pendingDeletion = nil } }
        )) {
            Button("Cancel", role: .cancel) { self.pendingDeletion = nil }
            Button("Remove", role: .destructive) {
                if let entry = self.pendingDeletion { self.actions.delete(entry) }
                self.pendingDeletion = nil
            }
        } message: {
            Text("This removes the saved corrections and pronunciation for this word.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            self.titleRow
            Text("FluidVoice fixes these words in dictation and finished meeting transcripts.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !self.entries.isEmpty {
                self.searchField
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, FluidPageLayout.inset)
        .padding(.top, FluidPageLayout.inset)
        .padding(.bottom, self.theme.metrics.spacing.md)
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.sm) {
            Text("\(self.entries.count) saved \(self.entries.count == 1 ? "word" : "words")")
                .fluidText(.groupTitle)
                .foregroundStyle(self.theme.look.text)
            Spacer()
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Button(action: self.actions.addWord) {
                    Label("Add word", systemImage: "plus")
                }
                .fluidAction(.primary)

                Button("More") { self.isMoreMenuPresented.toggle() }
                    .fluidAction()
                    .accessibilityLabel("More dictionary actions")
                    .help("Import, export, and advanced options")
                    .popover(isPresented: self.$isMoreMenuPresented, arrowEdge: .bottom) {
                        self.moreMenu
                    }
            }
            .fixedSize()
            // Anchored apart from the More button so the two popovers never compete for one anchor.
            .popover(isPresented: self.$isCustomWordsPresented, arrowEdge: .bottom) {
                self.customWords()
            }
        }
    }

    private var moreMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            DictionaryMenuItem(title: "Import…", systemImage: "square.and.arrow.down") {
                self.runFromMoreMenu(self.actions.importDictionary)
            }
            DictionaryMenuItem(title: "Export…", systemImage: "square.and.arrow.up") {
                self.runFromMoreMenu(self.actions.exportDictionary)
            }
            .disabled(self.entries.isEmpty)
            Divider().padding(.vertical, 4)
            DictionaryMenuItem(title: "Custom Words (Advanced)…", systemImage: "slider.horizontal.3") {
                self.runFromMoreMenu(self.actions.openCustomWords)
            }
        }
        .padding(6)
        .frame(minWidth: 240)
    }

    /// Waits for the menu popover to close so the next sheet, panel, or popover can present.
    private func runFromMoreMenu(_ action: @escaping () -> Void) {
        self.isMoreMenuPresented = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            action()
        }
    }

    private var searchField: some View {
        FluidSearchField(text: self.$searchText, placeholder: "Search words")
    }

    @ViewBuilder
    private var content: some View {
        if self.entries.isEmpty {
            ContentUnavailableView {
                Label("No words yet", systemImage: "character.book.closed")
            } description: {
                Text("Add names, brands, and jargon FluidVoice gets wrong. Say each one a few times and it learns how you pronounce it.")
            } actions: {
                Button(action: self.actions.addWord) {
                    Label("Add your first word", systemImage: "plus")
                }
                .fluidAction(.primary)
            }
            .frame(maxHeight: .infinity)
        } else {
            let groups = self.groupedEntries
            if groups.isEmpty {
                ContentUnavailableView.search(text: self.searchText)
                    .frame(maxHeight: .infinity)
            } else {
                self.entryList(groups)
            }
        }
    }

    private func entryList(_ groups: [(key: String, entries: [SettingsStore.CustomDictionaryEntry])]) -> some View {
        FluidScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(groups, id: \.key) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            self.row(for: entry)
                        }
                    } header: {
                        Text(group.key)
                            .font(self.theme.typography.caption)
                            .foregroundStyle(self.theme.palette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, self.rowOutset)
                            .padding(.top, self.theme.metrics.spacing.lg)
                            .padding(.bottom, self.theme.metrics.spacing.xs)
                    }
                }
            }
            .padding(.horizontal, FluidPageLayout.inset - self.rowOutset)
            .padding(.bottom, FluidPageLayout.inset)
            // Rows sliding under a still cursor would otherwise re-run hover and hit-testing every frame.
            .allowsHitTesting(!self.isScrolling)
        }
        .onScrollPhaseChange { _, phase in
            self.isScrolling = phase.isScrolling
        }
    }

    private func row(for entry: SettingsStore.CustomDictionaryEntry) -> some View {
        DictionaryHomeRow(
            entry: entry,
            onSelect: { self.actions.edit(entry) },
            onDelete: { self.pendingDeletion = entry }
        )
        .contextMenu {
            Button("Edit…", systemImage: "pencil") { self.actions.edit(entry) }
            Divider()
            Button("Remove Word…", systemImage: "trash", role: .destructive) { self.pendingDeletion = entry }
        }
    }
}

private struct DictionaryHomeRow: View {
    let entry: SettingsStore.CustomDictionaryEntry
    let onSelect: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private static let visibleTriggerLimit = 2

    /// Reserve the same space for two spellings and the overflow count in every row.
    private var spellingsColumnWidth: CGFloat {
        CGFloat(Self.visibleTriggerLimit) * (DictionaryTriggerChip.maximumWidth + self.theme.metrics.spacing.sm) + self.theme.metrics.spacing.xxl
    }

    private var accessibilitySummary: String {
        let base = self.entry.triggers.isEmpty
            ? "\(self.entry.replacement), learned from your voice"
            : "\(self.entry.replacement), replaces \(self.entry.triggers.joined(separator: ", "))"
        return self.entry.caseSensitive ? base + ", matches case" : base
    }

    private var highlighted: Bool {
        self.isHovered && self.isEnabled
    }

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Button(action: self.onSelect) {
                HStack(spacing: self.theme.metrics.spacing.md) {
                    self.heardSide
                        .frame(minWidth: 0, maxWidth: self.spellingsColumnWidth, alignment: .leading)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(self.theme.palette.secondaryText)
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        Text(self.entry.replacement)
                            .font(self.theme.typography.bodyStrong)
                            .foregroundStyle(self.theme.palette.primaryText)
                            .lineLimit(1)
                        if self.entry.caseSensitive {
                            Text("Aa")
                                .font(.fluidSystem(size: 10, weight: .semibold))
                                .foregroundStyle(self.theme.palette.secondaryText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(self.theme.palette.secondaryText.opacity(0.35), lineWidth: 1)
                                }
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, self.theme.metrics.spacing.md)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
            .accessibilityLabel(self.accessibilitySummary)
            .accessibilityHint("Opens the word for editing")
            .accessibilityAction(named: "Remove word", self.onDelete)

            Button(action: self.onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md, fillsWidth: false)
            .foregroundStyle(self.theme.palette.primaryText)
            .opacity(self.highlighted ? 1 : 0)
            .disabled(!self.highlighted)
            .accessibilityHidden(!self.highlighted)
            .accessibilityLabel("Remove \(self.entry.replacement)")
            .padding(.trailing, self.theme.metrics.spacing.sm)
        }
        .background {
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.highlighted ? self.theme.palette.primaryText.opacity(0.06) : .clear)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { self.isHovered = $0 && self.isEnabled }
        .onDisappear { self.isHovered = false }
    }

    @ViewBuilder
    private var heardSide: some View {
        if self.entry.triggers.isEmpty {
            Label("Learned from your voice", systemImage: "waveform")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.tertiaryText)
                .lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                self.spellings(limit: Self.visibleTriggerLimit)
                self.spellings(limit: 1)
            }
        }
    }

    private func spellings(limit: Int) -> some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            ForEach(Array(self.entry.triggers.prefix(limit).enumerated()), id: \.offset) { _, trigger in
                DictionaryTriggerChip(text: trigger)
            }
            if self.entry.triggers.count > limit {
                Text("+\(self.entry.triggers.count - limit)")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.tertiaryText)
                    .fixedSize()
            }
        }
    }
}

private struct DictionaryTriggerChip: View {
    static let maximumWidth: CGFloat = 106

    let text: String

    @Environment(\.theme) private var theme

    var body: some View {
        Text(self.text)
            .font(self.theme.typography.caption)
            .strikethrough(true, color: self.theme.palette.tertiaryText)
            .foregroundStyle(self.theme.palette.secondaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                self.theme.palette.primaryText.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .frame(maxWidth: Self.maximumWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct DictionaryMenuItem: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: self.action) {
            Label(self.title, systemImage: self.systemImage)
                .font(self.theme.typography.body)
                .foregroundStyle(self.isEnabled ? self.theme.palette.primaryText : self.theme.palette.tertiaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    self.isHovered && self.isEnabled ? self.theme.palette.primaryText.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { self.isHovered = $0 }
    }
}
