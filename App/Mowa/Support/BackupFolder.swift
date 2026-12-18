import Foundation

/// The app's own folder in Files: "Na moim iPhonie" → Mowa → Kopie zapasowe (FR-47).
/// Files shows the app's Documents folder (UIFileSharingEnabled in project.yml), so
/// nothing else may be stored there. iOS deletes it together with the app.
enum BackupFolder {
    static let directory = URL.documentsDirectory.appending(path: "Kopie zapasowe", directoryHint: .isDirectory)

    /// Called at launch: Files may hide the app's folder while it is empty.
    static func create(at directory: URL = directory) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
    }

    /// Writes one export off the main thread and returns its folder. An earlier export
    /// is never replaced: a second one in the same minute gets " (2)".
    static func save(_ export: LibraryExport, in directory: URL = directory) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try create(at: directory)
            var folder = directory.appending(path: export.folderName, directoryHint: .isDirectory)
            var number = 2
            while FileManager.default.fileExists(atPath: folder.path) {
                folder = directory.appending(path: "\(export.folderName) (\(number))", directoryHint: .isDirectory)
                number += 1
            }
            do {
                try create(at: folder)
                for (name, contents) in export.files {
                    try Data(contents.utf8).write(
                        to: folder.appending(path: name, directoryHint: .notDirectory),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                    )
                }
            } catch {
                // Half a backup would look like a whole one.
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return folder
        }.value
    }
}
