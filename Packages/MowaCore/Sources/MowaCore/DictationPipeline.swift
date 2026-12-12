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
    }

    private var jobs: AsyncStream<Job>.Continuation?
    private var pendingJobs = 0
    private var pendingJobSamples: Int64 = 0
    private var captureTask: Task<Void, Never>?
    private var finalPassTask: Task<Void, Never>?

    private var status = PipelineStatus(state: .idle)
    private var lastStatusEmit = Date.distantPast
    private var subscribers: [UUID: AsyncStream<PipelineStatus>.Continuation] = [:]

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
        guard status.state == .idle else { return }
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
        guard status.state == .paused else { return }
        await vad.reset()
        try await startCapture()
        setState(.recording)
    }

    /// Ends the session: stops capture, closes the open stretch, waits until every queued
    /// stretch is transcribed and saved, then deletes the session's audio.
    public func stop() async throws {
        switch status.state {
        case .finished, .finishing: return
        case .idle:
            setState(.finished)
            finishSubscribers()
            return
        default: break
        }
        let wasFailed: Bool
        if case .failed = status.state { wasFailed = true } else { wasFailed = false }
        await endCapture()
        setState(wasFailed ? status.state : .finishing)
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

    // MARK: - Capture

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
            guard case .stretchEnded(let start, let end, _) = event, end > start else { continue }
            pendingJobs += 1
            pendingJobSamples += end - start
            jobs?.yield(Job(start: start, end: end, spokenAt: wallClock(at: start)))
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
                let text = await Self.transcribeWithRetry(recognizer, samples)
                if let text, !text.isEmpty {
                    try await sink.append(ConfirmedSegment(
                        sessionID: sessionID, startSample: job.start, endSample: job.end,
                        text: text, spokenAt: job.spokenAt))
                }
                advanceConfirmed(to: job.end)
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
