import AppKit
import Combine
import Foundation

/// How much Fluid Intelligence changes what was said.
nonisolated enum CleanupLevel: String, Codable, CaseIterable, Identifiable {
    case none
    case prose
    case balanced
    case structured

    var id: String {
        self.rawValue
    }

    /// The style Fluid Intelligence's context models (Splash, Ripple) read for one dictation; nil is their normal style.
    var fluidIntelligenceStyle: String? {
        switch self {
        case .prose: "fewer lists"
        case .structured: "more lists and paragraphs"
        case .none, .balanced: nil
        }
    }

    /// Light cleanup and Organized (`structured`, kept as the saved name) need a model trained on styles; the others
    /// work with any model.
    var needsStyleModel: Bool {
        self.fluidIntelligenceStyle != nil
    }
}

/// How dictated text looks after cleanup. Each case behaves exactly as FluidDecode's
/// `tests/dictation_style/cases.jsonl` says, which is what the iPhone keyboard does.
nonisolated enum DictationTextStyle: String, Codable, CaseIterable, Identifiable {
    case formal
    case casual
    case veryCasual

    var id: String {
        self.rawValue
    }

    private static let caseSensitiveUnits: Set<String> = [
        "B", "b", "KB", "Kb", "MB", "Mb", "GB", "Gb", "TB", "Tb", "KiB", "MiB", "GiB", "TiB",
    ]
    private static let droppedPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", "…"]

    func apply(to text: String) -> String {
        let text = Self.withoutListItemPeriods(text)
        switch self {
        case .formal:
            return text
        case .casual:
            var result = text
            if let end = result.lastIndex(where: { !$0.isWhitespace }), result[end] == "." {
                result.remove(at: end)
            }
            return result
        case .veryCasual:
            var output = ""
            var token = ""
            var lineStart = true
            for character in text {
                if character.isWhitespace {
                    output += Self.veryCasualToken(token, lineStart: lineStart)
                    if !token.isEmpty { lineStart = false }
                    if character.isNewline { lineStart = true }
                    token = ""
                    output.append(character)
                } else {
                    token.append(character)
                }
            }
            return output + Self.veryCasualToken(token, lineStart: lineStart)
        }
    }

    private static let listMarker = #"^\s*(?:[-*•]|[0-9]{1,3}[.)])\s+"#
    private static let abbreviations: Set<String> = ["etc", "inc", "ltd", "co", "jr", "sr", "vs", "dr", "mr", "mrs", "ms", "st"]

    /// A list item is a phrase, so it ends without a period in every style. An item of more than one sentence keeps
    /// its periods, and so do abbreviations ("etc.", "a.m.") and ellipses. Shared rule: tests/dictation_style.
    static func withoutListItemPeriods(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let marker = line.range(of: listMarker, options: .regularExpression),
                  let end = line.lastIndex(where: { !$0.isWhitespace }), end >= marker.upperBound, line[end] == "."
            else { return String(line) }
            let item = line[marker.upperBound..<end]
            let lastWord = item.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            let keepsPeriod = item.hasSuffix(".")
                || item.range(of: #"[.!?]\s+\S"#, options: .regularExpression) != nil
                || lastWord.contains(".")
                || Self.abbreviations.contains(lastWord.lowercased())
            guard !keepsPeriod else { return String(line) }
            var trimmed = String(line)
            trimmed.remove(at: trimmed.index(trimmed.startIndex, offsetBy: line.distance(from: line.startIndex, to: end)))
            return trimmed
        }
        .joined(separator: "\n")
    }

    /// Keeps addresses, numbers, units, magnitudes and list numbers; lowercases and drops prose punctuation otherwise.
    private static func veryCasualToken(_ token: String, lineStart: Bool) -> String {
        let isAddress = token.contains("://") || token.contains("@") || token.hasPrefix("/") || token.hasPrefix("www.")
        if isAddress { return token }
        var characters = Self.caseSensitiveUnits.contains(token.trimmingCharacters(in: .punctuationCharacters))
            ? Array(token)
            : Array(token.lowercased())
        if token.range(of: #"^[0-9]+(?:\.[0-9]+)?[BM][.,!?;:…]*$"#, options: .regularExpression) != nil,
           let index = characters.firstIndex(where: { $0 == "b" || $0 == "m" })
        {
            characters[index] = characters[index] == "b" ? "B" : "M"
        }
        var kept: [Character] = []
        for (index, character) in characters.enumerated() {
            guard Self.droppedPunctuation.contains(character) else {
                kept.append(character)
                continue
            }
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if previous?.isNumber == true, next?.isNumber == true {
                kept.append(character)
            } else if character == ".", previous?.isNumber == true, next == nil, lineStart,
                      characters.dropLast().allSatisfy(\.isNumber)
            {
                kept.append(character)
            } else if character == ".", previous?.isLetter == true, next?.isLetter == true {
                kept.append(character)
            }
        }
        return String(kept)
    }
}

/// One kind of writing with its own cleanup level, style and apps. Everything else covers every app no other mode
/// lists, so it never lists apps itself.
nonisolated struct CleanupMode: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case work
        case personal
        case email
        case everythingElse
        case custom
    }

    struct App: Codable, Hashable {
        var bundleID: String
        var name: String
    }

    var id: String
    var kind: Kind
    var name: String
    var level: CleanupLevel
    var style: DictationTextStyle

    /// The Email tab is either No cleanup or the model's email format: greeting, paragraphs and a sign-off.
    var writesEmail: Bool {
        self.kind == .email && self.level != .none
    }

    /// What Fluid Intelligence reads for this mode's dictations; nil is its normal style.
    var fluidIntelligenceStyle: String? {
        self.writesEmail ? "email" : self.level.fluidIntelligenceStyle
    }

    /// An email is always formal; the other tabs use their writing tone.
    var textStyle: DictationTextStyle {
        self.kind == .email ? .formal : self.style
    }

    var apps: [App]
    /// Sites, as hosts: a browser tab on one of them follows this mode instead of the browser's own.
    var websites: [String] = []

    var listsApps: Bool {
        self.kind != .everythingElse
    }

    /// Sites each built-in mode starts with. Each is offered once, like the default apps.
    static let defaultWebsites: [(kind: Kind, site: String)] = [
        (.work, "app.slack.com"),
        (.work, "teams.microsoft.com"),
        (.work, "chat.google.com"),
        (.work, "linear.app"),
        (.work, "notion.so"),
        (.work, "docs.google.com"),
        (.work, "github.com"),
        (.work, "atlassian.net"),
        (.work, "app.asana.com"),
        (.personal, "web.whatsapp.com"),
        (.personal, "messenger.com"),
        (.personal, "web.telegram.org"),
        (.personal, "discord.com"),
        (.email, "mail.google.com"),
        (.email, "outlook.live.com"),
        (.email, "outlook.office.com"),
        (.email, "mail.yahoo.com"),
        (.email, "mail.proton.me"),
        (.email, "app.fastmail.com"),
        (.email, "mail.zoho.com"),
        (.email, "app.hey.com"),
        (.email, "mail.superhuman.com"),
        (.email, "mail.aol.com"),
    ]

    /// What a site is called on its tile: the product for the sites FluidVoice suggests, else the address, which may
    /// wrap only after its dots so it never breaks inside a word.
    static func websiteName(_ site: String) -> String {
        let names: [String: String] = [
            "app.slack.com": "Slack", "teams.microsoft.com": "Teams", "chat.google.com": "Google Chat",
            "linear.app": "Linear", "notion.so": "Notion", "docs.google.com": "Google Docs", "github.com": "GitHub",
            "atlassian.net": "Jira", "app.asana.com": "Asana", "web.whatsapp.com": "WhatsApp",
            "messenger.com": "Messenger", "web.telegram.org": "Telegram", "discord.com": "Discord",
            "mail.google.com": "Gmail", "outlook.live.com": "Outlook",
            "outlook.office.com": "Outlook 365", "mail.yahoo.com": "Yahoo Mail", "mail.proton.me": "Proton Mail",
            "app.fastmail.com": "Fastmail", "mail.zoho.com": "Zoho Mail", "app.hey.com": "HEY",
            "mail.superhuman.com": "Superhuman", "mail.aol.com": "AOL Mail",
        ]
        return names[site] ?? site.replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    /// A site as stored: its host, lowercased, without "www.". nil when the text isn't a web address.
    static func normalizedWebsite(_ text: String) -> String? {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !address.isEmpty, !address.contains(" ") else { return nil }
        if !address.contains("://") { address = "https://" + address }
        guard let host = URL(string: address)?.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".")
        else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A tab's host belongs to a site when it is the site or one of its subdomains.
    static func host(_ host: String, belongsTo site: String) -> Bool {
        guard let host = self.normalizedWebsite(host) else { return false }
        return host == site || host.hasSuffix("." + site)
    }

    static let builtInKinds: [Kind] = [.work, .personal, .email, .everythingElse]

    static func builtIn(_ kind: Kind, level: CleanupLevel) -> CleanupMode {
        switch kind {
        case .work: CleanupMode(id: "work", kind: .work, name: "Work", level: level, style: .formal, apps: [])
        case .personal: CleanupMode(id: "personal", kind: .personal, name: "Personal", level: level, style: .casual, apps: [])
        case .email: CleanupMode(id: "email", kind: .email, name: "Email", level: level, style: .formal, apps: [])
        case .everythingElse, .custom:
            CleanupMode(id: "everything-else", kind: .everythingElse, name: "Everything else", level: level, style: .formal, apps: [])
        }
    }

    /// Apps each built-in mode starts with when they are installed. Bundle IDs are lowercased, as app rules store them.
    static let defaultApps: [(kind: Kind, app: App)] = [
        (.work, App(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")),
        (.work, App(bundleID: "com.microsoft.teams2", name: "Microsoft Teams")),
        (.work, App(bundleID: "com.linear", name: "Linear")),
        (.work, App(bundleID: "notion.id", name: "Notion")),
        (.work, App(bundleID: "us.zoom.xos", name: "Zoom")),
        (.personal, App(bundleID: "com.apple.mobilesms", name: "Messages")),
        (.personal, App(bundleID: "net.whatsapp.whatsapp", name: "WhatsApp")),
        (.personal, App(bundleID: "com.tdesktop.telegram", name: "Telegram")),
        (.personal, App(bundleID: "ru.keepcoder.telegram", name: "Telegram")),
        (.personal, App(bundleID: "com.hnc.discord", name: "Discord")),
        (.email, App(bundleID: "com.apple.mail", name: "Mail")),
        (.email, App(bundleID: "com.microsoft.outlook", name: "Outlook")),
        (.email, App(bundleID: "com.readdle.smartemail-mac", name: "Spark")),
        (.email, App(bundleID: "com.superhuman.electron", name: "Superhuman")),
    ]

    /// Which default apps are installed. Reads the disk, so never call it on the main thread.
    static func installedDefaultAppIDs() -> Set<String> {
        Set(self.defaultApps.map(\.app.bundleID).filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        })
    }

    /// Every built-in mode exactly once and in order, custom modes after them, each app in one mode only.
    static func repaired(_ modes: [CleanupMode], level: @autoclosure () -> CleanupLevel) -> [CleanupMode] {
        var builtIns: [CleanupMode] = self.builtInKinds.map { kind in
            modes.first { $0.kind == kind } ?? self.builtIn(kind, level: level())
        }
        var customs = modes.filter { $0.kind == .custom }
        var seen = Set<String>()
        var seenSites = Set<String>()
        /// A browser is never placed whole; its sites are. Browsers saved before that rule drop out here.
        func unique(_ apps: [App]) -> [App] {
            apps.filter { !WebBrowsers.contains($0.bundleID) && seen.insert($0.bundleID).inserted }
        }
        func uniqueSites(_ sites: [String]) -> [String] {
            sites.compactMap(self.normalizedWebsite).filter { seenSites.insert($0).inserted }
        }
        for index in builtIns.indices {
            builtIns[index].apps = builtIns[index].listsApps ? unique(builtIns[index].apps) : []
            builtIns[index].websites = builtIns[index].listsApps ? uniqueSites(builtIns[index].websites) : []
        }
        for index in customs.indices {
            customs[index].apps = unique(customs[index].apps)
            customs[index].websites = uniqueSites(customs[index].websites)
        }
        return builtIns + customs
    }
}

extension CleanupMode {
    private enum CodingKeys: String, CodingKey {
        case id, kind, name, level, style, apps, websites
    }

    /// Modes saved before websites existed have no "websites" key; they load with none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.kind = try container.decode(Kind.self, forKey: .kind)
        self.name = try container.decode(String.self, forKey: .name)
        self.level = try container.decode(CleanupLevel.self, forKey: .level)
        self.style = try container.decode(DictationTextStyle.self, forKey: .style)
        self.apps = try container.decode([App].self, forKey: .apps)
        self.websites = try container.decodeIfPresent([String].self, forKey: .websites) ?? []
    }
}

