import CryptoKit
import Foundation

nonisolated enum CohereV2SpeechModelCatalog {
    enum Variant: String, CaseIterable {
        case standard = "2b"
        case nano
    }

    /// Where a model folder runs: Core ML or the Metal kernels (Fast mode).
    enum Engine: Equatable {
        case coreML
        case metal
    }

    enum FastModeSetup {
        case useInstalled
        case download
    }

    struct MetalArchive: Equatable {
        let folderName: String
        let expectedDownloadBytes: Int64
        let archiveURL: URL?
        let archiveSHA256: String
    }

    struct Descriptor: Equatable {
        enum InstallationRevisionError: Error { case invalidChecksum }

        let modelID: String
        let variant: Variant
        let folderName: String
        let expectedDownloadBytes: Int64
        let archiveURL: URL?
        let archiveSHA256: String?
        let manifestSHA256: String?
        let displayName: String
        let humanReadableName: String
        let languageSupport: String
        let downloadSize: String
        let cardDescription: String
        let requiredMemoryGB: Double
        let speedRating: Int
        let accuracyRating: Int
        let speedPercent: Double
        let accuracyPercent: Double
        let streamingPreviewIntervalSeconds: Double
        let minimumStreamingPreviewSeconds: Double
        var engine: Engine = .coreML
        var metalArchive: MetalArchive?

        static let metalStreamingPreviewIntervalSeconds: Double = 0.45
        static let metalMinimumStreamingPreviewSeconds: Double = 0.55

        /// Internal partial threshold passed to `CohereV2AsrManager.startStream`, kept slightly
        /// below the outer streaming timer so 1-sample timer jitter never skips a preview decode.
        var streamPartialIntervalSeconds: Double {
            max(0.1, self.streamingPreviewIntervalSeconds * 0.75)
        }

        /// This model's Fast mode folder, when it has one: the same descriptor pointing at the Metal export.
        var metal: Descriptor? {
            guard self.engine == .coreML, let archive = self.metalArchive else { return nil }
            return Descriptor(
                modelID: self.modelID,
                variant: self.variant,
                folderName: archive.folderName,
                expectedDownloadBytes: archive.expectedDownloadBytes,
                archiveURL: archive.archiveURL,
                archiveSHA256: archive.archiveSHA256,
                manifestSHA256: nil,
                displayName: self.displayName,
                humanReadableName: self.humanReadableName,
                languageSupport: self.languageSupport,
                downloadSize: self.downloadSize,
                cardDescription: self.cardDescription,
                requiredMemoryGB: self.requiredMemoryGB,
                speedRating: self.speedRating,
                accuracyRating: self.accuracyRating,
                speedPercent: self.speedPercent,
                accuracyPercent: self.accuracyPercent,
                streamingPreviewIntervalSeconds: Self.metalStreamingPreviewIntervalSeconds,
                minimumStreamingPreviewSeconds: Self.metalMinimumStreamingPreviewSeconds,
                engine: .metal,
                metalArchive: nil
            )
        }

        var hasPinnedArchive: Bool {
            self.archiveURL != nil && self.archiveSHA256 != nil
        }

        func cacheDirectory(in modelsDirectory: URL) -> URL {
            modelsDirectory.appendingPathComponent(self.folderName, isDirectory: true)
        }

        /// Whether the app has downloaded anything for this model, for either engine.
        func hasDownloadedFiles(in modelsDirectory: URL? = CohereV2SpeechModelCatalog.defaultModelsDirectory()) -> Bool {
            guard let modelsDirectory else { return false }
            return [self, self.metal].compactMap { $0 }.contains {
                FileManager.default.fileExists(atPath: $0.cacheDirectory(in: modelsDirectory).path)
            }
        }

        /// A fresh download prefers Metal. Never download a second copy on upgrade
        /// without a user choice, or attempt a local-only export that is missing.
        func prefersFastMode(saved: Bool?, supported: Bool, metalInstalled: Bool, coreMLInstalled: Bool) -> Bool {
            guard supported, let metal, metalInstalled || metal.hasPinnedArchive else { return false }
            return saved ?? !coreMLInstalled
        }

        @concurrent func prefersFastMode(in root: URL, saved: Bool?) async -> Bool {
            guard saved != false, let metal else { return false }
            let installed = metal.artifactsAreComplete(at: metal.cacheDirectory(in: root))
            return self.prefersFastMode(
                saved: saved,
                supported: true,
                metalInstalled: installed,
                coreMLInstalled: saved == nil && self.artifactsAreComplete(at: self.cacheDirectory(in: root))
            )
        }

        /// A working Fast mode install can stand alone. A Core ML copy is always usable as a fallback.
        func isInstalled(in root: URL, fastMode: Bool) -> Bool {
            if fastMode, let metal, metal.artifactsAreComplete(at: metal.cacheDirectory(in: root)) { return true }
            return self.artifactsAreComplete(at: self.cacheDirectory(in: root))
        }

        func artifactsAreComplete(at directory: URL) -> Bool {
            let manager = FileManager.default
            guard (try? manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType) == .typeDirectory else {
                return false
            }
            let manifestURL = directory.appendingPathComponent("cohere_v2.json", isDirectory: false)
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(ManifestCheck.self, from: manifestData),
                  manifest.size == self.variant.rawValue,
                  manifest.isMetal == (self.engine == .metal)
            else {
                return false
            }
            let requiredFiles = self.engine == .metal ? manifest.metalRequiredFiles : manifest.requiredFiles
            guard !requiredFiles.isEmpty else { return false }
            return requiredFiles.allSatisfy { relative in
                let url = directory.appendingPathComponent(relative)
                return HuggingFaceModelDownloader.artifactIsComplete(
                    at: url,
                    isDirectory: relative.hasSuffix(".mlmodelc")
                )
            }
        }

        func writeInstallationRevision(at directory: URL) throws {
            guard let hash = self.archiveSHA256, hash.count == 64,
                  hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw InstallationRevisionError.invalidChecksum }
            try Data(hash.utf8).write(
                to: directory.appendingPathComponent(CohereV2SpeechModelCatalog.installationRevisionFileName),
                options: .withoutOverwriting
            )
        }

        func installedManifestSHA256(at directory: URL) -> String? {
            let file = directory.appendingPathComponent("manifest.json")
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue,
                  size > 0, size <= 1_048_576,
                  let input = try? FileHandle(forReadingFrom: file)
            else { return nil }
            defer { try? input.close() }
            guard let data = try? input.read(upToCount: 1_048_577), data.count == size else { return nil }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    static let installationRevisionFileName = ".fluidvoice-archive-sha256"

    private struct ManifestCheck: Decodable {
        struct ModelFile: Decodable { let file: String }
        struct Files: Decodable {
            let encoder: ModelFile?
            let encoderPieces: [ModelFile]
            let subsampler: ModelFile?
            let cpuSubsampler: ModelFile?
            let timingHeads: ModelFile
            let crossKV: ModelFile
            let decoderStep: ModelFile?
            let decoderVerify: ModelFile?

            enum CodingKeys: String, CodingKey {
                case encoder
                case encoderPieces = "encoder_pieces"
                case subsampler
                case cpuSubsampler = "cpu_subsampler"
                case timingHeads = "timing_heads"
                case crossKV = "cross_kv"
                case decoderStep = "decoder_step"
                case decoderVerify = "decoder_verify"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.encoder = try container.decodeIfPresent(ModelFile.self, forKey: .encoder)
                self.encoderPieces = try container.decodeIfPresent([ModelFile].self, forKey: .encoderPieces) ?? []
                self.subsampler = try container.decodeIfPresent(ModelFile.self, forKey: .subsampler)
                self.cpuSubsampler = try container.decodeIfPresent(ModelFile.self, forKey: .cpuSubsampler)
                self.timingHeads = try container.decode(ModelFile.self, forKey: .timingHeads)
                self.crossKV = try container.decode(ModelFile.self, forKey: .crossKV)
                self.decoderStep = try container.decodeIfPresent(ModelFile.self, forKey: .decoderStep)
                self.decoderVerify = try container.decodeIfPresent(ModelFile.self, forKey: .decoderVerify)
            }

            var modelFiles: [String] {
                let encoders: [String]
                if !self.encoderPieces.isEmpty {
                    encoders = self.encoderPieces.map(\.file)
                } else {
                    encoders = self.encoder.map { [$0.file] } ?? []
                }
                guard !encoders.isEmpty, self.decoderStep != nil || self.decoderVerify != nil else { return [] }
                return [self.cpuSubsampler?.file, self.subsampler?.file].compactMap { $0 }
                    + encoders
                    + [self.timingHeads.file, self.crossKV.file]
                    + [self.decoderStep?.file, self.decoderVerify?.file].compactMap { $0 }
            }
        }

        struct Mel: Decodable { let filters: String }
        struct Timing: Decodable {
            let ctcVocab: String
            enum CodingKeys: String, CodingKey { case ctcVocab = "ctc_vocab" }
        }

        let size: String
        let engine: String?
        let files: Files
        let mel: Mel
        let timing: Timing
        let tokenizer: String

        var isMetal: Bool {
            self.engine == "metal"
        }

        /// A Metal folder: the shared host files and the Metal export, no Core ML pieces.
        var metalRequiredFiles: [String] {
            [
                "cohere_v2.json",
                self.tokenizer,
                "tokenizer_config.json",
                self.timing.ctcVocab,
                self.mel.filters,
                "weights.bin",
                "index.json",
            ]
        }

        var requiredFiles: [String] {
            let models = self.files.modelFiles
            guard !models.isEmpty else { return [] }
            return ["cohere_v2.json"] + models + [self.tokenizer, "tokenizer_config.json", self.timing.ctcVocab, self.mel.filters]
        }
    }

    static let standard = Descriptor(
        modelID: "cohere-v2",
        variant: .standard,
        folderName: "cohere-asr-v2-2b-coreml",
        expectedDownloadBytes: 1_530_961_920,
        archiveURL: URL(string: "https://models.fluidvoice.com/cohere/v2/cohere-asr-v2-2b-coreml.tar"),
        archiveSHA256: "f65ac98925914f3d1a0a9ac67a7862a702a286fae9ba9176a8cf5789d6ee9dda",
        manifestSHA256: nil,
        displayName: "Cohere v2",
        humanReadableName: "Cohere v2",
        languageSupport: "14 Languages (Auto Detect)",
        downloadSize: "1.53 GB",
        cardDescription: "Highest-accuracy multilingual dictation on Apple Silicon with automatic language detection and live preview.",
        requiredMemoryGB: 8.0,
        speedRating: 4,
        accuracyRating: 5,
        speedPercent: 0.88,
        accuracyPercent: 1.00,
        streamingPreviewIntervalSeconds: 1.0,
        minimumStreamingPreviewSeconds: 1.0,
        metalArchive: MetalArchive(
            folderName: "cohere-asr-v2-2b-metal-q4b16",
            expectedDownloadBytes: 1_385_134_080,
            archiveURL: URL(string: "https://models.fluidvoice.com/cohere/v2/cohere-asr-v2-2b-metal-q4b16.tar"),
            archiveSHA256: "88de6eb5c6004f30535e8c1b4d3e5c5f58e3b90d15d8a68c55a05f2e628580a6"
        )
    )

    static let nano = Descriptor(
        modelID: "cohere-v2-nano",
        variant: .nano,
        folderName: "cohere-asr-v2-nano-coreml",
        expectedDownloadBytes: 402_995_200,
        archiveURL: URL(string: "https://models.fluidvoice.com/cohere/v2/cohere-asr-v2-nano-coreml.tar"),
        archiveSHA256: "035235ff44cb9bf84428615c3f1a836b62dd7458eff810bb499cce273963b8e3",
        manifestSHA256: nil,
        displayName: "Cohere v2 Nano",
        humanReadableName: "Cohere v2 Nano",
        languageSupport: "14 Languages (Auto Detect)",
        downloadSize: "403 MB",
        cardDescription: "Compact, fast multilingual dictation on Apple Silicon with automatic language detection and live preview.",
        requiredMemoryGB: 4.0,
        speedRating: 5,
        accuracyRating: 5,
        speedPercent: 0.96,
        accuracyPercent: 0.95,
        streamingPreviewIntervalSeconds: 0.8,
        minimumStreamingPreviewSeconds: 0.8,
        metalArchive: MetalArchive(
            folderName: "cohere-asr-v2-nano-metal-q8",
            expectedDownloadBytes: 515_668_992,
            archiveURL: URL(string: "https://models.fluidvoice.com/cohere/v2/cohere-asr-v2-nano-metal-q8.tar"),
            archiveSHA256: "d1b5fa8941f964546e6600b53602c99cb72303552d14227cf9652d1ca0a25200"
        )
    )

    static let descriptors = [
        CohereV2SpeechModelCatalog.standard,
        CohereV2SpeechModelCatalog.nano,
    ]

    static func descriptor(forModelID modelID: String) -> Descriptor? {
        self.descriptors.first { $0.modelID == modelID }
    }

    static func descriptor(for variant: Variant) -> Descriptor {
        switch variant {
        case .standard: self.standard
        case .nano: self.nano
        }
    }

    static func defaultModelsDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    static func defaultCacheDirectory(for descriptor: Descriptor) -> URL? {
        self.defaultModelsDirectory().map { descriptor.cacheDirectory(in: $0) }
    }

    static let maximumArchiveBytes: Int64 = 3_221_225_472

    static let supportedLanguageCodes = [
        "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
    ]
}
