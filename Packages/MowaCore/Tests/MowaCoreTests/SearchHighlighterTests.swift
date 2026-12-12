import XCTest
@testable import MowaCore

final class SearchHighlighterTests: XCTestCase {
    private func strings(_ ranges: [Range<String.Index>], in text: String) -> [String] {
        ranges.map { String(text[$0]) }
    }

    func testAccentInsensitiveMatchHighlightsOriginalLetters() {
        let text = "Żółw idzie powoli, a ŻÓŁW śpi."
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "zolw", in: text), in: text), ["Żółw", "ŻÓŁW"])
    }

    func testPolishLetterLMapping() {
        let text = "Jadę do Łodzi i do Łódź."
        // Partial-word matching (same as the list search): "lodz" also matches the start of "Łodzi".
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "lodz", in: text), in: text), ["Łodz", "Łódź"])
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "lodzi", in: text), in: text), ["Łodzi"])
    }

    func testEveryQueryWordIsHighlightedAndPartialWordsMatch() {
        let text = "Deployment na produkcję w Kubernetesie"
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "kubernetes produkcje", in: text), in: text),
                       ["produkcję", "Kubernetes"])
    }

    func testOverlappingMatchesAreMerged() {
        let text = "aaaa"
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "aa aaa", in: text), in: text), ["aaaa"])
    }

    func testExpandingLetterMapsBackToOneCharacter() {
        let text = "Die Straße ist lang"
        XCTAssertEqual(strings(SearchHighlighter.ranges(of: "strasse", in: text), in: text), ["Straße"])
    }

    func testEmptyQueryOrNoMatch() {
        XCTAssertTrue(SearchHighlighter.ranges(of: "", in: "tekst").isEmpty)
        XCTAssertTrue(SearchHighlighter.ranges(of: "xyz", in: "tekst").isEmpty)
    }

    func testSnippetAroundMatchKeepsWholeWords() throws {
        let text = String(repeating: "słowo ", count: 20) + "Żółw jest tutaj " + String(repeating: "inne ", count: 20)
        let snippet = try XCTUnwrap(SearchHighlighter.snippet(of: text, query: "zolw", radius: 15))
        XCTAssertTrue(snippet.text.hasPrefix("…"))
        XCTAssertTrue(snippet.text.hasSuffix("…"))
        XCTAssertEqual(strings(snippet.ranges, in: snippet.text), ["Żółw"])
        XCTAssertFalse(snippet.text.contains("…owo"))
    }
}