extension SettingsStore {
    static let cleanupModesKey = "CleanupModes"
    static let cleanupModeSeededWebsitesKey = "CleanupModeSeededWebsites"
    static let cleanupModeSeededAppsKey = "CleanupModeSeededApps"
    /// Where the single cleanup style lived before modes; read once to start every mode at the same level.
    static let legacyFluidIntelligenceStyleKey = "FluidIntelligenceDictationStyle"

    var cleanupModes: [CleanupMode] {
        get {
            // The starting level is only worked out when a tab is created, never on an ordinary read.
            guard let data = UserDefaults.standard.data(forKey: Self.cleanupModesKey),
                  let modes = try? JSONDecoder().decode([CleanupMode].self, from: data)
            else {
                let level = self.legacyCleanupLevel
                return CleanupMode.builtInKinds.map { CleanupMode.builtIn($0, level: level) }
            }
            return CleanupMode.repaired(modes, level: self.legacyCleanupLevel)
        }
        set {
            self.objectWillChange.send()
            let modes = CleanupMode.repaired(newValue, level: self.legacyCleanupLevel)
            if let data = try? JSONEncoder().encode(modes) {
                UserDefaults.standard.set(data, forKey: Self.cleanupModesKey)
            }
            UserDefaults.standard.removeObject(forKey: Self.legacyFluidIntelligenceStyleKey)
        }
    }

