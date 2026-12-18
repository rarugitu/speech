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
                session.title = session.automaticTitle
            }
        }
        try save()
    }

    /// Marks a session finished. Deletes it instead if nothing was said, and
    /// returns false in that case.
    @discardableResult
    func finishSession(_ id: UUID, recordedSeconds: Double?) throws -> Bool {
        let session = try fetchSession(id)
        if session.segments.isEmpty {
            modelContext.delete(session)
            try save()
            return false
        }
        if let recordedSeconds {
            session.durationSeconds = max(session.durationSeconds, recordedSeconds)
        }
        session.isComplete = true
        try save()
        return true
    }

    /// This context lives as long as the app. A change that couldn't be saved must not
    /// be saved later with another session: by then the user may have corrected or
    /// deleted this one.
    private func save() throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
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
