import XCTest
@testable import MowaCore

final class PipelineTests: XCTestCase {
    private func makePipeline(_ source: any AudioSource, recognizer: FakeRecognizer = FakeRecognizer(), root: URL = makeTempDir())
        -> (DictationPipeline, MemorySink, AudioBufferStore, UUID) {
        let sink = MemorySink()
        let store = AudioBufferStore(rootDirectory: root)
        let id = UUID()
        let p = DictationPipeline(sessionID: id, startedAt: Date(), source: source, vad: FakeVAD(),
                                  recognizer: recognizer, buffer: store, sink: sink)
        return (p, sink, store, id)
    }

    func testEndToEndProducesSegmentsAndDeletesAudio() async throws {
        let audio = silence(1) + tone(2) + silence(1.5) + tone(1) + silence(1)
        let source = ScriptedSource([[.samples(audio)]])
        let (p, sink, store, id) = makePipeline(source)
        try await p.start()
        try await p.stop()
        let segs = await sink.segments
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(Double(segs[0].startSample), 16000 - 3200, accuracy: 600)
        XCTAssertEqual(Double(segs[0].endSample), 48000 + 3200, accuracy: 600)
        XCTAssertEqual(Double(segs[1].startSample), 72000 - 3200, accuracy: 600)
        XCTAssertTrue(segs.allSatisfy { $0.text.hasPrefix("n") && $0.sessionID == id })
        XCTAssertEqual(try store.pendingSessionIDs(), [])
        let final = await p.currentStatus
        XCTAssertEqual(final.state, .finished)
        XCTAssertEqual(final.backlogSeconds, 0)
    }

    /// "Zakończ" tapped while the microphone is still opening must not leave it on.
    func testStopWhileMicrophoneOpensEndsTheSession() async throws {
        for gatedStart in [1, 2] {  // 1: start(), 2: resume()
            let script: [AudioSourceEvent] = [.samples(silence(0.5) + tone(1))]
            let source = GatedSource(ScriptedSource([script, script]), gatedStart: gatedStart)
            let (p, sink, store, _) = makePipeline(source)
            if gatedStart == 2 {
                try await p.start()
                await p.pause()
            }
            let opening = Task { gatedStart == 1 ? try await p.start() : try await p.resume() }
            let waiting = await waitUntil { await source.isWaiting }
            XCTAssertTrue(waiting)
            let stopping = Task { try await p.stop() }
            try await Task.sleep(nanoseconds: 50_000_000)  // lets stop() get in first
            await source.open()
            try await opening.value
            try await stopping.value

            let state = await p.currentStatus.state
            let isCapturing = await source.isCapturing
            let segments = await sink.segments
            XCTAssertEqual(state, .finished)
            XCTAssertFalse(isCapturing)
            XCTAssertEqual(segments.count, gatedStart)
            XCTAssertEqual(try store.pendingSessionIDs(), [])
        }
    }

    func testSpeechRunningIntoStopIsFlushed() async throws {
        let source = ScriptedSource([[.samples(silence(0.5) + tone(2))]])
        let (p, sink, _, _) = makePipeline(source)
        try await p.start()
        try await p.stop()
        let segs = await sink.segments
        XCTAssertEqual(segs.count, 1)
        XCTAssertEqual(segs[0].endSample, Int64(silence(0.5).count + tone(2).count))
    }

    func testSlowRecognizerBuildsBacklogButRecordingContinues() async throws {
        var audio: [Float] = []
        for _ in 0..<5 { audio += tone(1) + silence(1) }
        let source = ScriptedSource([[.samples(audio)]])
        let recognizer = FakeRecognizer(delayMilliseconds: 150)
        let (p, sink, _, _) = makePipeline(source, recognizer: recognizer)
        let updates = await p.statusUpdates()
        let collector = Task { () -> Double in
            var maxBacklog = 0.0
            for await s in updates { maxBacklog = max(maxBacklog, s.backlogSeconds) }
            return maxBacklog
        }
        try await p.start()
        // All audio is ingested long before 5 × 150 ms of recognition finishes.
        let ingested = await waitUntil { await p.currentStatus.recordedSeconds >= 10 }
        XCTAssertTrue(ingested)
        let backlogNow = await p.currentStatus.backlogSeconds
        XCTAssertGreaterThan(backlogNow, 0)
        try await p.stop()
        let maxBacklog = await collector.value
        XCTAssertGreaterThan(maxBacklog, 1)
        let count = await sink.segments.count
        XCTAssertEqual(count, 5)
    }