    /// The level every mode starts at, so upgrading changes nothing until a mode is edited.
    private var legacyCleanupLevel: CleanupLevel {
        Self.startingCleanupLevel(
            legacyStyle: UserDefaults.standard.string(forKey: Self.legacyFluidIntelligenceStyleKey),
            hasModel: PrivateAIProviderPromptFormat.isAvailable(settings: self)
        )
    }

    /// Every tab starts at Balanced, or at the style picked before tabs existed. With no cleanup model on this Mac
    /// they start at No cleanup. A dictation key's off switch stays separate, so turning it on later just works.
    static func startingCleanupLevel(legacyStyle: String?, hasModel: Bool) -> CleanupLevel {
        guard hasModel else { return .none }
        return CleanupLevel.allCases.first { legacyStyle != nil && $0.fluidIntelligenceStyle == legacyStyle } ?? .balanced
    }

    /// The mode that decides dictation into an app. Email apps follow Everything else while the selected model
    /// can't write emails, so they still get cleanup.
    func cleanupMode(
        forApp appBundleID: String?,
        writesEmail: Bool = PrivateAIIntegrationService.selectedModelWritesEmail
    ) -> CleanupMode {
        let mode = self.websiteMode(forApp: appBundleID) ?? self.listingMode(forApp: appBundleID)
        guard mode.writesEmail, !writesEmail else { return mode }
        return self.listingMode(forApp: nil)
    }

