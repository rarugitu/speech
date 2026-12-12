import Foundation
import SwiftData
import MowaCore

enum TranscriptSinkError: LocalizedError {
    case sessionNotFound(UUID)

    var errorDescription: String? {
        switch self {
        case .sessionNotFound: "Nie znaleziono sesji w bazie transkrypcji."
        }
    }
}

/// Writes confirmed stretches to SwiftData. During a session this actor is the
/// only writer of the session record, which avoids conflicts with the UI context.
@ModelActor
actor SwiftDataTranscriptSink: TranscriptSink {
    /// Saves the segment durably before returning: the pipeline deletes the
    /// matching audio right after (D4, FR-40).
    func append(_ segment: ConfirmedSegment) async throws {
        let session = try fetchSession(segment.sessionID)
        session.durationSeconds = max(session.durationSeconds, segment.endSeconds)

        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            let record = SegmentRecord(segment)
            record.updateText(text)
            record.originalText = text
            modelContext.insert(record)
            record.session = session
            session.wordCount += CoreBridge.wordCount(text)
            if !session.titleEdited, session.wordCount - CoreBridge.wordCount(text) < CoreBridge.titleWordTarget {
                let joined = session.orderedSegments.map(\.text).joined(separator: " ")
                session.title = CoreBridge.title(fromFirstWords: joined)
            }
        }
        try modelContext.save()
    }

    /// Marks a session finished. Deletes it instead if nothing was said, and
    /// returns false in that case.
    @discardableResult
    func finishSession(_ id: UUID, recordedSeconds: Double?) throws -> Bool {
        let session = try fetchSession(id)
        if session.segments.isEmpty {
            modelContext.delete(session)
            try modelContext.save()
            return false
        }
        if let recordedSeconds {
            session.durationSeconds = max(session.durationSeconds, recordedSeconds)
        }
        session.isComplete = true
        try modelContext.save()
        return true
    }

    private func fetchSession(_ id: UUID) throws -> SessionRecord {
        var descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let session = try modelContext.fetch(descriptor).first else {
            throw TranscriptSinkError.sessionNotFound(id)
        }
        return session
    }
}
