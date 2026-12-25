import Accelerate
import CoreML
import CoreVideo
import Foundation

/// Core ML runtime shared in design with FV-iOS. Confined to the IndicSession actor.
final nonisolated class IndicTranscriber {
    struct Manifest: Decodable {
        let vocabulary: Int?
        let sampleRate: Int
        let windowSamples: Int
        let capacity: Int
        let verifyLength: Int
        let encoderPieces: Int
        let specialTokens: Int
        let eos: [Int]
        let prompt: [Int]
        let languageSlots: [Int]
        let scriptSlots: [Int]
        let scripts: [String: [Int]]
        let maxGenerationDelta: Int
        let languages: [String: Int]
    }

    enum Failure: LocalizedError {
        case missingOutput(String)
        case unsupportedLanguage(String)
        case unsupportedScript(String)
        case unexpectedLayout(String)

        var errorDescription: String? {
            switch self {
            case let .missingOutput(name): "The speech model did not return \(name)."
            case let .unsupportedLanguage(code): "The speech model does not support \(code)."
            case let .unsupportedScript(script): "The speech model does not support \(script) script."
            case let .unexpectedLayout(name): "The speech model returned an unexpected \(name)."
            }
        }
    }

    static let inputSampleRate = 16_000
    static let placeholderWords = ["ENGLISH", "REDACTED"]
    static let placeholderLeastLetters = 3
    static let loopLongestPeriod = 16
    static let loopLeastCopies = 4
    static let loopLeastTokens = 12

    static func loopEnd(_ tokens: [Int]) -> Int {
        for period in 1...self.loopLongestPeriod {
            var repeated = 0
            while repeated + period < tokens.count,
                  tokens[tokens.count - 1 - repeated] == tokens[tokens.count - 1 - repeated - period]
            {
                repeated += 1
            }
            let span = repeated + period
            if span >= self.loopLeastTokens, span >= self.loopLeastCopies * period { return tokens.count - span + period }
        }
        return tokens.count
    }

    static func spellsPlaceholder(_ letters: String) -> Bool {
        guard letters.count >= self.placeholderLeastLetters, letters.allSatisfy({ ("A"..."Z").contains($0) }) else { return false }
        return self.placeholderWords.contains { tag in
            (self.placeholderLeastLetters...tag.count).contains { size in
                String(repeating: String(tag.prefix(size)), count: (letters.count + size - 1) / size).hasPrefix(letters)
            }
        }
    }

    private let manifest: Manifest
    private let pieces: [String]
    private let frontend: MLModel
    private let encoder: [MLModel]
    private let crossKV: MLModel
    private let verify: MLModel
    private let step: MLModel
    private let log: @Sendable (String) -> Void

    static func validationIssue(in directory: URL) -> String? {
        let fileManager = FileManager.default
        guard let manifest = try? loadManifest(in: directory) else { return "missing-manifest" }
        guard (try? self.loadPieces(in: directory, manifest: manifest)) != nil else { return "invalid-tokens" }
        for name in self.modelNames(encoderPieces: manifest.encoderPieces) {
            let model = directory.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
            for file in ["coremldata.bin", "model.mil", "weights/weight.bin"] {
                guard fileManager.fileExists(atPath: model.appendingPathComponent(file).path) else {
                    return "missing-model:\(name)/\(file)"
                }
            }
        }
        return nil
    }

    init(directory: URL, log: @escaping @Sendable (String) -> Void) throws {
        self.log = log
        self.manifest = try Self.loadManifest(in: directory)
        self.pieces = try Self.loadPieces(in: directory, manifest: self.manifest)

        func load(_ name: String, units: MLComputeUnits = .cpuAndNeuralEngine, function: String? = nil) throws -> MLModel {
            try Task.checkCancellation()
            let started = ProcessInfo.processInfo.systemUptime
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            if let function { configuration.functionName = function }
            let model = try MLModel(
                contentsOf: directory.appendingPathComponent("\(name).mlmodelc", isDirectory: true),
                configuration: configuration
            )
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            log("indic load step=\(name)\(function.map { ".\($0)" } ?? "") ms=\(elapsed)")
            return model
        }

        self.frontend = try load("Frontend", units: .cpuOnly)
        self.encoder = try (1...self.manifest.encoderPieces).map { try load("Encoder-\($0)") }
        self.crossKV = try load("CrossKV")
        self.verify = try load("Decoder", function: "verify")
        self.step = try load("Decoder", function: "step")
    }

    struct Transcript {
        let text: String
        let tokens: [Int]
    }

    /// Only the last window can change as audio arrives. Keep its draft tokens, never its PCM.
    struct Preview: Sendable {
        let language: IndicLanguage
        let script: IndicScript
        private(set) var committedSamples = 0
        private(set) var sampleCount = 0
        private var committedText = ""
        private var draft: [Int] = []

        init(language: IndicLanguage, script: IndicScript) {
            self.language = language
            self.script = script
        }

        func offset(for total: Int, language: IndicLanguage, script: IndicScript) -> Int? {
            guard self.language == language, self.script == script, total > self.sampleCount else { return nil }
            return self.committedSamples
        }

        /// The caller supplies audio starting at committedSamples, including the previous unfinished window.
        mutating func update(
            windows: [Range<Int>], decode: (Range<Int>, [Int]) throws -> Transcript
        ) throws -> String {
            var text = self.committedText
            let start = self.committedSamples
            for (index, range) in windows.enumerated() {
                try Task.checkCancellation()
                let part = try decode(range, self.draft)
                if !part.text.isEmpty {
                    if !text.isEmpty { text += " " }
                    text += part.text
                }
                self.sampleCount = start + range.upperBound
                if index == windows.count - 1 {
                    self.draft = part.tokens
                } else {
                    self.committedSamples = self.sampleCount
                    self.committedText = text
                    self.draft = []
                }
            }
            return text
        }
    }

    func preview(samples: [Float], previous: Preview) throws -> (Preview, String) {
        var next = previous
        let text = try next.update(windows: self.windows(of: samples)) { range, draft in
            try self.transcribe(
                samples: range.count == samples.count ? samples : Array(samples[range]),
                language: previous.language.rawValue,
                script: previous.script.rawValue,
                draft: draft
            )
        }
        return (next, text)
    }

    func transcribe(samples: [Float], language: String, script: String, draft: [Int] = []) throws -> Transcript {
        guard !samples.isEmpty else { return Transcript(text: "", tokens: []) }
        guard let languageToken = manifest.languages[language] else { throw Failure.unsupportedLanguage(language) }
        guard let scriptTokens = manifest.scripts[script] else { throw Failure.unsupportedScript(script) }
        var prompt = self.manifest.prompt
        for slot in self.manifest.languageSlots {
            prompt[slot] = languageToken
        }
        for (slot, token) in zip(self.manifest.scriptSlots, scriptTokens) {
            prompt[slot] = token
        }
        let ranges = self.windows(of: samples)
        var results: [Transcript] = []
        for range in ranges {
            try Task.checkCancellation()
            guard samples[range].contains(where: { abs($0) >= 0.0005 }) else { continue }
            let result = try autoreleasepool {
                try self.transcribeWindow(
                    ranges.count == 1 ? samples : Array(samples[range]),
                    prompt: prompt,
                    draft: ranges.count == 1 ? draft : []
                )
            }
            results.append(result)
        }
        if results.count == 1 { return results[0] }
        return Transcript(
            text: results.map(\.text).filter { !$0.isEmpty }.joined(separator: " "),
            tokens: []
        )
    }

    private struct DecoderMetadata: Decodable {
        struct Output: Decodable {
            let name: String
            let shape: String
        }

        let outputSchema: [Output]
    }

    static func vocabulary(in directory: URL) throws -> Int {
        let metadata = try JSONDecoder().decode(
            [DecoderMetadata].self, from: Data(contentsOf: directory.appendingPathComponent("Decoder.mlmodelc/metadata.json"))
        )
        guard let shape = metadata.flatMap(\.outputSchema).first(where: { $0.name == "logits" })?.shape,
              let count = shape.split(whereSeparator: { !$0.isNumber }).last.flatMap({ Int($0) }), count > 0
        else { throw Failure.unexpectedLayout("decoder vocabulary") }
        return count
    }

    private static func loadPieces(in directory: URL, manifest: Manifest) throws -> [String] {
        var text = try String(contentsOf: directory.appendingPathComponent("tokens.txt"), encoding: .utf8)
        if text.last?.isNewline == true { text.removeLast() }
        let tokens = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let count = try vocabulary(in: directory)
        guard tokens.count == count, (manifest.vocabulary ?? count) == count else {
            throw Failure.unexpectedLayout("Indic vocabulary")
        }
        return tokens
    }

    private static func loadManifest(in directory: URL) throws -> Manifest {
        let manifest = try JSONDecoder().decode(
            Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        )
        guard manifest.sampleRate == self.inputSampleRate, manifest.windowSamples == 240_000, manifest.encoderPieces == 6,
              manifest.capacity == 256, manifest.verifyLength == 128,
              manifest.capacity > manifest.prompt.count + 1, manifest.verifyLength > manifest.prompt.count,
              manifest.verifyLength <= manifest.capacity, !manifest.eos.isEmpty, manifest.specialTokens >= 0,
              manifest.maxGenerationDelta >= 0,
              (manifest.languageSlots + manifest.scriptSlots).allSatisfy(manifest.prompt.indices.contains),
              manifest.scripts.values.allSatisfy({ $0.count == manifest.scriptSlots.count })
        else { throw Failure.unexpectedLayout("manifest") }
        return manifest
    }

    private static func modelNames(encoderPieces: Int) -> [String] {
        ["Frontend", "CrossKV", "Decoder"] + (1...encoderPieces).map { "Encoder-\($0)" }
    }

    func windows(of samples: [Float], startingAt offset: Int = 0) -> [Range<Int>] {
        let window = self.manifest.windowSamples
        let frame = self.manifest.sampleRate / 10
        var ranges: [Range<Int>] = []
        var start = offset
        while samples.count - start > window {
            let searchStart = start + window * 2 / 3
            var cut = start + window
            var quietest = Float.infinity
            var position = searchStart
            while position + frame <= start + window {
                var energy: Float = 0
                samples.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress { vDSP_svesq(base + position, 1, &energy, vDSP_Length(frame)) }
                }
                if energy < quietest {
                    quietest = energy
                    cut = position + frame / 2
                }
                position += frame
            }
            ranges.append(start..<cut)
            start = cut
        }
        ranges.append(start..<samples.count)
        return ranges
    }

    private func transcribeWindow(
        _ samples: [Float], prompt: [Int], draft: [Int]
    ) throws -> Transcript {
        try Task.checkCancellation()
        let started = ProcessInfo.processInfo.systemUptime
        let window = self.manifest.windowSamples
        let offset = samples.count < self.manifest.sampleRate ? (self.manifest.sampleRate - samples.count) / 2 : 0
        let length = max(samples.count, self.manifest.sampleRate)
        let audio = try Self.zeros([1, window], .float32)
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            audio.dataPointer.assumingMemoryBound(to: Float.self).advanced(by: offset)
                .update(from: base, count: samples.count)
        }
        let sampleLength = try Self.zeros([1], .int32)
        sampleLength[0] = NSNumber(value: length)
        let front = try frontend.prediction(from: Self.provider(["audio": audio, "sample_lengths": sampleLength]))
        let features = try Self.output(front, "features")
        let featureFrames = try Self.output(front, "feature_lengths")[0].intValue
        let frames = features.shape[2].intValue
        let mask = try Self.zeros([1, frames], .int32)
        let maskPointer = mask.dataPointer.assumingMemoryBound(to: Int32.self)
        for index in 0..<min(featureFrames, frames) {
            maskPointer[index] = 1
        }

        let head = try encoder[0].prediction(from: Self.provider(["features": features, "mask": mask]))
        let lengths = try Self.output(head, "encoder_lengths")
        var hidden = try Self.output(head, "hidden")
        for piece in self.encoder.dropFirst() {
            try Task.checkCancellation()
            hidden = try Self.output(
                piece.prediction(from: Self.provider(["hidden_in": hidden, "lengths": lengths])),
                "hidden"
            )
        }
        let encoderFrames = hidden.shape[1].intValue
        let encoderLength = min(lengths[0].intValue, encoderFrames)
        let encoded = ProcessInfo.processInfo.systemUptime

        let cross = try crossKV.prediction(from: Self.provider(["encoder_states": hidden]))
        let crossKeys = try Self.output(cross, "cross_keys")
        let crossValues = try Self.output(cross, "cross_values")
        let crossMask = try Self.zeros([1, 1, 1, encoderFrames], .float16)
        // Core ML converts to half precision even when Swift's Float16 is unavailable.
        let maskedValue: NSNumber = -10_000
        for index in encoderLength..<encoderFrames {
            crossMask[index] = maskedValue
        }

        var cacheShape = crossKeys.shape.map(\.intValue)
        cacheShape[3] = self.manifest.capacity
        let keys = try Self.sharedZeros(cacheShape)
        let values = try Self.sharedZeros(cacheShape)

        let token = try Self.zeros([1, 1], .int32)
        let position = try Self.zeros([1], .int32)
        let stepInput = try Self.provider([
            "token": token, "position": position, "self_keys": keys, "self_values": values,
            "cross_keys": crossKeys, "cross_values": crossValues, "cross_mask": crossMask,
        ])
        let span = self.manifest.verifyLength
        let limit = min(manifest.capacity - prompt.count - 1, encoderLength + self.manifest.maxGenerationDelta)
        let offered = Array(
            draft.prefix(min(span - prompt.count, max(0, limit - 1)))
                .prefix(while: { !self.manifest.eos.contains($0) })
        )
        let checked = try Self.zeros([1, span], .int32)
        let checkedPointer = checked.dataPointer.assumingMemoryBound(to: Int32.self)
        for index in 0..<span {
            let token = index < prompt.count ? prompt[index]
                : index - prompt.count < offered.count ? offered[index - prompt.count] : self.manifest.eos[0]
            checkedPointer[index] = Int32(token)
        }
        let verified = try verify.prediction(from: Self.provider([
            "tokens": checked, "cross_keys": crossKeys, "cross_values": crossValues, "cross_mask": crossMask,
        ]))
        let next = try Self.output(verified, "next_tokens")
        var accepted = 0
        while accepted < offered.count, next[prompt.count - 1 + accepted].intValue == offered[accepted] {
            accepted += 1
        }
        var generated = Array(offered.prefix(accepted)) + [next[prompt.count - 1 + accepted].intValue]
        try Self.write(Self.output(verified, "new_keys"), into: keys, at: 0, rows: prompt.count + accepted)
        try Self.write(Self.output(verified, "new_values"), into: values, at: 0, rows: prompt.count + accepted)
        let verifiedAt = ProcessInfo.processInfo.systemUptime

        var steps = 0
        var looped = Self.loopEnd(generated) < generated.count
        while !looped, let last = generated.last, !manifest.eos.contains(last), generated.count < limit {
            try Task.checkCancellation()
            let index = prompt.count + generated.count - 1
            token[0] = NSNumber(value: last)
            position[0] = NSNumber(value: index)
            try autoreleasepool {
                let next = try step.prediction(from: stepInput)
                try Self.write(Self.output(next, "new_keys"), into: keys, at: index, rows: 1)
                try Self.write(Self.output(next, "new_values"), into: values, at: index, rows: 1)
                try generated.append(Self.argmax(Self.output(next, "logits")))
            }
            steps += 1
            looped = Self.loopEnd(generated) < generated.count
        }
        if looped { generated.removeSubrange(Self.loopEnd(generated)...) }

        let written = generated.filter { !self.manifest.eos.contains($0) }
        guard written.allSatisfy(self.pieces.indices.contains) else { throw Failure.unexpectedLayout("Indic token ID") }
        let text = written
            .filter { $0 >= self.manifest.specialTokens }
            .map { self.pieces[$0] }
            .joined()
            .replacingOccurrences(of: "▁", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .filter { !Self.spellsPlaceholder($0.trimmingCharacters(in: CharacterSet.letters.inverted)) }
            .joined(separator: " ")
        let finished = ProcessInfo.processInfo.systemUptime
        self.log(
            "indic window samples=\(samples.count) encoderMs=\(Int((encoded - started) * 1000)) "
                + "verifyMs=\(Int((verifiedAt - encoded) * 1000)) stepsMs=\(Int((finished - verifiedAt) * 1000)) "
                + "draft=\(draft.count) accepted=\(accepted) steps=\(steps) looped=\(looped) tokens=\(generated.count) chars=\(text.count)"
        )
        return Transcript(text: text, tokens: written)
    }

    private static func zeros(_ shape: [Int], _ type: MLMultiArrayDataType) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: type)
        let width = type == .float16 ? 2 : 4
        array.dataPointer.initializeMemory(as: UInt8.self, repeating: 0, count: array.count * width)
        return array
    }

    private static func sharedZeros(_ shape: [Int]) throws -> MLMultiArray {
        guard let width = shape.last else { throw Failure.unexpectedLayout("cache shape") }
        let height = shape.dropLast().reduce(1, *)
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_OneComponent16Half, attributes, &buffer)
        guard let buffer else { return try self.zeros(shape, .float16) }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 0, CVPixelBufferGetBytesPerRow(buffer) * height)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return MLMultiArray(pixelBuffer: buffer, shape: shape.map { NSNumber(value: $0) })
    }

    private static func provider(_ values: [String: MLMultiArray]) throws -> MLDictionaryFeatureProvider {
        try MLDictionaryFeatureProvider(dictionary: values)
    }

    private static func output(_ result: MLFeatureProvider, _ name: String) throws -> MLMultiArray {
        guard let array = result.featureValue(for: name)?.multiArrayValue else { throw Failure.missingOutput(name) }
        return array
    }

    private static func argmax(_ logits: MLMultiArray) throws -> Int {
        guard logits.dataType == .float32, logits.strides.last?.intValue == 1 else {
            throw Failure.unexpectedLayout("logits")
        }
        var value: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(logits.dataPointer.assumingMemoryBound(to: Float.self), 1, &value, &index, vDSP_Length(logits.count))
        return Int(index)
    }

    private static func write(_ source: MLMultiArray, into cache: MLMultiArray, at position: Int, rows: Int) throws {
        let shape = cache.shape.map(\.intValue)
        let sourceShape = source.shape.map(\.intValue)
        let strides = cache.strides.map(\.intValue)
        let sourceStrides = source.strides.map(\.intValue)
        guard shape.count == 5, sourceShape.count == 5, source.dataType == .float16, cache.dataType == .float16,
              sourceShape[0] == shape[0], sourceShape[2] == shape[2], sourceShape[4] == shape[4],
              rows <= sourceShape[3], position >= 0, position + rows <= shape[3],
              strides[4] == 1, sourceStrides[4] == 1
        else { throw Failure.unexpectedLayout("cache slice") }
        let width = MemoryLayout<UInt16>.stride
        source.withUnsafeBytes { input in
            cache.withUnsafeMutableBytes { output, _ in
                guard let from = input.baseAddress, let to = output.baseAddress else { return }
                for layer in 0..<shape[0] {
                    for head in 0..<shape[2] {
                        for row in 0..<rows {
                            let read = layer * sourceStrides[0] + head * sourceStrides[2] + row * sourceStrides[3]
                            let store = layer * strides[0] + head * strides[2] + (position + row) * strides[3]
                            to.advanced(by: store * width)
                                .copyMemory(from: from.advanced(by: read * width), byteCount: shape[4] * width)
                        }
                    }
                }
            }
        }
    }
}
