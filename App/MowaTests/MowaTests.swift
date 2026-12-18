import Testing
import Foundation
import SwiftData
import MowaCore
@testable import Mowa

@MainActor
struct TranscriptSinkTests {
    @Test func appendSavesSegmentAndUpdatesSession() async throws {
        let container = PersistenceStack.makeContainer(inMemory: true)
        let session = SessionRecord(startedAt: .now)
        container.mainContext.insert(session)
        try container.mainContext.save()

        let sink = SwiftDataTranscriptSink(modelContainer: container)
        try await sink.append(ConfirmedSegment(
            sessionID: session.id,
            startSample: 0,
            endSample: Int64(2 * AudioSpec.sampleRate),
            text: "Żółw idzie powoli przez łąkę.",
            spokenAt: .now
        ))

        let fetched = try ModelContext(container).fetch(FetchDescriptor<SessionRecord>()).first
        let saved = try #require(fetched)
        #expect(saved.segments.count == 1)
        #expect(saved.wordCount == 5)
        #expect(saved.durationSeconds == 2)
        #expect(!saved.title.isEmpty)
        #expect(saved.segments.first?.originalText == "Żółw idzie powoli przez łąkę.")
        let normalizedText = try #require(saved.segments.first?.normalizedText)
        #expect(SearchQuery("zolw lake").matches(normalizedText))
    }

    @Test func emptySessionIsDeletedOnFinish() async throws {
        let container = PersistenceStack.makeContainer(inMemory: true)
        let session = SessionRecord(startedAt: .now)
        container.mainContext.insert(session)
        try container.mainContext.save()

        let sink = SwiftDataTranscriptSink(modelContainer: container)
        let kept = try await sink.finishSession(session.id, recordedSeconds: 3)
        #expect(kept == false)
        #expect(try ModelContext(container).fetch(FetchDescriptor<SessionRecord>()).isEmpty)
    }
}

struct PolishFormatTests {
    @Test(arguments: [(1, "1 słowo"), (2, "2 słowa"), (4, "4 słowa"), (5, "5 słów"), (12, "12 słów"), (22, "22 słowa"), (0, "0 słów")])
    func wordPlurals(count: Int, expected: String) {
        #expect(PolishFormat.words(count) == expected)
    }

    @Test func clock() {
        #expect(PolishFormat.clock(65) == "01:05")
        #expect(PolishFormat.clock(3723) == "1:02:03")
    }
}

@Suite("Battery log (NFR-3)")
struct BatteryMeasurementTests {
    private func entry(minutes: Double, from start: Float, to end: Float, charging: Bool = false) -> BatteryMeasurement {
        BatteryMeasurement(startedAt: .now, durationSeconds: minutes * 60, startLevel: start,
                           endLevel: end, liveTextUsed: true, wasCharging: charging)
    }

    /// iOS rounds each reading to 5 %, so 10 points in an hour is anything from 5 to 15.
    @Test func rateIsTheRangeThatFitsRoundedReadings() throws {
        let hour = try #require(entry(minutes: 60, from: 0.75, to: 0.65).percentPerHourRange)
        #expect(hour == 5...15)
        // 2026-12-18: 80 % → 80 % while the status bar fell to 78 %.
        let flat = try #require(entry(minutes: 27.6, from: 0.80, to: 0.80).percentPerHourRange)
        #expect(flat.lowerBound == 0)
        #expect(abs(flat.upperBound - 10.87) < 0.01)
        // The level can't go above 100 %.
        #expect(entry(minutes: 60, from: 1, to: 1).percentPerHourRange == 0...2.5)
    }

    @Test func shortOrChargingSessionsHaveNoRate() {
        #expect(entry(minutes: 9.6, from: 0.65, to: 0.65).percentPerHourRange == nil)
        #expect(entry(minutes: 60, from: 0.5, to: 0.6, charging: true).percentPerHourRange == nil)
    }
}

@MainActor
struct SearchHighlightTests {
    /// Substrings of `attributed` that carry a background colour, in order.
    private func highlightedParts(_ attributed: AttributedString) -> [String] {
        attributed.runs.compactMap { run in
            run.attributes[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] == nil
                ? nil
                : String(attributed[run.range].characters)
        }
    }

    @Test func accentInsensitiveQueryHighlightsOriginalLetters() {
        let attributed = SearchHighlight.highlighted("Żółw idzie powoli, a ŻÓŁW śpi.", query: "zolw")
        #expect(highlightedParts(attributed) == ["Żółw", "ŻÓŁW"])
    }

    @Test func textIsUnchangedAndEmptyQueryHighlightsNothing() {
        let text = "Jadę do Łodzi."
        #expect(String(SearchHighlight.highlighted(text, query: "").characters) == text)
        #expect(highlightedParts(SearchHighlight.highlighted(text, query: "")).isEmpty)
        #expect(String(SearchHighlight.highlighted(text, query: "lodz").characters) == text)
    }

    @Test func currentMatchGetsTheCurrentColour() {
        let text = "kot i kot"
        let ranges = SearchHighlight.ranges(of: "kot", in: text)
        #expect(ranges.count == 2)
        let attributed = SearchHighlight.highlighted(text, ranges: ranges, current: ranges[1])
        let colours = attributed.runs.compactMap {
            $0.attributes[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self]
        }
        #expect(colours == [SearchHighlight.matchBackground, SearchHighlight.currentBackground])
    }

    @Test func snippetHighlightsTheMatch() throws {
        let text = String(repeating: "słowo ", count: 20) + "Żółw jest tutaj " + String(repeating: "inne ", count: 20)
        let snippet = try #require(SearchHighlight.snippet(of: text, query: "zolw"))
        #expect(highlightedParts(snippet) == ["Żółw"])
    }
}
