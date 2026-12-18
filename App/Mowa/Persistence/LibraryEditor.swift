import Foundation
import SwiftData

enum LibraryEditorError: LocalizedError, Equatable {
    case sessionBusy
    case stretchNotFound

    var errorDescription: String? {
        switch self {
        case .sessionBusy: "Sesja jest nagrywana lub odzyskiwana. Spróbuj po jej zakończeniu."
        case .stretchNotFound: "Nie znaleziono tego fragmentu w bazie transkrypcji."
        }
    }
}

/// The only place that renames, corrects and deletes sessions (FR-41, FR-45, FR-46).
///
/// Every change gets a new context. It reads what the recorder saved last, while the
/// views' context may still hold older values. A failed change is thrown away with
/// its context, so the objects shown in the views never hold unsaved values.
@MainActor
struct LibraryEditor {
    /// Shown next to the actions that are off while a session is busy.
    static let busyHint = "Dostępne po zakończeniu sesji"

    let controller: SessionController

    /// An empty title brings the automatic one back.
    func rename(_ sessionID: UUID, to newTitle: String) throws {
        try change(sessionID) { session, _ in
            let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            session.titleEdited = !trimmed.isEmpty
            session.title = trimmed.isEmpty ? session.automaticTitle : trimmed
        }
    }

    /// Corrects one stretch; its original text is kept.
    func correct(_ segmentID: PersistentIdentifier, in sessionID: UUID, to newText: String) throws {
        try change(sessionID) { session, _ in
            guard let segment = session.segments.first(where: { $0.persistentModelID == segmentID }) else {
                throw LibraryEditorError.stretchNotFound
            }
            segment.updateText(newText.trimmingCharacters(in: .whitespacesAndNewlines))
            session.recountWords()
            if !session.titleEdited { session.title = session.automaticTitle }
        }
    }

    /// Deletes the session with its stretches, then its leftover audio. In this order
    /// a failed delete keeps the audio, which can still be transcribed.
    func delete(_ sessionID: UUID) throws {
        try change(sessionID) { session, context in
            context.delete(session)
        }
        controller.removeLeftoverAudio(of: sessionID)
    }

    /// Checks `isBusy` at the moment of saving: the session may have become busy after
    /// the editor was opened. Nothing here waits, so it can't change before the save.
    private func change(_ sessionID: UUID, _ apply: (SessionRecord, ModelContext) throws -> Void) throws {
        guard !controller.isBusy(sessionID) else { throw LibraryEditorError.sessionBusy }
        let context = ModelContext(controller.container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == sessionID })
        descriptor.fetchLimit = 1
        descriptor.relationshipKeyPathsForPrefetching = [\.segments]
        guard let session = try context.fetch(descriptor).first else {
            throw TranscriptSinkError.sessionNotFound(sessionID)
        }
        try apply(session, context)
        try context.save()
    }
}
