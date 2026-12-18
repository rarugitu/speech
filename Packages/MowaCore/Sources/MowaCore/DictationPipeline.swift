import Foundation

/// One dictation session: microphone → on-disk buffer → VAD → segmenter → final pass → sink.
///
/// Recording and recognition run as two independent tasks, so recording never waits
/// for the recognizer (FR-9): finished stretches queue up and their audio waits on disk.
///
/// Recognizer failures: a stretch whose transcription fails is retried once. If it fails
/// again, the stretch is skipped (no text) and its audio is still marked confirmed, so a
/// persistently failing recognizer can't make the buffer grow for hours. Errors from the
/// sink (the database) are fatal: the audio stays on disk for `recover`, and the status
/// switches to `.failed`.
///
/// Live draft (M2, option A of PRD §8.2): while `setDraftMode` is not `.off`, the same
/// recognizer is rerun on the open stretch every `mode.interval` seconds and the result is
/// published through `draftUpdates()`. Final text always has priority: a draft is skipped
/// while any finished stretch waits for the final pass, and at most one draft runs at a time.
public actor DictationPipeline {
    public let sessionID: UUID
    public let startedAt: Date

    private let source: any AudioSource
    private let vad: any VoiceActivityDetector
    private let recognizer: any SpeechRecognizer
    private let buffer: AudioBufferStore
    private let sink: any TranscriptSink
    private let config: SegmenterConfig

    private var segmenter: Segmenter
    private var pendingFrame: [Float] = []
    /// Sample position of `pendingFrame[0]`.
    private var pendingFrameStart: Int64 = 0
    private var recorded: Int64 = 0
    private var confirmed: Int64 = 0
    private var lastDiscardCheck: Int64 = 0

    /// Wall-clock anchors: audio sample → Date. A new anchor starts after each gap.
    private var anchors: [(sample: Int64, date: Date)] = []
    private var needsAnchor = true

    private struct Job: Sendable {
        var start: Int64
        var end: Int64
        var spokenAt: Date
        /// Wall-clock time of the stretch's last sample (for final-latency metrics).
        var endedAt: Date
        /// Why the stretch closed. Stretches cut at the length limit aren't timed (see
        /// `runFinalPass`).
        var reason: StretchEndReason
    }

    private var jobs: AsyncStream<Job>.Continuation?
    private var pendingJobs = 0
    private var pendingJobSamples: Int64 = 0
    private var captureTask: Task<Void, Never>?
    private var finalPassTask: Task<Void, Never>?

    /// True while `start()` or `resume()` waits for the microphone to open. `stop()` waits
    /// for it too: otherwise capture would begin after the session had ended.
    private var isOpening = false
    private var openingWaiters: [CheckedContinuation<Void, Never>] = []

    private var status = PipelineStatus(state: .idle)
    private var lastStatusEmit = Date.distantPast
    private var subscribers: [UUID: AsyncStream<PipelineStatus>.Continuation] = [:]

    // Live draft (M2).
    private var draftMode: DraftMode = .off
    private var draftTask: Task<Void, Never>?
    private var draftRunning = false
    /// The draft recognition in flight, if any (runs beside the tick loop).
    private var draftRunTask: Task<Void, Never>?
    /// Draft of the open stretch: its start sample, the sample the draft covers up to, text.
    private var openDraft: (start: Int64, upTo: Int64, text: String)?
    /// Drafts of closed stretches still waiting for their final text.
    private var closedDrafts: [DraftSnapshot.Item] = []
    private var lastDraftSnapshot = DraftSnapshot.empty
    private var draftSubscribers: [UUID: AsyncStream<DraftSnapshot>.Continuation] = [:]
    /// Tests shorten draft intervals with this factor.
    private var draftIntervalScale: Double = 1

    func setDraftIntervalScaleForTests(_ scale: Double) { draftIntervalScale = scale }
    func finalLatencySampleCountForTests() -> Int { finalLatencies.count }

    // Metrics (NFR-1).
    private var metrics = PipelineMetrics()
    private var draftLatencies: [Double] = []
    private var finalLatencies: [Double] = []
    private var recognizedAudioSeconds: Double = 0
    private var recognizerSeconds: Double = 0
    private static let maxMetricSamples = 500

    public init(
        sessionID: UUID,
        startedAt: Date,
        source: any AudioSource,
        vad: any VoiceActivityDetector,
        recognizer: any SpeechRecognizer,
        buffer: AudioBufferStore,
        sink: any TranscriptSink,
        config: SegmenterConfig = .default
    ) {
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.source = source
        self.vad = vad
        self.recognizer = recognizer
        self.buffer = buffer
        self.sink = sink
        self.config = config
        self.segmenter = Segmenter(config: config)
    }

    // MARK: - Control

    /// Starts capture and the final pass.
    public func start() async throws {
        guard status.state == .idle, !isOpening else { return }
        isOpening = true
        defer { finishOpening() }
        let (stream, continuation) = AsyncStream<Job>.makeStream(bufferingPolicy: .unbounded)
        jobs = continuation
        finalPassTask = Task { await self.runFinalPass(stream) }
        await vad.reset()
        try await startCapture()
        setState(.recording)
    }

    /// Stops capture and closes the open stretch. Recognition of queued stretches continues.
    public func pause() async {
        guard status.state == .recording || status.state == .interrupted else { return }
        await endCapture()
        setState(.paused)
    }

    /// Restarts capture after `pause()`. The audio timeline continues where it stopped.
    public func resume() async throws {
        guard status.state == .paused, !isOpening else { return }
        isOpening = true
        defer { finishOpening() }
        await vad.reset()
        try await startCapture()
        setState(.recording)
    }

    /// Ends the session: stops capture, closes the open stretch, waits until every queued
    /// stretch is transcribed and saved, then deletes the session's audio.
    public func stop() async throws {
        if isOpening { await withCheckedContinuation { openingWaiters.append($0) } }
        switch status.state {
        case .finished, .finishing: return
        case .idle:
            setState(.finished)
            await stopDrafts()
            finishSubscribers()
            return
        default: break
        }
        let wasFailed: Bool
        if case .failed = status.state { wasFailed = true } else { wasFailed = false }
        await endCapture()
        setState(wasFailed ? status.state : .finishing)
        await stopDrafts()
        jobs?.finish()
        jobs = nil
        await finalPassTask?.value
        finalPassTask = nil
        if case .failed(let message) = status.state {
            finishSubscribers()
            throw PipelineError.failed(message)
        }
        try buffer.removeSession(sessionID)
        setState(.finished)
        finishSubscribers()
    }

    /// Status stream for the UI. Emits the current status immediately, then on changes.
    public func statusUpdates() -> AsyncStream<PipelineStatus> {
        let (stream, continuation) = AsyncStream<PipelineStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.yield(status)
        if status.state == .finished { continuation.finish() }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeSubscriber(id) }
        }
        return stream
    }

    public var currentStatus: PipelineStatus { status }

    // MARK: - Live draft control

    /// Turns the live draft on or off, or changes how often it refreshes. `.off` stops
    /// scheduling drafts at once and publishes an empty snapshot.
    public func setDraftMode(_ mode: DraftMode) {
        guard status.state != .finished, status.state != .finishing else { return }
        guard mode != draftMode else { return }
        draftMode = mode
        draftTask?.cancel()
        draftTask = nil
        if mode == .off {
            openDraft = nil
            closedDrafts.removeAll()
            publishDraft()
        } else {
            draftTask = Task { await self.runDraftLoop() }
        }
    }

    /// Draft stream for the UI. Emits the current snapshot immediately, then on changes.
    public func draftUpdates() -> AsyncStream<DraftSnapshot> {
        let (stream, continuation) = AsyncStream<DraftSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        draftSubscribers[id] = continuation
        continuation.yield(lastDraftSnapshot)
        if status.state == .finished { continuation.finish() }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.removeDraftSubscriber(id) }
        }
        return stream
    }

    /// Latency, speed and counters for diagnostics (NFR-1).
    public func metricsSnapshot() -> PipelineMetrics {
        var m = metrics
        m.draftLatencyP50 = Self.percentile(draftLatencies, 0.5)
        m.draftLatencyP90 = Self.percentile(draftLatencies, 0.9)
        m.finalLatencyP50 = Self.percentile(finalLatencies, 0.5)
        m.finalLatencyP90 = Self.percentile(finalLatencies, 0.9)
        m.realTimeFactor = recognizerSeconds > 0 ? recognizedAudioSeconds / recognizerSeconds : nil
        return m
    }

    // MARK: - Capture

    private func finishOpening() {
        isOpening = false
        let waiters = openingWaiters
        openingWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func startCapture() async throws {
        let stream = try await source.start()
        needsAnchor = true
        captureTask = Task { await self.runCapture(stream) }
    }

    /// Stops the source, processes what it delivered, and closes the open stretch.
    private func endCapture() async {
        await source.stop()
        await captureTask?.value
        captureTask = nil
        await closeOpenStretch()
    }

    private func runCapture(_ stream: AsyncThrowingStream<AudioSourceEvent, Error>) async {
        do {
            for try await event in stream {
                switch event {
                case .samples(let samples):
                    try await ingest(samples)
                case .interruptionBegan:
                    await closeOpenStretch()
                    if status.state == .recording { setState(.interrupted) }
                case .interruptionEnded:
                    await vad.reset()
                    needsAnchor = true
                    if status.state == .interrupted { setState(.recording) }
                }
            }
        } catch {
            setState(.failed("Audio: \(error)"))
        }
    }

    private func ingest(_ samples: [Float]) async throws {
        guard !samples.isEmpty else { return }
        if needsAnchor {
            let date = Date().addingTimeInterval(-Double(samples.count) / Double(AudioSpec.sampleRate))
            anchors.append((recorded, date))
            needsAnchor = false
        }
        try buffer.append(sessionID: sessionID, samples: samples)
        if pendingFrame.isEmpty { pendingFrameStart = recorded }
        recorded += Int64(samples.count)
        pendingFrame.append(contentsOf: samples)

        let frameLength = vad.frameLength
        var consumed = 0
        while pendingFrame.count - consumed >= frameLength {
            let frame = Array(pendingFrame[consumed..<(consumed + frameLength)])
            let start = pendingFrameStart + Int64(consumed)
            consumed += frameLength
            await process(frame: frame, start: start, length: frameLength)
        }
        if consumed > 0 {
            pendingFrame.removeFirst(consumed)
            pendingFrameStart += Int64(consumed)
        }
        discardSilenceIfPossible()
        emitStatus(throttled: true)
    }

    private func process(frame: [Float], start: Int64, length: Int) async {
        var padded = frame
        if padded.count < vad.frameLength {
            padded.append(contentsOf: repeatElement(0, count: vad.frameLength - padded.count))
        }
        let probability: Float
        do {
            probability = try await vad.speechProbability(frame: padded)
        } catch {
            probability = 0
        }
        let events = segmenter.push(probability: probability, frameStart: start, frameLength: length, rms: rootMeanSquare(frame))
        handle(events)
        let inSpeech = segmenter.isInStretch
        if inSpeech != status.inSpeech {
            status.inSpeech = inSpeech
            emitStatus(throttled: false)
        }
    }

    /// Processes a partial trailing frame and flushes the segmenter.
    private func closeOpenStretch() async {
        if !pendingFrame.isEmpty {
            let frame = pendingFrame
            let start = pendingFrameStart
            pendingFrame.removeAll()
            pendingFrameStart = start + Int64(frame.count)
            await process(frame: frame, start: start, length: frame.count)
        }
        handle(segmenter.flush(atSample: recorded))
        needsAnchor = true
        status.inSpeech = false
        emitStatus(throttled: false)
    }

    private func handle(_ events: [SegmenterEvent]) {
        for event in events {
            guard case .stretchEnded(let start, let end, let reason) = event, end > start else { continue }
            switch reason {
            case .pause: metrics.stretchesEndedByPause += 1
            case .maxLength: metrics.stretchesCutAtMaxLength += 1
            case .flush: break
            }
            pendingJobs += 1
            pendingJobSamples += end - start
            jobs?.yield(Job(start: start, end: end, spokenAt: wallClock(at: start), endedAt: wallClock(at: end), reason: reason))
            if let draft = openDraft, draft.start == start {
                closedDrafts.append(DraftSnapshot.Item(startSample: start, endSample: end, text: draft.text, isOpen: false))
                openDraft = nil
                publishDraft()
            }
        }
        status.backlogSeconds = Double(pendingJobSamples) / Double(AudioSpec.sampleRate)
    }

    /// While nothing is queued and no stretch is open, silence that can't become part of
    /// a future stretch is deleted from disk (checked about once per second of audio).
    private func discardSilenceIfPossible() {
        guard recorded - lastDiscardCheck >= Int64(AudioSpec.sampleRate) else { return }
        lastDiscardCheck = recorded
        guard pendingJobs == 0, !segmenter.isInStretch else { return }
        advanceConfirmed(to: segmenter.discardableBefore)
    }

    private func advanceConfirmed(to sample: Int64) {
        guard sample > confirmed else { return }
        do {
            try buffer.markConfirmed(sessionID: sessionID, through: sample)
            confirmed = sample
        } catch {
            // Leaving the audio on disk is safe; it's retried on the next confirmation.
        }
    }

    private func wallClock(at sample: Int64) -> Date {
        guard let anchor = anchors.last(where: { $0.sample <= sample }) ?? anchors.first else {
            return startedAt.addingTimeInterval(Double(sample) / Double(AudioSpec.sampleRate))
        }
        return anchor.date.addingTimeInterval(Double(sample - anchor.sample) / Double(AudioSpec.sampleRate))
    }

    // MARK: - Final pass

    private func runFinalPass(_ stream: AsyncStream<Job>) async {
        for await job in stream {
            if case .failed = status.state {
                // Sink failed: leave remaining audio on disk for recovery.
                continue
            }
            do {
                let samples = try buffer.read(sessionID: sessionID, from: job.start, to: job.end)
                let began = Date()
                let text = await Self.transcribeWithRetry(recognizer, samples)
                recordRecognition(audioSamples: samples.count, seconds: Date().timeIntervalSince(began))
                metrics.finalRuns += 1
                if let text, !text.isEmpty {
                    try await sink.append(ConfirmedSegment(
                        sessionID: sessionID, startSample: job.start, endSample: job.end,
                        text: text, spokenAt: job.spokenAt))
                    // NFR-1 times confirmed text from the speaker's pause. A stretch cut at
                    // the length limit has no pause, and its end (the quietest point of the
                    // last ~2 s) is already up to 2 s old when the cut is made, so timing it
                    // inflates the figure in continuous speech (2026-12-17: p90 1.95 s).
                    // Those stretches are counted instead. Stretches closed by the user
                    // (pause, stop, interruption) are timed like a pause.
                    if job.reason != .maxLength {
                        Self.appendCapped(&finalLatencies, Date().timeIntervalSince(job.endedAt))
                    }
                }
                advanceConfirmed(to: job.end)
                removeClosedDraft(start: job.start)
            } catch {
                setState(.failed("Zapis: \(error)"))
            }
            pendingJobs -= 1
            pendingJobSamples -= job.end - job.start
            status.backlogSeconds = Double(pendingJobSamples) / Double(AudioSpec.sampleRate)
            emitStatus(throttled: false)
        }
    }

    static func transcribeWithRetry(_ recognizer: any SpeechRecognizer, _ samples: [Float]) async -> String? {
        for _ in 0..<2 {
            if let text = try? await recognizer.transcribe(samples: samples) {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    // MARK: - Live draft internals

    private func runDraftLoop() async {
        while !Task.isCancelled {
            guard let interval = draftMode.interval else { return }
            let nanos = UInt64(max(0.001, interval * draftIntervalScale) * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: nanos) } catch { return }
            if Task.isCancelled { return }
            draftTick()
        }
    }

    private func draftTick() {
        guard draftMode != .off, status.state == .recording, let start = segmenter.openStretchStart else { return }
        if draftRunning || pendingJobs > 0 {
            metrics.draftSkips += 1
            return
        }
        let upTo = recorded
        guard upTo - start >= Int64(Double(AudioSpec.sampleRate) * 0.3) else { return }
        let from = max(start, upTo - Int64(AudioSpec.sampleRate) * Int64(config.maxStretch.rounded(.up)))
        guard let samples = try? buffer.read(sessionID: sessionID, from: from, to: upTo), !samples.isEmpty else { return }

        draftRunning = true
        draftRunTask = Task { await self.runDraft(start: start, upTo: upTo, samples: samples) }
    }

    private func runDraft(start: Int64, upTo: Int64, samples: [Float]) async {
        let began = Date()
        let result = try? await recognizer.transcribe(samples: samples)
        let finishedAt = Date()
        draftRunning = false
        draftRunTask = nil
        recordRecognition(audioSamples: samples.count, seconds: finishedAt.timeIntervalSince(began))

        guard draftMode != .off, status.state != .finishing, status.state != .finished else { return }
        guard let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        metrics.draftRuns += 1
        Self.appendCapped(&draftLatencies, finishedAt.timeIntervalSince(wallClock(at: upTo)))

        if segmenter.openStretchStart == start {
            if let current = openDraft, current.start == start, current.upTo > upTo { return }
            openDraft = (start, upTo, text)
        } else if let index = closedDrafts.firstIndex(where: { $0.startSample == start }) {
            // The stretch closed while this draft ran; its final text isn't saved yet.
            closedDrafts[index].text = text
        } else {
            return // Final text already saved (or the stretch was skipped).
        }
        publishDraft()
    }

    private func removeClosedDraft(start: Int64) {
        let before = closedDrafts.count
        closedDrafts.removeAll { $0.startSample == start }
        if closedDrafts.count != before { publishDraft() }
    }

    private func currentDraftSnapshot() -> DraftSnapshot {
        guard draftMode != .off else { return .empty }
        var items = closedDrafts
        if let open = openDraft {
            items.append(DraftSnapshot.Item(startSample: open.start, endSample: open.upTo, text: open.text, isOpen: true))
        }
        items.sort { $0.startSample < $1.startSample }
        return DraftSnapshot(items: items)
    }

    private func publishDraft() {
        let snapshot = currentDraftSnapshot()
        guard snapshot != lastDraftSnapshot else { return }
        lastDraftSnapshot = snapshot
        for continuation in draftSubscribers.values { continuation.yield(snapshot) }
    }

    private func stopDrafts() async {
        let task = draftTask
        draftTask = nil
        task?.cancel()
        await task?.value
        await draftRunTask?.value
        draftMode = .off
        openDraft = nil
        closedDrafts.removeAll()
        publishDraft()
    }

    private func finishDraftSubscribers() {
        for continuation in draftSubscribers.values { continuation.finish() }
        draftSubscribers.removeAll()
    }

    private func removeDraftSubscriber(_ id: UUID) {
        draftSubscribers[id] = nil
    }

    private func recordRecognition(audioSamples: Int, seconds: Double) {
        recognizedAudioSeconds += Double(audioSamples) / Double(AudioSpec.sampleRate)
        recognizerSeconds += seconds
    }

    static func appendCapped(_ values: inout [Double], _ value: Double) {
        values.append(max(0, value))
        if values.count > maxMetricSamples { values.removeFirst(values.count - maxMetricSamples) }
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = Int((Double(sorted.count - 1) * p).rounded())
        return sorted[min(max(index, 0), sorted.count - 1)]
    }

    // MARK: - Status

    private func setState(_ state: PipelineState) {
        guard status.state != state else { return }
        status.state = state
        emitStatus(throttled: false)
    }

    private func emitStatus(throttled: Bool) {
        status.recordedSeconds = Double(recorded) / Double(AudioSpec.sampleRate)
        let now = Date()
        if throttled && now.timeIntervalSince(lastStatusEmit) < 0.1 { return }
        lastStatusEmit = now
        for continuation in subscribers.values { continuation.yield(status) }
    }

    private func finishSubscribers() {
        emitStatus(throttled: false)
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
        finishDraftSubscribers()
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    // MARK: - Crash recovery

    /// Transcribes audio a killed session left on disk (after its last confirmed point),
    /// then deletes the session's audio folder (NFR-8, D4). Reads the audio in blocks,
    /// so a long leftover never sits in memory at once.
    public static func recover(
        sessionID: UUID,
        startedAt: Date,
        vad: any VoiceActivityDetector,
        recognizer: any SpeechRecognizer,
        buffer: AudioBufferStore,
        sink: any TranscriptSink,
        config: SegmenterConfig = .default
    ) async throws {
        let confirmed = try buffer.confirmedThrough(sessionID: sessionID)
        let recorded = try buffer.recordedSamples(sessionID: sessionID)
        var segmenter = Segmenter(config: config, startingAt: confirmed)
        await vad.reset()

        func finish(_ events: [SegmenterEvent]) async throws {
            for event in events {
                guard case .stretchEnded(let start, let end, _) = event, end > start else { continue }
                let samples = try buffer.read(sessionID: sessionID, from: start, to: end)
                if let text = await transcribeWithRetry(recognizer, samples), !text.isEmpty {
                    try await sink.append(ConfirmedSegment(
                        sessionID: sessionID, startSample: start, endSample: end, text: text,
                        spokenAt: startedAt.addingTimeInterval(Double(start) / Double(AudioSpec.sampleRate))))
                }
                try buffer.markConfirmed(sessionID: sessionID, through: end)
            }
        }

        let frameLength = vad.frameLength
        let block = Int64(max(frameLength, (AudioSpec.sampleRate * 30 / frameLength) * frameLength))
        var position = confirmed
        while position < recorded {
            let end = min(recorded, position + block)
            let samples = try buffer.read(sessionID: sessionID, from: position, to: end)
            var offset = 0
            while offset < samples.count {
                let n = min(frameLength, samples.count - offset)
                var frame = Array(samples[offset..<(offset + n)])
                let rms = rootMeanSquare(frame)
                if frame.count < frameLength {
                    frame.append(contentsOf: repeatElement(0, count: frameLength - frame.count))
                }
                let p = (try? await vad.speechProbability(frame: frame)) ?? 0
                try await finish(segmenter.push(probability: p, frameStart: position + Int64(offset), frameLength: n, rms: rms))
                offset += n
            }
            position = end
        }
        try await finish(segmenter.flush(atSample: recorded))
        try buffer.removeSession(sessionID)
    }
}

public enum PipelineError: Error, Equatable {
    case failed(String)
}
