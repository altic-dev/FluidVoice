@testable import FluidVoice_Debug
import Foundation
import XCTest

/// Callers treat empty `content` as "no reply" and keep the user's dictation (#1570).
final class LLMClientBlankReplyTests: XCTestCase {
    func testWhitespaceOnlyReplyIsEmpty() async throws {
        let content = try await self.content(
            replying: #"{"choices":[{"finish_reason":"stop","message":{"content":" "}}]}"#
        )

        XCTAssertEqual(content, "")
    }

    func testPaddedReplyKeepsItsText() async throws {
        let content = try await self.content(
            replying: #"{"choices":[{"finish_reason":"stop","message":{"content":"  Keep  API 17.\n\n Done. \n"}}]}"#
        )

        XCTAssertEqual(content, "Keep  API 17.\n\n Done.")
    }

    // MARK: - Helpers

    private func content(replying payload: String) async throws -> String {
        BlankReplyURLProtocol.payload = payload
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BlankReplyURLProtocol.self]
        let client = LLMClient(session: URLSession(configuration: configuration))
        var config = LLMClient.Config(
            messages: [["role": "user", "content": "Keep API 17"]],
            model: "fixture-model",
            baseURL: "https://blank-reply.test/v1",
            apiKey: "test",
            streaming: false
        )
        config.maxRetries = 1
        config.timeoutSeconds = 5
        return try await client.call(config).content
    }
}

private final class BlankReplyURLProtocol: URLProtocol {
    nonisolated(unsafe) static var payload = ""

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "blank-reply.test"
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
                  headerFields: ["Content-Type": "application/json"]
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
