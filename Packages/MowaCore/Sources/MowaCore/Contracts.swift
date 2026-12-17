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

// MARK: - Live draft (M2, FR-2, option A)

/// How often the live draft is refreshed. The app picks the mode from whether the
/// transcript is on screen and from the phone's thermal state (NFR-4).
public enum DraftMode: Sendable, Equatable, CaseIterable {
    /// No draft: screen locked, app in background, transcript not visible, or critical heat.
    case off
    /// Refresh about every 0.75 s.
    case normal
    /// Refresh about every 1.5 s (phone getting warm).
    case reduced
    /// Refresh about every 3 s (phone hot).
    case minimal

    /// Seconds between draft refreshes; nil when off.
    public var interval: Double? {
        switch self {
        case .off: return nil
        case .normal: return 0.75
        case .reduced: return 1.5
        case .minimal: return 3.0
        }
    }
}

/// Grey text for speech that has no confirmed text yet. It replaces the previous
/// snapshot entirely. Items are ordered by `startSample`; an item disappears when
/// its stretch's confirmed text has been saved.
public struct DraftSnapshot: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public var startSample: Int64
        public var endSample: Int64
        public var text: String
        /// True while the speaker is still in this stretch.
        public var isOpen: Bool

        public init(startSample: Int64, endSample: Int64, text: String, isOpen: Bool) {
            self.startSample = startSample
            self.endSample = endSample
            self.text = text
            self.isOpen = isOpen
        }
    }

    public var items: [Item]

    public init(items: [Item] = []) { self.items = items }

    public static let empty = DraftSnapshot()
}

/// Measurements for M0/M2 (NFR-1), shown in the app's diagnostics.
/// Latencies are wall-clock seconds; percentiles over the session so far.
public struct PipelineMetrics: Sendable, Equatable {
    /// From the newest audio included in a draft to that draft being published.
    public var draftLatencyP50: Double?
    public var draftLatencyP90: Double?
    /// From the end of speech (end of the stretch's audio) to its confirmed text being saved.
    /// Includes the 0.75 s pause detection, so it is directly comparable with NFR-1's 2.0 s.
    /// Only stretches that ended at a pause or were closed by the user count: one cut at the
    /// length limit has no pause to measure from.
    public var finalLatencyP50: Double?
    public var finalLatencyP90: Double?
    /// Recognizer speed: seconds of audio per second of compute (higher is faster).
    public var realTimeFactor: Double?
    public var draftRuns: Int
    /// Draft refreshes skipped because the recognizer was busy or the final pass had a backlog.
    public var draftSkips: Int
    public var finalRuns: Int
    /// Stretches that ended because the speaker paused.
    public var stretchesEndedByPause: Int
    /// Stretches cut at the length limit (14 s) during continuous speech.
    public var stretchesCutAtMaxLength: Int

    public init(draftLatencyP50: Double? = nil, draftLatencyP90: Double? = nil,
                finalLatencyP50: Double? = nil, finalLatencyP90: Double? = nil,
                realTimeFactor: Double? = nil, draftRuns: Int = 0, draftSkips: Int = 0, finalRuns: Int = 0,
                stretchesEndedByPause: Int = 0, stretchesCutAtMaxLength: Int = 0) {
        self.draftLatencyP50 = draftLatencyP50
        self.draftLatencyP90 = draftLatencyP90
        self.finalLatencyP50 = finalLatencyP50
        self.finalLatencyP90 = finalLatencyP90
        self.realTimeFactor = realTimeFactor
        self.draftRuns = draftRuns
        self.draftSkips = draftSkips
        self.finalRuns = finalRuns
        self.stretchesEndedByPause = stretchesEndedByPause
        self.stretchesCutAtMaxLength = stretchesCutAtMaxLength
    }
}
