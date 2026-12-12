import XCTest
@testable import MowaCore

final class SearchNormalizerTests: XCTestCase {
    func testPolishLetters() {
        XCTAssertEqual(SearchNormalizer.normalize("żółw"), "zolw")
        XCTAssertEqual(SearchNormalizer.normalize("Łódź"), "lodz")
        XCTAssertEqual(SearchNormalizer.normalize("ZAŻÓŁĆ GĘŚLĄ JAŹŃ"), "zazolc gesla jazn")
        XCTAssertEqual(SearchNormalizer.normalize("  Straße \n\t Ørsted  "), "strasse orsted")
    }

    func testMatches() {
        let text = SearchNormalizer.normalize("Wczoraj widziałem żółwia w Łodzi.")
        XCTAssertTrue(SearchNormalizer.matches(query: "zolw", in: text))
        XCTAssertTrue(SearchNormalizer.matches(query: "ŻÓŁW lodzi", in: text))
        XCTAssertTrue(SearchNormalizer.matches(query: "", in: text))
        XCTAssertFalse(SearchNormalizer.matches(query: "zolw krakow", in: text))
    }
}

final class TranscriptExportTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    // 2026-12-12 14:03:00 UTC
    let start = Date(timeIntervalSince1970: 1_797_084_180)

    func doc() -> TranscriptDocument {
        TranscriptDocument(title: "Spotkanie", startedAt: start, durationSeconds: 3725, segments: [
            .init(offsetSeconds: 3.2, text: "Dzień dobry wszystkim."),
            .init(offsetSeconds: 3671, text: " Do zobaczenia. "),
        ])
    }

    func testMarkdownWithTimestamps() {
        let out = doc().render(format: .markdown, options: .init(includeTimestamps: true), timeZone: utc)
        XCTAssertEqual(out, """
        # Spotkanie

        *Nagrano: 2026-12-12 14:03 · Czas: 1 h 02 min · Słowa: 5*

        **[00:00:03]** Dzień dobry wszystkim.

        **[01:01:11]** Do zobaczenia.

        """)
    }

    func testPlainWithoutTimestamps() {
        let out = doc().render(format: .plainText, options: .init(includeTimestamps: false), timeZone: utc)
        XCTAssertEqual(out, """
        Spotkanie
        Nagrano: 2026-12-12 14:03 · Czas: 1 h 02 min · Słowa: 5

        Dzień dobry wszystkim.

        Do zobaczenia.

        """)
    }

    func testStats() {
        XCTAssertEqual(TranscriptStats.wordCount("Ala ma kota — i psa, 2 razy."), 7)
        XCTAssertEqual(TranscriptStats.title(fromFirstWords: "Dzisiaj omawiamy budżet na przyszły rok i plany."), "Dzisiaj omawiamy budżet na przyszły rok")
        XCTAssertEqual(TranscriptStats.title(fromFirstWords: "Krótko."), "Krótko")
        XCTAssertEqual(TranscriptStats.title(fromFirstWords: "  "), "Nowa sesja")
        XCTAssertEqual(TranscriptStats.formatDuration(12), "12 s")
        XCTAssertEqual(TranscriptStats.formatDuration(245), "4 min 05 s")
        XCTAssertEqual(TranscriptStats.formatDuration(3725), "1 h 02 min")
        XCTAssertEqual(TranscriptStats.formatTimestamp(3671.9), "01:01:11")
    }
}
