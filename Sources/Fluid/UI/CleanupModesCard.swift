import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What cleanup changed between what was said and what was written, in the written text's order: words and marks it
/// added, words it took out, and the rest as said. Case-only changes count as added, so a new capital stands out.
nonisolated enum CleanupChange {
    enum Kind: Equatable {
        case same
        case added
        case removed
    }

    struct Piece: Equatable {
        var text: String
        let kind: Kind
    }

    static func pieces(said: String, written: String) -> [Piece] {
        let saidWords = said.split(whereSeparator: \.isWhitespace).map(String.init)
        let writtenWords = self.words(written)
        let saidKeys = saidWords.map(self.key)
        let writtenKeys = writtenWords.map { self.key($0.word) }
        let common = self.commonLengths(saidKeys, writtenKeys)
        var pieces: [Piece] = []
        var needsSpace = false

        func append(_ text: String, _ kind: Kind) {
            guard !text.isEmpty else { return }
            if let last = pieces.last, last.kind == kind {
                pieces[pieces.count - 1].text += text
            } else {
                pieces.append(Piece(text: text, kind: kind))
            }
        }
        func appendRemoved(_ word: String) {
            let shown = word.trimmingCharacters(in: .punctuationCharacters)
            guard !shown.isEmpty else { return }
            if pieces.last?.kind == .removed {
                append(" " + shown, .removed)
            } else {
                if let last = pieces.last?.text.last, !last.isWhitespace { append(" ", .same) }
                append(shown, .removed)
            }
            needsSpace = true
        }
        func appendWritten(_ index: Int, matching saidWord: String?) {
            let gap = writtenWords[index].gap
            append(gap.isEmpty && needsSpace ? " " : gap, .same)
            needsSpace = false
            // A list dash or number is layout, not a change to the words.
            guard let saidWord else {
                return append(writtenWords[index].word, self.isListMarker(writtenWords, at: index) ? .same : .added)
            }
            for (character, kind) in self.characters(of: writtenWords[index].word, against: saidWord) {
                append(String(character), kind)
            }
        }

        var i = 0
        var j = 0
        while i < saidWords.count || j < writtenWords.count {
            if i < saidWords.count, j < writtenWords.count, !saidKeys[i].isEmpty, saidKeys[i] == writtenKeys[j] {
                appendWritten(j, matching: saidWords[i])
                i += 1
                j += 1
            } else if i < saidWords.count, j == writtenWords.count || common[i + 1][j] >= common[i][j + 1] {
                appendRemoved(saidWords[i])
                i += 1
            } else {
                appendWritten(j, matching: nil)
                j += 1
            }
        }
        return pieces
    }

    private static func isListMarker(_ words: [(gap: String, word: String)], at index: Int) -> Bool {
        let startsLine = index == 0 || words[index].gap.contains(where: \.isNewline)
        return startsLine && words[index].word.range(of: #"^(?:[-*•]|[0-9]{1,3}[.)])$"#, options: .regularExpression) != nil
    }

    /// The written text as words, each with the spaces or line breaks before it.
    private static func words(_ text: String) -> [(gap: String, word: String)] {
        var result: [(gap: String, word: String)] = []
        var gap = ""
        var word = ""
        for character in text {
            if character.isWhitespace {
                if !word.isEmpty {
                    result.append((gap, word))
                    gap = ""
                    word = ""
                }
                gap.append(character)
            } else {
                word.append(character)
            }
        }
        if !word.isEmpty { result.append((gap, word)) }
        return result
    }

    /// A word without case or punctuation, so "Monday." matches "monday"; a bullet or colon has no key.
    private static func key(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Each written character, marked added when the said word does not have it with the same case.
    private static func characters(of written: String, against said: String) -> [(Character, Kind)] {
        let writtenCharacters = Array(written)
        let saidCharacters = Array(said)
        let common = self.commonLengths(
            saidCharacters.map { $0.lowercased() },
            writtenCharacters.map { $0.lowercased() }
        )
        var result: [(Character, Kind)] = []
        var i = 0
        var j = 0
        while j < writtenCharacters.count {
            if i < saidCharacters.count, saidCharacters[i].lowercased() == writtenCharacters[j].lowercased() {
                result.append((writtenCharacters[j], saidCharacters[i] == writtenCharacters[j] ? .same : .added))
                i += 1
                j += 1
            } else if i < saidCharacters.count, common[i + 1][j] >= common[i][j + 1] {
                i += 1
            } else {
                result.append((writtenCharacters[j], .added))
                j += 1
            }
        }
        return result
    }

    /// Longest common subsequence lengths from each pair of positions to the end.
    private static func commonLengths<Element: Equatable>(_ a: [Element], _ b: [Element]) -> [[Int]] {
        var lengths = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        return lengths
    }
}

/// What one kind of writing shows: a sentence as said, and what each cleanup level wrote from it in Formal.
/// Every result came from a real run (Cohere speech, then Splash and Ripple, which agreed). Styles apply live.
private struct CleanupModeExample {
    enum Template {
        case chat
        case bubble
        case mail
        case field

        /// The message bubble's background in this tab's app, so the tab reads at a glance: Slack green for Work,
        /// Messages blue for Personal. nil draws a grey bubble; Email draws a Gmail compose window instead.
        var bubbleColor: Color? {
            switch self {
            case .chat: FluidBrandColors.slackGreen
            case .bubble: FluidBrandColors.messagesBubble
            case .mail, .field: nil
            }
        }
    }

    let said: String
    let template: Template
    let results: [CleanupLevel: String]
    /// The email format's result: a real Ripple run with its email adapter (2026-12-08), fed the sentence as the
    /// speech model writes it. A `[Name]` sign-off line, when the model writes one, is filled by the app.
    var email: String?

    /// Real Splash runs (2026-12-08), fed the sentence as the speech model writes it. Each ends on a sentence, so the
    /// writing tones differ on every card: a final period, a dropped one, or none and lowercase.
    private static let update = (
        said: "quick update, the build is green, the notes are done and we ship monday. let me know if anything is blocked",
        results: [
            CleanupLevel.none: "Quick update, the build is green, the notes are done and we ship Monday. Let me know if anything "
                + "is blocked.",
            .prose: "Quick update: the build is green, the notes are done, and we ship Monday. Let me know if anything is "
                + "blocked.",
            .balanced: "Quick update:\n\n- the build is green\n- the notes are done\n- we ship Monday\n\nLet me know if "
                + "anything is blocked.",
            .structured: "Quick update: the build is green, the notes are done, and we ship Monday.\n\nLet me know if "
                + "anything is blocked.",
        ]
    )

    static func of(_ kind: CleanupMode.Kind) -> CleanupModeExample {
        switch kind {
        case .work: CleanupModeExample(said: self.update.said, template: .chat, results: self.update.results)
        case .email:
            CleanupModeExample(
                said: "hey sam, just wanted to give you a quick update. the build is green, the notes are done and we ship "
                    + "monday. let me know if you need anything else. thanks",
                template: .mail,
                results: [
                    .none: "Hey Sam, just wanted to give you a quick update. The build is green, the notes are done and we "
                        + "ship Monday. Let me know if you need anything else. Thanks.",
                ],
                email: "Hey Sam,\n\nJust wanted to give you a quick update.\n\n- The build is green\n- the notes are done\n"
                    + "- we ship Monday\n\nLet me know if you need anything else.\n\nThanks."
            )
        case .custom: CleanupModeExample(said: self.update.said, template: .field, results: self.update.results)
        case .personal:
            CleanupModeExample(
                said: "trip update, the hotel is booked, the car is rented and we leave friday. let me know if that works for you",
                template: .bubble,
                results: [
                    .none: "Trip update, the hotel is booked, the car is rented and we leave Friday. Let me know if that "
                        + "works for you.",
                    .prose: "Trip update: the hotel is booked, the car is rented, and we leave Friday. Let me know if that "
                        + "works for you.",
                    .balanced: "Trip update:\n\n- the hotel is booked\n- the car is rented\n- we leave Friday\n\nLet me "
                        + "know if that works for you.",
                    .structured: "Trip update: the hotel is booked, the car is rented and we leave Friday.\n\nLet me know "
                        + "if that works for you.",
                ]
            )
        case .everythingElse:
            // A real Splash run (2026-12-08) at each level, fed the sentence as the speech model writes it.
            CleanupModeExample(
                said: "um so for saturday we need three things, first book the hotel, second rent a car, and third pack "
                    + "the chargers. also sarah said the flight might be delayed so let's check the times on thursday. oh "
                    + "and the dentist moved my appointment to monday at 10",
                template: .field,
                results: [
                    .none: "Um, so for Saturday, we need three things. First, book the hotel. Second, rent a car. And third, "
                        + "pack the chargers. Also, Sarah said the flight might be delayed, so let's check the times on "
                        + "Thursday. Oh, and the dentist moved my appointment to Monday at 10.",
                    .prose: "So for Saturday, we need 3 things: book the hotel, rent a car, and pack the chargers.\n\nAlso, "
                        + "Sarah said the flight might be delayed, so let's check the times on Thursday. Oh, and the dentist "
                        + "moved my appointment to Monday at 10.",
                    .balanced: "So for Saturday, we need 3 things:\n1. Book the hotel.\n2. Rent a car.\n3. Pack the chargers."
                        + "\n\nAlso, Sarah said the flight might be delayed, so let's check the times on Thursday. Oh, and "
                        + "the dentist moved my appointment to Monday at 10.",
                    .structured: "So for Saturday, we need 3 things:\n1. Book the hotel\n2. Rent a car\n3. Pack the chargers"
                        + "\n\nAlso, Sarah said the flight might be delayed, so let's check the times on Thursday. Oh, and "
                        + "the dentist moved my appointment to Monday at 10.",
                ]
            )
        }
    }

    func result(level: CleanupLevel, style: DictationTextStyle) -> String {
        style.apply(to: self.results[level] ?? self.said)
    }
}

/// Cleanup Styles' on-device part: one tab per kind of writing, each with a cleanup level, a style and its apps.
struct CleanupModesCard: View {
    /// Something keeps the modes from applying right now, with the one action that fixes it.
    struct Notice {
        let message: String
        let actionTitle: String
        let action: () -> Void
    }

    @ObservedObject var settings: SettingsStore
    /// Prose needs a model trained on styles; other models only offer Balanced.
    let offersStyleLevels: Bool
    /// The selected model writes emails; without it, Email apps follow Everything else.
    let writesEmail: Bool
    /// The model's latest release writes emails; true with `writesEmail` false means an update brings it.
    let offersEmail: Bool
    /// The update that brings email writing, when one is ready to install.
    var emailUpdate: CleanupEmailUpdate?
    let cleanupAvailable: Bool
    let notice: Notice?
    /// Called after a level needs on-device cleanup turned on for the dictation key.
    let usesCleanup: () -> Void
    /// Called after apps move, so lists of app rules elsewhere on the page stay current.
    let appsChanged: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedModeID = "work"
    @State private var namesNewMode = false
    @State private var renamesMode = false
    @State private var confirmsDelete = false
    @State private var draftName = ""

    private var modes: [CleanupMode] {
        self.settings.cleanupModes
    }

    private var mode: CleanupMode {
        self.modes.first { $0.id == self.selectedModeID } ?? self.modes[0]
    }

    var body: some View {
        let spacing = self.theme.metrics.spacing
        let mode = self.mode
        let example = CleanupModeExample.of(mode.kind)
        FluidSurfaceCard(padding: FluidSettingsLayout.rowInset) {
            VStack(alignment: .leading, spacing: spacing.lg) {
                HStack(spacing: spacing.sm) {
                    Text("Fluid Intelligence")
                        .fluidText(.groupTitle)
                        .foregroundStyle(self.theme.look.text)
                    FluidChip(text: "On device", systemImage: "lock.fill", style: .accent)
                    Spacer(minLength: 0)
                }
                self.tabs
                if let notice = self.notice {
                    HStack(spacing: spacing.md) {
                        Text(notice.message)
                            .fluidText(.body)
                            .foregroundStyle(self.theme.look.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: spacing.sm)
                        Button(notice.actionTitle, action: notice.action)
                            .fluidGlassAction()
                    }
                }
                if mode.kind == .custom { self.customModeActions(mode) }
                if mode.kind == .email {
                    self.emailChoice(mode, example: example)
                } else {
                    self.strengthAndTone(mode, example: example)
                }
                if mode.listsApps { self.apps(mode).padding(.top, spacing.md) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Delete \(mode.name)?", isPresented: self.$confirmsDelete) {
            Button("Delete", role: .destructive) {
                self.settings.deleteCleanupMode(mode.id)
                self.selectedModeID = "work"
            }
        } message: {
            Text("Its apps go back to Everything else.")
        }
    }

    /// Email is either what was said or the model's email format. It is always formal, so it has no tone.
    @ViewBuilder
    private func emailChoice(_ mode: CleanupMode, example: CleanupModeExample) -> some View {
        if !self.writesEmail {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                Text(
                    self.offersEmail
                        ? "Update your cleanup model to write emails. Until then, these apps follow Everything else."
                        : "Your cleanup model doesn't write emails, so these apps follow Everything else."
                )
                .fluidText(.body)
                .foregroundStyle(self.theme.look.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if self.offersEmail, let update = self.emailUpdate {
                    if update.isUpdating {
                        Text("Updating…")
                            .fluidText(.label)
                            .foregroundStyle(self.theme.look.secondaryText)
                    } else {
                        Button("Update", action: update.start)
                            .fluidGlassAction()
                    }
                }
            }
        }
        // Room under the tabs instead of the sentence as said; hovering an example shows what was said.
        Color.clear.frame(height: self.theme.metrics.spacing.sm).accessibilityHidden(true)
        self.section("Cleanup") {
            self.columns(2) {
                self.emailTile(writes: false, mode: mode, example: example)
                self.emailTile(writes: true, mode: mode, example: example)
            }
        }
    }

    private func emailTile(writes: Bool, mode: CleanupMode, example: CleanupModeExample) -> some View {
        let writesEmailWhenAvailable = self.cleanupAvailable && mode.writesEmail
        let isSelected = writesEmailWhenAvailable == writes
        let result = writes
            ? EmailSignOff.fill(example.email ?? example.said, name: MacUser.firstName)
            : example.result(level: .none, style: .formal)
        return Button {
            self.settings.setCleanupLevel(writes ? .balanced : .none, forMode: mode.id)
            if writes { self.usesCleanup() }
        } label: {
            self.tile(isSelected: isSelected) {
                Text(writes ? "Email" : "No cleanup")
                    .fluidText(.itemTitle)
                    .foregroundStyle(self.theme.look.text)
                Text(writes ? "Greeting, paragraphs and your sign-off" : "Exactly what you said")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                CleanupSteadyExample(
                    template: example.template,
                    said: example.said,
                    text: result,
                    reserving: [result],
                    alignment: .topLeading
                )
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: result)
                .padding(self.theme.metrics.spacing.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    self.theme.look.quietFill,
                    in: RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                )
                .padding(.top, self.theme.metrics.spacing.sm)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
        .disabled(writes && !self.cleanupAvailable)
        .accessibilityLabel(writes ? "Email" : "No cleanup")
        .accessibilityValue(result)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func strengthAndTone(_ mode: CleanupMode, example: CleanupModeExample) -> some View {
        let spacing = self.theme.metrics.spacing
        // Room under the tabs instead of the sentence as said; hovering an example shows what was said.
        Color.clear.frame(height: self.theme.metrics.spacing.sm).accessibilityHidden(true)
        // What the chosen level does sits beside the title and changes with the bar, so nothing hangs under it.
        let level = self.shownLevel(mode)
        VStack(alignment: .leading, spacing: spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: spacing.sm) {
                Text("Cleanup strength")
                    .fluidText(.groupTitle)
                    .foregroundStyle(self.theme.look.text)
                Text(Self.detail(for: level))
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: level)
                Spacer(minLength: 0)
            }
            CleanupLevelSlider(
                levels: self.levels(for: mode),
                selection: level,
                title: Self.title(for:),
                isEnabled: self.cleanupAvailable
            ) { level in
                self.settings.setCleanupLevel(level, forMode: mode.id)
                if level != .none { self.usesCleanup() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Each tone is a card that works as a radio button: what it is on the left, its result on the right, all
        // three shown at once so they compare without a click.
        self.section("Writing tone") {
            VStack(spacing: spacing.sm) {
                ForEach(DictationTextStyle.allCases) { style in
                    self.styleTile(style, mode: mode, example: example, level: level)
                }
            }
        }
        .padding(.top, spacing.md)
    }

    // MARK: - Tabs

    private var tabs: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: self.theme.metrics.spacing.xs) {
                    ForEach(self.modes) { mode in
                        Button { self.selectedModeID = mode.id } label: {
                            Label(mode.name, systemImage: Self.symbol(for: mode.kind))
                        }
                        .buttonStyle(FluidTabButtonStyle(isSelected: mode.id == self.mode.id))
                        .accessibilityAddTraits(mode.id == self.mode.id ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: self.theme.metrics.spacing.sm)
            Button {
                self.draftName = ""
                self.namesNewMode = true
            } label: {
                Image(systemName: "plus").fluidToolbarIcon()
            }
            .fluidGlassAction(circular: true, quiet: true)
            .help("New mode")
            .accessibilityLabel("New mode")
            .padding(.bottom, self.theme.metrics.spacing.xs)
            .fluidPopover(isPresented: self.$namesNewMode) {
                self.nameEditor(title: "New mode", actionTitle: "Add", excluding: nil) { name in
                    if let mode = self.settings.addCleanupMode(named: name) { self.selectedModeID = mode.id }
                }
            }
        }
        .overlay(alignment: .bottom) { FluidHairline() }
    }

    private static func symbol(for kind: CleanupMode.Kind) -> String {
        switch kind {
        case .work: "briefcase"
        case .personal: "person"
        case .email: "envelope"
        case .everythingElse: "square.grid.2x2"
        case .custom: "square.dashed"
        }
    }

    private func customModeActions(_ mode: CleanupMode) -> some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Spacer(minLength: 0)
            Button("Rename") {
                self.draftName = mode.name
                self.renamesMode = true
            }
            .fluidGlassAction(quiet: true)
            .fluidPopover(isPresented: self.$renamesMode) {
                self.nameEditor(title: "Rename mode", actionTitle: "Rename", excluding: mode.id) { name in
                    self.settings.renameCleanupMode(mode.id, to: name)
                }
            }
            Button("Delete", role: .destructive) { self.confirmsDelete = true }
                .fluidGlassAction(quiet: true)
        }
    }

    private func nameEditor(title: String, actionTitle: String, excluding id: String?, save: @escaping (String) -> Void) -> some View {
        CleanupModeNameEditor(
            title: title,
            actionTitle: actionTitle,
            name: self.$draftName,
            isAvailable: { self.settings.isAvailableCleanupModeName($0, excluding: id) },
            save: save
        )
    }

    // MARK: - Levels and styles

    private func levels(for mode: CleanupMode) -> [CleanupLevel] {
        self.offersStyleLevels ? CleanupLevel.allCases : CleanupLevel.allCases.filter { !$0.needsStyleModel }
    }

    /// A model without styles cleans Prose like Balanced, so it shows as Balanced.
    private func shownLevel(_ mode: CleanupMode) -> CleanupLevel {
        guard self.cleanupAvailable else { return .none }
        return mode.level.needsStyleModel && !self.offersStyleLevels ? .balanced : mode.level
    }

    /// What was said, read first; each writing tone below shows what it becomes.
    private static func title(for level: CleanupLevel) -> String {
        switch level {
        case .none: "No cleanup"
        case .prose: "Light cleanup"
        case .balanced: "Balanced"
        case .structured: "Organized"
        }
    }

    private static func detail(for level: CleanupLevel) -> String {
        switch level {
        case .none: "Exactly what you said"
        case .prose: "Removes ums and repeats"
        case .balanced: "Also turns spoken lists into bullets"
        case .structured: "Splits topics into paragraphs"
        }
    }

    /// A tone card's name column. The result sits right beside it, so the card is only as wide as the two together.
    private static let toneNameWidth: CGFloat = 200

    /// Room for a tone's result: a chat bubble's width, or more for a plain text field's longer writing.
    private static func toneResultWidth(_ template: CleanupModeExample.Template) -> CGFloat {
        template == .field ? 560 : 380
    }

    /// A tone card: a choice mark, its name written in that tone and what it does on the left; the result for this
    /// tab's strength right beside it, in the tab's own look.
    private func styleTile(
        _ style: DictationTextStyle,
        mode: CleanupMode,
        example: CleanupModeExample,
        level: CleanupLevel
    ) -> some View {
        let spacing = self.theme.metrics.spacing
        let isSelected = mode.style == style
        let result = example.result(level: level, style: style)
        return Button {
            self.settings.setDictationTextStyle(style, forMode: mode.id)
        } label: {
            self.tile(isSelected: isSelected) {
                HStack(alignment: .center, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: spacing.sm) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .fluidText(.rowTitle)
                            .foregroundStyle(isSelected ? self.theme.palette.accent : self.theme.look.tertiaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.sample(for: style))
                                .fluidText(.itemTitle)
                                .foregroundStyle(self.theme.look.text)
                            Text(Self.detail(for: style))
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                        }
                    }
                    .frame(width: Self.toneNameWidth, alignment: .leading)
                    Spacer(minLength: spacing.lg)
                    CleanupCappedWidth(maxWidth: Self.toneResultWidth(example.template)) {
                        CleanupSteadyExample(
                            template: example.template,
                            said: example.said,
                            text: result,
                            reserving: self.levels(for: mode).map { example.result(level: $0, style: style) },
                            hugsBubble: true
                        )
                    }
                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: result)
                }
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
        .accessibilityLabel(Self.title(for: style))
        .accessibilityValue(result)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The tone's name written in that tone, so the title itself shows the difference.
    private static func sample(for style: DictationTextStyle) -> String {
        switch style {
        case .formal: "Formal."
        case .casual: "Casual"
        case .veryCasual: "very casual"
        }
    }

    private static func title(for style: DictationTextStyle) -> String {
        switch style {
        case .formal: "Formal"
        case .casual: "Casual"
        case .veryCasual: "Very casual"
        }
    }

    private static func detail(for style: DictationTextStyle) -> String {
        switch style {
        case .formal: "Capitals and full punctuation"
        case .casual: "No period at the end"
        case .veryCasual: "Lowercase, no punctuation"
        }
    }

    // MARK: - Apps

    private func apps(_ mode: CleanupMode) -> some View {
        self.section("Apps and websites") {
            LazyVGrid(
                // Wide enough for a one-word name like "Superhuman" to fit on one line.
                columns: [GridItem(.adaptive(minimum: 88, maximum: 120), spacing: self.theme.metrics.spacing.sm)],
                alignment: .leading,
                spacing: self.theme.metrics.spacing.sm
            ) {
                ForEach(mode.apps, id: \.bundleID) { app in
                    CleanupModeAppTile(
                        app: app,
                        mode: mode,
                        otherModes: self.modes.filter { $0.listsApps && $0.id != mode.id },
                        move: { target in self.move(app, to: target) },
                        remove: { self.remove(app) }
                    )
                }
                ForEach(mode.websites, id: \.self) { site in
                    CleanupModeWebsiteTile(
                        site: site,
                        mode: mode,
                        otherModes: self.modes.filter { $0.listsApps && $0.id != mode.id },
                        move: { target in
                            self.settings.moveWebsite(site, toMode: target)
                            self.appsChanged()
                        },
                        remove: { self.settings.removeWebsiteFromCleanupModes(site) }
                    )
                }
                CleanupModeAddAppTile(
                    settings: self.settings,
                    mode: mode,
                    add: { app in self.move(app, to: mode.id) },
                    addWebsite: { text in self.settings.moveWebsite(text, toMode: mode.id) != nil }
                )
            }
        }
    }

    private func move(_ app: CleanupMode.App, to modeID: String) {
        self.settings.moveApp(app, toMode: modeID)
        self.appsChanged()
    }

    private func remove(_ app: CleanupMode.App) {
        self.settings.removeAppFromCleanupModes(app.bundleID)
        self.appsChanged()
    }

    // MARK: - Layout

    private func section(_ title: String, detail: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fluidText(.groupTitle)
                    .foregroundStyle(self.theme.look.text)
                if let detail {
                    Text(detail)
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
    }

    private func columns(_ count: Int, @ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: self.theme.metrics.spacing.sm, alignment: .top), count: count),
            alignment: .leading,
            spacing: self.theme.metrics.spacing.sm
        ) {
            content()
        }
    }

    /// The selected tile shows only an outline in the theme's accent; no fill, so the examples keep the color.
    private func tile(isSelected: Bool, @ViewBuilder content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            content()
        }
        .padding(self.theme.metrics.spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            shape.strokeBorder(isSelected ? self.theme.palette.accent : self.theme.look.edge, lineWidth: isSelected ? 1.5 : 1)
        }
    }
}

