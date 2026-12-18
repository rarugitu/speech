import CoreTransferable
import Foundation
import SwiftData
import UniformTypeIdentifiers

extension UTType {
    /// Declared in project.yml too, in case iOS doesn't know the type itself.
    static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

/// A session shared as a `.md` or `.txt` file (FR-44). It holds only the session's ID:
/// the text is read and written to a file when the user picks where to share it.
struct TranscriptFile: Transferable {
    let container: ModelContainer
    let sessionID: UUID
    let format: ShareFormat
    let includeTimestamps: Bool
    /// The share sheet doesn't explain why a file failed, so the view does.
    let onError: @MainActor @Sendable (String) -> Void

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .markdownText) { (file: TranscriptFile) in
            try await file.send()
        }
        .exportingCondition { $0.format == .markdown }
        FileRepresentation(exportedContentType: .plainText) { (file: TranscriptFile) in
            try await file.send()
        }
        .exportingCondition { $0.format == .plainText }
    }

    private func send() async throws -> SentTransferredFile {
        do {
            // The receiver gets a copy, so ours can be deleted later.
            return SentTransferredFile(try await write())
        } catch {
            if !(error is CancellationError) {
                await onError("Nie udało się przygotować pliku: \(error.localizedDescription)")
            }
            throw error
        }
    }

    // MARK: - Temporary copies (NFR-7)

    static let directory = URL.temporaryDirectory.appending(path: "SharedTranscripts", directoryHint: .isDirectory)

    /// Sharing the same session again replaces its file. The session view deletes the
    /// whole folder when it opens and closes, so copies don't pile up.
    func write() async throws -> URL {
        let export = try await LibraryExporter.exportSession(
            sessionID, from: container, format: format, includeTimestamps: includeTimestamps
        )
        try FileManager.default.createDirectory(
            at: Self.directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let url = Self.directory.appending(path: export.fileName, directoryHint: .notDirectory)
        try Data(export.contents.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    static func removeCopies() {
        try? FileManager.default.removeItem(at: directory)
    }
}
