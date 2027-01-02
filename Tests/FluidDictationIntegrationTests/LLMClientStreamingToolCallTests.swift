@testable import FluidVoice_Debug
import Foundation
import XCTest

/// OpenAI-compatible streams key each tool call by `index` and split its arguments across chunks.
final class LLMClientStreamingToolCallTests: XCTestCase {
    func testParallelToolCallsAreParsedSeparately() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"role":"assistant","content":"Found 3 lists. Now let me get the reminders in each one."}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"execute_terminal_command","arguments":""}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"command\":\"echo work\","}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"execute_terminal_command","arguments":""}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"purpose\":\"executing\"}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"{\"command\":\"echo groceries\",\"purpose\":\"executing\"}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#,
        ])

        XCTAssertEqual(response.content, "Found 3 lists. Now let me get the reminders in each one.")
        XCTAssertEqual(response.toolCalls.map(\.id), ["call_a", "call_b"])
        XCTAssertEqual(response.toolCalls.map { $0.getString("command") }, ["echo work", "echo groceries"])
    }

    /// Some providers omit `index`; the id then identifies which call a chunk belongs to.
    func testParallelToolCallsWithoutIndexAreMatchedByID() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"call_a","type":"function","function":{"name":"execute_terminal_command","arguments":"{\"command\":\"echo work\","}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"call_b","type":"function","function":{"name":"execute_terminal_command","arguments":"{\"command\":\"echo groceries\","}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"call_a","function":{"arguments":"\"purpose\":\"executing\"}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"id":"call_b","function":{"arguments":"\"purpose\":\"executing\"}"}}]}}]}"#,
        ])

        XCTAssertEqual(response.toolCalls.map(\.id), ["call_a", "call_b"])
        XCTAssertEqual(response.toolCalls.map { $0.getString("command") }, ["echo work", "echo groceries"])
    }

    func testSingleToolCallAfterTextIsParsed() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"content":"Checking."}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"execute_terminal_command","arguments":"{\"command\":"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"ls\",\"purpose\":\"checking\"}"}}]}}]}"#,
        ])

        XCTAssertEqual(response.toolCalls.count, 1)
        XCTAssertEqual(response.toolCalls.first?.id, "call_a")
        XCTAssertEqual(response.toolCalls.first?.getString("command"), "ls")
    }

    // MARK: - Gemini thought signatures

    func testStreamedThoughtSignatureOnFirstChunkIsCaptured() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","extra_content":{"google":{"thought_signature":"sig-a"}},"function":{"name":"execute_terminal_command","arguments":"{\"command\":"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"ls\"}"}}]}}]}"#,
        ])

        XCTAssertEqual(response.toolCalls.map(\.thoughtSignature), ["sig-a"])
        XCTAssertEqual(response.toolCalls.first?.getString("command"), "ls")
    }

    /// The signature may arrive in a chunk without `function`; later missing or empty values must not clear it.
    func testStreamedThoughtSignatureOnLaterChunkIsPreserved() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"execute_terminal_command","arguments":"{\"command\":"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"extra_content":{"google":{"thought_signature":"sig-late"}}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"extra_content":{"google":{"thought_signature":""}},"function":{"arguments":"\"ls\""}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"}"}}]}}]}"#,
        ])

        XCTAssertEqual(response.toolCalls.map(\.thoughtSignature), ["sig-late"])
        XCTAssertEqual(response.toolCalls.first?.getString("command"), "ls")
    }

    func testNonStreamingThoughtSignatureIsCaptured() async throws {
        let response = try await self.call(
            payload: #"""
            {"choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[
              {"id":"call_a","type":"function","extra_content":{"google":{"thought_signature":"sig-a"}},
               "function":{"name":"execute_terminal_command","arguments":"{\"command\":\"ls\"}"}}
            ]}}]}
            """#,
            streaming: false
        )

        XCTAssertEqual(response.toolCalls.map(\.thoughtSignature), ["sig-a"])
        XCTAssertEqual(response.toolCalls.first?.getString("command"), "ls")
    }

    /// Gemini signs only the first of several parallel calls. An unsigned call must replay exactly as it
    /// does for providers that never send signatures.
    func testOnlySignedParallelCallReplaysThoughtSignature() async throws {
        let response = try await self.call(streaming: [
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","extra_content":{"google":{"thought_signature":"sig-a"}},"function":{"name":"execute_terminal_command","arguments":"{}"}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"execute_terminal_command","arguments":"{}"}}]}}]}"#,
        ])
        let replayed = response.toolCalls.map {
            LLMClient.ToolCall.chatCompletionsPayload(id: $0.id, name: $0.name, argumentsJSON: "{}", thoughtSignature: $0.thoughtSignature)
        }

        let function = ["name": "execute_terminal_command", "arguments": "{}"]
        let expected: [[String: Any]] = [
            [
                "id": "call_a",
                "type": "function",
                "function": function,
                "extra_content": ["google": ["thought_signature": "sig-a"]],
            ],
            ["id": "call_b", "type": "function", "function": function],
        ]
        XCTAssertEqual(replayed as NSArray, expected as NSArray)
    }

    func testReplayThoughtSignatureMatchesOriginatingProviderAndEndpointOnly() {
        let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta/openai"
        let toolCall = CommandModeService.Message.ToolCall(
            id: "call_a",
            command: "ls",
            workingDirectory: nil,
            purpose: "List files",
            thoughtSignature: "sig-gemini",
            thoughtSignatureProviderID: "google",
            thoughtSignatureBaseURL: geminiBaseURL
        )

        XCTAssertEqual(
            CommandModeService.replayThoughtSignature(
                for: toolCall,
                providerID: "google",
                baseURL: "\(geminiBaseURL)/"
            ),
            "sig-gemini"
        )
        XCTAssertEqual(
            CommandModeService.replayThoughtSignature(
                for: toolCall,
                providerID: "google",
                baseURL: "\(geminiBaseURL)/chat/completions"
            ),
            "sig-gemini"
        )
        XCTAssertNil(
            CommandModeService.replayThoughtSignature(
                for: toolCall,
                providerID: "openai",
                baseURL: "https://api.openai.com/v1"
            )
        )
        XCTAssertNil(
            CommandModeService.replayThoughtSignature(
                for: toolCall,
                providerID: "google",
                baseURL: "https://custom-proxy.example.com/v1"
            )
        )

        let encodedPathCall = CommandModeService.Message.ToolCall(
            id: "call_encoded",
            command: "ls",
            workingDirectory: nil,
            purpose: "List files",
            thoughtSignature: "sig-encoded",
            thoughtSignatureProviderID: "custom",
            thoughtSignatureBaseURL: "https://proxy.example.com/tenant%2Fsub/"
        )
        XCTAssertNil(
            CommandModeService.replayThoughtSignature(
                for: encodedPathCall,
                providerID: "custom",
                baseURL: "https://proxy.example.com/tenant/sub"
            )
        )

        let payloadAfterProviderSwitch = LLMClient.ToolCall.chatCompletionsPayload(
            id: toolCall.id,
            name: "execute_terminal_command",
            argumentsJSON: "{}",
            thoughtSignature: CommandModeService.replayThoughtSignature(
                for: toolCall,
                providerID: "openai",
                baseURL: "https://api.openai.com/v1"
            )
        )
        XCTAssertNil(payloadAfterProviderSwitch["extra_content"])
    }

    // MARK: - Helpers

    private func call(streaming events: [String]) async throws -> LLMClient.Response {
        try await self.call(payload: events.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n", streaming: true)
    }

    private func call(payload: String, streaming: Bool) async throws -> LLMClient.Response {
        StreamingToolCallURLProtocol.payload = payload
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingToolCallURLProtocol.self]
        let suiteName = "LLMClientStreamingToolCallTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let client = LLMClient(
            session: URLSession(configuration: configuration),
            temperatureSupport: ModelTemperatureSupport(defaults: defaults)
        )
        var config = LLMClient.Config(
            messages: [["role": "user", "content": "List all reminders I have"]],
            model: "fixture-model",
            baseURL: "https://streaming-tool-call.test/v1",
            apiKey: "test",
            streaming: streaming,
            tools: [TerminalService.toolDefinition]
        )
        config.maxRetries = 1
        config.timeoutSeconds = 5
        return try await client.call(config)
    }
}

private final class StreamingToolCallURLProtocol: URLProtocol {
    nonisolated(unsafe) static var payload = ""

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "streaming-tool-call.test"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
