import Foundation

nonisolated enum DictationPipelineTargetKind: String, Codable, CaseIterable, Equatable {
    case global
    case app
    case website

    var displayName: String {
        switch self {
        case .global: return "All Apps"
        case .app: return "App (Bundle ID)"
        case .website: return "Website (Host)"
        }
    }
}

nonisolated enum DictationPipelineStepKind: Codable, Equatable {
    case wordReplacement(find: String, replace: String, caseSensitive: Bool = false, wholeWord: Bool = true)
    case regexReplacement(pattern: String, replace: String, caseSensitive: Bool = false)
    case scriptHook(command: String, arguments: [String] = [], timeoutSeconds: TimeInterval = 5.0)
}

nonisolated struct DictationPipelineStep: Codable, Identifiable, Equatable {
    var id: UUID = .init()
    var name: String
    var enabled: Bool = true
    var kind: DictationPipelineStepKind
}

nonisolated struct DictationPipeline: Codable, Identifiable, Equatable {
    var id: UUID = .init()
    var name: String
    var enabled: Bool = true
    var targetKind: DictationPipelineTargetKind
    /// Empty for `.global`; bundle identifier for `.app`; hostname (e.g. "app.slack.com" or "slack.com") for `.website`.
    var targetIdentifier: String
    var steps: [DictationPipelineStep]
}

nonisolated struct DictationPipelineContext: Equatable {
    var rawText: String
    var appBundleID: String
    var appName: String
    var windowTitle: String
    var websiteHost: String?
}

nonisolated struct DictationPipelineRunResult: Equatable {
    var text: String
    var appliedStepCount: Int
    var warnings: [String]
}

