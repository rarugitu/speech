import Testing
import Foundation
import SwiftData
import UniformTypeIdentifiers
import MowaCore
@testable import Mowa

@MainActor
@Suite("Export and sharing (FR-44, FR-47)")
struct ExportTests {
    private let container = PersistenceStack.makeContainer(inMemory: true)
    private let start = Date(timeIntervalSince1970: 1_781_000_000)

    @discardableResult
    private func addSession(_ title: String, texts: [String], complete: Bool = true) throws -> SessionRecord {
        let context = container.mainContext
        let session = SessionRecord(startedAt: start)
        session.title = title
        session.isComplete = complete
        context.insert(session)
        for (index, text) in texts.enumerated() {
            let second = Int64(AudioSpec.sampleRate)
            let segment = SegmentRecord(ConfirmedSegment(
                sessionID: session.id,
                startSample: Int64(index) * 10 * second,
                endSample: Int64(index + 1) * 10 * second,
                text: text,
                spokenAt: start
            ))
            context.insert(segment)
            segment.session = session
        }
        try context.save()
        return session
    }

    @Test func exportsEverySessionWithTextUnderItsOwnName() async throws {
        try addSession("Spotkanie", texts: ["Pierwsze."])
        try addSession("Spotkanie", texts: ["Drugie."])
        try addSession("Bez słów", texts: [])
        try addSession("Przerwana", texts: ["Trzecie."], complete: false)

        let export = try await LibraryExporter.exportAll(from: container, includeTimestamps: true)
        #expect(export.files.count == 3)
        #expect(Set(export.files.keys.map { $0.lowercased() }).count == 3)
        #expect(export.files.keys.allSatisfy { $0.hasSuffix(".md") })
        for text in ["Pierwsze.", "Drugie.", "Trzecie."] {
            #expect(export.files.values.filter { $0.contains(text) }.count == 1)
        }
        #expect(export.folderName.hasPrefix("Mowa "))
    }

    @Test func exportsCorrectedText() async throws {
        let session = try addSession("Zwierzęta", texts: ["Żuk idzie."])
        session.segments.first?.updateText("Żółw idzie.")
        try container.mainContext.save()

        let export = try await LibraryExporter.exportAll(from: container, includeTimestamps: true)
        let contents = try #require(export.files.values.first)
        #expect(contents.contains("Żółw idzie."))
        #expect(!contents.contains("Żuk"))
    }

    @Test func timestampsFollowTheSetting() async throws {
        try addSession("Spotkanie", texts: ["Raz.", "Dwa."])
        let with = try await LibraryExporter.exportAll(from: container, includeTimestamps: true)
        let without = try await LibraryExporter.exportAll(from: container, includeTimestamps: false)
        let stamped = try #require(with.files.values.first)
        let plain = try #require(without.files.values.first)
        #expect(stamped.contains("00:00:10"))
        #expect(!plain.contains("00:00:10"))
    }

    @Test func folderHoldsOneFilePerSession() throws {
        let document = ExportFolderDocument(export: LibraryExport(
            folderName: "Mowa 2026-12-18 14.03",
            files: ["a.md": "Żółw", "b.md": "Łódź"]
        ))
        let folder = document.makeFolder()
        #expect(folder.isDirectory)
        #expect(folder.preferredFilename == "Mowa 2026-12-18 14.03")
        let files = try #require(folder.fileWrappers)
        #expect(Set(files.keys) == ["a.md", "b.md"])
        #expect(files["a.md"]?.regularFileContents == Data("Żółw".utf8))
    }

    @Test func appFolderKeepsEveryExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "BackupTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let export = LibraryExport(folderName: "Mowa 2026-12-18 14.03", files: ["a.md": "Żółw", "b.md": "Łódź"])

        let first = try await BackupFolder.save(export, in: directory)
        let second = try await BackupFolder.save(export, in: directory)
        #expect(first.lastPathComponent == "Mowa 2026-12-18 14.03")
        #expect(second.lastPathComponent == "Mowa 2026-12-18 14.03 (2)")
        for folder in [first, second] {
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.md", "b.md"])
            #expect(try String(contentsOf: folder.appending(path: "a.md"), encoding: .utf8) == "Żółw")
        }
    }

    @Test func sharedFileHasTheChosenFormatAndOldCopiesAreRemoved() async throws {
        let session = try addSession("Spotkanie", texts: ["Żółw idzie."])
        TranscriptFile.removeCopies()
        defer { TranscriptFile.removeCopies() }

        for (format, fileExtension) in [(ShareFormat.markdown, "md"), (.plainText, "txt")] {
            let file = TranscriptFile(
                container: container, sessionID: session.id, format: format, includeTimestamps: false, onError: { _ in }
            )
            let url = try await file.write()
            #expect(url.lastPathComponent.hasSuffix(" Spotkanie.\(fileExtension)"))
            #expect(try String(contentsOf: url, encoding: .utf8)
                == CoreBridge.exportText(for: session, format: format, includeTimestamps: false))
        }
        func copyCount() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: TranscriptFile.directory.path).count
        }
        #expect(try copyCount() == 2)

        // A new copy may still be read by the app it was shared to.
        TranscriptFile.removeOldCopies()
        #expect(try copyCount() == 2)
        TranscriptFile.removeOldCopies(now: Date.now.addingTimeInterval(TranscriptFile.copyLifetime + 1))
        #expect(try copyCount() == 0)

        TranscriptFile.removeCopies()
        #expect(!FileManager.default.fileExists(atPath: TranscriptFile.directory.path))
    }

    @Test func markdownTypeIsKnown() {
        #expect(!UTType.markdownText.isDynamic)
        #expect(UTType.markdownText.tags[.filenameExtension]?.contains("md") == true)
    }
}
