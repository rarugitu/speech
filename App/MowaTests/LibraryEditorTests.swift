import Testing
import Foundation
import SwiftData
import MowaCore
@testable import Mowa

/// Each test gets its own audio buffer and, unless it needs one on disk, its own
/// in-memory library.
@MainActor
@Suite("Library editing (FR-41, FR-45, FR-46)")
final class LibraryEditorTests {
    private let folder: URL
    private let buffer: AudioBufferStore
    private let container = PersistenceStack.makeContainer(inMemory: true)
    /// Sessions can't be read once their context is gone.
    private var contexts: [ModelContext] = []

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "LibraryEditorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        buffer = AudioBufferStore(rootDirectory: folder.appending(path: "Audio", directoryHint: .isDirectory))
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeEditor(_ container: ModelContainer? = nil) -> LibraryEditor {
        LibraryEditor(controller: SessionController(container: container ?? self.container, buffer: buffer))
    }

    private func stretch(_ index: Int64, _ text: String, of session: UUID) -> ConfirmedSegment {
        let length = Int64(10 * AudioSpec.sampleRate)
        return ConfirmedSegment(
            sessionID: session, startSample: index * length, endSample: (index + 1) * length, text: text, spokenAt: .now
        )
    }

    /// Writes a finished session the way the recorder does.
    private func record(_ texts: [String], to container: ModelContainer? = nil) async throws -> UUID {
        let container = container ?? self.container
        let context = ModelContext(container)
        let session = SessionRecord(startedAt: .now)
        let id = session.id
        context.insert(session)
        try context.save()
        let sink = SwiftDataTranscriptSink(modelContainer: container)
        for (index, text) in texts.enumerated() {
            try await sink.append(stretch(Int64(index), text, of: id))
        }
        _ = try await sink.finishSession(id, recordedSeconds: nil)
        return id
    }

    /// What is saved, read in a new context.
    private func saved(_ id: UUID, in container: ModelContainer? = nil) throws -> SessionRecord? {
        let context = ModelContext(container ?? self.container)
        contexts.append(context)
        return try session(id, in: context)
    }