/// An example that keeps the room of its largest version: every text in `reserving`, plain and with its changes
/// marked, drawn invisibly. Moving the strength bar or hovering then changes the bubble, never the card around it.
private struct CleanupSteadyExample: View {
    let template: CleanupModeExample.Template
    let said: String
    let text: String
    let reserving: [String]
    var hugsBubble = false
    var alignment: Alignment = .trailing

    var body: some View {
        ZStack(alignment: self.alignment) {
            ForEach(Array(Set(self.reserving + [self.text])).sorted(), id: \.self) { candidate in
                ForEach([false, true], id: \.self) { marks in
                    CleanupModeExampleView(
                        template: self.template,
                        said: self.said,
                        text: candidate,
                        hugsBubble: self.hugsBubble,
                        marksChanges: marks
                    )
                    .hidden()
                    .allowsHitTesting(false)
                }
            }
            CleanupModeExampleView(template: self.template, said: self.said, text: self.text, hugsBubble: self.hugsBubble)
        }
    }
}

/// An installable model update that brings email writing.
struct CleanupEmailUpdate {
    let isUpdating: Bool
    let start: () -> Void
}

/// Gives its one view at most `maxWidth` and is exactly as wide as that view then is, so a bubble wraps at the cap
/// and still hugs its text.
private struct CleanupCappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(self.childProposal(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: self.childProposal(proposal))
    }

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? self.maxWidth, self.maxWidth), height: nil)
    }
}

