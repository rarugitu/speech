import XCTest
@testable import MowaCore

final class AudioBufferStoreTests: XCTestCase {
    func testRoundTripAcrossChunks() throws {
        let store = AudioBufferStore(rootDirectory: makeTempDir())
        let id = UUID()
        let audio = tone(2.5)
        try store.append(sessionID: id, samples: Array(audio[0..<10000]))
        try store.append(sessionID: id, samples: Array(audio[10000...]))
        XCTAssertEqual(try store.recordedSamples(sessionID: id), Int64(audio.count))
        let back = try store.read(sessionID: id, from: 12000, to: 30000)
        XCTAssertEqual(back.count, 18000)
        for i in 0..<back.count { XCTAssertEqual(back[i], audio[12000 + i], accuracy: 1.0 / 32767 + 1e-6) }
        let files = try FileManager.default.contentsOfDirectory(atPath: store.rootDirectory.appendingPathComponent(id.uuidString).path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".pcm") }.count, 3)
    }

    func testMarkConfirmedDeletesWholeChunksOnly() throws {
        let store = AudioBufferStore(rootDirectory: makeTempDir())
        let id = UUID()
        try store.append(sessionID: id, samples: tone(3))
        try store.markConfirmed(sessionID: id, through: 20000)
        let dir = store.rootDirectory.appendingPathComponent(id.uuidString)
        let pcm = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pcm") }.sorted()
        XCTAssertEqual(pcm, ["000000016000.pcm", "000000032000.pcm"])
        XCTAssertEqual(try store.confirmedThrough(sessionID: id), 20000)
        // Deleted range reads as silence; kept range is intact.
        XCTAssertEqual(try store.read(sessionID: id, from: 0, to: 10).allSatisfy { $0 == 0 }, true)
        XCTAssertEqual(try store.read(sessionID: id, from: 16000, to: 48000).count, 32000)
    }

    func testConfirmingEverythingThenAppendingAgain() throws {
        let store = AudioBufferStore(rootDirectory: makeTempDir())
        let id = UUID()
        try store.append(sessionID: id, samples: tone(1))
        try store.markConfirmed(sessionID: id, through: 16000)
        try store.append(sessionID: id, samples: tone(0.5))
        XCTAssertEqual(try store.recordedSamples(sessionID: id), 24000)
        XCTAssertEqual(try store.read(sessionID: id, from: 16000, to: 24000).count, 8000)
    }

    func testNewInstanceRebuildsStateFromDisk() throws {
        let root = makeTempDir()
        let id = UUID()
        do {
            let store = AudioBufferStore(rootDirectory: root)
            try store.append(sessionID: id, samples: tone(2.2))
            try store.markConfirmed(sessionID: id, through: 17000)
        } // "killed"
        let store2 = AudioBufferStore(rootDirectory: root)
        XCTAssertEqual(try store2.pendingSessionIDs(), [id])
        XCTAssertEqual(try store2.recordedSamples(sessionID: id), Int64(tone(2.2).count))
        XCTAssertEqual(try store2.confirmedThrough(sessionID: id), 17000)
        try store2.append(sessionID: id, samples: tone(0.1))
        XCTAssertEqual(try store2.recordedSamples(sessionID: id), Int64(tone(2.2).count + tone(0.1).count))
        try store2.removeSession(id)
        XCTAssertEqual(try store2.pendingSessionIDs(), [])
    }

    func testPrepareFileHookCalledForCreatedFiles() throws {
        final class Box: @unchecked Sendable { let lock = NSLock(); var urls: [URL] = [] }
        let box = Box()
        let store = AudioBufferStore(rootDirectory: makeTempDir().appendingPathComponent("buf")) { url in
            box.lock.lock(); box.urls.append(url); box.lock.unlock()
        }
        let id = UUID()
        try store.append(sessionID: id, samples: tone(1.5))
        try store.markConfirmed(sessionID: id, through: 100)
        let names = box.urls.map(\.lastPathComponent)
        XCTAssertTrue(names.contains("buf"))
        XCTAssertTrue(names.contains(id.uuidString))
        XCTAssertTrue(names.contains("000000000000.pcm"))
        XCTAssertTrue(names.contains("000000016000.pcm"))
        XCTAssertTrue(names.contains("confirmed"))
    }
}
