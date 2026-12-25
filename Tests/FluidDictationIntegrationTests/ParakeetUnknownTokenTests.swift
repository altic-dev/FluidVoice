#if arch(arm64)
import FluidAudio
@testable import FluidVoice_Debug
import XCTest

@MainActor
final class ParakeetUnknownTokenTests: XCTestCase {
    // The v3 vocabulary covers the rest of the Russian alphabet, in both cases.
    private let alphabet = "абвгдежзийклмнопрстуфхцчшщъыьэюя"
    private var vocabulary: [Int: String] {
        [0: "<unk>", 1: self.alphabet, 2: self.alphabet.uppercased()]
    }

    private func result(_ pieces: [String], unknownID: Int = 0) -> ASRResult {
        let timings = pieces.enumerated().map { index, piece in
            TokenTiming(
                token: piece,
                tokenId: piece == "<unk>" ? unknownID : 100 + index,
                startTime: Double(index),
                endTime: Double(index + 1),
                confidence: 0.8
            )
        }
        return ASRResult(
            text: pieces.joined().trimmingCharacters(in: .whitespaces),
            confidence: 0.9,
            duration: Double(pieces.count),
            processingTime: 0.1,
            tokenTimings: timings
        )
    }

    func testQuotedTitleAndMissingLetterShareOneUnknownID() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let raw = self.result([" Книга", " называется", " ", "<unk>", "В", "с", "<unk>", " о", " мире", "<unk>", "."])
        let decoded = await decoder.decode(raw)
        XCTAssertEqual(decoded.text, "Книга называется «Всё о мире».")
        let tokens = try XCTUnwrap(decoded.tokenTimings)
        XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["«", "ё", "»"])
        XCTAssertEqual(tokens.map(\.startTime), raw.tokenTimings?.map(\.startTime))
        XCTAssertEqual(tokens.map(\.endTime), raw.tokenTimings?.map(\.endTime))
        XCTAssertEqual(tokens.map(\.confidence), raw.tokenTimings?.map(\.confidence))
        XCTAssertEqual(decoded.confidence, raw.confidence)
    }

    func testLetterAtWordBoundariesAndInsideWords() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            (["<unk>", "л", "ка", "."], "ёлка."),
            ([" Е", "щ", "<unk>", "."], "Ещё."),
            ([" ид", "<unk>", "т"], "идёт"),
            ([" Фильм ", "<unk>", "<unk>", "лки", "<unk>", "."], "Фильм «Ёлки»."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testQuotationBoundariesFromParakeetV3() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        // Observed pieces, including the space before the first unknown (ID 7863).
        let raw = self.result([
            " В", " га", "з", "ете", " ", "<unk>", "К", "о", "м", "со", "мо", "ль", "ска", "я",
            " пра", "в", "да", "<unk>", " вы", "ш", "ла", " ста", "ть", "я", ".",
        ])
        let decoded = await decoder.decode(raw)
        XCTAssertEqual(decoded.text, "В газете «Комсомольская правда» вышла статья.")
    }

    func testShortRussianQuotesWithLittleLanguageContext() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            (["<unk>", "Привет", "<unk>"], "«Привет»"),
            ([" Книга ", "<unk>", "Мир", "<unk>"], "Книга «Мир»"),
            (["<unk>", "Война и мир", "<unk>"], "«Война и мир»"),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testKeepsUnresolvedAndNonModelText() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        for raw in [
            self.result(["<unk>"]),
            self.result(["Say ", "<unk>", "hello", "<unk>"]),
            self.result(["<unk>", "Здравейте", "<unk>"]),
            self.result(["<unk>", "Дякую", "<unk>"]),
            self.result(["Нажмите ", "<unk>", "Сохранить"]),
            self.result(["Нажмите ", "<unk>", "Сохранить. Другая фраза", "<unk>", "."]),
            self.result(["Това е българска книга ", "<unk>", "Заглавие", "<unk>", "."]),
            self.result([" Книга называется «Всё о мире»."]),
            self.result(["Прив", "<unk>", "т"]),
            self.result(["Вс", "<unk>"], unknownID: 99),
            self.result(["Вс<unk>"]),
            self.result(["Вс", "<unk>"]).withRescoring(text: "Другое слово и вс<unk>", detected: nil, applied: nil),
            ASRResult(text: "Вс<unk>", confidence: 1, duration: 1, processingTime: 0),
        ] {
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, raw.text)
        }
    }

    func testRequiresUniqueVocabularyGapAndUsesLoadedUnknownID() async throws {
        XCTAssertNil(ParakeetUnknownTokenDecoder(vocabulary: [0: "<unk>", 1: "abc"]))
        var complete = self.vocabulary
        complete[3] = "ёЁ"
        XCTAssertNil(ParakeetUnknownTokenDecoder(vocabulary: complete))
        var reordered = self.vocabulary
        reordered[42] = reordered.removeValue(forKey: 0)
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: reordered))
        let decoded = await decoder.decode(self.result([" В", "с", "<unk>", "."], unknownID: 42))
        XCTAssertEqual(decoded.text, "Всё.")
    }
}
#endif
