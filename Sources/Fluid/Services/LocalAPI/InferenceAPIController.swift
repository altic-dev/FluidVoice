import Foundation

@MainActor
final class InferenceAPIController: LocalAPIRouteHandler {
    struct TranscribeJSONRequest: Decodable {
        let path: String?
        let audioBase64: String?
        let filename: String?
    }

    struct TextRequest: Decodable {
        let text: String
    }

    struct TranscribeResponse: Encodable {
        let text: String
        let confidence: Float
        let sampleCount: Int
        let provider: String
    }

    struct PostprocessResponse: Encodable {
        let text: String
        let provider: String
        let model: String
    }

    func handle(_ request: LocalAPI.Request) async -> LocalAPI.Response {
        guard request.method == "POST" else {
            return LocalAPI.error("Method not allowed.", status: 405)
        }

        switch request.path {
        case "/v1/transcribe":
            return await self.transcribe(request)
        case "/v1/audio/transcriptions":
            return await self.transcribeOpenAIUpload(request)
        case "/v1/postprocess":
            return await self.postprocess(request)
        default:
            return LocalAPI.error("Route not found.", status: 404)
        }
    }

    /// 503 tells a client to retry the same request later; 400 means the request itself is wrong.
    static func errorResponse(for error: Error) -> LocalAPI.Response {
        switch error {
        case ASRActivityError.activityInProgress, MeetingModelResidencyError.busy:
            return LocalAPI.error(error.localizedDescription, status: 503)
        default:
            return LocalAPI.error(error.localizedDescription, status: 400)
        }
    }

    private func transcribe(_ request: LocalAPI.Request) async -> LocalAPI.Response {
        do {
            if let fileURL = try self.decodeFilePath(from: request) {
                return try await self.transcribeFile(fileURL)
            }

            return try await self.transcribeTemporaryFile(self.decodeUploadedAudioFile(from: request))
        } catch {
            return Self.errorResponse(for: error)
        }
    }

    /// OpenAI-compatible upload: one multipart `file` part. Other form fields (`model`, `language`,
    /// `keywords[]`, ...) are ignored because FluidVoice transcribes with its selected model and dictionary.
    private func transcribeOpenAIUpload(_ request: LocalAPI.Request) async -> LocalAPI.Response {
        let body = request.body
        let contentType = request.headers["content-type"]
        // Parse off the main actor so a large upload doesn't stall the UI.
        guard let parts = try? await Task.detached(priority: .utility, operation: {
            try LocalAPIMultipart.parts(body: body, contentType: contentType)
        }).value else {
            return LocalAPI.error("Expected a multipart/form-data body.", status: 400)
        }
        let files = parts.filter { $0.name == "file" }
        guard files.count == 1, let file = files.first, !file.data.isEmpty else {
            return LocalAPI.error("Expected exactly one nonempty file part.", status: 400)
        }

        /// Every copy of a repeated field counts; undecodable values are nil and never match "json".
        /// Values too long to be "json" or "true" are not decoded, so a huge field can't stall the main actor.
        func values(_ name: String) -> [String?] {
            parts.filter { $0.name == name }.map {
                guard $0.data.count <= 64 else { return "unsupported" }
                return String(data: $0.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
        if values("response_format").contains(where: { $0 != "json" && $0 != "" }) {
            return LocalAPI.error("Only response_format=json is supported.", status: 400)
        }
        if values("stream").contains("true") {
            return LocalAPI.error("Streaming is not supported.", status: 400)
        }

        do {
            let fileURL = try await LocalAPIAudioDecoder.temporaryFile(
                fromAudioData: file.data,
                suggestedExtension: URL(fileURLWithPath: file.filename ?? "").pathExtension
            )
            return try await self.transcribeTemporaryFile(fileURL)
        } catch {
            return Self.errorResponse(for: error)
        }
    }

    private func transcribeTemporaryFile(_ fileURL: URL) async throws -> LocalAPI.Response {
        do {
            let response = try await self.transcribeFile(fileURL)
            await LocalAPIAudioDecoder.removeTemporaryFile(at: fileURL)
            return response
        } catch {
            await LocalAPIAudioDecoder.removeTemporaryFile(at: fileURL)
            throw error
        }
    }

    private func transcribeFile(_ fileURL: URL) async throws -> LocalAPI.Response {
        let apiResult = try await AppServices.shared.asr.transcribeFileForAPI(fileURL)
        return LocalAPI.json(
            TranscribeResponse(
                text: apiResult.result.text,
                confidence: apiResult.result.confidence,
                sampleCount: apiResult.sampleCount,
                provider: SettingsStore.shared.selectedSpeechModel.displayName
            )
        )
    }

    private func decodeFilePath(from request: LocalAPI.Request) throws -> URL? {
        guard self.isJSON(request) else { return nil }
        let payload: TranscribeJSONRequest
        do {
            payload = try LocalAPI.decoder.decode(TranscribeJSONRequest.self, from: request.body)
        } catch {
            throw NSError(domain: "InferenceAPIController", code: -3, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON audio payload."])
        }

        guard let path = payload.path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func postprocess(_ request: LocalAPI.Request) async -> LocalAPI.Response {
        do {
            let text = try self.decodeText(from: request)
            let result = try await DictationPostProcessingService.shared.process(text)
            return LocalAPI.json(
                PostprocessResponse(
                    text: result.text,
                    provider: result.providerID,
                    model: result.model
                )
            )
        } catch {
            return Self.errorResponse(for: error)
        }
    }

    private func decodeUploadedAudioFile(from request: LocalAPI.Request) async throws -> URL {
        let data: Data
        let suggestedExtension: String
        if self.isJSON(request) {
            let payload: TranscribeJSONRequest
            do {
                payload = try LocalAPI.decoder.decode(TranscribeJSONRequest.self, from: request.body)
            } catch {
                throw NSError(domain: "InferenceAPIController", code: -3, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON audio payload."])
            }

            if let audioBase64 = payload.audioBase64,
               let decodedData = Data(base64Encoded: audioBase64)
            {
                data = decodedData
                suggestedExtension = payload.filename.flatMap { URL(fileURLWithPath: $0).pathExtension } ?? "wav"
            } else {
                throw NSError(domain: "InferenceAPIController", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing audio path or audioBase64."])
            }
        } else {
            guard !request.body.isEmpty else {
                throw NSError(domain: "InferenceAPIController", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing audio body."])
            }

            data = request.body
            let filename = request.headers["x-filename"] ?? "audio.wav"
            suggestedExtension = URL(fileURLWithPath: filename).pathExtension
        }

        return try await LocalAPIAudioDecoder.temporaryFile(
            fromAudioData: data,
            suggestedExtension: suggestedExtension
        )
    }

    private func decodeText(from request: LocalAPI.Request) throws -> String {
        if self.isJSON(request) {
            let payload: TextRequest
            do {
                payload = try LocalAPI.decoder.decode(TextRequest.self, from: request.body)
            } catch {
                throw NSError(domain: "InferenceAPIController", code: -4, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON text payload."])
            }
            return payload.text
        }

        guard let text = String(data: request.body, encoding: .utf8) else {
            throw NSError(domain: "InferenceAPIController", code: -2, userInfo: [NSLocalizedDescriptionKey: "Text body must be UTF-8."])
        }
        return text
    }

    private func isJSON(_ request: LocalAPI.Request) -> Bool {
        request.headers["content-type"]?.lowercased().contains("application/json") == true
    }
}
