import Foundation

/// Catalog of TinyASR language packs, mirroring the pack combinations Telegram ships.
///
/// A pack is the unit of download: one ~30–38 MiB INT4 model covering a fixed set of
/// languages (75 languages across 38 packs). Inside a pack the recognizer detects and
/// switches languages itself; the user-facing bundles are the packs, so FluidVoice
/// exposes one TinyASR speech model plus a selected pack instead of one model per pack.
/// Model files are hosted on Hugging Face (`TelegramMessenger/TinyASR`) and downloaded
/// at runtime like the Whisper GGUFs.
nonisolated enum TinyASRSpeechModelCatalog {
    /// Featured pack and fallback when no valid pack is stored.
    static let defaultPackID = "en-ru-uk"

    struct PackDescriptor: Equatable, Identifiable {
        let id: String
        let expectedDownloadBytes: Int64

        /// Language codes in the pack, in file order (`en-ru-uk` -> `["en", "ru", "uk"]`).
        /// Matches the codes `tinyasr_lang` reports for the loaded model.
        var languageCodes: [String] {
            self.id.split(separator: "-").map(String.init)
        }

        var archiveFileName: String {
            "\(self.id).tzf.gz"
        }

        var archiveURL: URL? {
            TinyASRSpeechModelCatalog.modelsBaseURL?.appendingPathComponent(self.archiveFileName)
        }

        var downloadSize: String {
            ByteCountFormatter.string(fromByteCount: self.expectedDownloadBytes, countStyle: .file)
        }

        /// Human-readable bundle description, e.g. "English, Russian, Ukrainian".
        var languageSupport: String {
            self.languageCodes
                .map { VoiceEngineLanguageCatalog.displayName(forLanguageID: $0) }
                .joined(separator: ", ")
        }

        func contains(languageCode: String) -> Bool {
            self.languageCodes.contains(languageCode)
        }
    }

    static let modelsBaseURL = URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models")

    static let vadArchiveFileName = "silero_vad.onnx.gz"
    static let vadExpectedDownloadBytes: Int64 = 1_936_861

    static let paraArchiveFileName = "tinypar.tpar.gz"
    static let paraExpectedDownloadBytes: Int64 = 714_826

    /// Spoken-language identification model (`tinylid`), used to route audio
    /// across more than one downloaded TinyASR pack.
    static let tinylidArchiveFileName = "tinylid.bin.gz"
    static let tinylidExpectedDownloadBytes: Int64 = 3_877_996

    static var vadArchiveURL: URL? {
        self.modelsBaseURL?.appendingPathComponent(self.vadArchiveFileName)
    }

    static var paraArchiveURL: URL? {
        self.modelsBaseURL?.appendingPathComponent(self.paraArchiveFileName)
    }

    static var tinylidArchiveURL: URL? {
        self.modelsBaseURL?.appendingPathComponent(self.tinylidArchiveFileName)
    }

    /// `en-ru-uk` first (the featured bundle), then the remaining packs by ID.
    static let packs: [PackDescriptor] = [
        PackDescriptor(id: "en-ru-uk", expectedDownloadBytes: 33_400_935),
        PackDescriptor(id: "am", expectedDownloadBytes: 36_730_123),
        PackDescriptor(id: "ar", expectedDownloadBytes: 31_288_180),
        PackDescriptor(id: "be", expectedDownloadBytes: 36_771_925),
        PackDescriptor(id: "bg-sr-hr-bs-sl-mk", expectedDownloadBytes: 36_792_910),
        PackDescriptor(id: "bn", expectedDownloadBytes: 35_834_382),
        PackDescriptor(id: "el", expectedDownloadBytes: 35_845_004),
        PackDescriptor(id: "en-es-it-pt", expectedDownloadBytes: 32_201_841),
        PackDescriptor(id: "en-fa", expectedDownloadBytes: 30_111_631),
        PackDescriptor(id: "en-km", expectedDownloadBytes: 30_127_841),
        PackDescriptor(id: "fa", expectedDownloadBytes: 35_815_690),
        PackDescriptor(id: "fr-de", expectedDownloadBytes: 32_274_593),
        PackDescriptor(id: "gu-bn-pa-si-or-as", expectedDownloadBytes: 38_290_793),
        PackDescriptor(id: "he", expectedDownloadBytes: 37_799_563),
        PackDescriptor(id: "hi-mr-ur", expectedDownloadBytes: 31_845_582),
        PackDescriptor(id: "hu-fi-et", expectedDownloadBytes: 37_774_766),
        PackDescriptor(id: "id-ms", expectedDownloadBytes: 31_307_736),
        PackDescriptor(id: "ja", expectedDownloadBytes: 38_764_152),
        PackDescriptor(id: "ka-hy", expectedDownloadBytes: 36_813_389),
        PackDescriptor(id: "kk-ky", expectedDownloadBytes: 37_766_858),
        PackDescriptor(id: "ko", expectedDownloadBytes: 37_771_646),
        PackDescriptor(id: "ku", expectedDownloadBytes: 36_787_158),
        PackDescriptor(id: "lt-lv", expectedDownloadBytes: 36_807_639),
        PackDescriptor(id: "mn", expectedDownloadBytes: 36_715_471),
        PackDescriptor(id: "my", expectedDownloadBytes: 35_838_550),
        PackDescriptor(id: "nl-sv-no-da-is-af", expectedDownloadBytes: 38_278_216),
        PackDescriptor(id: "pl-cs-sk", expectedDownloadBytes: 31_813_763),
        PackDescriptor(id: "ro-sq", expectedDownloadBytes: 36_809_390),
        PackDescriptor(id: "ta-te-kn-ml", expectedDownloadBytes: 38_749_394),
        PackDescriptor(id: "tg", expectedDownloadBytes: 36_742_394),
        PackDescriptor(id: "th-lo", expectedDownloadBytes: 36_804_870),
        PackDescriptor(id: "tk", expectedDownloadBytes: 36_778_359),
        PackDescriptor(id: "tr-az", expectedDownloadBytes: 31_313_496),
        PackDescriptor(id: "tt-ba", expectedDownloadBytes: 37_754_681),
        PackDescriptor(id: "uz", expectedDownloadBytes: 34_192_838),
        PackDescriptor(id: "vi", expectedDownloadBytes: 36_794_068),
        PackDescriptor(id: "yue", expectedDownloadBytes: 39_728_127),
        PackDescriptor(id: "zh", expectedDownloadBytes: 37_248_428),
    ]

    static func pack(forID id: String) -> PackDescriptor? {
        self.packs.first { $0.id == id }
    }

    /// Every language code covered by any pack, deduplicated, in catalog order.
    static let allLanguageCodes: [String] = {
        var seen = Set<String>()
        return TinyASRSpeechModelCatalog.packs.flatMap(\.languageCodes).filter { seen.insert($0).inserted }
    }()

    /// The stored pack ID resolved against the catalog, falling back to the featured pack.
    static func resolvedPack(forID id: String?) -> PackDescriptor {
        guard let id, let pack = self.pack(forID: id) else {
            return self.pack(forID: self.defaultPackID) ?? self.packs[0]
        }
        return pack
    }

    /// Every pack the user has enabled, in catalog order, deduplicated. An empty
    /// or invalid selection falls back to the featured `en-ru-uk` pack.
    static func resolvedPacks(forIDs ids: [String]) -> [PackDescriptor] {
        let resolved = ids.compactMap { self.pack(forID: $0) }
        guard !resolved.isEmpty else { return [self.resolvedPack(forID: nil)] }
        var seen = Set<String>()
        let ordered = self.packs.filter { pack in
            resolved.contains { $0.id == pack.id } && seen.insert(pack.id).inserted
        }
        return ordered.isEmpty ? [self.resolvedPack(forID: nil)] : ordered
    }

    static func resolvedPackIDs(forIDs ids: [String]) -> [String] {
        self.resolvedPacks(forIDs: ids).map(\.id)
    }

    static var allPackIDs: [String] {
        self.packs.map(\.id)
    }

    /// Unique language codes covered by the given packs, in catalog order.
    static func languageCodes(in packs: [PackDescriptor]) -> [String] {
        var seen = Set<String>()
        return packs.flatMap(\.languageCodes).filter { seen.insert($0).inserted }
    }

    /// Multi-pack auto-routing needs the spoken-language ID model.
    static func needsLanguageID(forPacks packs: [PackDescriptor]) -> Bool {
        packs.count > 1
    }

    static func totalDownloadBytes(for pack: PackDescriptor) -> Int64 {
        pack.expectedDownloadBytes + self.vadExpectedDownloadBytes + self.paraExpectedDownloadBytes
    }

    /// Download size for one or more selected packs, including the shared VAD,
    /// paragraph model, and (for multiple packs) the `tinylid` routing model.
    static func totalDownloadBytes(forPacks packs: [PackDescriptor]) -> Int64 {
        let packs = packs.isEmpty ? [self.resolvedPack(forID: nil)] : packs
        let models = packs.reduce(Int64(0)) { $0 + $1.expectedDownloadBytes }
        let routing = self.needsLanguageID(forPacks: packs) ? self.tinylidExpectedDownloadBytes : 0
        return models + self.vadExpectedDownloadBytes + self.paraExpectedDownloadBytes + routing
    }

    /// The most focused pack containing one language: fewest languages first, the
    /// featured pack wins ties, then pack ID for a stable choice.
    static func recommendedPack(containingLanguageCode code: String) -> PackDescriptor? {
        self.recommendedPack(containingLanguageCode: code, in: self.packs)
    }

    /// The most focused pack among `packs` that contains one language.
    static func recommendedPack(
        containingLanguageCode code: String,
        in packs: [PackDescriptor]
    ) -> PackDescriptor? {
        packs
            .filter { $0.contains(languageCode: code) }
            .sorted { lhs, rhs in
                if lhs.languageCodes.count != rhs.languageCodes.count {
                    return lhs.languageCodes.count < rhs.languageCodes.count
                }
                if (lhs.id == self.defaultPackID) != (rhs.id == self.defaultPackID) {
                    return lhs.id == self.defaultPackID
                }
                return lhs.id < rhs.id
            }
            .first
    }

    /// The most focused pack covering every requested language, when one exists.
    static func recommendedPack(forLanguageIDs languageIDs: [String]) -> PackDescriptor? {
        let requested = Set(languageIDs)
        guard !requested.isEmpty else { return nil }
        return self.packs
            .filter { requested.isSubset(of: Set($0.languageCodes)) }
            .sorted { lhs, rhs in
                if lhs.languageCodes.count != rhs.languageCodes.count {
                    return lhs.languageCodes.count < rhs.languageCodes.count
                }
                if (lhs.id == self.defaultPackID) != (rhs.id == self.defaultPackID) {
                    return lhs.id == self.defaultPackID
                }
                return lhs.id < rhs.id
            }
            .first
    }
}
