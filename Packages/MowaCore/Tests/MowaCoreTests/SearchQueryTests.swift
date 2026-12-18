import XCTest
@testable import MowaCore

final class SearchQueryTests: XCTestCase {
    private func matches(_ query: String, _ text: String) -> Bool {
        SearchQuery(query).matches(SearchNormalizer.normalize(text))
    }

    func testPolishLetters() {
        XCTAssertTrue(matches("zolw", "Widziałem żółwia."))
        XCTAssertTrue(matches("Lodz", "Jadę do miasta Łódź."))
        XCTAssertTrue(matches("ŁÓDŹ", "lodz"))
        XCTAssertFalse(matches("krakow", "Jadę do miasta Łódź."))
    }

    func testWordsAreNormalised() {
        XCTAssertEqual(SearchQuery("  Żółw \n ŁÓDŹ ").words, ["zolw", "lodz"])
        XCTAssertEqual(SearchQuery("Żółw"), SearchQuery(" zolw "))
    }

    func testAllWordsInOneText() {
        let first = "Budżet omówimy jutro.", second = "Spotkanie jest w Łodzi."
        XCTAssertTrue(matches("budzet jutro", first))
        XCTAssertTrue(matches("jutro budzet", first))
        // One word in each stretch isn't a match (C1).
        XCTAssertFalse([first, second].contains { matches("budzet spotkanie", $0) })
    }

    func testEmptyQueryMatchesEverything() {
        for query in ["", "  \n "] {
            XCTAssertTrue(SearchQuery(query).isEmpty)
            XCTAssertNil(SearchQuery(query).longestWord)
            XCTAssertTrue(matches(query, "cokolwiek"))
            XCTAssertTrue(matches(query, ""))
        }
        XCTAssertFalse(SearchQuery("a").isEmpty)
    }

    func testLongestWord() {
        XCTAssertEqual(SearchQuery("w Łodzi jutro").longestWord, "lodzi")
        XCTAssertEqual(SearchQuery("żółw").longestWord, "zolw")
    }

    /// M3 exit check: 100 sessions × 300 stretches × 30 words in under 300 ms.
    /// A word that occurs nowhere is the slowest case, because every text is read to its end.
    func testSearching100SessionsTakesUnder300ms() {
        let vocabulary = [
            "spotkanie", "żółw", "Łódź", "budżet", "przyszły", "rok", "plany", "zespół", "deployment",
            "Kubernetes", "jutro", "dzień", "dobry", "wszystkim", "ponieważ", "myślę", "że", "to", "jest",
            "ważne", "i", "w", "na", "źródło", "gęś", "jaźń", "nie", "nieistotne", "niedziela",
        ].map(SearchNormalizer.normalize)  // once per word: normalising 900 000 words would take most of the test
        var seed: UInt64 = 42
        func randomWord() -> String {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return vocabulary[Int((seed >> 33) % UInt64(vocabulary.count))]
        }
        let sessions = (0..<100).map { _ in
            (0..<300).map { _ in (0..<30).map { _ in randomWord() }.joined(separator: " ") + "." }
        }

        // The fastest of five runs: other work on the machine can only make a run slower.
        var best = Duration.seconds(1000)
        for _ in 0..<5 {
            var found = 0
            best = min(best, ContinuousClock().measure {
                let query = SearchQuery("nieistniejące")
                found = sessions.filter { $0.contains { query.matches($0) } }.count
            })
            XCTAssertEqual(found, 0)
        }
        print("Searching 100 sessions: \(best)")
        XCTAssertLessThan(best, .milliseconds(300))
    }
}
