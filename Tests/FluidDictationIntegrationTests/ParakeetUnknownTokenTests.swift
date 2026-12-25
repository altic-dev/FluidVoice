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
            ([" Я купил ", "<unk>", "лку и ещ", "<unk>", " одну вещь."], "Я купил ёлку и ещё одну вещь."),
            ([" У ", "<unk>", "лки есть вс", "<unk>", "."], "У ёлки есть всё."),
            ([" Фильм ", "<unk>", "<unk>", "лки", "<unk>", "."], "Фильм «Ёлки»."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testRestoredLettersFollowTheCaseOfEachWord() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            "ВСЁ", "ЕЩЁ!", "МОЁ И ТВОЁ", "МЁД", "ИДЁТ", "ЁЛКА", "ЁЖ.",
            "Всё, ВСЁ и всё.", "Ещё ЕЩЁ ещё.", "Лёд и МЁД.", "ВСЁ-таки", "ЖЁЛТО-ЗЕЛЁНЫЙ",
            "Её зовут Ольга.", "ЕЁ ЗОВУТ ОЛЬГА.", "ЕЁ ЁЖИК СЪЕЛ ВСЁ.", "трёхколёсный", "ТРЁХКОЛЁСНЫЙ",
            "Алёна", "ПЁТР", "Семён", "Семён идёт домой.", "ФЁДОР КУПИЛ ЁЛКУ.",
            "Её Фёдор встретил.", "Её Пётр знает.", "ЕЁ ФЁДОР ВСТРЕТИЛ.",
        ]
        for expected in cases {
            let pieces = expected.components(separatedBy: CharacterSet(charactersIn: "ёЁ"))
            let raw = self.result(pieces.dropFirst().reduce([pieces[0]]) { $0 + ["<unk>", $1] })
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token).joined(), expected.filter { "ёЁ".contains($0) })
        }
    }

    func testQuoteBoundariesPreserveCapitalLetters() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            (["<unk>", "ВС", "<unk>"], "«ВСЁ»", ["«", "Ё»"]),
            ([" Фильм ", "<unk>", "ЛКИ", "<unk>", "."], "Фильм «ЁЛКИ».", ["«Ё", "»"]),
            ([" Цвет ", "<unk>", "Ж", "<unk>", "ЛТЫЙ", "<unk>", "."], "Цвет «ЖЁЛТЫЙ».", ["«", "Ё", "»"]),
            ([" Буква ", "<unk>", "Ж", "<unk>", "."], "Буква «Ж».", ["«", "»"]),
            ([" Напишите букву ", "<unk>", "ж", "<unk>", "."], "Напишите букву «ж».", ["«", "»"]),
            ([" Начните с буквы ", "<unk>", "ж", "<unk>", "."], "Начните с буквы «ж».", ["«", "»"]),
            ([" Книга ", "<unk>", "ж", "<unk>", "."], "Книга «Ёж».", ["«Ё", "»"]),
            ([" Книга называется ", "<unk>", "ж", "<unk>", "."], "Книга называется «Ёж».", ["«Ё", "»"]),
            ([" Мы прочитали рассказ ", "<unk>", "ж", "<unk>", "."], "Мы прочитали рассказ «Ёж».", ["«Ё", "»"]),
            ([" Время ", "<unk>", "Ч", "<unk>", "."], "Время «Ч».", ["«", "»"]),
            ([" Слово ", "<unk>", "НЕ", "<unk>", "."], "Слово «НЕ».", ["«", "»"]),
            (["<unk>", "ВС", "<unk>", " И ", "<unk>", "ЛКИ", "<unk>", "."], "«ВСЁ» И «ЁЛКИ».", ["«", "Ё»", "«Ё", "»"]),
            (["<unk>", "ВС", "<unk>", " ЕЩ", "<unk>", " и ", "<unk>", "ЛКИ", "<unk>", "."], "«ВСЁ ЕЩЁ» и «ЁЛКИ».", ["«", "Ё", "Ё»", "«Ё", "»"]),
            ([" Я включил песню ", "<unk>", "ЕЩ", "<unk>", " и прослушал ВС", "<unk>", "."], "Я включил песню «ЕЩЁ» и прослушал ВСЁ.", ["«", "Ё»", "Ё"]),
            ([" Книга ", "<unk>", "Вс", "<unk>", " и фильм ", "<unk>", "лки", "<unk>", "."], "Книга «Всё» и фильм «Ёлки».", ["«", "ё»", "«Ё", "»"]),
            ([" Я выбрал две песни: ", "<unk>", "Ещ", "<unk>", " и ", "<unk>", "лки", "<unk>", "."], "Я выбрал две песни: «Ещё» и «Ёлки».", ["«", "ё»", "«Ё", "»"]),
            ([" Я выбрал ", "<unk>", "ЕЩ", "<unk>", " и посмотрел ", "<unk>", "ЛКИ", "<unk>", "."], "Я выбрал «ЕЩЁ» и посмотрел «ЁЛКИ».", ["«", "Ё»", "«Ё", "»"]),
            ([" Он сказал: ", "<unk>", "Вс", "<unk>", " и ", "<unk>", "лка", "<unk>", "."], "Он сказал: «Всё и ёлка».", ["«", "ё", "ё", "»"]),
            ([" Он сказал детям: ", "<unk>", "Ещ", "<unk>", " и ", "<unk>", "лку принесите", "<unk>", "."], "Он сказал детям: «Ещё и ёлку принесите».", ["«", "ё", "ё", "»"]),
            ([" Она сказала другу: ", "<unk>", "Ещ", "<unk>", " и ", "<unk>", "лку нужно купить", "<unk>", "."], "Она сказала другу: «Ещё и ёлку нужно купить».", ["«", "ё", "ё", "»"]),
            ([" Он сказал: ", "<unk>", "<unk>", "жик съел вс", "<unk>", "."], "Он сказал: «Ёжик съел всё».", ["«", "Ё", "ё»"]),
            ([" Он сказал: ", "<unk>", "ЛКИ И ВС", "<unk>", "<unk>", "."], "Он сказал: «ЁЛКИ И ВСЁ».", ["«Ё", "Ё", "»"]),
            ([" Я купил ", "<unk>", "ЛКУ, ПОТОМ ЕЩ", "<unk>", "."], "Я купил ЁЛКУ, ПОТОМ ЕЩЁ.", ["Ё", "Ё"]),
        ]
        for (pieces, expected, replacements) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), replacements)
        }
    }

    func testColonDoesNotTurnTwoRestoredLettersIntoQuotes() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        // A list and a quotation can have identical IDs when both delimiters
        // merge with letters. Keep the letters unless a separate quote survives.
        let cases = [
            ([" Я составил список того, что купил: ", "<unk>", "лку, подарки и бель", "<unk>", "."], "Я составил список того, что купил: ёлку, подарки и бельё."),
            ([" Я купил: ", "<unk>", "лку и бель", "<unk>"], "Я купил: ёлку и бельё"),
            ([" Мы привезли: ", "<unk>", "лку, ", "<unk>", "жика и бель", "<unk>", "."], "Мы привезли: ёлку, ёжика и бельё."),
            ([" Он сказал: ", "<unk>", "жик съел вс", "<unk>", "."], "Он сказал: ёжик съел всё."),
            ([" Он сказал: ", "<unk>", "ЛКИ И ВС", "<unk>", "."], "Он сказал: ЁЛКИ И ВСЁ."),
        ]
        for (pieces, expected) in cases {
            let raw = self.result(pieces)
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, expected)
            XCTAssertEqual(decoded.tokenTimings?.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
        }
    }

    func testSentencePieceCanMergeAQuoteAndLetterIntoOneUnknown() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        // The original v3 tokenizer encodes «Ёлки» as [7863, 0, 7900, 542, 0].
        let cases = [
            ([" ", "<unk>", "л", "ки", "<unk>"], "«Ёлки»", ["«Ё", "»"]),
            ([" Фильм ", "<unk>", "жик в тумане", "<unk>", "."], "Фильм «Ёжик в тумане».", ["«Ё", "»"]),
            ([" ", "<unk>", "В", "с", "<unk>"], "«Всё»", ["«", "ё»"]),
            ([" Он сказал: ", "<unk>", "Ещ", "<unk>", "."], "Он сказал: «Ещё».", ["«", "ё»"]),
        ]
        for (pieces, expected, replacements) in cases {
            let raw = self.result(pieces)
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), replacements)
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
            (["<unk>", "Пойд", "<unk>", "м?", "<unk>"], "«Пойдём?»"),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testQuotedWordsNumbersAndPunctuationInRussianContext() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Приложение называется ", "<unk>", "FluidVoice", "<unk>", "."], "Приложение называется «FluidVoice»."),
            ([" Я прочитал роман ", "<unk>", "1984", "<unk>", " вчера."], "Я прочитал роман «1984» вчера."),
            ([" Он спросил: ", "<unk>", "Кто там?", "<unk>"], "Он спросил: «Кто там?»"),
            ([" Пожалуйста, напишите в ответе слово ", "<unk>", "не", "<unk>", "."], "Пожалуйста, напишите в ответе слово «не»."),
            ([" Слово ", "<unk>", "не", "<unk>", " пишется отдельно."], "Слово «не» пишется отдельно."),
            ([" Песня ", "<unk>", "Ещ", "<unk>", " понравилась всем."], "Песня «Ещё» понравилась всем."),
            (["<unk>", "Вс", "<unk>", " и ", "<unk>", "лки", "<unk>", "."], "«Всё» и «Ёлки»."),
            ([" Выбери ", "<unk>", "Ещ", "<unk>", " или ", "<unk>", "лки", "<unk>", "."], "Выбери «Ещё» или «Ёлки»."),
            ([" Фильмы ", "<unk>", "Вс", "<unk>", ", ", "<unk>", "лки", "<unk>", "."], "Фильмы «Всё», «Ёлки»."),
            ([" Он сказал: ", "<unk>", "вс", "<unk>", " хорошо", "<unk>", "."], "Он сказал: «всё хорошо»."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testWordFinalAndInitialLettersStayInsideOneQuote() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Он сказал: ", "<unk>", "Купи ещ", "<unk>", " ", "<unk>", "лку", "<unk>", "."], "Он сказал: «Купи ещё ёлку»."),
            ([" Он попросил: ", "<unk>", "Принеси ещ", "<unk>", " ", "<unk>", "лку", "<unk>", "."], "Он попросил: «Принеси ещё ёлку»."),
            ([" Он сказал: ", "<unk>", "Купи ещ", "<unk>", " одну ", "<unk>", "лку", "<unk>", " и вышел."], "Он сказал: «Купи ещё одну ёлку» и вышел."),
            ([" Он сказал: ", "<unk>", "Напиши вс", "<unk>", " ", "<unk>", "мко", "<unk>", "."], "Он сказал: «Напиши всё ёмко»."),
            ([" Он сказал: ", "<unk>", "Купи ещ", "<unk>", " и ", "<unk>", "лку", "<unk>", "."], "Он сказал: «Купи ещё и ёлку»."),
            ([" Книга ", "<unk>", "Вс", "<unk>", " про ", "<unk>", "лку", "<unk>", "."], "Книга «Всё про ёлку»."),
        ]
        for (pieces, expected) in cases {
            let raw = self.result(pieces)
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["«", "ё", "ё", "»"])
            XCTAssertEqual(tokens.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
        }
    }

    func testPartialQuoteDoesNotCloseAtAnInteriorLetter() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let raw = self.result([" Он попросил: ", "<unk>", "Принеси ещ", "<unk>", " ", "<unk>", "лку"])
        let decoded = await decoder.decode(raw)
        XCTAssertEqual(decoded.text, "Он попросил: <unk>Принеси ещё ёлку")
    }

    func testDirectSpeechKeepsItsOpenerAcrossSentenceBreaks() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Он сказал: ", "<unk>", "лка красивая! Как она выросла?", "<unk>"], "Он сказал: «Ёлка красивая! Как она выросла?»"),
            ([" Он спросил: ", "<unk>", "жик спит? Он ид", "<unk>", "т!", "<unk>"], "Он спросил: «Ёжик спит? Он идёт!»"),
            ([" Он сказал: ", "<unk>", "Вс", "<unk>", ". Пойд", "<unk>", "м домой!", "<unk>"], "Он сказал: «Всё. Пойдём домой!»"),
            ([" Он сказал мне: ", "<unk>", "Вс", "<unk>", ". Пойд", "<unk>", "м домой!", "<unk>"], "Он сказал мне: «Всё. Пойдём домой!»"),
            ([" Она ответила нам: ", "<unk>", "лка выросла! Как быстро!", "<unk>"], "Она ответила нам: «Ёлка выросла! Как быстро!»"),
            ([" Он сказал: ", "<unk>", "Привет! ", "<unk>", "лка красивая!", "<unk>"], "Он сказал: «Привет! Ёлка красивая!»"),
            ([" Он сказал: ", "<unk>", "Привет! Это ", "<unk>", "лка", "<unk>", "."], "Он сказал: «Привет! Это ёлка»."),
            ([" Он сказал: ", "<unk>", "жик и белка увидели ", "<unk>", "лку", "<unk>", "."], "Он сказал: «Ёжик и белка увидели ёлку»."),
            ([" Я купил: ", "<unk>", "лку. Потом посмотрел ", "<unk>", "лки", "<unk>", "."], "Я купил: ёлку. Потом посмотрел «Ёлки»."),
            ([" Он сказал: ", "<unk>", "Вс", "<unk>", ". Я прочитал ", "<unk>", "лки", "<unk>", "."], "Он сказал: «Всё». Я прочитал «Ёлки»."),
            ([" Он сказал: ", "<unk>", "Вс", "<unk>", ". Вот ", "<unk>", "лки", "<unk>", "."], "Он сказал: «Всё». Вот «Ёлки»."),
            ([" Я купил: ", "<unk>", "лку. Вот ", "<unk>", "лки", "<unk>", "."], "Я купил: ёлку. Вот «Ёлки»."),
        ]
        for (pieces, expected) in cases {
            let raw = self.result(pieces)
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, expected)
            XCTAssertEqual(decoded.tokenTimings?.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
        }
    }

    func testHyphenatedWordsKeepOneOpeningQuote() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        for prefix in ["Он сказал: ", "Книга "] {
            let raw = self.result([prefix, "<unk>", "лки-", "<unk>", "лочки", "<unk>", "."])
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, prefix + "«Ёлки-ёлочки».")
            XCTAssertEqual(decoded.tokenTimings?.filter { $0.tokenId == 0 }.map(\.token), ["«Ё", "ё", "»"])
        }
        let title = self.result([" Я выбрал ", "<unk>", "лку, а он -", "<unk>", "лки", "<unk>", "."])
        let decoded = await decoder.decode(title)
        XCTAssertEqual(decoded.text, "Я выбрал ёлку, а он -«Ёлки».")
    }

    func testDirectSpeechKeepsMergedClosingQuoteAfterVerb() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Он сказал: ", "<unk>", "Вс", "<unk>", " будет хорошо, вот и вс", "<unk>", "."], "Он сказал: «Всё будет хорошо, вот и всё»."),
            ([" Он ответил: ", "<unk>", "Ещ", "<unk>", " немного, и мы успеем вс", "<unk>", "."], "Он ответил: «Ещё немного, и мы успеем всё»."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["«", "ё", "ё»"])
        }
    }

    func testMergedTitleEndingSurvivesLaterUnknownLetters() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Песня ", "<unk>", "Ещ", "<unk>", " напоминает про ", "<unk>", "лку."], "Песня «Ещё» напоминает про ёлку."),
            ([" Песня: ", "<unk>", "Ещ", "<unk>", " напоминает мне про вс", "<unk>", "."], "Песня: «Ещё» напоминает мне про всё."),
            ([" Я включил песню ", "<unk>", "Ещ", "<unk>", " и прослушал вс", "<unk>", "."], "Я включил песню «Ещё» и прослушал всё."),
            ([" Книга ", "<unk>", "Вс", "<unk>", " рассказывает про ", "<unk>", "лку."], "Книга «Всё» рассказывает про ёлку."),
            ([" Он включил ", "<unk>", "Вс", "<unk>", " и посмотрел ещ", "<unk>", "."], "Он включил «Всё» и посмотрел ещё."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["«", "ё»", "ё"])
        }
    }

    func testAbbreviationDoesNotCapitalizeTheNextLetter() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Через 10 мин. ", "<unk>", "лка уже стояла в комнате."], "Через 10 мин. ёлка уже стояла в комнате."),
            ([" На глубине 5 см. ", "<unk>", "мкость полна."], "На глубине 5 см. ёмкость полна."),
            ([" Он сказал: ", "<unk>", "Через 10 мин. ", "<unk>", "лка уже стояла в комнате", "<unk>", "."], "Он сказал: «Через 10 мин. ёлка уже стояла в комнате»."),
            ([" Вот и вс", "<unk>", "! ", "<unk>", "жик спит."], "Вот и всё! Ёжик спит."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testAbbreviationDoesNotEndQuote() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Он сказал: ", "<unk>", "Принеси ещ", "<unk>", " после 5 ч. вечера", "<unk>", "."], "Он сказал: «Принеси ещё после 5 ч. вечера»."),
            ([" Он сказал: ", "<unk>", "Принеси ещ", "<unk>", " в г. Москве", "<unk>", "."], "Он сказал: «Принеси ещё в г. Москве»."),
            ([" ОН СКАЗАЛ: ", "<unk>", "ПРИНЕСИ ЕЩ", "<unk>", " ЧЕРЕЗ 10 МИН. ПОСЛЕ ЗВОНКА", "<unk>", "."], "ОН СКАЗАЛ: «ПРИНЕСИ ЕЩЁ ЧЕРЕЗ 10 МИН. ПОСЛЕ ЗВОНКА»."),
            ([" Он спросил: ", "<unk>", "Привет. Как дела?", "<unk>"], "Он спросил: «Привет. Как дела?»"),
            ([" Он сказал: ", "<unk>", "Ещ", "<unk>", ". Я купил вс", "<unk>", "."], "Он сказал: «Ещё». Я купил всё."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
        }
    }

    func testTitleAndMultipleFollowingLetters() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let raw = self.result([" Песня ", "<unk>", "Ещ", "<unk>", " напомнила про ", "<unk>", "лку и про вс", "<unk>", "."])
        let decoded = await decoder.decode(raw)
        XCTAssertEqual(decoded.text, "Песня «Ещё» напомнила про ёлку и про всё.")
    }

    func testQuoteAfterPunctuationSupersedesAnEarlierLetter() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        for (before, after) in [(" (", ")."), (" [", "]."), (":", "."), ("-", ".")] {
            let raw = self.result([" Я купил ", "<unk>", "лку" + before, "<unk>", "Новогодняя", "<unk>", after])
            let decoded = await decoder.decode(raw)
            XCTAssertEqual(decoded.text, "Я купил ёлку" + before + "«Новогодняя»" + after)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["ё", "«", "»"])
        }
        let merged = self.result([" Я купил ", "<unk>", "лку:", "<unk>", "лки", "<unk>", "."])
        let decoded = await decoder.decode(merged)
        XCTAssertEqual(decoded.text, "Я купил ёлку:«Ёлки».")
    }

    func testMergedOpeningQuoteAfterAnEarlierWordInitialLetter() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            ([" Я купил ", "<unk>", "лку и посмотрел ", "<unk>", "лки", "<unk>", "."], "Я купил ёлку и посмотрел «Ёлки»."),
            ([" Я купил: ", "<unk>", "лку и посмотрел ", "<unk>", "лки", "<unk>", "."], "Я купил: ёлку и посмотрел «Ёлки»."),
            ([" Я купил ", "<unk>", "лку и прочитал ", "<unk>", "жик в тумане", "<unk>", "."], "Я купил ёлку и прочитал «Ёжик в тумане»."),
            ([" Я купил ", "<unk>", "лку и включил фильм ", "<unk>", "лки", "<unk>", "."], "Я купил ёлку и включил фильм «Ёлки»."),
            ([" Про ", "<unk>", "лку сняли фильм ", "<unk>", "лки", "<unk>", "."], "Про ёлку сняли фильм «Ёлки»."),
            ([" Про ", "<unk>", "лку написали книгу ", "<unk>", "жик в тумане", "<unk>", "."], "Про ёлку написали книгу «Ёжик в тумане»."),
            ([" Я купил ", "<unk>", "лку, потом посмотрел ", "<unk>", "лки", "<unk>", "."], "Я купил ёлку, потом посмотрел «Ёлки»."),
            ([" Я купил ", "<unk>", "лку и вечером посмотрел ", "<unk>", "лки", "<unk>", "."], "Я купил ёлку и вечером посмотрел «Ёлки»."),
        ]
        for (pieces, expected) in cases {
            let decoded = await decoder.decode(self.result(pieces))
            XCTAssertEqual(decoded.text, expected)
            let tokens = try XCTUnwrap(decoded.tokenTimings)
            XCTAssertEqual(tokens.filter { $0.tokenId == 0 }.map(\.token), ["ё", "«Ё", "»"])
        }
    }

    func testCompletedWordBeforePeriodDoesNotOpenNextTitle() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        // The dash in the original also encodes as ID 0. Keep it unresolved.
        let raw = self.result([" Я купил ", "<unk>", "лку. ", "<unk>", "лки", "<unk>", " ", "<unk>", " мой любимый фильм."])
        let decoded = await decoder.decode(raw)
        XCTAssertEqual(decoded.text, "Я купил ёлку. «Ёлки» <unk> мой любимый фильм.")
        XCTAssertEqual(decoded.tokenTimings?.filter { $0.tokenId == 0 }.map(\.token), ["ё", "«Ё", "»", "<unk>"])
        XCTAssertEqual(decoded.tokenTimings?.map(\.tokenId), raw.tokenTimings?.map(\.tokenId))
    }

    func testTwoWordInitialLettersWithinOneTitle() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            (" и ", "лка"), (" и его ", "лка"), (" увидел ", "лку"),
            (" вчера увидел ", "лку"), (" любил свою ", "лку"), (" увидел большую ", "лку"),
            (" увидел ночью ", "лку"), (" увидел утром ", "лку"),
        ]
        for (link, suffix) in cases {
            let decoded = await decoder.decode(self.result([" Книга ", "<unk>", "жик" + link, "<unk>", suffix, "<unk>", "."]))
            XCTAssertEqual(decoded.text, "Книга «Ёжик" + link + "ё" + suffix + "».")
        }
    }

    func testMergedClosingQuoteAtTheEndOfAPhrase() async throws {
        let decoder = try XCTUnwrap(ParakeetUnknownTokenDecoder(vocabulary: self.vocabulary))
        let cases = [
            (["<unk>", "Вс", "<unk>", " ещ", "<unk>"], "«Всё ещё»"),
            (["<unk>", "Ещ", "<unk>", " и ещ", "<unk>"], "«Ещё и ещё»"),
            ([" Он сказал: ", "<unk>", "Вот и вс", "<unk>", "."], "Он сказал: «Вот и всё»."),
            ([" Он сказал: ", "<unk>", "Дай ещ", "<unk>", " и вс", "<unk>", "."], "Он сказал: «Дай ещё и всё»."),
            ([" Слово ", "<unk>", "не", "<unk>", " и ещ", "<unk>", " одно слово."], "Слово «не» и ещё одно слово."),
            ([" Слово ", "<unk>", "не", "<unk>", " встречается ещ", "<unk>", "."], "Слово «не» встречается ещё."),
            ([" Слово ", "<unk>", "не", "<unk>", " и ", "<unk>", "лка."], "Слово «не» и ёлка."),
            ([" Песня ", "<unk>", "Ещ", "<unk>", " вс", "<unk>", " ещ", "<unk>", " популярна."], "Песня «Ещё» всё ещё популярна."),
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
            self.result(["<unk>", "1984", "<unk>"]),
            self.result([" Скидка ", "<unk>", "20%."]),
            self.result(["Say ", "<unk>", "hello", "<unk>"]),
            self.result(["<unk>", "Здравейте", "<unk>"]),
            self.result(["<unk>", "Дякую", "<unk>"]),
            self.result(["Нажмите ", "<unk>", "Сохранить"]),
            self.result(["Нажмите ", "<unk>", "Сохранить. Другая фраза", "<unk>", "."]),
            self.result(["Това е българска книга ", "<unk>", "Заглавие", "<unk>", "."]),
            self.result([" Книга называется «Всё о мире»."]),
            self.result(["Прив", "<unk>", "т"]),
            self.result(["ПРИВ", "<unk>", "Т"]),
            self.result(["ПРИВ", "<unk>", "т"]),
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
