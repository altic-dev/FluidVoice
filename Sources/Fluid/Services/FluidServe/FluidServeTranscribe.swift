import AVFoundation
import Foundation
#if arch(arm64)
import FluidAudio
#endif

/// Standalone audio/video transcription engine for `fluidvoice transcribe <file>` / `fluid transcribe <file>`.
///
/// Works even when the FluidVoice GUI app is closed:
/// - Extracts 16 kHz mono Float32 audio natively via AVFoundation (mp3, wav, m4a, caf, aiff, flac, mp4, mov, ...),
///   falling back to `ffmpeg` for containers AVFoundation cannot decode (mkv, webm, ogg/opus, avi, ...).
/// - Runs on-device FluidAudio Parakeet TDT models (reusing FluidVoice's local cache).
/// - Formats output as plain text, timestamped text, structured JSON (with word timestamps & segments), or SRT subtitles.
nonisolated enum FluidServeTranscribe {
    enum OutputFormat: String, CaseIterable, Equatable {
        case text
        case json
        case srt
    }

    enum ModelChoice: String, CaseIterable, Equatable {
        case v3
        case v2
    }

    struct Options: Equatable {
        var inputPath: String
        var format: OutputFormat = .text
        var includeTimestamps: Bool = false
        var outputPath: String? = nil
        var model: ModelChoice = .v3
        var chunkSeconds: TimeInterval = 120
    }

    struct WordTimestamp: Codable, Equatable {
        var word: String
        var start: TimeInterval
        var end: TimeInterval
        var confidence: Double
    }

    struct TranscriptSegment: Codable, Equatable {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
    }

    struct TranscriptDocument: Codable, Equatable {
        var file: String
        var durationSeconds: TimeInterval
        var model: String
        var text: String
        var segments: [TranscriptSegment]
        var words: [WordTimestamp]
    }

    enum TranscribeError: LocalizedError, Equatable {
        case usage(String)
        case fileNotFound(String)
        case unsupportedArchitecture
        case audioDecodeFailed(String)
        case transcriptionFailed(String)

        var errorDescription: String? {
            switch self {
            case let .usage(msg): return msg
            case let .fileNotFound(path): return "Input file not found: \(path)"
            case .unsupportedArchitecture: return "On-device Parakeet transcription requires Apple Silicon (arm64)."
            case let .audioDecodeFailed(detail): return "Could not decode audio: \(detail)"
            case let .transcriptionFailed(detail): return "Transcription failed: \(detail)"
            }
        }
    }

    static let usage = """
    Usage: fluidvoice transcribe <file> [options]

    Transcribe any local audio or video file on-device using FluidAudio Parakeet models.

    Options:
      --format text|json|srt   Output format (default: text)
      --timestamps             Include [MM:SS] timestamps in text output (always on for json/srt)
      --model v3|v2            Parakeet model version (default: v3)
      --out, -o PATH           Write output to PATH instead of stdout
      -h, --help               Show this help message
    """

    static func parse(arguments: [String]) throws -> Options {
        var inputPath: String?
        var format: OutputFormat = .text
        var includeTimestamps = false
        var outputPath: String?
        var model: ModelChoice = .v3

        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            switch arg {
            case "-h", "--help":
                throw TranscribeError.usage(Self.usage)
            case "--format", "-f":
                guard idx + 1 < arguments.count else {
                    throw TranscribeError.usage("--format requires text, json, or srt.")
                }
                guard let parsed = OutputFormat(rawValue: arguments[idx + 1].lowercased()) else {
                    throw TranscribeError.usage("Unsupported format '\(arguments[idx + 1])'. Choose text, json, or srt.")
                }
                format = parsed
                idx += 2
            case "--timestamps", "-t":
                includeTimestamps = true
                idx += 1
            case "--model", "-m":
                guard idx + 1 < arguments.count else {
                    throw TranscribeError.usage("--model requires v3 or v2.")
                }
                guard let parsed = ModelChoice(rawValue: arguments[idx + 1].lowercased()) else {
                    throw TranscribeError.usage("Unsupported model '\(arguments[idx + 1])'. Choose v3 or v2.")
                }
                model = parsed
                idx += 2
            case "--out", "-o":
                guard idx + 1 < arguments.count else {
                    throw TranscribeError.usage("\(arg) requires a file path.")
                }
                outputPath = arguments[idx + 1]
                idx += 2
            default:
                if arg.hasPrefix("-") {
                    throw TranscribeError.usage("Unknown option \(arg).\n\n\(Self.usage)")
                }
                if inputPath == nil {
                    inputPath = arg
                } else {
                    throw TranscribeError.usage("Unexpected extra argument '\(arg)'.\n\n\(Self.usage)")
                }
                idx += 1
            }
        }

        guard let inputPath, !inputPath.isEmpty else {
            throw TranscribeError.usage("Specify an audio or video file to transcribe.\n\n\(Self.usage)")
        }

        return Options(
            inputPath: inputPath,
            format: format,
            includeTimestamps: includeTimestamps,
            outputPath: outputPath,
            model: model
        )
    }

    // MARK: - Media Decoding (AVFoundation + ffmpeg fallback)

    static let targetSampleRate: Double = 16_000

    /// Extracts 16 kHz mono Float32 samples from any audio or video file.
    static func loadMono16kSamples(from fileURL: URL) async throws -> [Float] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw TranscribeError.fileNotFound(fileURL.path)
        }
        do {
            let samples = try await Self.decodeWithAVFoundation(fileURL: fileURL)
            if !samples.isEmpty { return samples }
        } catch {
            // Fall through to ffmpeg for containers AVFoundation doesn't natively support (e.g. mkv, webm, ogg).
            if let ffmpegSamples = try? decodeWithFFmpeg(fileURL: fileURL), !ffmpegSamples.isEmpty {
                return ffmpegSamples
            }
            throw TranscribeError.audioDecodeFailed(error.localizedDescription)
        }
        if let ffmpegSamples = try? decodeWithFFmpeg(fileURL: fileURL), !ffmpegSamples.isEmpty {
            return ffmpegSamples
        }
        throw TranscribeError.audioDecodeFailed("No audio samples could be extracted from \(fileURL.lastPathComponent).")
    }

    private static func decodeWithAVFoundation(fileURL: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: fileURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw TranscribeError.audioDecodeFailed("No audio track found in \(fileURL.lastPathComponent).")
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw TranscribeError.audioDecodeFailed("AVAssetReader rejected audio track output.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TranscribeError.audioDecodeFailed(reader.error?.localizedDescription ?? "AVAssetReader failed to start.")
        }

        var samples: [Float] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let dataPointer, length > 0 else { continue }
            let count = length / MemoryLayout<Float>.size
            dataPointer.withMemoryRebound(to: Float.self, capacity: count) { ptr in
                samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
            }
        }

        if reader.status == .failed {
            throw TranscribeError.audioDecodeFailed(reader.error?.localizedDescription ?? "AVAssetReader failed during decode.")
        }
        return samples
    }

    private static func decodeWithFFmpeg(fileURL: URL) throws -> [Float] {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ]
        guard let ffmpegPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw TranscribeError.audioDecodeFailed("ffmpeg is not installed.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = [
            "-v", "error",
            "-i", fileURL.path,
            "-vn",
            "-ac", "1",
            "-ar", "16000",
            "-f", "f32le",
            "pipe:1",
        ]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let err = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "ffmpeg failed"
            throw TranscribeError.audioDecodeFailed(err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Float.self)
            return Array(ptr.prefix(count))
        }
    }

    // MARK: - On-device Parakeet Execution

    static func transcribe(options: Options) async throws -> TranscriptDocument {
        #if arch(arm64)
        let expanded = (options.inputPath as NSString).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expanded)
        let samples = try await Self.loadMono16kSamples(from: fileURL)
        let durationSeconds = Double(samples.count) / Self.targetSampleRate

        let asrVersion: AsrModelVersion = options.model == .v2 ? .v2 : .v3
        let modelLabel = options.model == .v2 ? "parakeet-tdt-0.6b-v2" : "parakeet-tdt-0.6b-v3"
        let models = try await AsrModels.downloadAndLoad(version: asrVersion)
        let manager = AsrManager(config: ASRConfig.default)
        try await manager.initialize(models: models)

        let chunkSize = max(16_000, Int((options.chunkSeconds * Self.targetSampleRate).rounded()))
        var allWords: [WordTimestamp] = []
        var chunkTexts: [String] = []
        var offsetSamples = 0

        while offsetSamples < samples.count {
            let endSamples = min(samples.count, offsetSamples + chunkSize)
            let chunk = Array(samples[offsetSamples..<endSamples])
            let chunkOffsetSeconds = Double(offsetSamples) / Self.targetSampleRate
            let result = try await manager.transcribe(chunk, source: .microphone)
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                chunkTexts.append(trimmed)
            }
            if let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty {
                let rawTokens = tokenTimings.map {
                    RawTokenTiming(
                        token: $0.token,
                        start: $0.startTime + chunkOffsetSeconds,
                        end: $0.endTime + chunkOffsetSeconds,
                        confidence: Double($0.confidence)
                    )
                }
                allWords.append(contentsOf: Self.groupWords(from: rawTokens))
            } else if !trimmed.isEmpty {
                // Fallback single segment timing if token timings were absent.
                let chunkEnd = Double(endSamples) / Self.targetSampleRate
                allWords.append(WordTimestamp(word: trimmed, start: chunkOffsetSeconds, end: chunkEnd, confidence: Double(result.confidence)))
            }
            offsetSamples = endSamples
        }

        let fullText = chunkTexts.joined(separator: " ")
        let segments = Self.buildSegments(from: allWords, fallbackText: fullText, duration: durationSeconds)
        return TranscriptDocument(
            file: fileURL.lastPathComponent,
            durationSeconds: durationSeconds,
            model: modelLabel,
            text: fullText,
            segments: segments,
            words: allWords
        )
        #else
        throw TranscribeError.unsupportedArchitecture
        #endif
    }

    // MARK: - Token -> Word -> Segment -> Output Formatters

    struct RawTokenTiming: Equatable {
        var token: String
        var start: TimeInterval
        var end: TimeInterval
        var confidence: Double
    }

    /// Merges SentencePiece / subword tokens (prefixed by `▁` or space) into clean word timestamps.
    static func groupWords(from tokens: [RawTokenTiming]) -> [WordTimestamp] {
        var words: [WordTimestamp] = []
        var currentText = ""
        var currentStart: TimeInterval = 0
        var currentEnd: TimeInterval = 0
        var confidenceSum: Double = 0
        var confidenceCount = 0

        func flush() {
            let cleaned = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                words.append(WordTimestamp(
                    word: cleaned,
                    start: currentStart,
                    end: max(currentStart, currentEnd),
                    confidence: confidenceCount > 0 ? (confidenceSum / Double(confidenceCount)) : 1.0
                ))
            }
            currentText = ""
            confidenceSum = 0
            confidenceCount = 0
        }

        for token in tokens {
            let piece = token.token
            let startsNewWord = piece.hasPrefix("▁") || piece.hasPrefix(" ") || currentText.isEmpty
            let normalized = piece.replacingOccurrences(of: "▁", with: " ")
            if startsNewWord, !currentText.isEmpty {
                flush()
            }
            if currentText.isEmpty {
                currentStart = token.start
            }
            currentText += normalized
            currentEnd = token.end
            confidenceSum += token.confidence
            confidenceCount += 1
        }
        flush()
        return words
    }

    /// Groups word timestamps into readable subtitle/transcript segments (<= 12 words, <= 5s, or sentence punctuation).
    static func buildSegments(
        from words: [WordTimestamp],
        fallbackText: String,
        duration: TimeInterval
    ) -> [TranscriptSegment] {
        guard !words.isEmpty else {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [TranscriptSegment(start: 0, end: max(0, duration), text: trimmed)]
        }

        var segments: [TranscriptSegment] = []
        var bucket: [WordTimestamp] = []

        func flush() {
            guard let first = bucket.first, let last = bucket.last else { return }
            let text = bucket.map(\.word).joined(separator: " ")
            segments.append(TranscriptSegment(start: first.start, end: max(first.start, last.end), text: text))
            bucket.removeAll()
        }

        for word in words {
            if let prev = bucket.last, word.start - prev.end >= 1.2 {
                flush()
            }
            bucket.append(word)
            let span = (bucket.last?.end ?? 0) - (bucket.first?.start ?? 0)
            let endsSentence = word.word.last.map { $0 == "." || $0 == "!" || $0 == "?" } == true
            if endsSentence || bucket.count >= 12 || span >= 5.0 {
                flush()
            }
        }
        flush()
        return segments
    }

    static func format(_ document: TranscriptDocument, options: Options) throws -> String {
        switch options.format {
        case .text:
            if options.includeTimestamps, !document.segments.isEmpty {
                return document.segments.map { segment in
                    "[\(FluidServeMeetings.timestampText(segment.start))] \(segment.text)"
                }.joined(separator: "\n")
            }
            return document.text

        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(document)
            return String(data: data, encoding: .utf8) ?? "{}"

        case .srt:
            return document.segments.enumerated().map { index, segment in
                """
                \(index + 1)
                \(Self.srtTimestamp(segment.start)) --> \(Self.srtTimestamp(max(segment.start + 0.1, segment.end)))
                \(segment.text)
                """
            }.joined(separator: "\n\n")
        }
    }

    static func srtTimestamp(_ seconds: TimeInterval) -> String {
        let totalMillis = max(0, Int((seconds * 1000.0).rounded()))
        let hours = totalMillis / 3_600_000
        let minutes = (totalMillis % 3_600_000) / 60_000
        let secs = (totalMillis % 60_000) / 1000
        let millis = totalMillis % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }
}