    func testInterruptionClosesStretch() async throws {
        let source = ScriptedSource([[.samples(tone(1)), .interruptionBegan, .interruptionEnded, .samples(tone(1) + silence(1))]])
        let (p, sink, _, _) = makePipeline(source)
        try await p.start()
        try await p.stop()
        let segs = await sink.segments
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0].endSample, 16000)
        XCTAssertGreaterThanOrEqual(segs[1].startSample, 16000)
    }

    func testPauseResumeContinuesTimeline() async throws {
        let source = ScriptedSource([[.samples(tone(1))], [.samples(tone(1) + silence(1))]])
        let (p, sink, _, _) = makePipeline(source)
        try await p.start()
        await p.pause()
        let paused = await p.currentStatus.state
        XCTAssertEqual(paused, .paused)
        try await p.resume()
        try await p.stop()
        XCTAssertEqual(source.startCount, 2)
        let segs = await sink.segments
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0].startSample, 0)
        XCTAssertEqual(segs[0].endSample, 16000)
        XCTAssertEqual(segs[1].startSample, 16000)
        let recorded = await p.currentStatus.recordedSeconds
        XCTAssertEqual(recorded, 3, accuracy: 0.01)
    }

    func testRecognizerRetriesOnceThenSkips() async throws {
        let audio = tone(1) + silence(1) + tone(1) + silence(1)
        // First stretch: fails twice (skipped). Second: succeeds.
        let recognizer = FakeRecognizer(failuresBeforeSuccess: 2)
        let (p, sink, store, _) = makePipeline(ScriptedSource([[.samples(audio)]]), recognizer: recognizer)
        try await p.start()
        try await p.stop()
        let count = await sink.segments.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(recognizer.calls, 3)
        XCTAssertEqual(try store.pendingSessionIDs(), [])
    }

    func testRecoverAfterKill() async throws {
        let root = makeTempDir()
        let audio = silence(0.5) + tone(1) + silence(1.5) + tone(1.5) // second stretch still open
        let source = ScriptedSource([[.samples(audio)]])
        let (p, sink, _, id) = makePipeline(source, root: root)
        try await p.start()
        let firstSaved = await waitUntil { await sink.segments.count == 1 }
        XCTAssertTrue(firstSaved)
        _ = await waitUntil { await p.currentStatus.recordedSeconds >= 4.5 }
        // Simulated kill: the pipeline is abandoned, never stopped.
        let firstEnd = await sink.segments[0].endSample

        let store2 = AudioBufferStore(rootDirectory: root)
        XCTAssertEqual(try store2.pendingSessionIDs(), [id])
        XCTAssertGreaterThanOrEqual(try store2.confirmedThrough(sessionID: id), firstEnd)
        let sink2 = MemorySink()
        try await DictationPipeline.recover(sessionID: id, startedAt: Date(), vad: FakeVAD(),
                                            recognizer: FakeRecognizer(), buffer: store2, sink: sink2)
        let recovered = await sink2.segments
        XCTAssertEqual(recovered.count, 1)
        XCTAssertGreaterThanOrEqual(recovered[0].startSample, firstEnd)
        XCTAssertEqual(recovered[0].endSample, Int64(audio.count))
        XCTAssertEqual(try store2.pendingSessionIDs(), [])
        _ = p // keep alive until here
    }

    func testLongSilenceIsDiscardedFromDisk() async throws {
        let root = makeTempDir()
        let source = ScriptedSource([[.samples(tone(1) + silence(10))]])
        let (p, sink, store, id) = makePipeline(source, root: root)
        try await p.start()
        _ = await waitUntil { await p.currentStatus.recordedSeconds >= 11 }
        _ = await waitUntil { await sink.segments.count == 1 }
        _ = await waitUntil { (try? store.confirmedThrough(sessionID: id)) ?? 0 > 8 * 16000 }
        let dir = root.appendingPathComponent(id.uuidString)
        let pcm = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pcm") }
        XCTAssertLessThanOrEqual(pcm.count, 3, "only the last seconds of silence stay on disk")
        try await p.stop()
    }
}
