import Foundation
import SwiftData
import MowaCore

/// What a library search found.
struct LibrarySearchResults: Sendable {
    /// Every session with a match, in its title or in a stretch.
    var sessionIDs: Set<UUID> = []
    /// Highlighted excerpt of the first matching stretch. Sessions found only by
    /// their title have none.
    var excerpts: [UUID: AttributedString] = [:]
}

/// Accent-insensitive search over the titles and every stretch (FR-43), off the
/// main thread. All the words must be in the same stretch, or all in the title.
@ModelActor
actor LibrarySearch {
    /// Stretches loaded in the first round; each further round loads twice as many.
    private static let firstBatchSize = 500

    /// Runs one search with its own actor and context. A context made on the main
    /// thread would also work there, and a reused one could return old text.
    static func results(for query: SearchQuery, in container: ModelContainer) async throws -> LibrarySearchResults {
        let task = Task.detached(priority: .userInitiated) {
            try await LibrarySearch(modelContainer: container).search(query)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func search(_ query: SearchQuery) throws -> LibrarySearchResults {
        assert(!Thread.isMainThread, "The search must not block the main thread")
        guard let longestWord = query.longestWord else { return LibrarySearchResults() }

        var results = LibrarySearchResults()
        /// Sessions without a matching stretch so far.
        var remaining: Set<UUID> = []
        for session in try modelContext.fetch(FetchDescriptor<SessionRecord>()) {
            remaining.insert(session.id)
            if query.matches(CoreBridge.normalizeForSearch(session.title)) {
                results.sessionIDs.insert(session.id)
            }
        }

        // Only the first match of each session is needed, and loading every stretch
        // with a common word is slow. So the stretches are read in rounds, earliest
        // first, leaving out the sessions that already have their match.
        let highlightQuery = query.words.joined(separator: " ")
        var batchSize = Self.firstBatchSize
        var earliestStart = Int64.min
        while !remaining.isEmpty {
            try Task.checkCancellation()
            let batch = try stretches(
                containing: longestWord,
                from: earliestStart,
                excluding: Array(results.excerpts.keys),
                limit: batchSize
            )
            for stretch in batch where remaining.contains(stretch.sessionID) && query.matches(stretch.normalizedText) {
                remaining.remove(stretch.sessionID)
                results.sessionIDs.insert(stretch.sessionID)
                results.excerpts[stretch.sessionID] = SearchHighlight.snippet(of: stretch.text, query: highlightQuery)
            }
            guard batch.count == batchSize, let last = batch.last else { break }
            // Stretches of several sessions can start at the same sample, so the next
            // round starts at this one again. It always gets further: it is larger.
            earliestStart = last.startSample
            batchSize *= 2
        }
        return results
    }

    /// The earliest stretches that contain `word`; the database does the filtering.
    private func stretches(
        containing word: String,
        from earliestStart: Int64,
        excluding sessionIDs: [UUID],
        limit: Int
    ) throws -> [SegmentRecord] {
        var descriptor = FetchDescriptor<SegmentRecord>(
            predicate: #Predicate<SegmentRecord> {
                $0.startSample >= earliestStart
                    && $0.normalizedText.contains(word)
                    && !sessionIDs.contains($0.sessionID)
            },
            sortBy: [SortDescriptor(\.startSample)]
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor)
    }
}
