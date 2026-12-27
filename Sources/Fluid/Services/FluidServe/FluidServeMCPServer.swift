import Foundation

/// Built-in read-only MCP stdio server (`fluidvoice mcp`) over local FluidVoice meetings.
///
/// Zero-setup local MCP server design:
/// - JSON-RPC 2.0 over stdin/stdout (newline-delimited JSON or Content-Length framed)
/// - Tools: `list_meetings`, `search_transcripts`, `get_transcript`, `get_meeting_notes`, `get_chapters`
/// - Resources: `fluid-meeting://<id>` and resource template `fluid-meeting://{meeting_id}`
/// - Strictly Foundation-only and read-only so the CLI binary starts instantaneously with zero side effects.
final nonisolated class FluidServeMCPServer {
    static let protocolVersion = "2024-11-05"
    static let resourceScheme = "fluid-meeting://"
    static let serverVersion = "1.0.0"

    static let instructions =
        "Locally recorded FluidVoice meetings captured on this Mac. Transcripts come from on-device speech recognition and speaker diarization. "
            + "Typical flow: call list_meetings or search_transcripts to locate a meeting and timestamp, then get_transcript around it, "
            + "get_meeting_notes for notes and saved summaries, and get_chapters for topic chapters with mm:ss spans. "
            + "Everything is read-only and stays on this machine."

    private let root: URL
    private let now: () -> Date
    private let timeZone: TimeZone
    private let fileManager: FileManager

    init(
        root: URL = FluidServeMeetings.defaultRoot(),
        now: @escaping () -> Date = Date.init,
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) {
        self.root = root
        self.now = now
        self.timeZone = timeZone
        self.fileManager = fileManager
    }

    /// Runs the stdio JSON-RPC loop until stdin hits EOF.
    func runStdio() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            // Support LSP/MCP Content-Length headers if a client uses framed stdio.
            if trimmed.lowercased().hasPrefix("content-length:") {
                let lenStr = trimmed.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                if let byteCount = Int(lenStr), byteCount > 0 {
                    // Consume blank separator line(s)
                    while let headerLine = readLine(strippingNewline: true) {
                        if headerLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
                    }
                    let bodyData = FileHandle.standardInput.readData(ofLength: byteCount)
                    if let body = String(data: bodyData, encoding: .utf8),
                       let response = self.handleLine(body)
                    {
                        self.writeFramed(response)
                    }
                }
                continue
            }

            if let response = self.handleLine(trimmed) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
                fflush(stdout)
            }
        }
    }

    private func writeFramed(_ json: String) {
        let body = Data(json.utf8)
        let header = "Content-Length: \(body.count)\r\n\r\n"
        FileHandle.standardOutput.write(Data(header.utf8))
        FileHandle.standardOutput.write(body)
        fflush(stdout)
    }

    /// Pure request dispatcher for unit testing and stdio execution.
    func handleLine(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return Self.encodeJSON(self.errorResponse(id: NSNull(), code: -32_700, message: "Parse error"))
        }

        let id = object["id"]
        guard let method = object["method"] as? String else {
            guard let id else { return nil }
            return Self.encodeJSON(self.errorResponse(id: id, code: -32_600, message: "Invalid Request"))
        }

        // JSON-RPC notifications omit `id` and expect no reply.
        if id == nil {
            return nil
        }
        let responseID = id ?? NSNull()
        let params = object["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"] as? String
            let negotiatedVersion = clientVersion.flatMap { $0.isEmpty ? nil : $0 } ?? Self.protocolVersion
            let result: [String: Any] = [
                "protocolVersion": negotiatedVersion,
                "capabilities": [
                    "tools": [:] as [String: Any],
                    "resources": [:] as [String: Any],
                ],
                "serverInfo": [
                    "name": "fluid-meetings",
                    "title": "FluidVoice Meetings",
                    "version": Self.serverVersion,
                ],
                "instructions": Self.instructions,
            ]
            return Self.encodeJSON(self.successResponse(id: responseID, result: result))

        case "ping":
            return Self.encodeJSON(self.successResponse(id: responseID, result: [:] as [String: Any]))

        case "tools/list":
            return Self.encodeJSON(self.successResponse(id: responseID, result: ["tools": Self.toolDefinitions()]))

        case "tools/call":
            guard let name = params["name"] as? String else {
                return Self.encodeJSON(self.errorResponse(id: responseID, code: -32_602, message: "Missing tool name"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = self.callTool(name: name, arguments: arguments)
            return Self.encodeJSON(self.successResponse(id: responseID, result: toolResult))

        case "resources/list":
            let entries = FluidServeMeetings.entries(root: self.root, includeInProgress: true, fileManager: self.fileManager)
            let resources: [[String: Any]] = entries.map { entry in
                [
                    "uri": "\(Self.resourceScheme)\(entry.meeting.id.uuidString)",
                    "name": entry.meeting.id.uuidString,
                    "title": entry.meeting.title,
                    "description": "Meeting transcript and notes, started \(FluidServeMeetings.dateText(entry.meeting.startedAt, timeZone: self.timeZone))",
                    "mimeType": "text/markdown",
                ]
            }
            return Self.encodeJSON(self.successResponse(id: responseID, result: ["resources": resources]))

        case "resources/templates/list":
            let templates: [[String: Any]] = [
                [
                    "uriTemplate": "\(Self.resourceScheme){meeting_id}",
                    "name": "meeting",
                    "title": "Meeting Markdown",
                    "description": "A meeting's metadata, chapters, notes, summaries, and transcript",
                    "mimeType": "text/markdown",
                ],
            ]
            return Self.encodeJSON(self.successResponse(id: responseID, result: ["resourceTemplates": templates]))

        case "resources/read":
            guard let uri = params["uri"] as? String, uri.hasPrefix(Self.resourceScheme) else {
                return Self.encodeJSON(self.errorResponse(id: responseID, code: -32_002, message: "Unknown resource URI"))
            }
            let idPart = String(uri.dropFirst(Self.resourceScheme.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let entries = FluidServeMeetings.entries(root: self.root, includeInProgress: true, fileManager: self.fileManager)
            do {
                let entry = try FluidServeMeetings.resolve(idPart, in: entries)
                let md = FluidServeMeetings.markdown(for: entry, fileManager: self.fileManager, timeZone: self.timeZone)
                let result: [String: Any] = [
                    "contents": [
                        [
                            "uri": uri,
                            "mimeType": "text/markdown",
                            "text": md,
                        ],
                    ],
                ]
                return Self.encodeJSON(self.successResponse(id: responseID, result: result))
            } catch {
                return Self.encodeJSON(self.errorResponse(id: responseID, code: -32_002, message: error.localizedDescription))
            }

        default:
            return Self.encodeJSON(self.errorResponse(id: responseID, code: -32_601, message: "Method not found: \(method)"))
        }
    }

    // MARK: - Tool dispatch

    private func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        switch name {
        case "list_meetings":
            return self.toolListMeetings(arguments)
        case "search_transcripts":
            return self.toolSearchTranscripts(arguments)
        case "get_transcript":
            return self.toolGetTranscript(arguments)
        case "get_meeting_notes":
            return self.toolGetMeetingNotes(arguments)
        case "get_chapters":
            return self.toolGetChapters(arguments)
        default:
            return Self.toolError("Unknown tool: \(name)")
        }
    }

    private func toolListMeetings(_ args: [String: Any]) -> [String: Any] {
        let now = self.now()
        let sinceDate: Date?
        if let sinceText = args["since"] as? String, !sinceText.isEmpty {
            guard let parsed = Self.parseDateBound(sinceText, endOfDay: false, now: now, timeZone: self.timeZone) else {
                return Self.toolError("Invalid `since` value: \(sinceText)")
            }
            sinceDate = parsed
        } else {
            sinceDate = nil
        }
        let untilDate: Date?
        if let untilText = args["until"] as? String, !untilText.isEmpty {
            guard let parsed = Self.parseDateBound(untilText, endOfDay: true, now: now, timeZone: self.timeZone) else {
                return Self.toolError("Invalid `until` value: \(untilText)")
            }
            untilDate = parsed
        } else {
            untilDate = nil
        }

        let includeInProgress = (args["include_in_progress"] as? Bool) ?? true
        let limit = min(200, max(1, (args["limit"] as? Int) ?? 20))
        var entries = FluidServeMeetings.entries(
            root: self.root,
            since: sinceDate,
            until: untilDate,
            includeInProgress: includeInProgress,
            fileManager: self.fileManager
        )
        if let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let tokens = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).map(String.init)
            entries = entries.filter { entry in
                let haystack = entry.meeting.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                return tokens.allSatisfy { haystack.contains($0) }
            }
        }
        let limited = Array(entries.prefix(limit))
        let listing = FluidServeMeetings.listing(limited, timeZone: self.timeZone, fileManager: self.fileManager)
        return Self.toolSuccess(listing)
    }

    private func toolSearchTranscripts(_ args: [String: Any]) -> [String: Any] {
        guard let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            return Self.toolError("`query` is required.")
        }
        let now = self.now()
        let sinceDate = (args["since"] as? String).flatMap { Self.parseDateBound($0, endOfDay: false, now: now, timeZone: self.timeZone) }
        let untilDate = (args["until"] as? String).flatMap { Self.parseDateBound($0, endOfDay: true, now: now, timeZone: self.timeZone) }
        let includeInProgress = (args["include_in_progress"] as? Bool) ?? true
        let fuzzy = (args["fuzzy"] as? Bool) ?? true
        let limit = min(50, max(1, (args["limit"] as? Int) ?? 10))

        var entries = FluidServeMeetings.entries(
            root: self.root,
            since: sinceDate,
            until: untilDate,
            includeInProgress: includeInProgress,
            fileManager: self.fileManager
        )
        if let meetingID = args["meeting_id"] as? String, !meetingID.isEmpty {
            do {
                entries = try [FluidServeMeetings.resolve(meetingID, in: entries)]
            } catch {
                return Self.toolError(error.localizedDescription)
            }
        }

        let hits = FluidServeMeetings.search(query, in: entries, limit: limit, fuzzy: fuzzy)
        guard !hits.isEmpty else {
            return Self.toolSuccess("No transcript or note passages matched \"\(query)\".")
        }
        var lines: [String] = []
        var lastID: UUID?
        for hit in hits {
            if hit.meeting.id != lastID {
                if lastID != nil { lines.append("") }
                lines.append("\(hit.meeting.id.uuidString.prefix(8))  \(FluidServeMeetings.dateText(hit.meeting.startedAt, timeZone: self.timeZone))  \(hit.meeting.title)")
                lastID = hit.meeting.id
            }
            lines.append("  " + hit.line)
        }
        return Self.toolSuccess(lines.joined(separator: "\n"))
    }

    private func toolGetTranscript(_ args: [String: Any]) -> [String: Any] {
        guard let meetingID = (args["meeting_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !meetingID.isEmpty else {
            return Self.toolError("`meeting_id` is required.")
        }
        let entries = FluidServeMeetings.entries(root: self.root, includeInProgress: true, fileManager: self.fileManager)
        let entry: FluidServeMeetings.Entry
        do {
            entry = try FluidServeMeetings.resolve(meetingID, in: entries)
        } catch {
            return Self.toolError(error.localizedDescription)
        }

        let startRaw = args["start"] ?? args["from"]
        let endRaw = args["end"] ?? args["to"]
        if args["start"] != nil, args["from"] != nil {
            return Self.toolError("Give either `start` or `from`, not both.")
        }
        if args["end"] != nil, args["to"] != nil {
            return Self.toolError("Give either `end` or `to`, not both.")
        }
        let fromSeconds: TimeInterval?
        if let startRaw {
            guard let parsed = Self.parseOffset(startRaw) else { return Self.toolError("Invalid start offset.") }
            fromSeconds = parsed
        } else {
            fromSeconds = nil
        }
        let toSeconds: TimeInterval?
        if let endRaw {
            guard let parsed = Self.parseOffset(endRaw) else { return Self.toolError("Invalid end offset.") }
            toSeconds = parsed
        } else {
            toSeconds = nil
        }
        if let fromSeconds, let toSeconds, fromSeconds >= toSeconds {
            return Self.toolError("`start` must be earlier than `end`.")
        }

        let speakerFilter = (args["speaker"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let maxChars = max(500, (args["max_chars"] as? Int) ?? 20_000)
        let cursorIndex = (args["cursor"] as? String).flatMap(Int.init) ?? 0

        let filteredTurns = entry.meeting.turns.filter { segment in
            if let fromSeconds, segment.end.seconds < fromSeconds { return false }
            if let toSeconds, segment.start.seconds > toSeconds { return false }
            if let speakerFilter, !speakerFilter.isEmpty, speakerFilter != "all" {
                let label = FluidServeMeetings.speakerLabel(for: segment, in: entry.meeting).lowercased()
                let isLocal = segment.speakerID.flatMap { sid in
                    entry.meeting.speakers.first(where: { $0.id == sid })?.isLocalUser
                } ?? false
                if speakerFilter == "you" { return isLocal || label == "you" }
                if speakerFilter == "them" { return !isLocal && label != "you" }
                return label.contains(speakerFilter)
            }
            return true
        }

        guard !filteredTurns.isEmpty else {
            return Self.toolSuccess(FluidServeMeetings.header(for: entry, timeZone: self.timeZone) + "\n----------\nNo turns matched.")
        }

        let startIdx = min(max(0, cursorIndex), filteredTurns.count)
        var rendered = FluidServeMeetings.header(for: entry, timeZone: self.timeZone) + "\n----------\n"
        var nextIndex: Int?
        for idx in startIdx..<filteredTurns.count {
            let line = FluidServeMeetings.line(for: filteredTurns[idx], in: entry.meeting)
            if idx > startIdx, rendered.count + line.count + 2 > maxChars {
                nextIndex = idx
                break
            }
            if idx > startIdx { rendered += "\n\n" }
            rendered += line
        }
        if let nextIndex {
            rendered += "\n\n---\nnext_cursor: \(nextIndex)"
        }
        return Self.toolSuccess(rendered)
    }

    private func toolGetMeetingNotes(_ args: [String: Any]) -> [String: Any] {
        guard let meetingID = (args["meeting_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !meetingID.isEmpty else {
            return Self.toolError("`meeting_id` is required.")
        }
        let entries = FluidServeMeetings.entries(root: self.root, includeInProgress: true, fileManager: self.fileManager)
        let entry: FluidServeMeetings.Entry
        do {
            entry = try FluidServeMeetings.resolve(meetingID, in: entries)
        } catch {
            return Self.toolError(error.localizedDescription)
        }

        var parts: [String] = [FluidServeMeetings.header(for: entry, timeZone: self.timeZone)]
        let notes = FluidServeMeetings.notes(of: entry.meeting)
        let summaries = FluidServeMeetings.savedSummaries(for: entry, fileManager: self.fileManager)
        if let notes {
            parts.append("Notes:\n\(notes)")
        }
        for summary in summaries {
            var title = "Summary (\(summary.style))"
            if summary.isOutdated { title += " [outdated]" }
            parts.append("\(title):\n\(summary.text)")
        }
        if notes == nil, summaries.isEmpty {
            parts.append("No saved notes or summaries for this meeting. Use get_transcript to read the transcript.")
        }
        return Self.toolSuccess(parts.joined(separator: "\n----------\n"))
    }

    private func toolGetChapters(_ args: [String: Any]) -> [String: Any] {
        guard let meetingID = (args["meeting_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !meetingID.isEmpty else {
            return Self.toolError("`meeting_id` is required.")
        }
        let entries = FluidServeMeetings.entries(root: self.root, includeInProgress: true, fileManager: self.fileManager)
        let entry: FluidServeMeetings.Entry
        do {
            entry = try FluidServeMeetings.resolve(meetingID, in: entries)
        } catch {
            return Self.toolError(error.localizedDescription)
        }

        let header = FluidServeMeetings.header(for: entry, timeZone: self.timeZone)
        let chaptersText = FluidServeMeetings.chaptersText(for: entry.meeting)
        if chaptersText.isEmpty {
            return Self.toolSuccess(header + "\n----------\nNo chapters are stored for this meeting.")
        }
        return Self.toolSuccess(header + "\n----------\n" + chaptersText)
    }

    // MARK: - Parsing helpers

    private static func parseOffset(_ raw: Any) -> TimeInterval? {
        if let number = raw as? Double { return number >= 0 ? number : nil }
        if let number = raw as? Int { return number >= 0 ? TimeInterval(number) : nil }
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let seconds = Double(trimmed), seconds >= 0 { return seconds }
            return FluidServeMeetings.seconds(fromClock: trimmed)
        }
        return nil
    }

    private static func parseDateBound(_ text: String, endOfDay: Bool, now: Date, timeZone: TimeZone) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if trimmed == "today" {
            let start = calendar.startOfDay(for: now)
            return endOfDay ? calendar.date(byAdding: .day, value: 1, to: start) : start
        }
        if trimmed == "yesterday" {
            let startOfToday = calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .day, value: -1, to: startOfToday)
            return endOfDay ? startOfToday : start
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = iso.date(from: text) { return parsed }
        iso.formatOptions = [.withInternetDateTime]
        if let parsed = iso.date(from: text) { return parsed }
        if let base = FluidServeMeetings.sinceDate(from: text, now: now, timeZone: timeZone) {
            if endOfDay, trimmed.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
                return calendar.date(byAdding: .day, value: 1, to: base)
            }
            return base
        }
        return nil
    }

    // MARK: - JSON-RPC envelopes & schemas

    private func successResponse(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func toolSuccess(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": false]
    }

    private static func toolError(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    private static func encodeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8)
        else { return "{}" }
        return string
    }

    static func toolDefinitions() -> [[String: Any]] {
        let annotations: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]
        return [
            [
                "name": "list_meetings",
                "description": "List recorded FluidVoice meetings newest first with id, title, date, duration, speaker count, and saved summaries.",
                "annotations": annotations,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "since": ["type": "string", "description": "Earliest time: YYYY-MM-DD, ISO-8601, today, yesterday, 7d, or 24h."],
                        "until": ["type": "string", "description": "Latest time bound."],
                        "query": ["type": "string", "description": "Words that must appear in the meeting title."],
                        "limit": ["type": "integer", "description": "Max meetings to return (default 20, max 200)."],
                        "include_in_progress": ["type": "boolean", "description": "Include an active recording (default true)."],
                    ],
                ],
            ],
            [
                "name": "search_transcripts",
                "description": "Search across meeting transcripts and notes. Case- and accent-insensitive, with fuzzy matching for ASR misspellings by default. Wrap in quotes for exact phrase.",
                "annotations": annotations,
                "inputSchema": [
                    "type": "object",
                    "required": ["query"],
                    "properties": [
                        "query": ["type": "string", "description": "Words or quoted phrase to find."],
                        "since": ["type": "string"],
                        "until": ["type": "string"],
                        "meeting_id": ["type": "string", "description": "Optional meeting id (or prefix / latest) to scope search."],
                        "limit": ["type": "integer", "description": "Max passages to return (default 10, max 50)."],
                        "fuzzy": ["type": "boolean", "description": "Allow prefix and small spelling tolerances (default true)."],
                        "include_in_progress": ["type": "boolean"],
                    ],
                ],
            ],
            [
                "name": "get_transcript",
                "description": "Read a meeting's speaker-attributed transcript with mm:ss timestamps. Supports start/end (or from/to) ranges, speaker filtering, and cursor pagination.",
                "annotations": annotations,
                "inputSchema": [
                    "type": "object",
                    "required": ["meeting_id"],
                    "properties": [
                        "meeting_id": ["type": "string", "description": "Meeting id, prefix, or 'latest'."],
                        "start": ["description": "Start offset as mm:ss, h:mm:ss, or seconds."],
                        "end": ["description": "End offset as mm:ss, h:mm:ss, or seconds."],
                        "from": ["description": "Alias for start."],
                        "to": ["description": "Alias for end."],
                        "speaker": ["type": "string", "description": "'you', 'them', 'all', or speaker display name."],
                        "max_chars": ["type": "integer", "description": "Maximum characters to return (default 20000)."],
                        "cursor": ["type": "string", "description": "next_cursor from a previous response."],
                    ],
                ],
            ],
            [
                "name": "get_meeting_notes",
                "description": "Read stored user notes and saved AI summaries for a meeting. Never generates new summaries.",
                "annotations": annotations,
                "inputSchema": [
                    "type": "object",
                    "required": ["meeting_id"],
                    "properties": [
                        "meeting_id": ["type": "string", "description": "Meeting id, prefix, or 'latest'."],
                    ],
                ],
            ],
            [
                "name": "get_chapters",
                "description": "Read a meeting's topic chapters, each with title, summary, and mm:ss start/end range for targeted transcript reading.",
                "annotations": annotations,
                "inputSchema": [
                    "type": "object",
                    "required": ["meeting_id"],
                    "properties": [
                        "meeting_id": ["type": "string", "description": "Meeting id, prefix, or 'latest'."],
                    ],
                ],
            ],
        ]
    }
}
