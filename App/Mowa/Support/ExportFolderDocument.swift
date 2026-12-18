import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The folder with all exported sessions, written by `.fileExporter` (FR-47). The
/// contents stay in memory, so the app itself writes no temporary copies.
struct ExportFolderDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.folder]

    let export: LibraryExport

    init(export: LibraryExport) {
        self.export = export
    }

    /// Required by the protocol. The app only writes these folders.
    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.featureUnsupported)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        makeFolder()
    }

    func makeFolder() -> FileWrapper {
        let folder = FileWrapper(directoryWithFileWrappers: export.files.mapValues { contents in
            FileWrapper(regularFileWithContents: Data(contents.utf8))
        })
        folder.preferredFilename = export.folderName
        return folder
    }
}
