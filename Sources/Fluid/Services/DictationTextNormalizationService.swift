import Foundation

/// macOS adapter. Loads the catalog once off the UI thread, then returns an immutable formatter snapshot.
actor DictationTextNormalizationService {
    static let shared = DictationTextNormalizationService()
    private let loadCatalog: @Sendable () -> Data?
    private var didLoadEmoji = false
    private var normalizer = FluidTextNormalizer()

    init(loadCatalog: @escaping @Sendable () -> Data? = DictationTextNormalizationService.bundledCatalog) {
        self.loadCatalog = loadCatalog
    }

    private nonisolated static func bundledCatalog() -> Data? {
        guard let url = Bundle.main.url(forResource: "fluid-text-emoji-en", withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Synchronous fast path for inputs that cannot trigger spoken-emoji expansion,
    /// avoiding an unnecessary actor hop and MainActor resume on the hot dictation path.
    nonisolated static func immediateFormatterIfEligible(for text: String) -> FluidTextNormalizer? {
        guard text.utf8.count > FluidTextNormalizer.maximumUTF8Length
            || text.range(of: "emoji", options: .caseInsensitive) == nil
        else {
            return nil
        }
        return FluidTextNormalizer()
    }

    nonisolated func formatter(for text: String) async -> FluidTextNormalizer {
        // A previous catalog load must not change the formatter selected
        // for later input.
        if let immediate = Self.immediateFormatterIfEligible(for: text) {
            return immediate
        }
        return await self.loadEmojiFormatter()
    }

    private func loadEmojiFormatter() -> FluidTextNormalizer {
        if !self.didLoadEmoji {
            self.didLoadEmoji = true
            if let data = self.loadCatalog(), let emoji = SpokenEmojiRules(data: data) {
                self.normalizer = FluidTextNormalizer(emoji: emoji)
            }
        }
        return self.normalizer
    }
}
