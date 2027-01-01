import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import NIOFoundationEssentialsCompat

nonisolated struct LocalAPIRouter: HTTPResponder {
    typealias Context = BasicRequestContext

    private let responder: RouterResponder<Context>
    private let paths: Set<String>
    private let port: UInt16
    private static let liveStreamPath = "/v1/meetings/live/stream"

    @MainActor
    init(
        port: UInt16 = LocalAPI.defaultPort,
        meetingStore: any MeetingSessionStoring = MeetingSessionStore.shared,
        liveTranscript: any MeetingLiveTranscriptProviding = MeetingCoordinatorLiveTranscriptProvider()
    ) {
        let health = HealthController()
        let history = HistoryAPIController()
        let meetings = MeetingAPIController(store: meetingStore, liveTranscript: liveTranscript)
        let dictionary = DictionaryAPIController()
        let inference = InferenceAPIController()
        let routes: [(HTTPRequest.Method, String, any LocalAPIRouteHandler)] = [
            (.get, "/v1/health", health),
            (.get, "/v1/history", history),
            (.get, "/v1/meetings", meetings),
            (.get, "/v1/meetings/transcript", meetings),
            (.get, "/v1/meetings/live", meetings),
            (.get, "/v1/dictionary/replacements", dictionary),
            (.post, "/v1/dictionary/replacements", dictionary),
            (.get, "/v1/dictionary/custom-words", dictionary),
            (.post, "/v1/dictionary/custom-words", dictionary),
            (.post, "/v1/transcribe", inference),
            (.post, "/v1/audio/transcriptions", inference),
            (.post, "/v1/postprocess", inference),
        ]

        let router = Router(context: Context.self)
        for (method, path, handler) in routes {
            router.on(RouterPath(path), method: method) { request, _ in
                try await Self.handle(request, with: handler)
            }
        }
        router.get(RouterPath(Self.liveStreamPath)) { _, _ in
            await Self.liveStream(MeetingLiveEventStream(provider: liveTranscript))
        }
        self.responder = router.buildResponder()
        self.paths = Set(routes.map { $0.1 } + [Self.liveStreamPath])
        self.port = port
    }

    func respond(to request: Request, context: Context) async throws -> Response {
        // The HTTP/1 codec moves the Host header into :authority.
        let host = request.head.authority
        if request.headers.contains(where: { $0.name.canonicalName == "host" }) {
            return Self.makeResponse(LocalAPI.error("Host not allowed.", status: 403), closeConnection: true)
        }
        if let rejection = LocalAPI.untrustedRequestRejection(
            host: host,
            hasOrigin: request.headers.contains(.origin),
            port: self.port
        ) {
            return Self.makeResponse(rejection, closeConnection: true)
        }

        // Preserve the original URL decoding and exact path matching.
        let target = "http://127.0.0.1" + (request.head.path ?? "/")
        guard let components = URLComponents(string: target), self.paths.contains(components.path) else {
            return Self.makeResponse(LocalAPI.error("Route not found.", status: 404), closeConnection: true)
        }
        var head = request.head
        head.path = components.path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        var response = try await self.responder.respond(to: Request(head: head, body: request.body), context: context)
        if context.endpointPath == "NotFound" {
            response = Self.makeResponse(LocalAPI.error("Method not allowed.", status: 405), closeConnection: true)
        }
        if request.headers.containsConnectionClose {
            response.headers[.connection] = "close"
        }
        if components.path == "/v1/meetings/live" || components.path == Self.liveStreamPath {
            response.headers[.cacheControl] = "no-store"
        }
        return response
    }

    private static func handle(_ request: Request, with handler: any LocalAPIRouteHandler) async throws -> Response {
        if let length = request.headers[.contentLength], let count = UInt64(length),
           count > LocalAPI.maxRequestBytes
        {
            return self.makeResponse(LocalAPI.error("Request too large.", status: 413), closeConnection: true)
        }

        let body: ByteBuffer
        do {
            body = try await request.body.collect(upTo: LocalAPI.maxRequestBytes)
        } catch is NIOTooManyBytesError {
            return Self.makeResponse(LocalAPI.error("Request too large.", status: 413), closeConnection: true)
        }

        var headers: [String: String] = [:]
        for field in request.headers {
            headers[field.name.canonicalName] = field.value
        }
        headers["host"] = request.head.authority

        var query: [String: String] = [:]
        if let target = request.head.path, let items = URLComponents(string: target)?.queryItems {
            for item in items where !item.name.isEmpty {
                query[item.name] = item.value
            }
        }
        let response = await handler.handle(LocalAPI.Request(
            method: request.method.rawValue,
            path: request.uri.path,
            query: query,
            headers: headers,
            body: Data(buffer: body)
        ))
        return Self.makeResponse(response)
    }

    /// Server-Sent Events for one meeting. The response finishes when that meeting ends.
    private static func liveStream(_ stream: MeetingLiveEventStream) async -> Response {
        guard await stream.provider.currentLiveTranscript().sessionID != nil else {
            return self.makeResponse(LocalAPI.error("No meeting is recording.", status: 404))
        }
        let body = ResponseBody { writer in
            _ = try await stream.run { events in
                var buffer = ByteBuffer()
                if events.isEmpty { buffer.writeString(": keep-alive\n\n") }
                for event in events {
                    buffer.writeString("event: \(event.name)\ndata: ")
                    try buffer.writeBytes(LocalAPI.encoder.encode(event))
                    buffer.writeString("\n\n")
                }
                try await writer.write(buffer)
            }
            try await writer.finish(nil)
        }
        return Response(
            status: .ok,
            headers: [.contentType: "text/event-stream; charset=utf-8", .connection: "close"],
            body: body
        )
    }

    private static func makeResponse(_ local: LocalAPI.Response, closeConnection: Bool = false) -> Response {
        var headers = HTTPFields()
        for (name, value) in local.headers {
            if let field = HTTPField.Name(name) {
                headers[field] = value
            }
        }
        var response = Response(
            status: .init(code: local.status),
            headers: headers,
            body: .init(byteBuffer: ByteBuffer(bytes: local.body))
        )
        if closeConnection {
            response.headers[.connection] = "close"
        }
        // Hummingbird inserts Content-Length for known-size bodies, including zero.
        if local.status == 204 || local.status == 304 {
            response.headers[.contentLength] = nil
        }
        return response
    }
}

extension HTTPFields {
    nonisolated var containsConnectionClose: Bool {
        guard let value = self[.connection] else { return false }
        return value.split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("close") == .orderedSame
        }
    }
}

private struct HealthController: LocalAPIRouteHandler {
    struct Body: Encodable {
        let status: String
        let version: String
    }

    func handle(_ request: LocalAPI.Request) async -> LocalAPI.Response {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        return LocalAPI.json(Body(status: "ok", version: version))
    }
}
