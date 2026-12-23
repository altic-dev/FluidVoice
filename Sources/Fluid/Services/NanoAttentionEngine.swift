import Foundation

/// Whether this Mac is pointed at a nanoattention checkpoint for Cohere Transcribe 2.0.
/// Set the `NanoAttentionModelDirectory` default to the converted checkpoint folder.
nonisolated enum NanoAttention {
    static let modelDirectoryKey = "NanoAttentionModelDirectory"

    static var modelDirectory: URL? {
        #if arch(arm64) && canImport(CCohereNano)
        guard let path = UserDefaults.standard.string(forKey: self.modelDirectoryKey), !path.isEmpty else { return nil }
        let directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        let complete = ["model.safetensors", "config.json"].allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
        return complete ? directory : nil
        #else
        return nil
        #endif
    }

    static var isEnabled: Bool {
        self.modelDirectory != nil
    }
}

#if arch(arm64) && canImport(CCohereNano)
import CCohereNano

/// Experimental: Cohere Transcribe on nanoattention's Metal kernels (https://github.com/justrach/nanoattention),
/// which also run on M1 and M2. Off unless `NanoAttention.modelDirectory` is set.
final nonisolated class NanoAttentionEngine: @unchecked Sendable {
    /// The library keeps its error text per thread, and one model must not run two clips at once.
    private let queue: DispatchQueue
    private let model: OpaquePointer
    let backendName: String

    private init(queue: DispatchQueue, model: OpaquePointer) {
        self.queue = queue
        self.model = model
        self.backendName = String(cString: cohere_asr_backend_name(model))
    }

    deinit {
        cohere_asr_close(self.model)
    }

    static func load(from directory: URL) async throws -> NanoAttentionEngine {
        let queue = DispatchQueue(label: "app.fluid.nanoattention", qos: .userInitiated)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let model = cohere_asr_open(directory.path) else {
                    continuation.resume(throwing: self.lastError("could not open \(directory.path)"))
                    return
                }
                let engine = NanoAttentionEngine(queue: queue, model: model)
                // The first clip builds the GPU pipelines; do that now rather than on the first dictation.
                // It also proves the GPU can run them, so that a failure here can fall back to Core ML.
                let warmUp = (0..<16_000).map { Float(sin(Double($0) * 0.17)) * 0.05 }
                continuation.resume(with: Result {
                    _ = try engine.run(warmUp, language: "en")
                    return engine
                })
            }
        }
    }

    /// `samples` is 16 kHz mono. `language` is a two letter code, or "auto".
    func transcribe(_ samples: [Float], language: String) async throws -> String {
        guard !samples.isEmpty else { return "" }
        return try await withCheckedThrowingContinuation { continuation in
            self.queue.async {
                continuation.resume(with: Result { try self.run(samples, language: language) })
            }
        }
    }

    private func run(_ samples: [Float], language: String) throws -> String {
        var output: UnsafeMutablePointer<CChar>?
        let status = language.withCString { languageCode in
            "verbatim".withCString { mode in
                var options = CohereAsrOptions(language: languageCode, mode: mode, punctuation: 1)
                return samples.withUnsafeBufferPointer { buffer in
                    cohere_asr_transcribe(self.model, buffer.baseAddress, buffer.count, &options, &output)
                }
            }
        }
        guard status == 0, let output else { throw Self.lastError("transcription failed (\(status))") }
        defer { cohere_asr_free_text(output) }
        return String(cString: output)
    }

    private static func lastError(_ fallback: String) -> NSError {
        let detail = String(cString: cohere_asr_last_error())
        return NSError(
            domain: "NanoAttentionEngine",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "nanoattention: \(detail.isEmpty ? fallback : detail)"]
        )
    }
}
#endif
