import Foundation
@testable import MowaCore

let sr = AudioSpec.sampleRate

func tone(_ seconds: Double, amplitude: Float = 0.3) -> [Float] {
    let n = Int(seconds * Double(sr))
    return (0..<n).map { amplitude * sinf(2 * .pi * 220 * Float($0) / Float(sr)) }
}

func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * Double(sr))) }

func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("mowa-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// VAD keyed on frame loudness.
struct FakeVAD: VoiceActivityDetector {
    var frameLength: Int = 512
    func speechProbability(frame: [Float]) async throws -> Float {
        rootMeanSquare(frame) > 0.05 ? 0.9 : 0.05
    }
    func reset() async {}
}

/// Returns "n<sample count>", optionally slowly, optionally failing.
final class FakeRecognizer: SpeechRecognizer, @unchecked Sendable {
    let delay: UInt64
    private let lock = NSLock()
    private var _calls = 0
    var failuresBeforeSuccess: Int

    init(delayMilliseconds: UInt64 = 0, failuresBeforeSuccess: Int = 0) {
        self.delay = delayMilliseconds * 1_000_000
        self.failuresBeforeSuccess = failuresBeforeSuccess
    }

    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }

    func transcribe(samples: [Float]) async throws -> String {
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        let fail: Bool = {
            lock.lock(); defer { lock.unlock() }
            _calls += 1
            if failuresBeforeSuccess > 0 { failuresBeforeSuccess -= 1; return true }
            return false
        }()
        if fail { throw NSError(domain: "fake", code: 1) }
        return " n\(samples.count) "
    }
}

actor MemorySink: TranscriptSink {
    private(set) var segments: [ConfirmedSegment] = []
    func append(_ segment: ConfirmedSegment) async throws { segments.append(segment) }
}

/// Each `start()` plays the next script; the stream stays open until `stop()`
/// (like a microphone), unless `finishAfterScript` is set.
final class ScriptedSource: AudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [[AudioSourceEvent]]
    private var continuation: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation?
    private(set) var startCount = 0

    init(_ scripts: [[AudioSourceEvent]]) { self.scripts = scripts }

    func start() async throws -> AsyncThrowingStream<AudioSourceEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioSourceEvent, Error>.makeStream()
        let script: [AudioSourceEvent] = {
            lock.lock(); defer { lock.unlock() }
            startCount += 1
            self.continuation = continuation
            return scripts.isEmpty ? [] : scripts.removeFirst()
        }()
        for event in script {
            // Deliver audio in 100 ms pieces, like a microphone tap.
            if case .samples(let s) = event {
                var i = 0
                while i < s.count {
                    let n = min(1600, s.count - i)
                    continuation.yield(.samples(Array(s[i..<(i + n)])))
                    i += n
                }
            } else {
                continuation.yield(event)
            }
        }
        return stream
    }

    func stop() async {
        let c: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        c?.finish()
    }
}

/// A microphone that opens only when the test says so, from the `gatedStart`-th start on.
actor GatedSource: AudioSource {
    private let source: ScriptedSource
    private let gatedStart: Int
    private var starts = 0
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var isCapturing = false
    var isWaiting: Bool { gate != nil }

    init(_ source: ScriptedSource, gatedStart: Int) {
        self.source = source
        self.gatedStart = gatedStart
    }

    func open() {
        gate?.resume()
        gate = nil
    }

    func start() async throws -> AsyncThrowingStream<AudioSourceEvent, Error> {
        starts += 1
        if starts >= gatedStart { await withCheckedContinuation { gate = $0 } }
        isCapturing = true
        return try await source.start()
    }

    func stop() async {
        isCapturing = false
        await source.stop()
    }
}

func waitUntil(timeout: Double = 5, _ condition: @escaping () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}