    private func session(_ id: UUID, in context: ModelContext) throws -> SessionRecord? {
        try context.fetch(FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })).first
    }

    private func segmentID(_ index: Int, of id: UUID) throws -> PersistentIdentifier {
        try #require(try saved(id)).orderedSegments[index].persistentModelID
    }

    private func audioFolderExists(_ id: UUID) throws -> Bool {
        try buffer.pendingSessionIDs().contains(id)
    }

    // MARK: - Correcting and renaming

    @Test func correctionUpdatesEverythingButTheOriginal() async throws {
        let id = try await record(["Żuk idzie.", "Potem śpi."])
        try makeEditor().correct(segmentID(0, of: id), in: id, to: " Wielki żółw idzie. ")

        let session = try #require(try saved(id))
        let segment = session.orderedSegments[0]
        #expect(segment.text == "Wielki żółw idzie.")
        #expect(segment.originalText == "Żuk idzie.")
        #expect(segment.normalizedText == CoreBridge.normalizeForSearch("Wielki żółw idzie."))
        #expect(session.wordCount == 5)
        #expect(session.title == "Wielki żółw idzie. Potem śpi")
    }

    @Test func correctionKeepsTheUsersTitle() async throws {
        let id = try await record(["Żuk idzie."])
        let editor = makeEditor()
        try editor.rename(id, to: " Zwierzęta ")
        try editor.correct(segmentID(0, of: id), in: id, to: "Żółw idzie.")

        let session = try #require(try saved(id))
        #expect(session.title == "Zwierzęta")
        #expect(session.titleEdited)
    }

    @Test func emptyTitleBringsTheAutomaticOneBack() async throws {
        let id = try await record(["Żółw idzie."])
        let editor = makeEditor()
        try editor.rename(id, to: "Zwierzęta")
        try editor.rename(id, to: "  ")

        let session = try #require(try saved(id))
        #expect(session.title == "Żółw idzie")
        #expect(!session.titleEdited)
    }

    /// The views' context knew the session before the recorder added its text.
    @Test func editsStartFromWhatTheRecorderSavedAndReachTheViews() async throws {
        let context = container.mainContext
        let shown = SessionRecord(startedAt: .now)
        let id = shown.id
        context.insert(shown)
        try context.save()
        #expect(shown.segments.isEmpty)

        let sink = SwiftDataTranscriptSink(modelContainer: container)
        try await sink.append(stretch(0, "Żuk idzie.", of: id))
        try await sink.append(stretch(1, "Potem śpi.", of: id))
        _ = try await sink.finishSession(id, recordedSeconds: 20)
        try makeEditor().correct(segmentID(0, of: id), in: id, to: "Wielki żółw idzie.")

        let session = try #require(try saved(id))
        #expect(session.wordCount == 5)
        #expect(session.isComplete)
        #expect(session.durationSeconds == 20)

        // The object in the views' context follows, at the latest after a moment.
        for _ in 0..<100 where shown.title != session.title {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(shown.title == "Wielki żółw idzie. Potem śpi")
        #expect(shown.wordCount == 5)
        #expect(shown.orderedSegments.map(\.text) == ["Wielki żółw idzie.", "Potem śpi."])
    }

    // MARK: - Deleting

    @Test func deletingRemovesStretchesAndAudio() async throws {
        let id = try await record(["Żółw idzie.", "Potem śpi."])
        let other = try await record(["Kot śpi."])
        let editor = makeEditor()
        // Left behind after the launch, as when stopping a session fails.
        try buffer.append(sessionID: id, samples: [0.1, 0.2])
        try buffer.append(sessionID: other, samples: [0.1, 0.2])
        try editor.delete(id)

        #expect(try saved(id) == nil)
        let segments = try ModelContext(container).fetch(FetchDescriptor<SegmentRecord>())
        #expect(segments.map(\.sessionID) == [other])
        #expect(try !audioFolderExists(id))
        #expect(try audioFolderExists(other))
    }

    /// A library that can be read but not written makes every save fail.
    @Test func failedChangesKeepTheAudioAndWhatTheViewsShow() async throws {
        let store = folder.appending(path: "Test.store")
        func open(allowsSave: Bool) throws -> ModelContainer {
            let schema = PersistenceStack.schema
            return try ModelContainer(
                for: schema, configurations: [ModelConfiguration(schema: schema, url: store, allowsSave: allowsSave)]
            )
        }
        let id = try await record(["Żółw idzie."], to: open(allowsSave: true))

        let readOnly = try open(allowsSave: false)
        let shown = try #require(try session(id, in: readOnly.mainContext))
        let segment = try #require(shown.segments.first)
        let editor = makeEditor(readOnly)
        try buffer.append(sessionID: id, samples: [0.1, 0.2])

        #expect(throws: (any Error).self) { try editor.rename(id, to: "Inny") }
        #expect(throws: (any Error).self) { try editor.correct(segment.persistentModelID, in: id, to: "Kot.") }
        #expect(throws: (any Error).self) { try editor.delete(id) }

        #expect(shown.title == "Żółw idzie")
        #expect(!shown.titleEdited)
        #expect(segment.text == "Żółw idzie.")
        #expect(!shown.isDeleted)
        #expect(!readOnly.mainContext.hasChanges)
        #expect(try saved(id, in: readOnly) != nil)
        #expect(try audioFolderExists(id))
    }

    // MARK: - Busy sessions (C4)

    @Test func sessionWaitingForRecoveryCannotBeChanged() async throws {
        let waiting = try await record(["Żółw idzie."])
        let finished = try await record(["Kot śpi."])
        try buffer.append(sessionID: waiting, samples: [0.1, 0.2])
        // Like at launch: the engines aren't loaded yet.
        let controller = SessionController(container: container, buffer: buffer)
        let editor = LibraryEditor(controller: controller)
        let stretchID = try segmentID(0, of: waiting)

        #expect(controller.isBusy(waiting))
        #expect(!controller.isBusy(finished))
        #expect(throws: LibraryEditorError.sessionBusy) { try editor.rename(waiting, to: "Inny") }
        #expect(throws: LibraryEditorError.sessionBusy) { try editor.correct(stretchID, in: waiting, to: "Kot.") }
        #expect(throws: LibraryEditorError.sessionBusy) { try editor.delete(waiting) }
        #expect(try saved(waiting)?.title == "Żółw idzie")
        #expect(try saved(waiting)?.orderedSegments.map(\.text) == ["Żółw idzie."])
        #expect(try audioFolderExists(waiting))
        try editor.rename(finished, to: "Kot")
    }

    @Test func sessionIsFreeWhenRecoveryCannotRun() async throws {
        let id = try await record(["Żółw idzie."])
        try buffer.append(sessionID: id, samples: [0.1, 0.2])
        let controller = SessionController(container: container, buffer: buffer)
        #expect(controller.isBusy(id))

        // The engines didn't load. The audio stays for the next launch.
        await controller.recoverInterruptedSessions()
        #expect(!controller.isBusy(id))
        #expect(try audioFolderExists(id))

        try LibraryEditor(controller: controller).delete(id)
        #expect(try saved(id) == nil)
        #expect(try !audioFolderExists(id))
    }
}
