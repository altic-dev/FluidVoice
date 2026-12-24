import Foundation

// MARK: - Error Types

nonisolated enum LLMError: Error, LocalizedError, @unchecked Sendable {
    case invalidURL
    case invalidResponse
    case httpError(Int, String)
    case networkError(Error)
    case encodingError
    case timeout(TimeInterval)
    case invalidRequest(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .invalidResponse:
            return "Invalid response from LLM"
        case let .httpError(code, message):
            return "HTTP \(code): \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
        case let .networkError(error):
            return Self.userFacingNetworkMessage(from: error)
        case .encodingError:
            return "Failed to encode request"
        case let .timeout(seconds):
            return "Request timed out after \(Int(seconds)) seconds"
        case let .invalidRequest(message):
            return message
        }
    }

    private static func userFacingNetworkMessage(from error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "Network error: \(error.localizedDescription)"
        }

        switch urlError.code {
        case .notConnectedToInternet:
            return "Network error: no internet connection."
        case .timedOut:
            return "Network error: request timed out."
        case .cannotFindHost:
            return "Network error: could not find API host."
        case .cannotConnectToHost:
            return "Network error: could not connect to API host."
        case .networkConnectionLost:
            return "Network error: connection dropped during the request."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return "Network error: TLS certificate validation failed."
        default:
            return "Network error: \(urlError.localizedDescription)"
        }
    }
}

// MARK: - LLMClient