    /// The mode listing the site open in the app's front tab, when the app is a browser this dictation reads.
    /// The most specific listed site wins, so gist.github.com in Personal beats github.com in Work.
    private func websiteMode(forApp appBundleID: String?) -> CleanupMode? {
        guard let host = DictationAppSession.shared.website(for: appBundleID) else { return nil }
        let matches = self.cleanupModes.filter(\.listsApps).flatMap { mode in
            mode.websites.filter { CleanupMode.host(host, belongsTo: $0) }.map { (mode: mode, length: $0.count) }
        }
        return matches.max { $0.length < $1.length }?.mode
    }

    /// The mode whose tab lists the app, else Everything else.
    func listingMode(forApp appBundleID: String?) -> CleanupMode {
        let modes = self.cleanupModes
        if let bundleID = Self.normalizedCleanupBundleID(appBundleID),
           let listing = modes.first(where: { $0.listsApps && $0.apps.contains { $0.bundleID == bundleID } })
        {
            return listing
        }
        return modes.first { $0.kind == .everythingElse } ?? CleanupMode.builtIn(.everythingElse, level: .balanced)
    }

    /// For one app, whether its mode cleans up. With no app named, the question is whether dictation cleans up
    /// anywhere, so one mode that does is enough: Speech & AI and Deactivate must not miss Work because Everything
    /// else is off.
    func cleansUp(
        forApp appBundleID: String?,
        writesEmail: Bool = PrivateAIIntegrationService.selectedModelWritesEmail
    ) -> Bool {
        guard appBundleID != nil else {
            return self.cleanupModes.contains { $0.level != .none && (!$0.writesEmail || writesEmail) }
        }
        return self.cleanupMode(forApp: appBundleID, writesEmail: writesEmail).level != .none
    }

