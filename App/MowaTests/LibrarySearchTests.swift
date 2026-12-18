import Testing
import Foundation
import SwiftData
import MowaCore
@testable import Mowa

/// A library on disk in its own temporary folder: an in-memory store hides the
/// cost of loading.
private struct TemporaryLibrary {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "LibrarySearchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func open() throws -> ModelContainer {
        let schema = PersistenceStack.schema
        let configuration = ModelConfiguration(schema: schema, url: folder.appending(path: "Test.store"))
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Saves one finished session with 10-second stretches, in a context of its own so
/// that seeding many sessions stays quick.
@discardableResult
private func addSession(title: String = "Notatka", _ texts: [String], to container: ModelContainer) throws -> UUID {
    let context = ModelContext(container)
    context.autosaveEnabled = false
    let session = SessionRecord(startedAt: .now)
    session.title = title
    session.isComplete = true
    context.insert(session)
    let length = Int64(10 * AudioSpec.sampleRate)
    let segments = texts.enumerated().map { index, text in
        SegmentRecord(ConfirmedSegment(
            sessionID: session.id,
            startSample: Int64(index) * length,
            endSample: Int64(index + 1) * length,
            text: text,
            spokenAt: .now
        ))
    }
    for segment in segments { context.insert(segment) }
    session.segments = segments
    try context.save()
    return session.id
}

@Suite("Library search (FR-43)", .serialized)
struct LibrarySearchTests {
    private func search(_ text: String, in container: ModelContainer) async throws -> LibrarySearchResults {
        try await LibrarySearch.results(for: SearchQuery(text), in: container)
    }

    private func excerpt(_ results: LibrarySearchResults, _ id: UUID) -> String? {
        results.excerpts[id].map { String($0.characters) }
    }

    @Test func findsPolishLettersTypedWithoutAccents() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        let container = try library.open()
        let turtle = try addSession(["Dzień dobry.", "Żółw idzie powoli.", "Drugi żółw śpi."], to: container)
        let city = try addSession(["Jutro jadę do miasta Łódź."], to: container)

        let turtles = try await search("zolw", in: container)
        #expect(turtles.sessionIDs == [turtle])
        // The excerpt comes from the first matching stretch.
        #expect(excerpt(turtles, turtle) == "Żółw idzie powoli.")

        let cities = try await search("Lodz", in: container)
        #expect(cities.sessionIDs == [city])
        #expect(try await search("wieloryb", in: container).sessionIDs.isEmpty)
    }

    /// Decision C1: all the words in one stretch, or all in the title.
    @Test func wordsMustShareAStretchOrTheTitle() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        let container = try library.open()
        let session = try addSession(title: "Wyjazd służbowy", ["Żółw idzie powoli.", "Łódź jest duża."], to: container)

        #expect(try await search("zolw lodz", in: container).sessionIDs.isEmpty)
        #expect(try await search("wyjazd zolw", in: container).sessionIDs.isEmpty)
        #expect(try await search("powoli zolw", in: container).sessionIDs == [session])

        let byTitle = try await search("sluzbowy wyjazd", in: container)
        #expect(byTitle.sessionIDs == [session])
        #expect(byTitle.excerpts.isEmpty)
    }

    /// More stretches contain the longest word than one round loads.
    @Test func findsAMatchAfterTheFirstRound() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        let container = try library.open()
        let texts = Array(repeating: "Spotkanie trwa.", count: 1_700) + ["Spotkanie i kot."]
        let session = try addSession(texts, to: container)

        let results = try await search("spotkanie kot", in: container)
        #expect(excerpt(results, session) == "Spotkanie i kot.")
    }

    /// Started from the main actor, like in the app: `LibrarySearch` itself asserts
    /// that it isn't on the main thread.
    @MainActor
    @Test func seesChangesMadeInAnotherContext() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        let container = try library.open()
        let session = try addSession(["Kot śpi."], to: container)
        #expect(try await search("kot", in: container).sessionIDs == [session])

        let context = container.mainContext
        let segment = try #require(try context.fetch(FetchDescriptor<SegmentRecord>()).first)
        segment.updateText("Pies śpi.")
        try context.save()
        #expect(try await search("kot", in: container).sessionIDs.isEmpty)
        let corrected = try await search("pies", in: container)
        #expect(excerpt(corrected, session) == "Pies śpi.")

        context.delete(try #require(try context.fetch(FetchDescriptor<SessionRecord>()).first))
        try context.save()
        #expect(try await search("pies", in: container).sessionIDs.isEmpty)
    }

    /// PRD §10 (M3): searching 100 sessions takes under 300 ms.
    @Test func hundredSessionsTakeUnder300Milliseconds() async throws {
        let library = try TemporaryLibrary()
        defer { library.remove() }
        // 100 sessions × 300 stretches × 30 words; "dzisiaj" is in every stretch.
        let words = ["żółw", "idzie", "powoli", "przez", "łąkę", "spotkanie", "projekt", "ważne", "jutro", "książka"]
        do {
            let seeding = try library.open()
            for session in 0..<100 {
                let texts = (0..<300).map { stretch -> String in
                    let others = (1..<30).map { words[(session + stretch * 3 + $0) % words.count] }
                    return "dzisiaj " + others.joined(separator: " ")
                }
                try addSession(title: "Sesja \(session)", texts, to: seeding)
            }
        }

        // Opened again, so nothing is left in memory from the seeding.
        let container = try library.open()
        for (word, expectedCount) in [("dzisiaj", 100), ("wieloryb", 0)] {
            let clock = ContinuousClock()
            var times: [Duration] = []
            for _ in 0..<5 {
                let start = clock.now
                let results = try await search(word, in: container)
                times.append(clock.now - start)
                #expect(results.sessionIDs.count == expectedCount)
                #expect(results.excerpts.count == expectedCount)
            }
            let median = times.sorted()[2]
            #expect(median < .milliseconds(300), "\(word): \(times)")
        }
    }
}