/// The example result drawn the way the app it is written in shows it. The only color on the page lives here,
/// and it is each app's own: a green Slack bubble, a blue Messages bubble, a Gmail compose window, a grey bubble.
private struct CleanupModeExampleView: View {
    /// About a phone's width, so a chat bubble sits in a conversation rather than a corner. A plain text field
    /// holds longer writing, so it gets more room.
    static func conversationWidth(for template: CleanupModeExample.Template) -> CGFloat {
        template == .field ? 640 : 420
    }

    /// The bubble for apps without a color of their own: a step lighter than the panel in dark, darker in light.
    static func greyBubble(_ look: AppTheme.Look) -> Color {
        look.text.opacity(0.12)
    }

    let template: CleanupModeExample.Template
    /// What was said, so hovering shows what cleanup changed.
    let said: String
    let text: String
    /// Just the bubble, as wide as its text, for a card that places it; otherwise a conversation around it.
    var hugsBubble = false
    /// Fixed marks for a copy that only holds space; nil follows the pointer.
    var marksChanges: Bool?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The changes show only while the pointer is on the example, so the result reads clean by default.
    @State private var showsChanges = false

    var body: some View {
        Group { self.template(look: self.theme.look, corner: self.theme.metrics.corners.sm) }
            .foregroundStyle(self.theme.look.text)
            .onHover { hovering in
                withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.15)) { self.showsChanges = hovering }
            }
    }

    @ViewBuilder
    private func template(look: AppTheme.Look, corner: CGFloat) -> some View {
        let spacing = self.theme.metrics.spacing
        switch self.template {
        case .chat, .bubble, .field:
            if self.hugsBubble {
                self.bubble(look: look)
            } else {
                // A phone-width conversation, centred: in a wide panel the sent bubble would sit alone in the corner.
                HStack {
                    Spacer(minLength: spacing.xl * 3)
                    self.bubble(look: look)
                }
                .frame(maxWidth: Self.conversationWidth(for: self.template))
                .frame(maxWidth: .infinity)
            }
        case .mail:
            VStack(alignment: .leading, spacing: 0) {
                Text("New Message")
                    .fluidText(.label)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, spacing.sm)
                    .padding(.vertical, spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FluidBrandColors.mailHeader)
                self.mailField("To", "Sam")
                FluidHairline()
                self.mailField("Subject", "Launch")
                FluidHairline()
                self.message.padding(spacing.sm)
                Text("Send")
                    .fluidText(.label)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, spacing.md)
                    .padding(.vertical, spacing.xs)
                    .background(FluidBrandColors.mailSend, in: Capsule())
                    .padding([.horizontal, .bottom], spacing.sm)
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(look.edge) }
        }
    }

    /// The result as the app shows it: white on the app's own bubble color, the page's text color on grey.
    private func bubble(look: AppTheme.Look) -> some View {
        let spacing = self.theme.metrics.spacing
        return self.message
            .foregroundStyle(self.template.bubbleColor == nil ? look.text : Color.white)
            .padding(.horizontal, spacing.md + 2)
            .padding(.vertical, spacing.sm + 2)
            .background(self.template.bubbleColor ?? Self.greyBubble(look), in: UnevenRoundedRectangle(
                topLeadingRadius: 18,
                bottomLeadingRadius: 18,
                bottomTrailingRadius: 5,
                topTrailingRadius: 18,
                style: .continuous
            ))
    }

    private var message: some View {
        Text((self.marksChanges ?? self.showsChanges) ? self.markedText : AttributedString(self.text))
            .fluidText(.body)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What cleanup changed, in type only: added letters and marks in bold, removed words faint and struck through.
    /// No color, so it reads the same on every bubble.
    private var markedText: AttributedString {
        var marked = AttributedString()
        for piece in CleanupChange.pieces(said: self.said, written: self.text) {
            var run = AttributedString(piece.text)
            switch piece.kind {
            case .same:
                break
            case .added:
                run.inlinePresentationIntent = .stronglyEmphasized
            case .removed:
                run.foregroundColor = Self.removedColor(on: self.template)
                run.strikethroughStyle = .single
            }
            marked += run
        }
        return marked
    }

    private static func removedColor(on template: CleanupModeExample.Template) -> Color {
        template.bubbleColor == nil ? Color.secondary.opacity(0.7) : Color.white.opacity(0.55)
    }

    private func mailField(_ label: String, _ value: String) -> some View {
        HStack(spacing: self.theme.metrics.spacing.xs) {
            Text(label).foregroundStyle(self.theme.look.tertiaryText)
            Text(value).foregroundStyle(self.theme.look.secondaryText)
        }
        .fluidText(.label)
        .padding(.horizontal, self.theme.metrics.spacing.sm)
        .padding(.vertical, self.theme.metrics.spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One app in a mode: its icon and name. Clicking offers to move it to another mode or take it out.
private struct CleanupModeAppTile: View {
    let app: CleanupMode.App
    let mode: CleanupMode
    let otherModes: [CleanupMode]
    let move: (String) -> Void
    let remove: () -> Void
    @Environment(\.theme) private var theme
    @State private var showsMenu = false

    var body: some View {
        Button { self.showsMenu = true } label: {
            CleanupModeAppTileLabel {
                AppBundleIcon(bundleID: self.app.bundleID, size: 20)
                Text(self.app.name)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
        .accessibilityLabel(self.app.name)
        .accessibilityHint("Move or remove")
        .fluidPopover(isPresented: self.$showsMenu) {
            FluidMenu {
                ForEach(self.otherModes) { other in
                    FluidMenuItem(title: "Move to \(other.name)", systemImage: "arrow.right") { self.move(other.id) }
                }
                if !self.otherModes.isEmpty { FluidMenuDivider() }
                FluidMenuItem(title: "Remove from \(self.mode.name)", systemImage: "minus.circle") { self.remove() }
            }
        }
    }
}

/// One site in a mode: a globe and its address. Clicking offers to move it to another mode or take it out.
private struct CleanupModeWebsiteTile: View {
    let site: String
    let mode: CleanupMode
    let otherModes: [CleanupMode]
    let move: (String) -> Void
    let remove: () -> Void
    @Environment(\.theme) private var theme
    @State private var showsMenu = false

    var body: some View {
        Button { self.showsMenu = true } label: {
            CleanupModeAppTileLabel {
                Image(systemName: "globe")
                    .font(.fluidSystem(size: 15, weight: .regular))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(self.theme.look.secondaryText)
                Text(CleanupMode.websiteName(self.site))
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
        .help(self.site)
        .accessibilityLabel(self.site)
        .accessibilityHint("Move or remove")
        .fluidPopover(isPresented: self.$showsMenu) {
            FluidMenu {
                ForEach(self.otherModes) { other in
                    FluidMenuItem(title: "Move to \(other.name)", systemImage: "arrow.right") { self.move(other.id) }
                }
                if !self.otherModes.isEmpty { FluidMenuDivider() }
                FluidMenuItem(title: "Remove from \(self.mode.name)", systemImage: "minus.circle") { self.remove() }
            }
        }
    }
}

/// The last tile in a mode's apps: pick a running app, or any app on disk.
private struct CleanupModeAddAppTile: View {
    @ObservedObject var settings: SettingsStore
    let mode: CleanupMode
    let add: (CleanupMode.App) -> Void
    /// Adds a typed site; false when it isn't a web address.
    let addWebsite: (String) -> Bool
    @Environment(\.theme) private var theme
    @State private var showsMenu = false

    var body: some View {
        Button { self.showsMenu = true } label: {
            CleanupModeAppTileLabel(isDashed: true) {
                Image(systemName: "plus")
                    .font(.fluidSystem(size: 15, weight: .regular))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(self.theme.look.secondaryText)
                Text("Add")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.md)
        .accessibilityLabel("Add app to \(self.mode.name)")
        .fluidPopover(isPresented: self.$showsMenu) {
            CleanupModeAppPicker(
                settings: self.settings,
                placedHere: Set(self.mode.apps.map(\.bundleID)),
                add: self.add,
                addWebsite: self.addWebsite
            )
        }
    }
}

/// Running apps to add, each saying where it is now so moving it is never a surprise, then any app on disk.
/// The pop-up keeps the view it was opened with, so the list loads here, when it opens.
private struct CleanupModeAppPicker: View {
    @ObservedObject var settings: SettingsStore
    let placedHere: Set<String>
    let add: (CleanupMode.App) -> Void
    let addWebsite: (String) -> Bool
    @Environment(\.dismissFluidPopover) private var dismiss
    @State private var candidates: [CleanupMode.App] = []
    /// Set when adding a site: typed, or from a browser picked in the list, whose front tab fills the field.
    @State private var websiteEntry: CleanupModeWebsiteEntry.Source?
    /// A scroll view has no height of its own, so the list measures itself and scrolls past `maxListHeight`.
    @State private var listHeight: CGFloat = 0
    private let maxListHeight: CGFloat = 320

    var body: some View {
        if let source = self.websiteEntry {
            CleanupModeWebsiteEntry(source: source, addWebsite: self.addWebsite)
        } else {
            self.list
        }
    }

    private var list: some View {
        FluidMenu {
            if !self.candidates.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(self.candidates, id: \.bundleID) { app in
                            // A browser holds many kinds of writing, so it starts with its sites, not the whole app.
                            if WebBrowsers.contains(app.bundleID) {
                                FluidMenuItem(title: "\(app.name) · Choose a website", systemImage: "globe", closesMenu: false) {
                                    self.websiteEntry = .browser(app)
                                }
                            } else {
                                FluidMenuItem(title: self.title(for: app), systemImage: "app") { self.add(app) }
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.listHeight = $0 }
                }
                .frame(height: min(self.listHeight, self.maxListHeight))
                FluidMenuDivider()
            }
            FluidMenuItem(title: "Website…", systemImage: "globe", closesMenu: false) { self.websiteEntry = .typed }
            FluidMenuItem(title: "Choose App…", systemImage: "folder", closesMenu: false) {
                guard let app = Self.chooseApp() else { return }
                if WebBrowsers.contains(app.bundleID) {
                    self.websiteEntry = .browser(app)
                } else {
                    self.dismiss()
                    self.add(app)
                }
            }
        }
        .onAppear { self.candidates = Self.runningApps(excluding: self.placedHere) }
    }

    private func title(for app: CleanupMode.App) -> String {
        if let binding = self.settings.appPromptBinding(for: .dictate, appBundleID: app.bundleID) {
            let style = self.settings.dictationPromptProfiles.first { $0.id == binding.promptID }?.name
            return "\(app.name) · Uses \(style ?? SettingsStore.DictationModeLabels.externalDefault)"
        }
        let current = self.settings.listingMode(forApp: app.bundleID)
        return current.listsApps ? "\(app.name) · In \(current.name)" : app.name
    }

    private static func runningApps(excluding placedHere: Set<String>) -> [CleanupMode.App] {
        let ownID = Bundle.main.bundleIdentifier?.lowercased()
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { application -> CleanupMode.App? in
            guard application.activationPolicy == .regular,
                  let id = SettingsStore.normalizedCleanupBundleID(application.bundleIdentifier),
                  id != ownID, !placedHere.contains(id), seen.insert(id).inserted
            else { return nil }
            return CleanupMode.App(bundleID: id, name: application.localizedName ?? id)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func chooseApp() -> CleanupMode.App? {
        let panel = NSOpenPanel()
        panel.title = "Choose App"
        panel.prompt = "Add App"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url,
              let id = SettingsStore.normalizedCleanupBundleID(Bundle(url: url)?.bundleIdentifier)
        else { return nil }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return CleanupMode.App(bundleID: id, name: name)
    }
}

/// Adds a site to a mode; the site counts in every browser. Picked from a browser, the field starts with that
/// browser's front tab. Return adds; an address that isn't a site is refused.
private struct CleanupModeWebsiteEntry: View {
    enum Source: Equatable {
        case typed
        case browser(CleanupMode.App)
    }

    let source: Source
    let addWebsite: (String) -> Bool
    @Environment(\.theme) private var theme
    @Environment(\.dismissFluidPopover) private var dismiss
    @State private var address = ""
    @FocusState private var isFocused: Bool
    @MainActor private static let tabReader = AXBrowserTabReader()

    var body: some View {
        let canAdd = CleanupMode.normalizedWebsite(self.address) != nil
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.title).fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
            TextField("mail.google.com", text: self.$address)
                .textFieldStyle(.plain)
                .fluidText(.body)
                .focused(self.$isFocused)
                .fluidFieldChrome(isFocused: self.isFocused)
                .onSubmit { if canAdd { self.commit() } }
            HStack {
                Spacer(minLength: 0)
                Button("Add") { self.commit() }
                    .fluidGlassAction(prominent: true)
                    .disabled(!canAdd)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 300)
        .onAppear { self.isFocused = true }
        .task { await self.fillFromBrowser() }
    }

    private var title: String {
        if case let .browser(app) = self.source { return "A website in \(app.name)" }
        return "Add a website"
    }

    private func fillFromBrowser() async {
        guard case let .browser(app) = self.source,
              let running = NSWorkspace.shared.runningApplications.first(where: {
                  $0.bundleIdentifier?.caseInsensitiveCompare(app.bundleID) == .orderedSame
              }),
              let host = await Self.tabReader.frontmostTabURL(bundleIdentifier: app.bundleID, processID: running.processIdentifier)?.host,
              self.address.isEmpty
        else { return }
        self.address = CleanupMode.normalizedWebsite(host) ?? ""
    }

    private func commit() {
        guard self.addWebsite(self.address) else { return }
        self.dismiss()
    }
}

/// The shape every app tile shares: icon over name, centred, with a hairline edge.
private struct CleanupModeAppTileLabel<Content: View>: View {
    var isDashed = false
    @ViewBuilder let content: () -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: self.theme.metrics.spacing.xs) {
            self.content()
        }
        .padding(.vertical, self.theme.metrics.spacing.sm)
        .padding(.horizontal, self.theme.metrics.spacing.xs)
        .frame(maxWidth: .infinity, minHeight: 58)
        .overlay {
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .strokeBorder(self.theme.look.edge, style: StrokeStyle(lineWidth: 1, dash: self.isDashed ? [3, 3] : []))
        }
    }
}

/// Names a new mode or renames one. Return saves; a name already used is refused.
private struct CleanupModeNameEditor: View {
    let title: String
    let actionTitle: String
    @Binding var name: String
    let isAvailable: (String) -> Bool
    let save: (String) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.dismissFluidPopover) private var dismiss
    @FocusState private var isFocused: Bool

    var body: some View {
        let canSave = self.isAvailable(self.name)
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.title).fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
            TextField("Name", text: self.$name)
                .textFieldStyle(.plain)
                .fluidText(.body)
                .focused(self.$isFocused)
                .fluidFieldChrome(isFocused: self.isFocused)
                .onSubmit { if canSave { self.commit() } }
            HStack {
                Spacer(minLength: 0)
                Button(self.actionTitle) { self.commit() }
                    .fluidGlassAction(prominent: true)
                    .disabled(!canSave)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 260)
        .onAppear { self.isFocused = true }
    }

    private func commit() {
        self.save(self.name)
        self.dismiss()
    }
}

/// Cleanup as one bar that fills in the theme's accent from changing nothing to changing the most. The knob follows
/// a drag and settles on the nearest level; clicking a level's name or the arrow keys move it too. The bar stays
/// calm; the tone cards below show what the strength does.
private struct CleanupLevelSlider: View {
    let levels: [CleanupLevel]
    let selection: CleanupLevel
    let title: (CleanupLevel) -> String
    let isEnabled: Bool
    let choose: (CleanupLevel) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    /// Where the knob is while dragging, 0 to 1; nil when it rests on the selected level.
    @State private var dragPosition: CGFloat?
    /// Keyboard focus shows as a soft ring around the knob, the part the arrow keys move.
    @FocusState private var isFocused: Bool

    private let knobSize: CGFloat = 20
    private let trackHeight: CGFloat = 8
    private let stopSize: CGFloat = 4

    private var index: Int {
        self.levels.firstIndex(of: self.selection) ?? 0
    }

    private var restingPosition: CGFloat {
        self.position(of: self.index)
    }

    var body: some View {
        VStack(spacing: self.theme.metrics.spacing.xs) {
            GeometryReader { proxy in
                self.bar(width: proxy.size.width)
            }
            .frame(height: self.knobSize + 4)
            self.names
        }
        .opacity(self.isEnabled ? 1 : 0.5)
        .disabled(!self.isEnabled)
        .focusable(self.isEnabled)
        .focused(self.$isFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { self.step(-1) }
        .onKeyPress(.rightArrow) { self.step(1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cleanup")
        .accessibilityValue(self.title(self.selection))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = self.step(1)
            case .decrement: _ = self.step(-1)
            @unknown default: break
            }
        }
    }

    private func bar(width: CGFloat) -> some View {
        let look = self.theme.look
        let accent = self.theme.palette.accent
        let inset = self.knobSize / 2
        let length = max(width - self.knobSize, 1)
        let position = self.dragPosition ?? self.restingPosition
        let middle = (self.knobSize + 4) / 2
        let settle: Animation? = self.reduceMotion || self.dragPosition != nil ? nil : .smooth(duration: 0.35)
        // The bar runs the full width, so the knob at either end sits inside its rounded caps. The ends are stops
        // already; only the stops between them get a dot, centred on the bar.
        let fillWidth = inset + position * length
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(look.quietFill)
                .frame(width: width, height: self.trackHeight)
                .position(x: width / 2, y: middle)
            Capsule()
                .fill(LinearGradient(colors: [accent.opacity(0.55), accent], startPoint: .leading, endPoint: .trailing))
                .frame(width: fillWidth, height: self.trackHeight)
                .position(x: fillWidth / 2, y: middle)
            ForEach(Array(self.levels.indices.dropFirst().dropLast()), id: \.self) { stop in
                let stopPosition = self.position(of: stop)
                Circle()
                    .fill(stopPosition <= position ? Color.white.opacity(0.9) : look.secondaryText.opacity(0.45))
                    .frame(width: self.stopSize, height: self.stopSize)
                    .position(x: inset + stopPosition * length, y: middle)
            }
            Circle()
                .fill(Color.white)
                .overlay { Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                .background { Circle().fill(accent.opacity(self.isFocused ? 0.3 : 0)).padding(-4) }
                .frame(width: self.knobSize, height: self.knobSize)
                .scaleEffect(self.isHovered && self.isEnabled ? 1.08 : 1)
                .position(x: inset + position * length, y: middle)
        }
        .animation(settle, value: position)
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.isHovered)
        .contentShape(Rectangle())
        .onHover { self.isHovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dragged = min(max((value.location.x - inset) / length, 0), 1)
                    self.dragPosition = dragged
                    let nearest = self.levels[Int((dragged * CGFloat(self.levels.count - 1)).rounded())]
                    if nearest != self.selection { self.choose(nearest) }
                }
                .onEnded { _ in self.dragPosition = nil }
        )
    }

    /// Each name sits under its stop: the first starts at the left end, the last ends at the right one, any other is
    /// centred on its stop, so four or more names never overlap.
    private var names: some View {
        // A hidden copy of one name gives the row its height; the names are laid out on top of it.
        self.name(0)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) { self.placedNames }
    }

    private var placedNames: some View {
        GeometryReader { proxy in
            let inset = self.knobSize / 2
            let length = max(proxy.size.width - self.knobSize, 1)
            ZStack(alignment: .topLeading) {
                ForEach(self.levels.indices, id: \.self) { stop in
                    let x = inset + self.position(of: stop) * length
                    let anchor: CGFloat = stop == 0 ? 0 : (stop == self.levels.count - 1 ? 1 : 0.5)
                    self.name(stop)
                        .alignmentGuide(.leading) { size in
                            stop == 0 ? 0 : (stop == self.levels.count - 1 ? size.width - proxy.size.width : size.width * anchor - x)
                        }
                }
            }
            .frame(width: proxy.size.width, alignment: .topLeading)
        }
    }

    private func name(_ stop: Int) -> some View {
        let level = self.levels[stop]
        return Button { self.choose(level) } label: {
            Text(self.title(level))
                .fluidText(.label)
                .fontWeight(level == self.selection ? .semibold : .regular)
                .foregroundStyle(level == self.selection ? self.theme.look.text : self.theme.look.secondaryText)
                .padding(.horizontal, self.theme.metrics.spacing.xs)
                .padding(.vertical, 2)
                .fixedSize()
        }
        .fluidSelectableRow(isSelected: false, cornerRadius: self.theme.metrics.corners.sm, fillsWidth: false)
        .focusEffectDisabled()
    }

    private func position(of stop: Int) -> CGFloat {
        self.levels.count > 1 ? CGFloat(stop) / CGFloat(self.levels.count - 1) : 0
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        let next = min(max(self.index + delta, 0), self.levels.count - 1)
        guard next != self.index else { return .ignored }
        self.choose(self.levels[next])
        return .handled
    }
}