/// Unified LLM communication layer for all modes (Transcription, Command, Rewrite).
/// Handles HTTP requests, SSE streaming, thinking token extraction, and tool call parsing.
/// Stateless, thread-safe transport. Keeping streaming decode off MainActor prevents
/// provider token bursts from delaying dictation UI and final text delivery.
final nonisolated class LLMClient: @unchecked Sendable {
    static let shared = LLMClient()

    /// Default timeout for LLM requests (30 seconds)
    static let defaultTimeoutSeconds: TimeInterval = 30

    /// Pooled connections idle longer than this can be dead on some network paths: the next
    /// request stalls ~6.5 s before failing with -1005 (#1016). Requests under ~60 s apart were fine.
    static let idleConnectionLimit: TimeInterval = 45

    /// URLSession configured with appropriate timeouts; replaced after an idle gap.
    private var session: URLSession
    private let idleConnectionLimit: TimeInterval
    private let sessionLock = NSLock()
    private var activeRequests = 0
    private var lastRequestEnd: Date?

    /// Learns which models reject `temperature` so later requests stop sending it.
    private let temperatureSupport: ModelTemperatureSupport

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = Self.defaultTimeoutSeconds
        config.timeoutIntervalForResource = Self.defaultTimeoutSeconds * 2 // Allow extra time for resource loading
        self.session = URLSession(configuration: config)
        self.temperatureSupport = .shared
        self.idleConnectionLimit = Self.idleConnectionLimit
    }

    /// Test seam for deterministic transport fixtures; callers own the session configuration.
    init(
        session: URLSession,
        temperatureSupport: ModelTemperatureSupport = .shared,
        idleConnectionLimit: TimeInterval = LLMClient.idleConnectionLimit
    ) {
        self.session = session
        self.temperatureSupport = temperatureSupport
        self.idleConnectionLimit = idleConnectionLimit
    }

    // MARK: - Response Types

    struct Response: @unchecked Sendable {
        /// Extracted <think>...</think> content (nil if none)
        let thinking: String?
        /// Main response content with thinking tags stripped
        let content: String
        /// Parsed tool calls for agentic modes (nil if none)
        let toolCalls: [ToolCall]
        /// Non-streaming completion metadata; callers can reject partial text without changing other workflows.
        var isIncomplete = false
    }

    struct ToolCall: @unchecked Sendable {
        let id: String
        let name: String
        let arguments: [String: Any]
        /// Opaque Gemini token that must be returned with this call on the next request (nil for other providers)
        var thoughtSignature: String? = nil

        /// Get a string argument by key
        func getString(_ key: String) -> String? {
            return self.arguments[key] as? String
        }

        /// Get an optional string argument, returning nil if empty
        func getOptionalString(_ key: String) -> String? {
            guard let value = arguments[key] as? String, !value.isEmpty else { return nil }
            return value
        }

        /// Builds the Chat Completions `tool_calls` entry that replays a call in the assistant message.
        static func chatCompletionsPayload(id: String, name: String, argumentsJSON: String, thoughtSignature: String?) -> [String: Any] {
            var payload: [String: Any] = [
                "id": id,
                "type": "function",
                "function": [
                    "name": name,
                    "arguments": argumentsJSON,
                ],
            ]
            if let thoughtSignature {
                payload["extra_content"] = ["google": ["thought_signature": thoughtSignature]]
            }
            return payload
        }
    }

    /// Collects one streamed tool call from either the Chat Completions or Responses stream.
    private struct ToolCallAccumulator {
        var id: String?
        var callID: String?
        var name: String?
        var arguments: String = ""
        var thoughtSignature: String?

        static func toolCalls(from calls: [Int: Self]) -> [ToolCall] {
            calls.keys.sorted().compactMap { calls[$0]?.toolCall() }
        }

        private func toolCall() -> ToolCall? {
            guard let name else { return nil }
            let arguments = self.arguments.isEmpty ? "{}" : self.arguments
            guard let argsData = arguments.data(using: .utf8),
                  let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]
            else {
                DebugLogger.shared.warning(
                    "LLMClient: Dropping streamed tool call \(name) with unparseable arguments (\(self.arguments.count) chars)",
                    source: "LLMClient"
                )
                return nil
            }
            return ToolCall(
                id: self.callID ?? self.id ?? "call_\(UUID().uuidString.prefix(8))",
                name: name,
                arguments: args,
                thoughtSignature: self.thoughtSignature
            )
        }
    }

    // MARK: - Configuration

    struct Config: @unchecked Sendable {
        let messages: [[String: Any]]
        let model: String
        let baseURL: String
        let apiKey: String
        let streaming: Bool
        let tools: [[String: Any]]
        var temperature: Double?

        /// Optional token limit (max_tokens or max_completion_tokens depending on model)
        var maxTokens: Int?

        /// Extra parameters to add to the request body (e.g., reasoning_effort, enable_thinking)
        /// These are model-specific and come from user settings
        var extraParameters: [String: Any]

        /// Optional dictation pipeline correlation for bounded latency diagnostics.
        let benchmarkID: String?

        // Retry configuration
        var maxRetries: Int = 3
        var retryDelayMs: Int = 200

        /// Timeout configuration (nil = use default)
        var timeoutSeconds: TimeInterval?

        // Optional real-time callbacks (for streaming UI updates)
        var onThinkingStart: (@Sendable () -> Void)?
        var onThinkingChunk: (@Sendable (String) -> Void)?
        var onThinkingEnd: (@Sendable () -> Void)?
        var onContentChunk: (@Sendable (String) -> Void)?
        var onToolCallStart: (@Sendable (String) -> Void)?

        init(
            messages: [[String: Any]],
            model: String,
            baseURL: String,
            apiKey: String,
            streaming: Bool = true,
            tools: [[String: Any]] = [],
            temperature: Double? = nil,
            maxTokens: Int? = nil,
            extraParameters: [String: Any] = [:],
            benchmarkID: String? = nil
        ) {
            self.messages = messages
            self.model = model
            self.baseURL = baseURL
            self.apiKey = apiKey
            self.streaming = streaming
            self.tools = tools
            self.temperature = temperature
            self.maxTokens = maxTokens
            self.extraParameters = extraParameters
            self.benchmarkID = benchmarkID
        }
    }

    // MARK: - Main Entry Point

    /// Make an LLM API call with the given configuration.
    /// Supports both streaming and non-streaming modes.
    /// Handles thinking token extraction, tool call parsing, and retries.
    @concurrent func call(_ config: Config) async throws -> Response {
        self.benchmark(config, "call_enter")
        var request = try buildRequest(config)
        self.benchmark(config, "request_built bodyBytes=\(request.httpBody?.count ?? 0)")

        // Apply timeout to the request itself
        let timeout = config.timeoutSeconds ?? Self.defaultTimeoutSeconds
        request.timeoutInterval = timeout

        // Execute the request. We rely on URLRequest/URLSession timeouts (30s default) rather
        // than racing a separate "timeout task". A task-group timeout wrapper can accidentally
        // keep the caller suspended until the full timeout elapses, which is the exact stall
        // we want to eliminate for overlay responsiveness.
        do {
            let response = try await self.executeWithRetry(request: request, config: config)
            self.benchmark(config, "call_return")
            return response
        } catch let LLMError.httpError(400, body) where config.temperature != nil && body.lowercased().contains("temperature") {
            // Models keep dropping `temperature` (Opus 4.7+, Haiku 5.5, gpt-5...). The 400 arrives
            // before any streamed output, so retrying once without it cannot duplicate text.
            DebugLogger.shared.warning(
                "LLMClient: \(config.model) rejected temperature; retrying without it",
                source: "LLMClient"
            )
            self.temperatureSupport.record([config.model: false], baseURL: config.baseURL)
            var retryConfig = config
            retryConfig.temperature = nil
            return try await self.call(retryConfig)
        } catch {
            self.benchmark(config, "call_fail")
            throw error
        }
    }

    /// Execute request with retry logic (extracted for timeout wrapper)
    private func executeWithRetry(request: URLRequest, config: Config) async throws -> Response {
        let session = self.acquireSession()
        defer { self.releaseSession() }
        var lastError: Error?
        for attempt in 1...config.maxRetries {
            do {
                self.benchmark(config, "attempt_start attempt=\(attempt)")
                if config.streaming {
                    if self.isResponsesRequest(request) {
                        return try await self.processResponsesStreaming(request: request, config: config, session: session)
                    }
                    return try await self.processStreaming(request: request, config: config, session: session)
                } else {
                    return try await self.processNonStreaming(request: request, config: config, session: session)
                }
            } catch let error as URLError where self.isRetryableError(error) {
                lastError = LLMError.networkError(error)
                DebugLogger.shared.warning("LLMClient: Retry \(attempt)/\(config.maxRetries) due to \(error.code.rawValue)", source: "LLMClient")
                if attempt < config.maxRetries {
                    // Exponential backoff
                    let delayNs = UInt64(config.retryDelayMs * 1_000_000 * attempt)
                    try? await Task.sleep(nanoseconds: delayNs)
                    continue
                }
            } catch let error as URLError {
                throw LLMError.networkError(error)
            } catch {
                throw error // Non-retryable error
            }
        }

        throw lastError ?? LLMError.networkError(
            NSError(domain: "LLMClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Request failed after retries"])
        )
    }

    /// Returns the session for one call, replacing it first if no request ran for longer than
    /// `idleConnectionLimit`, so a connection the network path dropped is not reused (#1016).
    private func acquireSession() -> URLSession {
        self.sessionLock.withLock {
            if self.activeRequests == 0, let lastEnd = self.lastRequestEnd {
                let idle = Date().timeIntervalSince(lastEnd)
                if idle > self.idleConnectionLimit {
                    DebugLogger.shared.debug("LLMClient: Opening a fresh connection after \(Int(idle)) s idle", source: "LLMClient")
                    self.session.finishTasksAndInvalidate()
                    self.session = URLSession(configuration: self.session.configuration)
                }
            }
            self.activeRequests += 1
            return self.session
        }
    }

    private func releaseSession() {
        self.sessionLock.withLock {
            self.activeRequests -= 1
            self.lastRequestEnd = Date()
        }
    }

    // MARK: - Request Building

    func buildRequest(_ config: Config) throws -> URLRequest {
        // Build endpoint URL
        let baseURL = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseURL.isEmpty else {
            DebugLogger.shared.error("LLMClient: Missing base URL; refusing to fall back to OpenAI", source: "LLMClient")
            throw LLMError.invalidURL
        }

        let useResponsesAPI = Self.shouldUseResponsesAPI(baseURL: baseURL, model: config.model)
        let endpoint = Self.endpoint(for: baseURL, useResponsesAPI: useResponsesAPI)

        guard let url = URL(string: endpoint) else {
            throw LLMError.invalidURL
        }

        let body = useResponsesAPI ? self.buildResponsesBody(config) : self.buildChatCompletionsBody(config)

        // Serialize to JSON
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body, options: []) else {
            throw LLMError.encodingError
        }

        // Build URLRequest
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        // Send Authorization whenever a key exists; some localhost endpoints still require auth.
        if !config.apiKey.isEmpty {
            request.addValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }

        request.httpBody = jsonData

        DebugLogger.shared.debug(
            "LLMClient: Request ready url=\(endpoint) messages=\(config.messages.count) "
                + "model=\(config.model) streaming=\(config.streaming) bodyBytes=\(jsonData.count)",
            source: "LLMClient"
        )

        return request
    }

    private static func appendingPath(_ path: String, to baseURL: String) -> String {
        baseURL.hasSuffix("/") ? "\(baseURL)\(path)" : "\(baseURL)/\(path)"
    }

    static func endpoint(for baseURL: String, useResponsesAPI: Bool) -> String {
        if useResponsesAPI {
            if baseURL.contains("/responses") {
                return baseURL
            }
            if baseURL.contains("/chat/completions") {
                return baseURL.replacingOccurrences(of: "/chat/completions", with: "/responses")
            }
            return self.appendingPath("responses", to: baseURL)
        }

        if baseURL.contains("/chat/completions") ||
            baseURL.contains("/api/chat") ||
            baseURL.contains("/api/generate")
        {
            return baseURL
        }
        return self.appendingPath("chat/completions", to: baseURL)
    }

    static func shouldUseResponsesAPI(baseURL: String, model: String) -> Bool {
        if baseURL.contains("/responses") {
            return true
        }

        guard let url = URL(string: baseURL),
              url.host?.lowercased() == "api.openai.com"
        else { return false }

        let modelLower = model.lowercased()
        return modelLower.hasPrefix("gpt-6") ||
            modelLower.hasPrefix("gpt-5") ||
            modelLower.hasPrefix("o1") ||
            modelLower.hasPrefix("o3") ||
            modelLower.hasPrefix("o4")
    }

    private func isResponsesRequest(_ request: URLRequest) -> Bool {
        request.url?.path.contains("/responses") == true
    }

    func buildChatCompletionsBody(_ config: Config) -> [String: Any] {
        var body: [String: Any] = [
            "model": config.model,
            "messages": config.messages,
        ]

        // Add temperature if provided (reasoning models like o1/o3/gpt-5 don't support it)
        if let temp = config.temperature {
            body["temperature"] = temp
        }

        // Add tools if provided
        if !config.tools.isEmpty {
            body["tools"] = config.tools
            body["tool_choice"] = "auto"
        }

        // Always send stream explicitly — providers like Ollama treat an absent key as true
        body["stream"] = config.streaming

        // Layer 1: Model-specific parameters (e.g., enable_thinking for Nemotron)
        let modelExtras = ThinkingParserFactory.getExtraParameters(for: config.model)
        for (key, value) in modelExtras {
            body[key] = value
        }

        // Layer 2: User-provided extra parameters (e.g., reasoning_effort from settings)
        for (key, value) in config.extraParameters {
            body[key] = value
        }

        // Final Layer: Common parameters with model-specific keys
        if let tokens = config.maxTokens {
            if Self.usesReasoningCompletionTokenParameter(config.model) {
                body["max_completion_tokens"] = tokens
            } else {
                body["max_tokens"] = tokens
            }
        }

        return body
    }

    private static func usesReasoningCompletionTokenParameter(_ model: String) -> Bool {
        var modelLower = model.lowercased()
        if let slash = modelLower.firstIndex(of: "/") {
            modelLower = String(modelLower[modelLower.index(after: slash)...])
        }
        return modelLower.hasPrefix("gpt-6") ||
            modelLower.hasPrefix("gpt-5") ||
            modelLower.contains("gpt-5.") ||
            modelLower.hasPrefix("o1") ||
            modelLower.hasPrefix("o3") ||
            modelLower.hasPrefix("o4") ||
            modelLower.contains("gpt-oss") ||
            (modelLower.contains("deepseek") && modelLower.contains("reasoner"))
    }

    func buildResponsesBody(_ config: Config) -> [String: Any] {
        var body: [String: Any] = [
            "model": config.model,
            "input": self.responsesInput(from: config.messages),
            "store": false,
        ]

        // Always send stream explicitly — providers like Ollama treat an absent key as true
        body["stream"] = config.streaming

        if !config.tools.isEmpty {
            body["tools"] = self.responsesTools(from: config.tools)
            body["tool_choice"] = "auto"
        }

        if let tokens = config.maxTokens {
            body["max_output_tokens"] = tokens
        }

        if let temp = config.temperature {
            body["temperature"] = temp
        }

        for (key, value) in ThinkingParserFactory.getExtraParameters(for: config.model) {
            self.addResponsesExtraParameter(name: key, value: value, to: &body)
        }

        for (key, value) in config.extraParameters {
            self.addResponsesExtraParameter(name: key, value: value, to: &body)
        }

        return body
    }

    private func addResponsesExtraParameter(name: String, value: Any, to body: inout [String: Any]) {
        if name == "reasoning_effort" {
            body["reasoning"] = ["effort": value]
        } else {
            body[name] = value
        }
    }

    private func responsesTools(from chatTools: [[String: Any]]) -> [[String: Any]] {
        var tools: [[String: Any]] = []

        for chatTool in chatTools {
            guard chatTool["type"] as? String == "function",
                  let function = chatTool["function"] as? [String: Any],
                  let name = function["name"] as? String,
                  let parameters = function["parameters"] as? [String: Any]
            else { continue }

            var tool: [String: Any] = [
                "type": "function",
                "name": name,
                "parameters": parameters,
                "strict": false,
            ]
            if let description = function["description"] as? String {
                tool["description"] = description
            }
            tools.append(tool)
        }

        return tools
    }

    private func responsesInput(from messages: [[String: Any]]) -> [[String: Any]] {
        var input: [[String: Any]] = []

        for message in messages {
            let role = message["role"] as? String ?? "user"

            if role == "tool" {
                input.append([
                    "type": "function_call_output",
                    "call_id": message["tool_call_id"] as? String ?? "call_unknown",
                    "output": message["content"] as? String ?? "",
                ])
                continue
            }

            if let content = message["content"] as? String, !content.isEmpty {
                input.append([
                    "role": role,
                    "content": content,
                ])
            } else if let parts = message["content"] as? [[String: Any]], !parts.isEmpty {
                input.append([
                    "role": role,
                    "content": parts.map(self.responsesContentPart),
                ])
            }

            guard let toolCalls = message["tool_calls"] as? [[String: Any]] else { continue }
            for toolCall in toolCalls {
                guard let function = toolCall["function"] as? [String: Any],
                      let name = function["name"] as? String
                else { continue }

                input.append([
                    "type": "function_call",
                    "call_id": toolCall["id"] as? String ?? "call_\(UUID().uuidString.prefix(8))",
                    "name": name,
                    "arguments": function["arguments"] as? String ?? "{}",
                ])
            }
        }

        return input
    }

    /// Chat Completions content parts use different type names in the Responses API.
    private func responsesContentPart(_ part: [String: Any]) -> [String: Any] {
        switch part["type"] as? String {
        case "text":
            return ["type": "input_text", "text": part["text"] as? String ?? ""]
        case "image_url":
            let url = (part["image_url"] as? [String: Any])?["url"] as? String ?? ""
            return ["type": "input_image", "image_url": url]
        default:
            return part
        }
    }

    // MARK: - Non-Streaming Response

    private func processNonStreaming(request: URLRequest, config: Config, session: URLSession) async throws -> Response {
        DebugLogger.shared.debug("LLMClient: Making non-streaming request to \(request.url?.absoluteString ?? "unknown")", source: "LLMClient")

        let (data, response) = try await session.data(for: request)
        self.benchmark(config, "response_data bytes=\(data.count)")

        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let errText = String(data: data, encoding: .utf8) ?? "Unknown error"
            DebugLogger.shared.error("LLMClient: HTTP error \(http.statusCode): \(errText.prefix(200))", source: "LLMClient")
            throw LLMError.httpError(http.statusCode, errText)
        }

        DebugLogger.shared.debug("LLMClient: Non-streaming response received (\(data.count) bytes)", source: "LLMClient")

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.invalidResponse
        }

        var parsed: Response
        if self.isResponsesRequest(request) {
            parsed = try self.parseResponsesResponse(json)
            let status = json["status"] as? String
            let output = json["output"] as? [[String: Any]] ?? []
            parsed.isIncomplete = (status != nil && status != "completed") ||
                json["incomplete_details"] is [String: Any] ||
                output.contains { $0["status"] as? String == "incomplete" }
        } else {
            guard let choices = json["choices"] as? [[String: Any]],
                  let choice = choices.first,
                  let message = choice["message"] as? [String: Any]
            else { throw LLMError.invalidResponse }
            parsed = self.parseMessageResponse(message)
            // Only truncation counts; compatible servers use varied names for a normal stop.
            if let reason = choice["finish_reason"] as? String {
                parsed.isIncomplete = ["length", "max_tokens", "content_filter"].contains(reason.lowercased())
            }
        }
        self.benchmark(config, "response_decoded")
        return parsed
    }

    private func processResponsesStreaming(request: URLRequest, config: Config, session: URLSession) async throws -> Response {
        DebugLogger.shared.debug("LLMClient: Starting Responses streaming request to \(request.url?.absoluteString ?? "unknown")", source: "LLMClient")

        let (bytes, response) = try await session.bytes(for: request)
        self.benchmark(config, "response_headers")

        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
            }
            let errText = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw LLMError.httpError(http.statusCode, errText)
        }

        var contentBuffer: [String] = []
        var toolCallsByIndex: [Int: ToolCallAccumulator] = [:]
        var didLogFirstContent = false

        for try await rawLine in bytes.lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("data:") else { continue }

            var jsonString = String(line.dropFirst(5))
            if jsonString.hasPrefix(" ") {
                jsonString = String(jsonString.dropFirst(1))
            }
            if jsonString.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                continue
            }

            guard let jsonData = jsonString.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let type = event["type"] as? String
            else {
                continue
            }

            switch type {
            case "response.output_text.delta":
                if let delta = event["delta"] as? String {
                    if !didLogFirstContent, !delta.isEmpty {
                        didLogFirstContent = true
                        self.benchmark(config, "first_content")
                    }
                    contentBuffer.append(delta)
                    config.onContentChunk?(delta)
                }
            case "response.output_item.added", "response.output_item.done":
                guard let item = event["item"] as? [String: Any],
                      item["type"] as? String == "function_call"
                else { continue }
                let index = event["output_index"] as? Int ?? 0
                var call = toolCallsByIndex[index] ?? ToolCallAccumulator()
                call.id = item["id"] as? String ?? call.id
                call.callID = item["call_id"] as? String ?? call.callID
                call.name = item["name"] as? String ?? call.name
                if let arguments = item["arguments"] as? String, !arguments.isEmpty {
                    call.arguments = arguments
                }
                toolCallsByIndex[index] = call
                if let name = call.name {
                    config.onToolCallStart?(name)
                }
            case "response.function_call_arguments.delta":
                let index = event["output_index"] as? Int ?? 0
                toolCallsByIndex[index, default: ToolCallAccumulator()].arguments += event["delta"] as? String ?? ""
            case "response.function_call_arguments.done":
                let index = event["output_index"] as? Int ?? 0
                var call = toolCallsByIndex[index] ?? ToolCallAccumulator()
                call.id = event["item_id"] as? String ?? call.id
                call.callID = event["call_id"] as? String ?? call.callID
                call.name = event["name"] as? String ?? call.name
                call.arguments = event["arguments"] as? String ?? call.arguments
                if let item = event["item"] as? [String: Any] {
                    call.id = item["id"] as? String ?? call.id
                    call.callID = item["call_id"] as? String ?? call.callID
                    call.name = item["name"] as? String ?? call.name
                    call.arguments = item["arguments"] as? String ?? call.arguments
                }
                toolCallsByIndex[index] = call
            default:
                continue
            }
        }

        let toolCalls = ToolCallAccumulator.toolCalls(from: toolCallsByIndex)

        let parsed = Response(
            thinking: nil,
            content: contentBuffer.joined().trimmingCharacters(in: .whitespacesAndNewlines),
            toolCalls: toolCalls
        )
        self.benchmark(config, "response_decoded")
        return parsed
    }

    private func processStreaming(request: URLRequest, config: Config, session: URLSession) async throws -> Response {
        DebugLogger.shared.debug("LLMClient: Starting streaming request to \(request.url?.absoluteString ?? "unknown")", source: "LLMClient")

        let (bytes, response) = try await session.bytes(for: request)
        self.benchmark(config, "response_headers")

        // Check for HTTP errors
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
            }
            let errText = String(data: errorData, encoding: .utf8) ?? "Unknown error"
            throw LLMError.httpError(http.statusCode, errText)
        }

        // Create the appropriate parser for this model
        var parser = ThinkingParserFactory.createParser(for: config.model)

        // Streaming state
        var state = ThinkingParserState.initial
        var thinkingBuffer: [String] = []
        var contentBuffer: [String] = []
        var tagDetectionBuffer = ""
        var usesSeparateReasoningFields = false
        var didLogFirstContent = false

        // Tool call accumulation, keyed by the stream's `index` so parallel calls stay separate
        var toolCallsByIndex: [Int: ToolCallAccumulator] = [:]

        // Process SSE lines
        for try await rawLine in bytes.lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("data:") else { continue }

            var jsonString = String(line.dropFirst(5))
            if jsonString.hasPrefix(" ") {
                jsonString = String(jsonString.dropFirst(1))
            }

            if jsonString.trimmingCharacters(in: .whitespaces) == "[DONE]" {
                continue
            }

            guard let jsonData = jsonString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any]
            else {
                continue
            }

            // Preserve bounded raw diagnostics without re-serializing every token.
            if thinkingBuffer.count + contentBuffer.count < 8 || delta["tool_calls"] != nil {
                let rawDelta = jsonString
                DebugLogger.shared.logLazy(level: .debug, source: "LLMClient") {
                    "LLMClient: Full Delta: \(rawDelta)"
                }
            }

            // Handle separate reasoning fields (OpenAI 'reasoning', 'reasoning_content', DeepSeek, etc.)
            let reasoningField = delta["reasoning_content"] as? String ??
                delta["reasoning"] as? String ??
                delta["thought"] as? String ??
                delta["thinking"] as? String

            if let reasoning = reasoningField {
                usesSeparateReasoningFields = true
                if state == .initial {
                    state = .inThinking
                    config.onThinkingStart?()
                }
                thinkingBuffer.append(reasoning)
                config.onThinkingChunk?(reasoning)
            }

            // Handle content with potential <think> tags
            if let content = delta["content"] as? String {
                if usesSeparateReasoningFields {
                    if state == .inThinking {
                        state = .inContent
                        config.onThinkingEnd?()
                    }
                    if !didLogFirstContent, !content.isEmpty {
                        didLogFirstContent = true
                        self.benchmark(config, "first_content")
                    }
                    contentBuffer.append(content)
                    config.onContentChunk?(content)
                } else {
                    // If we were in thinking mode via a separate field (not tag-based),
                    // receiving "content" usually means the thinking phase is over.
                    if state == .inThinking && reasoningField == nil && tagDetectionBuffer.isEmpty {
                        // This is a subtle heuristic: if we were thinking, didn't just get a reasoning field chunk,
                        // and have no partial tags buffered, we should check if this content chunk
                        // is the start of the final answer.
                        // For safety with tag-based parsers, we let the parser decide unless it's a known separate-field model.
                    }

                    // Debug: Log first few chunks and any chunk containing think tags
                    let containsThinkTag = content.contains("<think") || content.contains("</think") || content.contains("<thinking") || content.contains("</thinking")
                    if thinkingBuffer.count + contentBuffer.count < 8 || containsThinkTag {
                        let escaped = content.replacingOccurrences(of: "\n", with: "\\n")
                        let marker = containsThinkTag ? " [HAS THINK TAG!]" : ""
                        DebugLogger.shared.debug("LLMClient: Chunk '\(escaped)'\(marker)", source: "LLMClient")
                    }

                    let previousState = state
                    let (newState, thinkChunk, contentChunk) = parser.processChunk(
                        content,
                        currentState: state,
                        tagBuffer: &tagDetectionBuffer
                    )

                    // Handle state transitions for callbacks
                    if previousState != .inThinking && newState == .inThinking {
                        DebugLogger.shared.debug("LLMClient: State transition → inThinking", source: "LLMClient")
                        config.onThinkingStart?()
                    }
                    if previousState == .inThinking && newState == .inContent {
                        DebugLogger.shared.debug("LLMClient: State transition → inContent", source: "LLMClient")
                        config.onThinkingEnd?()
                    }
                    state = newState

                    // Accumulate and callback
                    if !thinkChunk.isEmpty {
                        thinkingBuffer.append(thinkChunk)
                        config.onThinkingChunk?(thinkChunk)
                    }
                    if !contentChunk.isEmpty {
                        if !didLogFirstContent {
                            didLogFirstContent = true
                            self.benchmark(config, "first_content")
                        }
                        contentBuffer.append(contentChunk)
                        config.onContentChunk?(contentChunk)
                    }
                }
            }

            // Handle tool calls (streamed in parts)
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                for tc in toolCalls {
                    let index: Int
                    if let streamIndex = tc["index"] as? Int {
                        index = streamIndex
                    } else if let id = tc["id"] as? String {
                        // Without `index`, the id identifies the call; an unseen id starts a new one.
                        index = toolCallsByIndex.first(where: { $0.value.id == id })?.key
                            ?? (toolCallsByIndex.keys.max() ?? -1) + 1
                    } else {
                        index = toolCallsByIndex.keys.max() ?? 0
                    }
                    if let id = tc["id"] as? String {
                        toolCallsByIndex[index, default: ToolCallAccumulator()].id = id
                    }
                    // Read before `function`, which a chunk carrying only the signature may omit.
                    if let signature = Self.thoughtSignature(in: tc) {
                        toolCallsByIndex[index, default: ToolCallAccumulator()].thoughtSignature = signature
                    }
                    guard let function = tc["function"] as? [String: Any] else { continue }
                    if let name = function["name"] as? String, !name.isEmpty, toolCallsByIndex[index]?.name == nil {
                        toolCallsByIndex[index, default: ToolCallAccumulator()].name = name
                        config.onToolCallStart?(name)
                    }
                    // Append in place; copying the accumulator out would copy the whole string per chunk.
                    if let args = function["arguments"] as? String {
                        toolCallsByIndex[index, default: ToolCallAccumulator()].arguments += args
                    }
                }
            }
        }

        // Finalize - flush any remaining content in tagDetectionBuffer
        if !tagDetectionBuffer.isEmpty {
            // Anything left in the buffer should go to the appropriate place
            if state == .inThinking {
                thinkingBuffer.append(tagDetectionBuffer)
                config.onThinkingChunk?(tagDetectionBuffer)
                DebugLogger.shared.debug("LLMClient: Flushing remaining tagBuffer to thinking (\(tagDetectionBuffer.count) chars)", source: "LLMClient")
            } else {
                contentBuffer.append(tagDetectionBuffer)
                config.onContentChunk?(tagDetectionBuffer)
                DebugLogger.shared.debug("LLMClient: Flushing remaining tagBuffer to content (\(tagDetectionBuffer.count) chars)", source: "LLMClient")
            }
        }

        // Use parser's finalize to get final clean thinking and content
        let (thinkingText, contentText) = parser.finalize(thinkingBuffer: thinkingBuffer, contentBuffer: contentBuffer, finalState: state)

        DebugLogger.shared.debug("LLMClient: Streaming complete. Thinking: \(thinkingText.count) chars, Content: \(contentText.count) chars", source: "LLMClient")

        let parsedToolCalls = ToolCallAccumulator.toolCalls(from: toolCallsByIndex)
        if !parsedToolCalls.isEmpty {
            DebugLogger.shared.debug("LLMClient: Parsed \(parsedToolCalls.count) tool call(s)", source: "LLMClient")
        }

        DebugLogger.shared.debug(
            "LLMClient: Returning response. Content length: \(contentText.count), Has thinking: \(thinkingText.isEmpty ? "No" : "Yes (\(thinkingText.count) chars)")",
            source: "LLMClient"
        )

        let parsed = Response(
            thinking: thinkingText.isEmpty ? nil : thinkingText,
            content: contentText,
            toolCalls: parsedToolCalls
        )
        self.benchmark(config, "response_decoded")
        return parsed
    }

    /// Reads the signature Gemini's OpenAI-compatible endpoint attaches to a `tool_calls` entry.
    private static func thoughtSignature(in toolCall: [String: Any]) -> String? {
        let extraContent = toolCall["extra_content"] as? [String: Any]
        let google = extraContent?["google"] as? [String: Any]
        guard let signature = google?["thought_signature"] as? String, !signature.isEmpty else { return nil }
        return signature
    }

    // MARK: - Parse Non-Streaming Message

    private func parseResponsesResponse(_ json: [String: Any]) throws -> Response {
        guard let output = json["output"] as? [[String: Any]] else {
            throw LLMError.invalidResponse
        }

        var contentParts: [String] = []
        var parsedToolCalls: [ToolCall] = []

        for item in output {
            switch item["type"] as? String {
            case "message":
                guard let content = item["content"] as? [[String: Any]] else { continue }
                for part in content {
                    if part["type"] as? String == "output_text",
                       let text = part["text"] as? String
                    {
                        contentParts.append(text)
                    }
                }
            case "function_call":
                guard let name = item["name"] as? String,
                      let argsString = item["arguments"] as? String,
                      let argsData = argsString.data(using: .utf8),
                      let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]
                else { continue }

                parsedToolCalls.append(
                    ToolCall(
                        id: item["call_id"] as? String ?? item["id"] as? String ?? "call_\(UUID().uuidString.prefix(8))",
                        name: name,
                        arguments: args
                    )
                )
            default:
                continue
            }
        }

        let rawContent = contentParts.joined()
        let (thinking, cleanedContent) = self.stripThinkingTags(rawContent)

        return Response(
            thinking: thinking.isEmpty ? nil : thinking,
            content: cleanedContent.isEmpty ? rawContent.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedContent,
            toolCalls: parsedToolCalls
        )
    }

    private func parseMessageResponse(_ message: [String: Any]) -> Response {
        // Extract content
        let rawContent = message["content"] as? String ?? ""

        // Check for tool calls
        var parsedToolCalls: [ToolCall] = []
        if let toolCalls = message["tool_calls"] as? [[String: Any]] {
            parsedToolCalls = toolCalls.compactMap { tc -> ToolCall? in
                guard let function = tc["function"] as? [String: Any],
                      let name = function["name"] as? String,
                      let argsString = function["arguments"] as? String,
                      let argsData = argsString.data(using: .utf8),
                      let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]
                else {
                    return nil
                }
                let id = tc["id"] as? String ?? "call_\(UUID().uuidString.prefix(8))"
                return ToolCall(id: id, name: name, arguments: args, thoughtSignature: Self.thoughtSignature(in: tc))
            }
            // Empty tool calls are fine, no action needed
        }

        // Strip thinking tags and extract thinking content
        let (thinking, cleanedContent) = self.stripThinkingTags(rawContent)

        // Also check for multiple reasoning field variants
        let reasoningContent = message["reasoning_content"] as? String ??
            message["reasoning"] as? String ??
            message["thought"] as? String ??
            message["thinking"] as? String

        let finalThinking = [thinking, reasoningContent].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")

        return Response(
            thinking: finalThinking.isEmpty ? nil : finalThinking,
            content: cleanedContent.isEmpty ? rawContent : cleanedContent,
            toolCalls: parsedToolCalls
        )
    }

    // MARK: - Thinking Token Extraction

    /// Pattern matches both <think>...</think> and <thinking>...</thinking> including multiline
    private static let thinkingTagPattern = #"<think(?:ing)?>([\s\S]*?)</think(?:ing)?>"#

    /// Pattern for orphan closing tags with content before them (no opening tag)
    private static let orphanThinkingPattern = #"^([\s\S]*?)</think(?:ing)?>"#

    /// Strips thinking tags from text and returns (thinking, cleanedContent)
    func stripThinkingTags(_ text: String) -> (thinking: String, content: String) {
        var workingText = text
        var thinking = ""

        // Models that emit a proper <think>…</think> block may still leak a stray
        // </think> later in their answer. Detect up front whether an opening tag was
        // ever present so the orphan pass below is only applied to the no-opening-tag
        // case it is meant for (e.g. Nemotron's "thoughts</think>response").
        let hasOpeningThinkTag = text.range(of: "<think>") != nil
            || text.range(of: "<thinking>") != nil

        // First, handle proper <think>...</think> pairs
        if let regex = try? NSRegularExpression(pattern: Self.thinkingTagPattern, options: []) {
            let range = NSRange(workingText.startIndex..., in: workingText)
            let matches = regex.matches(in: workingText, options: [], range: range)

            for match in matches {
                if let thinkRange = Range(match.range(at: 1), in: workingText) {
                    thinking += String(workingText[thinkRange])
                }
            }

            workingText = regex.stringByReplacingMatches(in: workingText, options: [], range: range, withTemplate: "")
        }

        // Second, handle orphan closing tags (content before </think> without opening tag)
        // This handles cases like "We have a request...</think>Hello!" (Nemotron-style output
        // that begins with thinking and uses </think> as the separator, with no opening tag).
        // Skip this when an opening tag was present: there the thinking section was already
        // removed above, so any remaining </think> is stray markup and is stripped below
        // rather than reclassifying the preceding answer text as thinking (which dropped the
        // text between the real close and the stray close from the visible response).
        if !hasOpeningThinkTag,
           let orphanRegex = try? NSRegularExpression(pattern: Self.orphanThinkingPattern, options: [])
        {
            let range = NSRange(workingText.startIndex..., in: workingText)
            let matches = orphanRegex.matches(in: workingText, options: [], range: range)

            for match in matches {
                if let thinkRange = Range(match.range(at: 1), in: workingText) {
                    thinking += String(workingText[thinkRange])
                }
            }

            workingText = orphanRegex.stringByReplacingMatches(in: workingText, options: [], range: range, withTemplate: "")
        }

        // Also remove any stray </think> or </thinking> tags that might remain
        workingText = workingText.replacingOccurrences(of: "</think>", with: "")
        workingText = workingText.replacingOccurrences(of: "</thinking>", with: "")
        workingText = workingText.replacingOccurrences(of: "<think>", with: "")
        workingText = workingText.replacingOccurrences(of: "<thinking>", with: "")

        let cleaned = workingText.trimmingCharacters(in: .whitespacesAndNewlines)

        return (thinking, cleaned)
    }

    // MARK: - Helper Methods

    /// Check if an error is retryable (transient network issues)
    private func isRetryableError(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet,
             .timedOut,
             .networkConnectionLost,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Check if a URL is a local/private endpoint
    private func isLocalEndpoint(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let host = url.host else { return false }

        let hostLower = host.lowercased()

        // Localhost
        if hostLower == "localhost" || hostLower == "127.0.0.1" {
            return true
        }

        // 127.x.x.x
        if hostLower.hasPrefix("127.") {
            return true
        }

        // 10.x.x.x (Private Class A)
        if hostLower.hasPrefix("10.") {
            return true
        }

        // 192.168.x.x (Private Class C)
        if hostLower.hasPrefix("192.168.") {
            return true
        }

        // 172.16.x.x - 172.31.x.x (Private Class B)
        if hostLower.hasPrefix("172.") {
            let components = hostLower.split(separator: ".")
            if components.count >= 2,
               let secondOctet = Int(components[1]),
               secondOctet >= 16 && secondOctet <= 31
            {
                return true
            }
        }

        return false
    }

    // MARK: - Logging Helpers

    private func benchmark(_ config: Config, _ message: @autoclosure () -> String) {
        guard DebugLogger.diagnosticsEnabled, let id = config.benchmarkID else { return }
        DebugLogger.shared.benchmark(
            "LLM_BENCH",
            message: "id=\(id) \(message())",
            source: "LLMBenchmark"
        )
    }
}
