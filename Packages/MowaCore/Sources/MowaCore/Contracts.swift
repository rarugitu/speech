import Foundation

// Shared contracts between MowaCore, the FluidAudio/AVFoundation adapters and
// the app. Changing a signature here affects every layer: keep it stable.

public enum AudioSpec {
    /// All audio inside Mowa is 16 kHz mono Float32 in [-1, 1].
    public static let sampleRate = 16_000
}

// MARK: - Recognition

/// Final-pass speech recognizer (Parakeet Ultra in the app, fakes in tests).
public protocol SpeechRecognizer: Sendable {
    /// Transcribes one finished stretch (at most ~14 s) of 16 kHz mono audio.
    /// Returns text with punctuation and capitals; empty if nothing was said.
    func transcribe(samples: [Float]) async throws -> String
}

/// Streaming voice activity detector (Silero in the app, fakes in tests).
/// It is called with consecutive frames of exactly `frameLength` samples.
public protocol VoiceActivityDetector: Sendable {
    var frameLength: Int { get }
    /// Speech probability 0...1 for the next frame of the stream.
    func speechProbability(frame: [Float]) async throws -> Float
    /// Forget stream state (between sessions, after a pause).
    func reset() async
}

// MARK: - Audio input

public enum AudioSourceEvent: Sendable, Equatable {
    /// Consecutive 16 kHz mono samples, any length.
    case samples([Float])
    /// Phone call, Siri, alarm: no audio until `interruptionEnded`.
    case interruptionBegan
    /// The source has restarted capture by itself.
    case interruptionEnded
}

/// Microphone in the app, file or synthetic audio in tests.
public protocol AudioSource: Sendable {
    /// Starts capture. The stream finishes after `stop()` or on a fatal error.
    func start() async throws -> AsyncThrowingStream<AudioSourceEvent, Error>
    func stop() async
}

// MARK: - Output

/// One confirmed stretch of text. Times are on the session's audio timeline:
/// sample 0 is the first recorded sample; paused time is not counted.
public struct ConfirmedSegment: Sendable, Equatable, Codable {
    public var sessionID: UUID
    public var startSample: Int64
    public var endSample: Int64
    public var text: String
    /// Wall-clock time when this stretch started being spoken.
    public var spokenAt: Date

    public init(sessionID: UUID, startSample: Int64, endSample: Int64, text: String, spokenAt: Date) {
        self.sessionID = sessionID
        self.startSample = startSample
        self.endSample = endSample
        self.text = text
        self.spokenAt = spokenAt
    }

    public var startSeconds: Double { Double(startSample) / Double(AudioSpec.sampleRate) }
    public var endSeconds: Double { Double(endSample) / Double(AudioSpec.sampleRate) }
}

/// Where confirmed text goes (SwiftData in the app, in-memory in tests).
/// `append` must have durably saved the segment when it returns, because the
/// pipeline deletes the matching audio right after.
public protocol TranscriptSink: Sendable {
    func append(_ segment: ConfirmedSegment) async throws
}

// MARK: - Pipeline status (for the UI)

public enum PipelineState: Sendable, Equatable {
    case idle, recording, paused, interrupted, finishing, finished
    case failed(String)
}

public struct PipelineStatus: Sendable, Equatable {
    public var state: PipelineState
    /// Seconds of recorded audio not yet turned into confirmed text (FR-9).
    public var backlogSeconds: Double
    /// Total recorded audio so far, in seconds.
    public var recordedSeconds: Double
    /// True while the VAD hears speech.
    public var inSpeech: Bool

    public init(state: PipelineState, backlogSeconds: Double = 0, recordedSeconds: Double = 0, inSpeech: Bool = false) {
        self.state = state
        self.backlogSeconds = backlogSeconds
        self.recordedSeconds = recordedSeconds
        self.inSpeech = inSpeech
    }
}
