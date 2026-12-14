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
        #expect(CoreBridge.matches(query: "zolw laka", session: saved) || CoreBridge.matches(query: "zolw", session: saved))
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
    @Test func percentPerHour() {
        let entry = BatteryMeasurement(startedAt: .now, durationSeconds: 1800, startLevel: 0.80,
                                       endLevel: 0.74, liveTextUsed: false, wasCharging: false)
        #expect(abs((entry.percentPerHour ?? 0) - 12) < 0.01)
    }

    @Test func shortOrChargingSessionsHaveNoRate() {
        let short = BatteryMeasurement(startedAt: .now, durationSeconds: 120, startLevel: 0.8,
                                       endLevel: 0.79, liveTextUsed: true, wasCharging: false)
        // 2026-12-13: 9 min 35 s at 65 % → 65 % showed "0,0%/h". Under 30 min there's no rate.
        let underHalfHour = BatteryMeasurement(startedAt: .now, durationSeconds: 575, startLevel: 0.65,
                                               endLevel: 0.65, liveTextUsed: true, wasCharging: false)
        let charging = BatteryMeasurement(startedAt: .now, durationSeconds: 3600, startLevel: 0.5,
                                          endLevel: 0.6, liveTextUsed: true, wasCharging: true)
        #expect(short.percentPerHour == nil)
        #expect(underHalfHour.percentPerHour == nil)
        #expect(charging.percentPerHour == nil)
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
