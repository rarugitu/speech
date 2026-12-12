import Foundation
import SwiftData

enum PersistenceStack {
    static let schema = Schema([SessionRecord.self, SegmentRecord.self])

    /// The transcript database lives in Application Support/Transcripts with data
    /// protection "until first unlock", so saving keeps working while the phone
    /// is locked (NFR-7). New files inherit the directory's protection class.
    static func makeContainer(inMemory: Bool = false) -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            configuration = ModelConfiguration(schema: schema, url: storeDirectory().appending(path: "Mowa.store"))
        }
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Nie można otworzyć bazy transkrypcji: \(error)")
        }
    }

    static func storeDirectory() -> URL {
        let directory = URL.applicationSupportDirectory.appending(path: "Transcripts", directoryHint: .isDirectory)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: protection)
        try? FileManager.default.setAttributes(protection, ofItemAtPath: directory.path)
        return directory
    }
}
