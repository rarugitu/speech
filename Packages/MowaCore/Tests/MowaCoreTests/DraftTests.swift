import XCTest
@testable import MowaCore

/// Microphone-like source the test feeds over time.
final class LiveSource: AudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation?

    func start() async throws -> AsyncThrowingStream<AudioSourceEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioSourceEvent, Error>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func stop() async {
        let c = lock.withLock { () -> AsyncThrowingStream<AudioSourceEvent, Error>.Continuation? in
            let c = continuation
            continuation = nil
            return c
        }
        c?.finish()
    }

    /// Delivers `samples` in 100 ms pieces, `pause` seconds apart (real time if 0.1).
    func push(_ samples: [Float], pause: Double = 0.01) async {
        var i = 0
        while i < samples.count {
            let n = min(1600, samples.count - i)
            let piece = Array(samples[i..<(i + n)])
            _ = lock.withLock { continuation?.yield(.samples(piece)) }
            i += n
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
        }
    }
}

/// Collects every draft snapshot the pipeline publishes.
final class DraftCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshots: [DraftSnapshot] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<DraftSnapshot>) {
        task = Task { [weak self] in
            for await snapshot in stream { self?.add(snapshot) }
        }
    }

    private func add(_ s: DraftSnapshot) { lock.withLock { _snapshots.append(s) } }
    var snapshots: [DraftSnapshot] { lock.withLock { _snapshots } }
    var latest: DraftSnapshot? { snapshots.last }
}

/// Sink whose `append` waits until the test releases it.
actor GatedSink: TranscriptSink {
    private(set) var segments: [ConfirmedSegment] = []
    private var released = false
    func release() { released = true }
    func append(_ segment: ConfirmedSegment) async throws {
        while !released { try? await Task.sleep(nanoseconds: 5_000_000) }
        segments.append(segment)
    }
}

final class DraftTests: XCTestCase {
    private func makePipeline(
        source: LiveSource,
        recognizer: FakeRecognizer = FakeRecognizer(),
        sink: any TranscriptSink = MemorySink(),
        scale: Double = 0.02
    ) async -> (DictationPipeline, AudioBufferStore) {
        let store = AudioBufferStore(rootDirectory: makeTempDir())
        let p = DictationPipeline(sessionID: UUID(), startedAt: Date(), source: source, vad: FakeVAD(),
                                  recognizer: recognizer, buffer: store, sink: sink)
        await p.setDraftIntervalScaleForTests(scale)
        return (p, store)
    }

    func testDraftsAppearWhileSpeakingAndCoverOpenStretch() async throws {
        let source = LiveSource()
        let (p, _) = await makePipeline(source: source)
        let drafts = DraftCollector(await p.draftUpdates())
        await p.setDraftMode(.normal)
        try await p.start()
        await source.push(silence(0.5))
        await source.push(tone(1.5))

        let appeared = await waitUntil { drafts.latest?.items.contains(where: { $0.isOpen }) == true }
        XCTAssertTrue(appeared)
        let item = try XCTUnwrap(drafts.snapshots.last(where: { $0.items.contains(where: \.isOpen) })?.items.first(where: \.isOpen))
        // Stretch starts at 0.5 s minus 0.2 s pre-roll.
        XCTAssertEqual(Double(item.startSample), 8000 - 3200, accuracy: 600)
        XCTAssertGreaterThan(item.endSample, item.startSample)
        // FakeRecognizer echoes the sample count: the draft covers exactly [start, upTo).
        XCTAssertEqual(item.text, "n\(item.endSample - item.startSample)")

        try await p.stop()
        let m = await p.metricsSnapshot()
        XCTAssertGreaterThan(m.draftRuns, 0)
        XCTAssertNotNil(m.draftLatencyP50)
        XCTAssertNotNil(m.draftLatencyP90)
        XCTAssertNotNil(m.finalLatencyP50)
        XCTAssertNotNil(m.realTimeFactor)
        XCTAssertEqual(m.finalRuns, 1)
        XCTAssertEqual(drafts.latest, .empty)
    }

    /// Continuous speech is cut at the length limit; those cuts are counted but not timed,
    /// because NFR-1 measures from a pause (2026-12-17: p90 1.95 s in continuous speech).
    func testStretchesCutAtMaxLengthAreNotTimed() async throws {
        let source = LiveSource()
        let store = AudioBufferStore(rootDirectory: makeTempDir())
        let config = SegmenterConfig(maxStretch: 2, cutSearchWindow: 0.5)
        let p = DictationPipeline(sessionID: UUID(), startedAt: Date(), source: source, vad: FakeVAD(),
                                  recognizer: FakeRecognizer(), buffer: store, sink: MemorySink(),
                                  config: config)
        try await p.start()
        await source.push(tone(5))
        await source.push(silence(1.5))

        let paused = await waitUntil { await p.metricsSnapshot().stretchesEndedByPause == 1 }
        XCTAssertTrue(paused)
        _ = await waitUntil { await p.currentStatus.backlogSeconds == 0 }
        try await p.stop()

        let m = await p.metricsSnapshot()
        XCTAssertGreaterThanOrEqual(m.stretchesCutAtMaxLength, 2)
        XCTAssertEqual(m.stretchesEndedByPause, 1)
        XCTAssertEqual(m.finalRuns, m.stretchesCutAtMaxLength + 1)
        // Only the stretch that ended at the pause is timed.
        let timed = await p.finalLatencySampleCountForTests()
        XCTAssertEqual(timed, 1)
        XCTAssertNotNil(m.finalLatencyP90)
    }

