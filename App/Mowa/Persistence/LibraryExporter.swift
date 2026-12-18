import Foundation
import SwiftData
import MowaCore

/// All sessions ready to be written to a folder: file names with their contents (FR-47).
struct LibraryExport: Sendable, Equatable {
    var folderName: String
    var files: [String: String]
}

/// One session ready to be shared as a file (FR-44).
struct SessionExport: Sendable, Equatable {
    var fileName: String
    var contents: String
}

/// Reads sessions for exporting, in its own context and off the main thread. Only
/// plain values leave the actor. A running or interrupted session is exported with
/// the text saved so far.
@ModelActor
actor LibraryExporter {
    /// One Markdown file per session that has text, oldest first.
    static func exportAll(from container: ModelContainer, includeTimestamps: Bool) async throws -> LibraryExport {
        // Detached, so the actor and its context are also created off the main thread.
        try await Task.detached(priority: .userInitiated) {
            try await LibraryExporter(modelContainer: container).allSessions(includeTimestamps: includeTimestamps)
        }.value
    }

    static func exportSession(
        _ id: UUID, from container: ModelContainer, format: ShareFormat, includeTimestamps: Bool
    ) async throws -> SessionExport {
        try await Task.detached(priority: .userInitiated) {
            try await LibraryExporter(modelContainer: container)
                .session(id, format: format, includeTimestamps: includeTimestamps)
        }.value
    }

    private func allSessions(includeTimestamps: Bool) throws -> LibraryExport {
        var descriptor = FetchDescriptor<SessionRecord>(sortBy: [SortDescriptor(\.startedAt)])
        descriptor.relationshipKeyPathsForPrefetching = [\.segments]

        // One namer for the whole export keeps the names unique.
        var namer = ExportFileNamer()
        var files: [String: String] = [:]
        for session in try modelContext.fetch(descriptor) where Self.hasText(session) {
            let name = namer.fileName(title: session.displayTitle, startedAt: session.startedAt, format: .markdown)
            files[name] = CoreBridge.exportText(for: session, format: .markdown, includeTimestamps: includeTimestamps)
        }
        return LibraryExport(folderName: ExportFileNamer.folderName(for: .now), files: files)
    }

    private func session(_ id: UUID, format: ShareFormat, includeTimestamps: Bool) throws -> SessionExport {
        var descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let session = try modelContext.fetch(descriptor).first else {
            throw TranscriptSinkError.sessionNotFound(id)
        }
        let coreFormat: ExportFormat = switch format {
        case .plainText: .plainText
        case .markdown: .markdown
        }
        var namer = ExportFileNamer()
        return SessionExport(
            fileName: namer.fileName(title: session.displayTitle, startedAt: session.startedAt, format: coreFormat),
            contents: CoreBridge.exportText(for: session, format: format, includeTimestamps: includeTimestamps)
        )
    }

    private static func hasText(_ session: SessionRecord) -> Bool {
        session.segments.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
