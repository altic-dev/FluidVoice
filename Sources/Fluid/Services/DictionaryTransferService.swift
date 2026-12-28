import AppKit
import Foundation

struct DictionaryTransferReplacement: Codable, Equatable {
    let from: [String]
    let to: String
    let caseSensitive: Bool

    init(from: [String], to: String, caseSensitive: Bool = false) {
        self.from = from
        self.to = to
        self.caseSensitive = caseSensitive
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.from) {
            self.from = try Self.decodeStringList(from: container, key: .from)
        } else if container.contains(.triggers) {
            self.from = try Self.decodeStringList(from: container, key: .triggers)
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.from,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected from or triggers.")
            )
        }

        self.caseSensitive = try container.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        self.to = try container.decodeIfPresent(String.self, forKey: .to)
            ?? container.decode(String.self, forKey: .replacement)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.from, forKey: .from)
        try container.encode(self.to, forKey: .to)
        if self.caseSensitive { try container.encode(true, forKey: .caseSensitive) }
    }

    private enum CodingKeys: String, CodingKey {
        case from
        case to
        case triggers
        case replacement
        case caseSensitive
    }

    private static func decodeStringList(
        from container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) throws -> [String] {
        if let values = try? container.decodeIfPresent([String].self, forKey: key) {
            return values
        }
        if let value = try? container.decodeIfPresent(String.self, forKey: key) {
            return [value]
        }
        if try container.decodeNil(forKey: key) {
            return []
        }
        var codingPath = container.codingPath
        codingPath.append(key)
        throw DecodingError.typeMismatch(
            [String].self,
            DecodingError.Context(codingPath: codingPath, debugDescription: "Expected a string or list of strings.")
        )
    }
}

struct DictionaryTransferDocument: Codable, Equatable {
    let replacements: [DictionaryTransferReplacement]
    let customWords: [DictionaryTransferCustomWord]

    init(replacements: [DictionaryTransferReplacement], customWords: [String]) {
        self.init(
            replacements: replacements,
            customWordEntries: customWords.map { DictionaryTransferCustomWord(text: $0, weight: nil) }
        )
    }

    init(replacements: [DictionaryTransferReplacement], customWordEntries: [DictionaryTransferCustomWord]) {
        self.replacements = replacements
        self.customWords = customWordEntries
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let replacements = try Self.decodeReplacements(from: container)
        let customWords = try Self.decodeCustomWords(from: container)

        guard replacements.found || customWords.found else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected replacements, customWords, terms, or API items/entries."
                )
            )
        }

        self.replacements = replacements.values
        self.customWords = customWords.values
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.replacements, forKey: .replacements)
        try container.encode(self.customWords, forKey: .customWords)
    }

    private enum CodingKeys: String, CodingKey {
        case replacements
        case customWords
        case terms
        case items
        case entries
    }

    private static func decodeReplacements(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> (found: Bool, values: [DictionaryTransferReplacement]) {
        if container.contains(.replacements) {
            return try (true, container.decode([DictionaryTransferReplacement].self, forKey: .replacements))
        }
        if container.contains(.items),
           let replacements = try? container.decode([DictionaryTransferReplacement].self, forKey: .items)
        {
            return (true, replacements)
        }
        if container.contains(.entries),
           let replacements = try? container.decode([DictionaryTransferReplacement].self, forKey: .entries)
        {
            return (true, replacements)
        }
        return (false, [])
    }

    private static func decodeCustomWords(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> (found: Bool, values: [DictionaryTransferCustomWord]) {
        let customWords = try Self.decodeCustomWordValues(from: container, key: .customWords)
        if customWords.found {
            return customWords
        }
        let terms = try Self.decodeCustomWordValues(from: container, key: .terms)
        if terms.found {
            return terms
        }
        if container.contains(.items),
           let items = try? Self.decodeCustomWordValues(from: container, key: .items),
           items.found
        {
            return items
        }
        if container.contains(.entries),
           let entries = try? Self.decodeCustomWordValues(from: container, key: .entries),
           entries.found
        {
            return entries
        }
        return (false, [])
    }

    private static func decodeCustomWordValues(
        from container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) throws -> (found: Bool, values: [DictionaryTransferCustomWord]) {
        guard container.contains(key) else { return (false, []) }
        return try (true, container.decode([DictionaryTransferCustomWord].self, forKey: key))
    }
}

struct DictionaryTransferCustomWord: Codable, Equatable {
    let text: String
    let weight: Float?

    init(text: String, weight: Float?) {
        self.text = text
        self.weight = weight
    }

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.text = text
            self.weight = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.weight = try container.decodeIfPresent(Float.self, forKey: .weight)
    }

    func encode(to encoder: Encoder) throws {
        if self.weight == nil {
            var container = encoder.singleValueContainer()
            try container.encode(self.text)
            return
        }

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.text, forKey: .text)
        try container.encodeIfPresent(self.weight, forKey: .weight)
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case weight
    }
}