    func testNoDraftsWhenOff() async throws {
        let source = LiveSource()
        let recognizer = FakeRecognizer()
        let (p, _) = await makePipeline(source: source, recognizer: recognizer)
        try await p.start()
        await source.push(tone(1.5))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(recognizer.calls, 0)
        try await p.stop()
        let m = await p.metricsSnapshot()
        XCTAssertEqual(m.draftRuns, 0)
        XCTAssertEqual(m.draftSkips, 0)
        XCTAssertEqual(recognizer.calls, 1) // only the final pass
    }

    func testClosedDraftStaysUntilFinalTextIsSaved() async throws {
        let source = LiveSource()
        let sink = GatedSink()
        let (p, _) = await makePipeline(source: source, sink: sink)
        let drafts = DraftCollector(await p.draftUpdates())
        await p.setDraftMode(.normal)
        try await p.start()
        await source.push(tone(1))
        let open = await waitUntil { drafts.latest?.items.contains(where: { $0.isOpen }) == true }
        XCTAssertTrue(open)

        // A pause closes the stretch; the sink holds the final text back.
        await source.push(silence(1.2))
        let closed = await waitUntil {
            guard let items = drafts.latest?.items else { return false }
            return items.count == 1 && items[0].isOpen == false
        }
        XCTAssertTrue(closed)
        let closedItem = try XCTUnwrap(drafts.latest?.items.first)
        XCTAssertEqual(closedItem.startSample, 0)
        XCTAssertEqual(Double(closedItem.endSample), 16000, accuracy: 13000) // stretch end, ≥ 1 s

        await sink.release()
        let gone = await waitUntil { drafts.latest?.items.isEmpty == true }
        XCTAssertTrue(gone)
        let saved = await sink.segments.count
        XCTAssertEqual(saved, 1)
        try await p.stop()
    }

    func testDraftsSkippedWhileFinalPassHasBacklog() async throws {
        let source = LiveSource()
        let recognizer = FakeRecognizer(delayMilliseconds: 300)
        let (p, _) = await makePipeline(source: source, recognizer: recognizer, scale: 0.02)
        await p.setDraftMode(.normal)
        try await p.start()
        // First stretch closes, its slow final pass runs while the next stretch is spoken.
        await source.push(tone(0.6) + silence(1.0), pause: 0.001)
        let pushStart = Date()
        await source.push(tone(1.0), pause: 0.02)
        let ingested = await waitUntil(timeout: 2) { await p.currentStatus.recordedSeconds >= 2.55 }
        XCTAssertTrue(ingested, "recording must not wait for recognition")
        XCTAssertLessThan(Date().timeIntervalSince(pushStart), 1.5)
        let skips = await p.metricsSnapshot().draftSkips
        XCTAssertGreaterThan(skips, 0)
        try await p.stop()
    }

    func testTurningDraftOffPublishesEmpty() async throws {
        let source = LiveSource()
        let (p, _) = await makePipeline(source: source)
        let drafts = DraftCollector(await p.draftUpdates())
        await p.setDraftMode(.normal)
        try await p.start()
        await source.push(tone(1.2))
        let shown = await waitUntil { drafts.latest?.items.isEmpty == false }
        XCTAssertTrue(shown)
        await p.setDraftMode(.off)
        let empty = await waitUntil { drafts.latest == .empty }
        XCTAssertTrue(empty)
        let runsAfterOff = await p.metricsSnapshot().draftRuns
        await source.push(tone(0.5))
        try? await Task.sleep(nanoseconds: 100_000_000)
        let runsLater = await p.metricsSnapshot().draftRuns
        XCTAssertEqual(runsAfterOff, runsLater)
        try await p.stop()
    }

    func testModeIntervals() {
        XCTAssertNil(DraftMode.off.interval)
        XCTAssertEqual(DraftMode.normal.interval, 0.75)
        XCTAssertEqual(DraftMode.reduced.interval, 1.5)
        XCTAssertEqual(DraftMode.minimal.interval, 3.0)
        XCTAssertEqual(DictationPipeline.percentile([3, 1, 2, 10], 0.5), 3)
        XCTAssertNil(DictationPipeline.percentile([], 0.9))
    }
}