/// Runs ordered per-app and per-website post-processing pipelines (word replacements, regex
/// replacements, and local script hooks) alongside FluidVoice's existing AI cleanup modes.
nonisolated enum DictationPipelineEngine {
    /// Selects matching enabled pipelines in precedence order: Global -> App -> Website (broadest to most specific).
    static func matchingPipelines(
        from pipelines: [DictationPipeline],
        appBundleID: String,
        websiteHost: String?
    ) -> [DictationPipeline] {
        let normalizedApp = appBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedHost = Self.normalizeHost(websiteHost)

        let globalMatches = pipelines.filter { $0.enabled && $0.targetKind == .global }
        let appMatches = pipelines.filter { pipeline in
            guard pipeline.enabled, pipeline.targetKind == .app else { return false }
            let target = pipeline.targetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !target.isEmpty && target == normalizedApp
        }
        let websiteMatches = pipelines.filter { pipeline in
            guard pipeline.enabled, pipeline.targetKind == .website, let host = normalizedHost else { return false }
            guard let target = Self.normalizeHost(pipeline.targetIdentifier) else { return false }
            return Self.hostMatches(host, target: target)
        }.sorted { lhs, rhs in
            let lLen = Self.normalizeHost(lhs.targetIdentifier)?.count ?? 0
            let rLen = Self.normalizeHost(rhs.targetIdentifier)?.count ?? 0
            return lLen < rLen
        }

        return globalMatches + appMatches + websiteMatches
    }

    static func run(
        text: String,
        context: DictationPipelineContext,
        pipelines: [DictationPipeline]
    ) async -> DictationPipelineRunResult {
        let matched = Self.matchingPipelines(
            from: pipelines,
            appBundleID: context.appBundleID,
            websiteHost: context.websiteHost
        )
        guard !matched.isEmpty else {
            return DictationPipelineRunResult(text: text, appliedStepCount: 0, warnings: [])
        }

        var current = text
        var applied = 0
        var warnings: [String] = []

        for pipeline in matched {
            for step in pipeline.steps where step.enabled {
                switch step.kind {
                case let .wordReplacement(find, replace, caseSensitive, wholeWord):
                    guard !find.isEmpty else { continue }
                    let updated = Self.applyWordReplacement(
                        current,
                        find: find,
                        replace: replace,
                        caseSensitive: caseSensitive,
                        wholeWord: wholeWord
                    )
                    if updated != current { applied += 1 }
                    current = updated

                case let .regexReplacement(pattern, replace, caseSensitive):
                    guard !pattern.isEmpty else { continue }
                    do {
                        let updated = try Self.applyRegexReplacement(
                            current,
                            pattern: pattern,
                            replace: replace,
                            caseSensitive: caseSensitive
                        )
                        if updated != current { applied += 1 }
                        current = updated
                    } catch {
                        warnings.append("Regex step '\(step.name)' failed: \(error.localizedDescription)")
                    }

                case let .scriptHook(command, arguments, timeoutSeconds):
                    let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedCommand.isEmpty else { continue }
                    let outcome = await Self.runScriptHook(
                        command: trimmedCommand,
                        arguments: arguments,
                        timeoutSeconds: max(0.25, min(timeoutSeconds, 30.0)),
                        currentText: current,
                        context: context
                    )
                    switch outcome {
                    case let .success(transformed):
                        if transformed != current { applied += 1 }
                        current = transformed
                    case let .failure(error):
                        warnings.append("Script step '\(step.name)' failed: \(error.localizedDescription)")
                    }
                }
            }
        }

        return DictationPipelineRunResult(text: current, appliedStepCount: applied, warnings: warnings)
    }

    // MARK: - Replacement steps

    static func applyWordReplacement(
        _ input: String,
        find: String,
        replace: String,
        caseSensitive: Bool,
        wholeWord: Bool
    ) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: find)
        let pattern: String
        if wholeWord {
            let leadingBoundary = find.first.map { $0.isLetter || $0.isNumber || $0 == "_" } == true ? "\\b" : ""
            let trailingBoundary = find.last.map { $0.isLetter || $0.isNumber || $0 == "_" } == true ? "\\b" : ""
            pattern = "\(leadingBoundary)\(escaped)\(trailingBoundary)"
        } else {
            pattern = escaped
        }
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let escapedTemplate = NSRegularExpression.escapedTemplate(for: replace)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: escapedTemplate)
    }

    static func applyRegexReplacement(
        _ input: String,
        pattern: String,
        replace: String,
        caseSensitive: Bool
    ) throws -> String {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        let regex = try NSRegularExpression(pattern: pattern, options: options)
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: replace)
    }

    // MARK: - Script hook execution

    enum ScriptHookError: LocalizedError {
        case launchFailed(String)
        case timedOut(TimeInterval)
        case nonZeroExit(Int32, String)

        var errorDescription: String? {
            switch self {
            case let .launchFailed(detail): return "Could not start script: \(detail)"
            case let .timedOut(seconds): return "Script timed out after \(String(format: "%.1fs", seconds))."
            case let .nonZeroExit(code, stderr):
                return stderr.isEmpty ? "Script exited with status \(code)." : "Script exited \(code): \(stderr)"
            }
        }
    }

    static func runScriptHook(
        command: String,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        currentText: String,
        context: DictationPipelineContext
    ) async -> Result<String, ScriptHookError> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Self.executeScriptSync(
                    command: command,
                    arguments: arguments,
                    timeoutSeconds: timeoutSeconds,
                    currentText: currentText,
                    context: context
                )
                continuation.resume(returning: result)
            }
        }
    }

    private static func executeScriptSync(
        command: String,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        currentText: String,
        context: DictationPipelineContext
    ) -> Result<String, ScriptHookError> {
        let process = Process()
        let expandedCommand = (command as NSString).expandingTildeInPath
        if expandedCommand.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: expandedCommand) && arguments.isEmpty {
            process.executableURL = URL(fileURLWithPath: expandedCommand)
            process.arguments = []
        } else if expandedCommand.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: expandedCommand) {
            process.executableURL = URL(fileURLWithPath: expandedCommand)
            process.arguments = arguments
        } else {
            // Run via user's login-like shell PATH (supports `node script.ts`, `tsx ...`, `python3 ...`, shell pipelines).
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            let fullCommand = arguments.isEmpty
                ? command
                : ([command] + arguments.map(Self.shellQuote)).joined(separator: " ")
            process.arguments = ["-c", fullCommand]
        }

        var env = ProcessInfo.processInfo.environment
        let extraPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = ([existingPath] + extraPaths).filter { !$0.isEmpty }.joined(separator: ":")
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let payload: [String: Any] = [
            "text": currentText,
            "rawText": context.rawText,
            "appBundleID": context.appBundleID,
            "appName": context.appName,
            "windowTitle": context.windowTitle,
            "websiteHost": context.websiteHost ?? NSNull(),
        ]
        let inputData = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data()

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        do {
            try process.run()
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }

        stdinPipe.fileHandleForWriting.write(inputData)
        try? stdinPipe.fileHandleForWriting.close()

        let waitResult = finished.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 0.5)
            return .failure(.timedOut(timeoutSeconds))
        }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = (String(data: errData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard process.terminationStatus == 0 else {
            return .failure(.nonZeroExit(process.terminationStatus, stderrText))
        }

        guard let rawOutput = String(data: outData, encoding: .utf8) else {
            return .success(currentText)
        }

        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let jsonData = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
           let transformed = object["text"] as? String
        {
            return .success(transformed)
        }

        // Preserve exact output, stripping only a single trailing newline if the input did not end with one.
        if !currentText.hasSuffix("\n"), rawOutput.hasSuffix("\n") {
            return .success(String(rawOutput.dropLast()))
        }
        return .success(rawOutput)
    }

    // MARK: - Host matching

    static func normalizeHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let schemeRange = host.range(of: "://") {
            host = String(host[schemeRange.upperBound...])
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host.isEmpty ? nil : host
    }

    static func hostMatches(_ host: String, target: String) -> Bool {
        host == target || host.hasSuffix("." + target)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
