import Foundation

/// A Granola-compatible client/project folder for organizing meetings.
///
/// Foundation-only so both the `FluidVoice` app target and the `fluidvoice` CLI/MCP target share
/// the exact same folder model, registry persistence (`folders.json`), and domain auto-match rules.
nonisolated struct MeetingFolder: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var diskFolderName: String
    var description: String? = nil
    var visibility: String? = nil
    var domainRules: [String] = []
    var titleKeywords: [String] = []
    var granolaURL: String? = nil

    init(
        id: String,
        name: String,
        diskFolderName: String? = nil,
        description: String? = nil,
        visibility: String? = nil,
        domainRules: [String] = [],
        titleKeywords: [String] = [],
        granolaURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.diskFolderName = diskFolderName ?? Self.sanitizeDiskFolderName(name, fallback: id)
        self.description = description
        self.visibility = visibility
        self.domainRules = domainRules.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        self.titleKeywords = titleKeywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        self.granolaURL = granolaURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, diskFolderName, description, visibility, domainRules, titleKeywords, granolaURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.diskFolderName = try container.decodeIfPresent(String.self, forKey: .diskFolderName)
            ?? Self.sanitizeDiskFolderName(self.name, fallback: self.id)
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        self.domainRules = try container.decodeIfPresent([String].self, forKey: .domainRules) ?? []
        self.titleKeywords = try container.decodeIfPresent([String].self, forKey: .titleKeywords) ?? []
        self.granolaURL = try container.decodeIfPresent(String.self, forKey: .granolaURL)
    }

    /// Sanitizes a folder name for safe on-disk directory naming.
    static func sanitizeDiskFolderName(_ raw: String, maxLength: Int = 64, fallback: String = "Untitled") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|\r\n\t")
        var replaced = ""
        var inIllegal = false
        for scalar in trimmed.unicodeScalars {
            if illegal.contains(scalar) {
                if !inIllegal {
                    replaced.append("-")
                    inIllegal = true
                }
            } else {
                replaced.unicodeScalars.append(scalar)
                inIllegal = false
            }
        }
        let collapsed = replaced
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        guard !collapsed.isEmpty else { return fallback }
        if collapsed.count <= maxLength {
            return collapsed
        }
        let truncated = String(collapsed.prefix(maxLength))
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return truncated.isEmpty ? fallback : truncated
    }
}

/// Persisted at `<MeetingsRoot>/folders.json`.
nonisolated struct MeetingFolderRegistry: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = Self.currentSchemaVersion
    var updatedAt: Date = .init()
    var folders: [MeetingFolder]

    /// Default client folders list starts empty so users define their own folders and domain rules.
    static let defaultClientFolders: [MeetingFolder] = []

    static func defaultRegistry(now: Date = Date()) -> Self {
        Self(schemaVersion: self.currentSchemaVersion, updatedAt: now, folders: self.defaultClientFolders)
    }

    /// Finds a folder by exact ID or case-insensitive display/disk name.
    func folder(matching identifierOrName: String) -> MeetingFolder? {
        let needle = identifierOrName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let folded = needle.lowercased()
        if let exact = self.folders.first(where: { $0.id.lowercased() == folded }) {
            return exact
        }
        return self.folders.first {
            $0.name.lowercased() == folded || $0.diskFolderName.lowercased() == folded
        }
    }

    /// Merges incoming folders while keeping existing
    /// domain rules and deduplicating by ID or case-insensitive name.
    mutating func mergeFolders(_ incoming: [MeetingFolder], now: Date = Date()) {
        for folder in incoming {
            if let existingIndex = self.folders.firstIndex(where: { $0.id == folder.id }) {
                var merged = self.folders[existingIndex]
                if !folder.name.isEmpty { merged.name = folder.name }
                if !folder.diskFolderName.isEmpty { merged.diskFolderName = folder.diskFolderName }
                if merged.description == nil { merged.description = folder.description }
                if merged.visibility == nil { merged.visibility = folder.visibility }
                if merged.granolaURL == nil { merged.granolaURL = folder.granolaURL }
                merged.domainRules = Array(Set(merged.domainRules).union(folder.domainRules)).sorted()
                merged.titleKeywords = Array(Set(merged.titleKeywords).union(folder.titleKeywords)).sorted()
                self.folders[existingIndex] = merged
            } else if let nameIndex = self.folders.firstIndex(where: {
                $0.name.caseInsensitiveCompare(folder.name) == .orderedSame
            }) {
                var merged = self.folders[nameIndex]
                merged.domainRules = Array(Set(merged.domainRules).union(folder.domainRules)).sorted()
                merged.titleKeywords = Array(Set(merged.titleKeywords).union(folder.titleKeywords)).sorted()
                if merged.description == nil { merged.description = folder.description }
                if merged.granolaURL == nil { merged.granolaURL = folder.granolaURL }
                self.folders[nameIndex] = merged
            } else {
                self.folders.append(folder)
            }
        }
        self.updatedAt = now
    }
}

