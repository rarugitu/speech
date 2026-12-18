import XCTest
@testable import MowaCore

final class ExportFileNamerTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    // 2026-12-12 14:03:00 UTC
    let start = Date(timeIntervalSince1970: 1_797_084_180)

    private func name(_ title: String, _ format: ExportFormat = .markdown) -> String {
        var namer = ExportFileNamer(timeZone: utc)
        return namer.fileName(title: title, startedAt: start, format: format)
    }

    func testDateTitleAndExtension() {
        XCTAssertEqual(name("Spotkanie"), "2026-12-12 14.03 Spotkanie.md")
        XCTAssertEqual(name("Spotkanie", .plainText), "2026-12-12 14.03 Spotkanie.txt")
        var warsaw = ExportFileNamer(timeZone: TimeZone(secondsFromGMT: 3600)!)
        XCTAssertEqual(warsaw.fileName(title: "A", startedAt: start, format: .markdown), "2026-12-12 15.03 A.md")
        XCTAssertEqual(ExportFileNamer.folderName(for: start, timeZone: utc), "Mowa 2026-12-12 14.03")
    }

    func testForbiddenCharacters() {
        XCTAssertEqual(name("24/7 o 14:30 C:\\dane"), "2026-12-12 14.03 24-7 o 14-30 C--dane.md")
        XCTAssertEqual(name("  a\n\tb \u{0}\u{7F} c  "), "2026-12-12 14.03 a b c.md")
        XCTAssertEqual(name("..ukryty plik. ."), "2026-12-12 14.03 ukryty plik.md")
    }

    func testEmptyTitle() {
        for title in ["", "  \n", "...", "\u{0}"] {
            XCTAssertEqual(name(title), "2026-12-12 14.03 Bez tytułu.md")
        }
    }

    func testPolishLettersAreComposed() {
        let decomposed = "Żółć w Łodzi".decomposedStringWithCanonicalMapping
        // Compared as bytes: Swift strings are equal in either form.
        XCTAssertEqual(Array(name(decomposed).utf8), Array("2026-12-12 14.03 Żółć w Łodzi.md".utf8))
    }

    func testRepeatedNamesGetNumbers() {
        var namer = ExportFileNamer(timeZone: utc)
        func next(_ title: String, _ format: ExportFormat = .markdown) -> String {
            namer.fileName(title: title, startedAt: start, format: format)
        }
        XCTAssertEqual(next("Żółw"), "2026-12-12 14.03 Żółw.md")
        XCTAssertEqual(next("ŻÓŁW"), "2026-12-12 14.03 ŻÓŁW (2).md")
        XCTAssertEqual(next("Żółw"), "2026-12-12 14.03 Żółw (3).md")
        XCTAssertEqual(next("Żółw", .plainText), "2026-12-12 14.03 Żółw.txt")
        // A title that already looks like a numbered name.
        XCTAssertEqual(next("żółw (2)"), "2026-12-12 14.03 żółw (2) (2).md")
    }

    func testLongNamesFitIn200Bytes() {
        let family = "👨‍👩‍👧‍👦"
        for title in [
            String(repeating: "a", count: 500), String(repeating: "ż", count: 500),
            String(repeating: "x" + family, count: 50), String(repeating: "a. ", count: 200),
        ] {
            var namer = ExportFileNamer(timeZone: utc)
            var names: Set<String> = []
            for number in 1...12 {
                let name = namer.fileName(title: title, startedAt: start, format: .plainText)
                XCTAssertLessThanOrEqual(name.utf8.count, 200)
                XCTAssertGreaterThan(name.utf8.count, 170)
                XCTAssertTrue(name.hasSuffix(number == 1 ? ".txt" : " (\(number)).txt"), name)
                // Nothing is cut in half: every emoji left is a whole one.
                XCTAssertTrue(name.allSatisfy { $0.isASCII || $0 == "ż" || String($0) == family }, name)
                names.insert(name)
            }
            XCTAssertEqual(names.count, 12)
        }
        XCTAssertEqual(name(String(repeating: "a", count: 500)).utf8.count, 200)
    }
}