enum DictionaryTransferImportMode {
    case merge
    case replace
}

struct DictionaryTransferState {
    let replacements: [SettingsStore.CustomDictionaryEntry]
    let customWords: [ParakeetVocabularyStore.VocabularyConfig.Term]
}

struct DictionaryTransferSummary {
    let replacementCount: Int
    let customWordCount: Int
}

enum DictionaryTransferServiceError: LocalizedError {
    case invalidJSON
    case airDropUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "The selected file is not a valid FluidVoice dictionary file."
        case .airDropUnavailable:
            return "Turn on Wi-Fi and Bluetooth, then try again."
        }
    }
}

@MainActor
final class DictionaryTransferService: NSObject, NSSharingServiceDelegate {
    static let shared = DictionaryTransferService()

    nonisolated static var phoneShareDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FluidVoiceDictionaryShares", isDirectory: true)
    }

    private static let importedCustomWordWeight: Float = 10.0
    private static let maxCustomWords = 256
    private static let phoneDictionaryFilename = "FluidVoice Dictionary.fluiddictionary"
    private static let completedShareCleanupDelay: Duration = .seconds(60)
    private nonisolated static let staleShareMaxAge: TimeInterval = 3600

    private struct ActivePhoneShare {
        let service: NSSharingService
        let folder: URL
    }

    private var activePhoneShares: [ObjectIdentifier: ActivePhoneShare] = [:]

    override private init() {
        super.init()
    }

    func makeExportDocument() throws -> DictionaryTransferDocument {
        try DictionaryTransferDocument(
            replacements: SettingsStore.shared.customDictionaryEntries.compactMap(Self.exportReplacement(from:)),
            customWordEntries: Self.exportCustomWords(from: ParakeetVocabularyStore.shared.loadUserBoostTerms())
        )
    }

    /// The iPhone app claims this file extension, so AirDrop opens the file there.
    func writePhoneDictionary(
        in rootDirectory: URL = DictionaryTransferService.phoneShareDirectory
    ) throws -> URL {
        let document = try Self.phoneDocument(
            entries: SettingsStore.shared.customDictionaryEntries,
            customWords: ParakeetVocabularyStore.shared.loadUserBoostTerms()
        )
        let fm = FileManager.default
        try fm.createDirectory(
            at: rootDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let shareFolder = rootDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(
            at: shareFolder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file = shareFolder.appendingPathComponent(Self.phoneDictionaryFilename)
        do {
            try self.encode(document).write(to: file, options: .atomic)
        } catch {
            try? fm.removeItem(at: shareFolder)
            throw error
        }
        return file
    }

    func sendPhoneDictionary() throws {
        let file = try self.writePhoneDictionary()
        let folder = file.deletingLastPathComponent()
        guard let airDrop = NSSharingService(named: .sendViaAirDrop),
              airDrop.canPerform(withItems: [file])
        else {
            try? FileManager.default.removeItem(at: folder)
            throw DictionaryTransferServiceError.airDropUnavailable
        }
        airDrop.delegate = self
        self.activePhoneShares[ObjectIdentifier(airDrop)] = ActivePhoneShare(service: airDrop, folder: folder)
        airDrop.perform(withItems: [file])
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        self.finishPhoneShare(for: sharingService, delay: nil)
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        // macOS can invoke didShareItems before AirDrop finishes copying the file (rdar://63030288).
        self.finishPhoneShare(for: sharingService, delay: Self.completedShareCleanupDelay)
    }

    nonisolated static func cleanupStalePhoneShares(
        in rootDirectory: URL = DictionaryTransferService.phoneShareDirectory,
        olderThan maxAge: TimeInterval = DictionaryTransferService.staleShareMaxAge,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for item in items {
            let modifiedAt = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let age = modifiedAt.map { now.timeIntervalSince($0) } ?? .infinity
            guard age >= maxAge else { continue }
            try? fm.removeItem(at: item)
        }
    }

    private func finishPhoneShare(for sharingService: NSSharingService, delay: Duration?) {
        guard let share = self.activePhoneShares.removeValue(forKey: ObjectIdentifier(sharingService)) else { return }
        sharingService.delegate = nil
        let folder = share.folder
        guard let delay else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: delay)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Words learned only from the user's voice have no spellings to replace, so they travel as custom words.
    static func phoneDocument(
        entries: [SettingsStore.CustomDictionaryEntry],
        customWords: [ParakeetVocabularyStore.VocabularyConfig.Term]
    ) -> DictionaryTransferDocument {
        let voiceLearnedWords = entries.filter(\.triggers.isEmpty).map {
            DictionaryTransferCustomWord(text: $0.replacement, weight: nil)
        }
        return DictionaryTransferDocument(
            replacements: entries.compactMap(self.exportReplacement(from:)),
            customWordEntries: self.exportCustomWords(
                from: self.exportCustomWords(from: customWords) + voiceLearnedWords
            )
        )
    }

    func encode(_ document: DictionaryTransferDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Self.normalizedDocument(document))
    }

    func decode(_ data: Data) throws -> DictionaryTransferDocument {
        do {
            let document = try JSONDecoder().decode(DictionaryTransferDocument.self, from: data)
            return Self.normalizedDocument(document)
        } catch {
            throw DictionaryTransferServiceError.invalidJSON
        }
    }

    @discardableResult
    func restore(_ document: DictionaryTransferDocument, mode: DictionaryTransferImportMode) throws -> DictionaryTransferSummary {
        let currentWords = try ParakeetVocabularyStore.shared.loadUserBoostTerms()
        let state = try Self.importState(
            document: document,
            mode: mode,
            currentReplacements: SettingsStore.shared.customDictionaryEntries,
            currentCustomWords: currentWords
        )

        if state.customWords != currentWords {
            try ParakeetVocabularyStore.shared.saveUserBoostTerms(state.customWords)
        }
        SettingsStore.shared.customDictionaryEntries = state.replacements

        return DictionaryTransferSummary(
            replacementCount: state.replacements.count,
            customWordCount: state.customWords.count
        )
    }

    func suggestedFilename(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        return "FluidVoice_Dictionary_\(formatter.string(from: date)).json"
    }

    static func importState(
        document: DictionaryTransferDocument,
        mode: DictionaryTransferImportMode,
        currentReplacements: [SettingsStore.CustomDictionaryEntry],
        currentCustomWords: [ParakeetVocabularyStore.VocabularyConfig.Term]
    ) throws -> DictionaryTransferState {
        let normalizedDocument = self.normalizedDocument(document)
        var replacements = mode == .replace ? [] : currentReplacements
        for replacement in normalizedDocument.replacements {
            guard let entry = self.storeReplacement(from: replacement) else { continue }
            self.upsert(entry, into: &replacements)
        }

        var customWords = mode == .replace ? [] : currentCustomWords
        for word in normalizedDocument.customWords {
            guard customWords.count < self.maxCustomWords else { break }
            if customWords.contains(where: { $0.text.caseInsensitiveCompare(word.text) == .orderedSame }) {
                continue
            }
            customWords.append(
                ParakeetVocabularyStore.VocabularyConfig.Term(
                    text: word.text,
                    weight: word.weight ?? self.importedCustomWordWeight,
                    aliases: []
                )
            )
        }

        return DictionaryTransferState(replacements: replacements, customWords: customWords)
    }

    private static func normalizedDocument(_ document: DictionaryTransferDocument) -> DictionaryTransferDocument {
        DictionaryTransferDocument(
            replacements: document.replacements.compactMap(self.exportReplacement(from:)),
            customWordEntries: self.exportCustomWords(from: document.customWords)
        )
    }

    private static func exportReplacement(from entry: SettingsStore.CustomDictionaryEntry) -> DictionaryTransferReplacement? {
        let from = self.normalizedUniqueStrings(entry.triggers, caseSensitive: entry.caseSensitive)
        let to = SettingsStore.CustomDictionaryEntry.sanitizedReplacement(entry.replacement)
        guard !from.isEmpty, !to.isEmpty else { return nil }
        return DictionaryTransferReplacement(from: from, to: to, caseSensitive: entry.caseSensitive)
    }

    private static func exportReplacement(from replacement: DictionaryTransferReplacement) -> DictionaryTransferReplacement? {
        let from = self.normalizedUniqueStrings(replacement.from, caseSensitive: replacement.caseSensitive)
        let to = SettingsStore.CustomDictionaryEntry.sanitizedReplacement(replacement.to)
        guard !from.isEmpty, !to.isEmpty else { return nil }
        return DictionaryTransferReplacement(from: from, to: to, caseSensitive: replacement.caseSensitive)
    }

    private static func storeReplacement(
        from replacement: DictionaryTransferReplacement
    ) -> SettingsStore.CustomDictionaryEntry? {
        let from = self.normalizedUniqueStrings(replacement.from, caseSensitive: replacement.caseSensitive)
        let to = SettingsStore.CustomDictionaryEntry.sanitizedReplacement(replacement.to)
        guard !from.isEmpty, !to.isEmpty else { return nil }
        return SettingsStore.CustomDictionaryEntry(triggers: from, replacement: to, caseSensitive: replacement.caseSensitive)
    }

    private static func exportCustomWords(
        from terms: [ParakeetVocabularyStore.VocabularyConfig.Term]
    ) -> [DictionaryTransferCustomWord] {
        self.exportCustomWords(
            from: terms.map { DictionaryTransferCustomWord(text: $0.text, weight: $0.weight) }
        )
    }

    private static func exportCustomWords(
        from words: [DictionaryTransferCustomWord]
    ) -> [DictionaryTransferCustomWord] {
        var seen: Set<String> = []
        var result: [DictionaryTransferCustomWord] = []
        result.reserveCapacity(words.count)

        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let key = text.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(DictionaryTransferCustomWord(text: text, weight: word.weight))
        }

        return result
    }

    private static func upsert(
        _ entry: SettingsStore.CustomDictionaryEntry,
        into entries: inout [SettingsStore.CustomDictionaryEntry]
    ) {
        let matchingIndex = entries.firstIndex {
            $0.caseSensitive == entry.caseSensitive && ($0.caseSensitive ? $0.replacement == entry.replacement : $0.replacement.caseInsensitiveCompare(entry.replacement) == .orderedSame)
        }
        let replacementID = matchingIndex.map { entries[$0].id } ?? entry.id
        let replacementText = matchingIndex.map { entries[$0].replacement } ?? entry.replacement
        let previousTriggers = matchingIndex.map { entries[$0].triggers } ?? []
        let combinedTriggers = self.normalizedUniqueStrings(previousTriggers + entry.triggers, caseSensitive: entry.caseSensitive)

        entries.removeAll {
            $0.caseSensitive == entry.caseSensitive && ($0.caseSensitive ? $0.replacement == entry.replacement : $0.replacement.caseInsensitiveCompare(entry.replacement) == .orderedSame)
        }

        entries = entries.compactMap { existing in
            let remainingTriggers = existing.triggers.filter { trigger in
                !combinedTriggers.contains {
                    SettingsStore.CustomDictionaryEntry.triggersOverlap(trigger, caseSensitive: existing.caseSensitive, $0, caseSensitive: entry.caseSensitive)
                }
            }
            guard !remainingTriggers.isEmpty else { return nil }
            return SettingsStore.CustomDictionaryEntry(
                id: existing.id,
                triggers: remainingTriggers,
                replacement: existing.replacement,
                caseSensitive: existing.caseSensitive
            )
        }

        entries.append(
            SettingsStore.CustomDictionaryEntry(
                id: replacementID,
                triggers: combinedTriggers,
                replacement: replacementText,
                caseSensitive: entry.caseSensitive
            )
        )
    }

    private static func normalizedUniqueStrings(_ values: [String], caseSensitive: Bool) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(values.count)

        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let output = trimmed
            let key = caseSensitive ? output : output.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(output)
        }

        return result
    }
}