/// Pure folder auto-assignment matcher using calendar attendee domains and meeting titles.
nonisolated enum MeetingFolderMatcher {
    /// Consumer and generic conferencing domains that should never match a client folder.
    static let ignoredEmailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
        "yahoo.com", "outlook.com", "hotmail.com", "live.com", "msn.com",
        "proton.me", "protonmail.com", "aol.com", "fastmail.com",
        "calendar.google.com", "group.calendar.google.com", "resource.calendar.google.com",
    ]

    /// Extracts a normalized lowercase domain from an email address or bare domain string.
    static func normalizedDomain(from raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("mailto:") {
            value = String(value.dropFirst("mailto:".count))
        }
        if let at = value.lastIndex(of: "@") {
            value = String(value[value.index(after: at)...])
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " <>()[]\"'"))
        guard value.contains("."), !value.contains(" "), !value.contains("/") else { return nil }
        return value
    }

    /// Returns all matching folders ordered deterministically (domain matches first, then title matches).
    static func matchFolders(
        title: String,
        calendarTitle: String? = nil,
        attendeeDomains: [String] = [],
        attendeeEmails: [String] = [],
        in folders: [MeetingFolder]
    ) -> [MeetingFolder] {
        var domains = Set<String>()
        for raw in attendeeDomains + attendeeEmails {
            if let domain = Self.normalizedDomain(from: raw), !Self.ignoredEmailDomains.contains(domain) {
                domains.insert(domain)
            }
        }

        let searchableTitles = [title, calendarTitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.lowercased() }

        var matchedByDomain: [MeetingFolder] = []
        var matchedByTitle: [MeetingFolder] = []
        var seenIDs = Set<String>()

        for folder in folders {
            let domainHit = folder.domainRules.contains { rule in
                let normalizedRule = rule.lowercased()
                return domains.contains { domain in
                    domain == normalizedRule || domain.hasSuffix("." + normalizedRule)
                }
            }
            if domainHit, seenIDs.insert(folder.id).inserted {
                matchedByDomain.append(folder)
            }
        }

        for folder in folders where !seenIDs.contains(folder.id) {
            let keywords = folder.titleKeywords.isEmpty ? [folder.name.lowercased()] : folder.titleKeywords
            let titleHit = searchableTitles.contains { candidateTitle in
                keywords.contains { keyword in
                    Self.containsWholePhrase(keyword, in: candidateTitle)
                }
            }
            if titleHit, seenIDs.insert(folder.id).inserted {
                matchedByTitle.append(folder)
            }
        }

        return matchedByDomain + matchedByTitle
    }

    /// Word-boundary phrase check so short names like "Ops" don't match "drops" or "stops".
    private static func containsWholePhrase(_ phrase: String, in text: String) -> Bool {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        let pattern = "(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Lightweight persistence for `<MeetingsRoot>/folders.json`, shared by app and CLI/MCP.
nonisolated enum MeetingFolderStore {
    static let fileName = "folders.json"

    static func fileURL(in root: URL) -> URL {
        root.appendingPathComponent(self.fileName, isDirectory: false)
    }

    /// Loads `folders.json`, seeding default client rules if the file does not exist yet.
    static func load(from root: URL, fileManager: FileManager = .default) -> MeetingFolderRegistry {
        let url = Self.fileURL(in: root)
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else {
            return .defaultRegistry()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(MeetingFolderRegistry.self, from: data) {
            return decoded
        }
        return .defaultRegistry()
    }

    /// Saves `folders.json` atomically with owner-only permissions.
    static func save(_ registry: MeetingFolderRegistry, to root: URL, fileManager: FileManager = .default) throws {
        if !fileManager.fileExists(atPath: root.path) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(registry)
        let url = Self.fileURL(in: root)
        try data.write(to: url, options: .atomic)
    }

    /// Ensures `folders.json` exists on disk with default client rules and returns it.
    @discardableResult
    static func ensureInitialized(in root: URL, fileManager: FileManager = .default) throws -> MeetingFolderRegistry {
        let url = Self.fileURL(in: root)
        if fileManager.fileExists(atPath: url.path) {
            return Self.load(from: root, fileManager: fileManager)
        }
        let registry = MeetingFolderRegistry.defaultRegistry()
        try Self.save(registry, to: root, fileManager: fileManager)
        return registry
    }

    /// Creates a new custom folder, saves `folders.json`, and returns the created folder.
    @discardableResult
    static func createFolder(
        name: String,
        description: String? = nil,
        domainRules: [String] = [],
        titleKeywords: [String] = [],
        in root: URL,
        fileManager: FileManager = .default
    ) throws -> MeetingFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "MeetingFolderStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Folder name cannot be empty."])
        }
        var registry = Self.load(from: root, fileManager: fileManager)
        if let existing = registry.folder(matching: trimmed) {
            return existing
        }
        let slug = MeetingFolder.sanitizeDiskFolderName(trimmed, maxLength: 32, fallback: "folder")
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
        let folder = MeetingFolder(
            id: "fol_\(slug)_\(UUID().uuidString.prefix(6).lowercased())",
            name: trimmed,
            diskFolderName: MeetingFolder.sanitizeDiskFolderName(trimmed),
            description: description,
            visibility: "workspace",
            domainRules: domainRules,
            titleKeywords: titleKeywords.isEmpty ? [trimmed.lowercased()] : titleKeywords
        )
        registry.folders.append(folder)
        registry.updatedAt = Date()
        try Self.save(registry, to: root, fileManager: fileManager)
        return folder
    }
}
