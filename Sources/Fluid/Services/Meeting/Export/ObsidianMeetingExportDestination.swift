import Foundation

/// One Markdown file per meeting. Obsidian picks files up from the vault, so it does not need to be running.
nonisolated struct ObsidianMeetingExportDestination: MeetingExportDestination {
    static let destinationID = "obsidian"

    let id = Self.destinationID
    let name = "Obsidian"
    var readPreferences: @MainActor @Sendable () -> MeetingExportPreferences = {
        SettingsStore.shared.meetingExportPreferences[Self.destinationID] ?? .init()
    }

    private enum WriteError: LocalizedError {
        case folderMissing(URL)

        var errorDescription: String? {
            switch self {
            case let .folderMissing(url): "The folder “\(url.lastPathComponent)” could not be found."
            }
        }
    }

    @MainActor func preferences() -> MeetingExportPreferences {
        self.readPreferences()
    }

    func write(
        _ document: MeetingExportDocument,
        to target: String,
        previous: MeetingExportReceipt?,
        isEdit: Bool
    ) throws -> MeetingExportReceipt {
        guard let previous, let url = Self.locate(previous.location) else {
            if let previous, isEdit { return previous }
            return try Self.create(document, in: URL(fileURLWithPath: target, isDirectory: true))
        }
        return try Self.update(url, with: document, previous: previous)
    }

    private static func create(_ document: MeetingExportDocument, in folder: URL) throws -> MeetingExportReceipt {
        // Never recreate a missing folder: a vault on a disconnected drive would gain a stray copy.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw WriteError.folderMissing(folder)
        }
        let date = self.format(document.startedAt, "yyyy-MM-dd'T'HH:mm:ss")
        let sections = document.sections.sorted { $0.order < $1.order }
        let text = (["---\ndate: \(date)\n---"] + sections.map(\.markdown)).joined(separator: "\n\n") + "\n"
        let url = self.availableURL(for: document, in: folder, current: nil)
        try Data(text.utf8).write(to: url, options: .atomic)
        return try .init(location: self.location(of: url), title: document.title, sections: sections)
    }

    private static func update(
        _ original: URL,
        with document: MeetingExportDocument,
        previous: MeetingExportReceipt
    ) throws -> MeetingExportReceipt {
        var url = original
        let stored = try String(contentsOf: url, encoding: .utf8)
        var text = stored
        var sections = previous.sections
        for section in document.sections.sorted(by: { $0.order < $1.order }) {
            let index = sections.firstIndex { $0.key == section.key }
            if let index, let range = self.range(of: sections[index].markdown, in: text) {
                text.replaceSubrange(range, with: section.markdown)
                sections[index] = section
            } else if index == nil || document.newSectionKeys.contains(section.key) {
                sections.removeAll { $0.key == section.key }
                self.insert(section, into: &text, beside: sections)
                sections.append(section)
            }
            // Otherwise the user changed or removed this section in Obsidian, so it stays as they left it.
        }
        if text != stored { try self.replaceContents(of: url, with: text) }

        // Only a new title renames the file, so a name the user chose in Obsidian stays.
        if document.title != previous.title {
            let renamed = self.availableURL(for: document, in: url.deletingLastPathComponent(), current: url)
            if renamed.lastPathComponent != url.lastPathComponent {
                try FileManager.default.moveItem(at: url, to: renamed)
                url = renamed
            }
        }
        return try .init(location: self.location(of: url), title: document.title, sections: sections)
    }

    // MARK: - Sections

    /// Whole lines only, so text the user added to the end of a line counts as a change.
    private static func range(of section: String, in text: String) -> Range<String.Index>? {
        var searched = text.startIndex..<text.endIndex
        while let range = text.range(of: section, options: .literal, range: searched) {
            let startsLine = range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)].isNewline
            let endsLine = range.upperBound == text.endIndex || text[range.upperBound].isNewline
            if startsLine, endsLine { return range }
            searched = range.upperBound..<text.endIndex
        }
        return nil
    }

    private static func insert(_ section: MeetingExportSection, into text: inout String, beside sections: [MeetingExportSection]) {
        let placed = sections.compactMap { known in self.range(of: known.markdown, in: text).map { (order: known.order, range: $0) } }
        if let before = placed.filter({ $0.order < section.order }).max(by: { $0.order < $1.order }) {
            text.insert(contentsOf: "\n\n\(section.markdown)", at: before.range.upperBound)
        } else if let after = placed.min(by: { $0.order < $1.order }) {
            text.insert(contentsOf: "\(section.markdown)\n\n", at: after.range.lowerBound)
        } else {
            text = text.trimmingCharacters(in: .newlines) + "\n\n\(section.markdown)\n"
        }
    }

    // MARK: - Files

    /// A bookmark, so a note moved or renamed in Obsidian is still found.
    private static func location(of url: URL) throws -> String {
        try url.bookmarkData().base64EncodedString()
    }

    private static func locate(_ location: String) -> URL? {
        var isStale = false
        guard let bookmark = Data(base64Encoded: location),
              let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        // Deleting a note moves it to the Mac's trash or the vault's own.
        return url.pathComponents.contains { $0 == ".Trash" || $0 == ".trash" || $0 == ".Trashes" } ? nil : url
    }

    /// Unlike an atomic write, this keeps the file's creation date, which Obsidian sorts by.
    private static func replaceContents(of url: URL, with text: String) throws {
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let replacement = directory.appendingPathComponent(url.lastPathComponent)
        try Data(text.utf8).write(to: replacement)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
    }

    /// The meeting's title. Obsidian shows the file name as the note's title, so a date is added only
    /// when another note already has the name.
    private static func availableURL(for document: MeetingExportDocument, in folder: URL, current: URL?) -> URL {
        let name = self.fileName(for: document.title)
        let dated = "\(name) \(self.format(document.startedAt, "yyyy-MM-dd HH.mm"))"
        var candidates = [name, "\(name) \(self.format(document.startedAt, "yyyy-MM-dd"))", dated]
        var copy = 2
        while true {
            let candidate = candidates.isEmpty ? "\(dated) \(copy)" : candidates.removeFirst()
            if candidates.isEmpty { copy += 1 }
            let url = folder.appendingPathComponent("\(candidate).md")
            // The volume may ignore case, so a change of case only finds the note itself.
            if !FileManager.default.fileExists(atPath: url.path) || url.lastPathComponent.lowercased() == current?.lastPathComponent.lowercased() {
                return url
            }
        }
    }

    /// The title with only what file names cannot hold, and `# ^ |` from Obsidian links, replaced.
    private static func fileName(for title: String) -> String {
        let removed = CharacterSet(charactersIn: "*?\"<>#^").union(.controlCharacters).union(.newlines)
        var name = title
            .replacingOccurrences(of: ": ", with: " - ")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:|")).joined(separator: "-")
            .components(separatedBy: removed).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        // A leading dot hides the file.
        name = String(name.drop { $0 == "." || $0 == " " })
        // File names are limited to 255 bytes, and one character can take many.
        while name.utf8.count > 200 {
            name.removeLast()
        }
        return name.isEmpty ? "Meeting" : name
    }

    private static func format(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