    func setCleanupLevel(_ level: CleanupLevel, forMode id: String) {
        self.updateCleanupMode(id) { $0.level = level }
    }

    func setDictationTextStyle(_ style: DictationTextStyle, forMode id: String) {
        self.updateCleanupMode(id) { $0.style = style }
    }

    /// Puts an app in one mode and takes it out of every other place that decided its cleanup, so an app is never
    /// claimed twice. Moving it to Everything else just removes it.
    func moveApp(_ app: CleanupMode.App, toMode id: String) {
        guard let bundleID = Self.normalizedCleanupBundleID(app.bundleID), !WebBrowsers.contains(bundleID) else { return }
        var modes = self.cleanupModes
        guard let target = modes.firstIndex(where: { $0.id == id }) else { return }
        for index in modes.indices {
            modes[index].apps.removeAll { $0.bundleID == bundleID }
        }
        if modes[target].listsApps {
            modes[target].apps.append(CleanupMode.App(bundleID: bundleID, name: app.name))
        }
        self.cleanupModes = modes
        self.removeAppPromptBinding(for: .dictate, appBundleID: bundleID)
        self.markDefaultAppsSeeded([bundleID])
    }

    func removeAppFromCleanupModes(_ appBundleID: String) {
        guard let bundleID = Self.normalizedCleanupBundleID(appBundleID) else { return }
        var modes = self.cleanupModes
        guard modes.contains(where: { $0.apps.contains { $0.bundleID == bundleID } }) else { return }
        for index in modes.indices {
            modes[index].apps.removeAll { $0.bundleID == bundleID }
        }
        self.cleanupModes = modes
        self.markDefaultAppsSeeded([bundleID])
    }

    /// Puts a site in one mode and takes it out of the others; nil when the text isn't a web address.
    @discardableResult
    func moveWebsite(_ text: String, toMode id: String) -> String? {
        guard let site = CleanupMode.normalizedWebsite(text) else { return nil }
        var modes = self.cleanupModes
        guard let target = modes.firstIndex(where: { $0.id == id }) else { return nil }
        for index in modes.indices {
            modes[index].websites.removeAll { $0 == site }
        }
        if modes[target].listsApps { modes[target].websites.append(site) }
        self.cleanupModes = modes
        self.markDefaultWebsitesSeeded([site])
        return site
    }

    func removeWebsiteFromCleanupModes(_ site: String) {
        var modes = self.cleanupModes
        for index in modes.indices {
            modes[index].websites.removeAll { $0 == site }
        }
        self.cleanupModes = modes
        self.markDefaultWebsitesSeeded([site])
    }

    /// Adds default sites that have never been placed. Each is offered once, so a site someone moved or removed
    /// stays where they put it.
    func addDefaultWebsites() {
        var seeded = Set(UserDefaults.standard.stringArray(forKey: Self.cleanupModeSeededWebsitesKey) ?? [])
        var modes = self.cleanupModes
        var placed = Set(modes.flatMap(\.websites))
        for entry in CleanupMode.defaultWebsites where !seeded.contains(entry.site) {
            seeded.insert(entry.site)
            guard !placed.contains(entry.site), let index = modes.firstIndex(where: { $0.kind == entry.kind }) else { continue }
            modes[index].websites.append(entry.site)
            placed.insert(entry.site)
        }
        self.cleanupModes = modes
        UserDefaults.standard.set(seeded.sorted(), forKey: Self.cleanupModeSeededWebsitesKey)
    }

