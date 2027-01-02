@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class LocalAPIOpenAITranscriptionTests: XCTestCase {
    private let boundary = "fluid-test-boundary"

    func testParsesFilePartAndFieldsLikeOpenAIClientsSendThem() throws {
        // Audio bytes may contain CRLF and dashes; only CRLF followed by the boundary ends a part.
        let audio = Data([0x52, 0x49, 0x46, 0x46, 0x0D, 0x0A, 0x2D, 0x2D, 0x00, 0xFF])
        let body = self.body([
            .field("model", "gpt-transcribe"),
            .field("keywords[]", "FluidVoice"),
            .file("dictation.wav", audio),
        ])

        let parts = try LocalAPIMultipart.parts(
            body: body,
            contentType: "multipart/form-data; boundary=\"\(self.boundary)\""
        )

        XCTAssertEqual(parts.map(\.name), ["model", "keywords[]", "file"])
        XCTAssertEqual(parts[0].data, Data("gpt-transcribe".utf8))
        XCTAssertEqual(parts[2].filename, "dictation.wav")
        XCTAssertEqual(parts[2].data, audio)
    }

    func testRejectsBodiesThatAreNotMultipart() {
        let body = self.body([.file("a.wav", Data([1]))])
        XCTAssertThrowsError(try LocalAPIMultipart.parts(body: body, contentType: "application/json"))
        XCTAssertThrowsError(try LocalAPIMultipart.parts(body: body, contentType: "multipart/form-data"))
        XCTAssertThrowsError(try LocalAPIMultipart.parts(body: body, contentType: nil))
        XCTAssertThrowsError(try LocalAPIMultipart.parts(
            body: Data("--\(self.boundary)\r\nno header end".utf8),
            contentType: self.contentType
        ))
        XCTAssertThrowsError(try LocalAPIMultipart.parts(
            body: Data("--\(self.boundary)\r\nContent-Disposition: form-data; name=\"file\"\r\n\r\nunterminated".utf8),
            contentType: self.contentType
        ))
        let atCap = Array(repeating: FormPart.field("keywords[]", "x"), count: LocalAPIMultipart.maxParts)
        XCTAssertEqual(try LocalAPIMultipart.parts(body: self.body(atCap), contentType: self.contentType).count, LocalAPIMultipart.maxParts)
        XCTAssertThrowsError(try LocalAPIMultipart.parts(body: self.body(atCap + [.field("x", "y")]), contentType: self.contentType))
    }

    func testRouteRejectsUnsupportedRequestsBeforeTranscribing() async throws {
        let controller = InferenceAPIController()
        let cases: [(String?, Data, String)] = [
            ("application/json", Data("{}".utf8), "Expected a multipart/form-data body."),
            (self.contentType, self.body([.field("model", "x")]), "Expected exactly one nonempty file part."),
            (self.contentType, self.body([.file("a.wav", Data())]), "Expected exactly one nonempty file part."),
            (self.contentType, self.body([.file("a.wav", Data([1])), .file("b.wav", Data([2]))]), "Expected exactly one nonempty file part."),
            (self.contentType, self.body([.file("a.wav", Data([1])), .field("response_format", "text")]), "Only response_format=json is supported."),
            (self.contentType, self.body([.file("a.wav", Data([1])), .field("stream", "true")]), "Streaming is not supported."),
            // A later repeat must not hide an earlier unsupported value.
            (self.contentType, self.body([.file("a.wav", Data([1])), .field("response_format", "text"), .field("response_format", "json")]), "Only response_format=json is supported."),
            (self.contentType, self.body([.file("a.wav", Data([1])), .field("stream", "true"), .field("stream", "false")]), "Streaming is not supported."),
            (self.contentType, self.body([.file("a.wav", Data([1])), .field("response_format", String(repeating: "x", count: 65))]), "Only response_format=json is supported."),
        ]

        for (contentType, body, message) in cases {
            let response = await controller.handle(LocalAPI.Request(
                method: "POST",
                path: "/v1/audio/transcriptions",
                query: [:],
                headers: contentType.map { ["content-type": $0] } ?? [:],
                body: body
            ))
            XCTAssertEqual(response.status, 400, message)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            XCTAssertEqual(json["error"] as? String, message)
        }
    }

    func testTranscriptionRoutesReturn503OnlyWhileBusy() async throws {
        let controller = InferenceAPIController()
        let missingFile = "/nonexistent/\(UUID().uuidString).wav"
        let pathRequest = try LocalAPI.Request(
            method: "POST",
            path: "/v1/transcribe",
            query: [:],
            headers: ["content-type": "application/json"],
            body: JSONSerialization.data(withJSONObject: ["path": missingFile])
        )
        let uploadRequest = LocalAPI.Request(
            method: "POST",
            path: "/v1/audio/transcriptions",
            query: [:],
            headers: ["content-type": self.contentType],
            body: self.body([.file("a.wav", Data([1]))])
        )

        let asr = AppServices.shared.asr
        let lease = try asr.acquireExclusiveActivity(.dictation)
        defer { asr.releaseExclusiveActivity(lease) }
        for request in [pathRequest, uploadRequest] {
            let response = await controller.handle(request)
            XCTAssertEqual(response.status, 503, request.path)
            XCTAssertEqual(try self.errorMessage(response), "Wait for the active dictation to finish.")
        }

        // The same request is a client error once nothing else is running.
        asr.releaseExclusiveActivity(lease)
        let response = await controller.handle(pathRequest)
        XCTAssertEqual(response.status, 400)
        XCTAssertEqual(try self.errorMessage(response), "Audio file is not readable.")
    }

    func testBusyModelsMapTo503() throws {
        let response = InferenceAPIController.errorResponse(for: MeetingModelResidencyError.busy)
        XCTAssertEqual(response.status, 503)
        XCTAssertEqual(try self.errorMessage(response), "Models are busy. Wait for the current model operation to finish.")
        XCTAssertEqual(InferenceAPIController.errorResponse(for: MeetingModelResidencyError.terminating).status, 400)
    }

    // MARK: - Helpers

    private func errorMessage(_ response: LocalAPI.Response) throws -> String? {
        let json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        return json?["error"] as? String
    }

    private enum FormPart {
        case field(String, String)
        case file(String, Data)
    }

    private var contentType: String {
        "multipart/form-data; boundary=\(self.boundary)"
    }

    private func body(_ parts: [FormPart]) -> Data {
        var data = Data()
        for part in parts {
            data.append(Data("--\(self.boundary)\r\n".utf8))
            switch part {
            case let .field(name, value):
                data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)".utf8))
            case let .file(filename, bytes):
                data.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
                data.append(bytes)
            }
            data.append(Data("\r\n".utf8))
        }
        data.append(Data("--\(self.boundary)--\r\n".utf8))
        return data
    }
}