    private func markDefaultWebsitesSeeded(_ sites: [String]) {
        let defaults = Set(CleanupMode.defaultWebsites.map(\.site))
        let newlySeeded = sites.filter(defaults.contains)
        guard !newlySeeded.isEmpty else { return }
        let seeded = Set(UserDefaults.standard.stringArray(forKey: Self.cleanupModeSeededWebsitesKey) ?? []).union(newlySeeded)
        UserDefaults.standard.set(seeded.sorted(), forKey: Self.cleanupModeSeededWebsitesKey)
    }

    /// A new mode with Everything else's level; nil when the name is empty or another mode already has it.
    @discardableResult
    func addCleanupMode(named name: String) -> CleanupMode? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.isAvailableCleanupModeName(trimmed, excluding: nil) else { return nil }
        let base = self.listingMode(forApp: nil)
        let mode = CleanupMode(id: UUID().uuidString, kind: .custom, name: trimmed, level: base.level, style: base.style, apps: [])
        self.cleanupModes.append(mode)
        return mode
    }

    @discardableResult
    func renameCleanupMode(_ id: String, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.cleanupModes.contains(where: { $0.id == id && $0.kind == .custom }),
              self.isAvailableCleanupModeName(trimmed, excluding: id)
        else { return false }
        self.updateCleanupMode(id) { $0.name = trimmed }
        return true
    }

    /// Only your own modes can go; their apps fall back to Everything else.
    func deleteCleanupMode(_ id: String) {
        var modes = self.cleanupModes
        modes.removeAll { $0.id == id && $0.kind == .custom }
        self.cleanupModes = modes
    }

    func isAvailableCleanupModeName(_ name: String, excluding id: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !self.cleanupModes.contains {
            $0.id != id && $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    /// Adds installed default apps that have never been placed. Each app is offered once, so an app someone moved or
    /// removed stays where they put it, and one installed later still joins its mode.
    func addInstalledDefaultApps(installed: Set<String>) {
        var seeded = Set(UserDefaults.standard.stringArray(forKey: Self.cleanupModeSeededAppsKey) ?? [])
        var modes = self.cleanupModes
        let bound = Set(self.appPromptBindings(for: .dictate).map(\.appBundleID))
        var placed = Set(modes.flatMap { $0.apps.map(\.bundleID) }).union(bound)
        for entry in CleanupMode.defaultApps where installed.contains(entry.app.bundleID) && !seeded.contains(entry.app.bundleID) {
            seeded.insert(entry.app.bundleID)
            guard !placed.contains(entry.app.bundleID),
                  let index = modes.firstIndex(where: { $0.kind == entry.kind })
            else { continue }
            modes[index].apps.append(entry.app)
            placed.insert(entry.app.bundleID)
        }
        self.cleanupModes = modes
        UserDefaults.standard.set(seeded.sorted(), forKey: Self.cleanupModeSeededAppsKey)
    }

    private func markDefaultAppsSeeded(_ bundleIDs: [String]) {
        let defaults = Set(CleanupMode.defaultApps.map(\.app.bundleID))
        let newlySeeded = bundleIDs.filter(defaults.contains)
        guard !newlySeeded.isEmpty else { return }
        let seeded = Set(UserDefaults.standard.stringArray(forKey: Self.cleanupModeSeededAppsKey) ?? []).union(newlySeeded)
        UserDefaults.standard.set(seeded.sorted(), forKey: Self.cleanupModeSeededAppsKey)
    }

    private func updateCleanupMode(_ id: String, _ change: (inout CleanupMode) -> Void) {
        var modes = self.cleanupModes
        guard let index = modes.firstIndex(where: { $0.id == id }) else { return }
        change(&modes[index])
        self.cleanupModes = modes
    }

    static func normalizedCleanupBundleID(_ value: String?) -> String? {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return normalized.isEmpty ? nil : normalized
    }
}
