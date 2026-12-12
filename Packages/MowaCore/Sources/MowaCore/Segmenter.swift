import Foundation

/// Tuning for cutting the audio stream into stretches for the final pass (PRD §8.2).
public struct SegmenterConfig: Sendable, Equatable {
    /// Probability at or above which a frame counts as speech when not in a stretch.
    public var speechThreshold: Float
    /// Probability below which a frame counts as silence inside a stretch (hysteresis).
    public var negativeThreshold: Float
    /// Silence that ends a stretch, in seconds.
    public var silenceToEnd: Double
    /// Longest stretch, in seconds. Longer speech is cut at a quiet moment.
    public var maxStretch: Double
    /// How far back from the max-length point to look for the quietest frame, in seconds.
    public var cutSearchWindow: Double
    /// Audio kept before detected speech start (and after its end), in seconds.
    public var preRoll: Double
    /// Speech shorter than this is ignored as a click or bump, in seconds.
    public var minSpeech: Double

    public init(
        speechThreshold: Float = 0.5,
        negativeThreshold: Float = 0.35,
        silenceToEnd: Double = 0.75,
        maxStretch: Double = 14,
        cutSearchWindow: Double = 2,
        preRoll: Double = 0.2,
        minSpeech: Double = 0.25
    ) {
        self.speechThreshold = speechThreshold
        self.negativeThreshold = negativeThreshold
        self.silenceToEnd = silenceToEnd
        self.maxStretch = maxStretch
        self.cutSearchWindow = cutSearchWindow
        self.preRoll = preRoll
        self.minSpeech = minSpeech
    }

    public static let `default` = SegmenterConfig()
}

public enum StretchEndReason: Sendable, Equatable {
    /// The speaker paused for `silenceToEnd`.
    case pause
    /// The stretch reached `maxStretch` and was cut at its quietest recent frame.
    case maxLength
    /// Closed from outside: pause, interruption, stop.
    case flush
}

public enum SegmenterEvent: Sendable, Equatable {
    case stretchStarted(atSample: Int64)
    case stretchEnded(startSample: Int64, endSample: Int64, reason: StretchEndReason)
}

/// Pure state machine: VAD frames in, stretch boundaries out. Sample positions are
/// on the session's audio timeline. Stretches never overlap and are emitted in order.
public struct Segmenter: Sendable {
    public let config: SegmenterConfig

    private struct Frame: Sendable {
        var start: Int64
        var length: Int
        var rms: Float
        var end: Int64 { start + Int64(length) }
    }

    private let preRollSamples: Int64
    private let silenceToEndSamples: Int64
    private let maxStretchSamples: Int64
    private let cutWindowSamples: Int64
    private let minSpeechSamples: Int64

    /// End of the last emitted stretch (or the starting point); new stretches never start before it.
    private var lastStretchEnd: Int64
    /// End of the last frame pushed.
    private var processedEnd: Int64

    // Idle state: a run of speech frames not yet long enough to open a stretch.
    private var candidateStart: Int64?
    private var candidateSpeech: Int64 = 0

    // Open stretch.
    private var stretchStart: Int64?
    private var silenceStart: Int64?
    private var silenceRun: Int64 = 0
    private var recentFrames: [Frame] = []

    public init(config: SegmenterConfig = .default, startingAt sample: Int64 = 0) {
        self.config = config
        let sr = Double(AudioSpec.sampleRate)
        preRollSamples = Int64(config.preRoll * sr)
        silenceToEndSamples = Int64(config.silenceToEnd * sr)
        maxStretchSamples = Int64(config.maxStretch * sr)
        cutWindowSamples = Int64(config.cutSearchWindow * sr)
        minSpeechSamples = Int64(config.minSpeech * sr)
        lastStretchEnd = sample
        processedEnd = sample
    }

    /// True while a stretch is open.
    public var isInStretch: Bool { stretchStart != nil }

    /// Start of the open stretch, if any.
    public var openStretchStart: Int64? { stretchStart }

    /// Audio before this sample can no longer become part of any future stretch
    /// (it's before the open stretch, or before any possible pre-roll).
    public var discardableBefore: Int64 {
        if let stretchStart { return stretchStart }
        let anchor = candidateStart ?? processedEnd
        return max(lastStretchEnd, anchor - preRollSamples)
    }

    public mutating func push(probability: Float, frameStart: Int64, frameLength: Int, rms: Float) -> [SegmenterEvent] {
        let frame = Frame(start: frameStart, length: frameLength, rms: rms)
        processedEnd = max(processedEnd, frame.end)
        var events: [SegmenterEvent] = []

        if let start = stretchStart {
            recentFrames.append(frame)
            if probability < config.negativeThreshold {
                if silenceStart == nil { silenceStart = frame.start }
                silenceRun += Int64(frame.length)
                if silenceRun >= silenceToEndSamples, let sStart = silenceStart {
                    let end = min(frame.end, sStart + preRollSamples)
                    events.append(.stretchEnded(startSample: start, endSample: end, reason: .pause))
                    closeStretch(at: end)
                    return events
                }
            } else {
                silenceStart = nil
                silenceRun = 0
            }
            if frame.end - start >= maxStretchSamples {
                let cut = quietestCutPoint(stretchStart: start, now: frame.end)
                events.append(.stretchEnded(startSample: start, endSample: cut, reason: .maxLength))
                events.append(.stretchStarted(atSample: cut))
                lastStretchEnd = cut
                stretchStart = cut
                recentFrames.removeAll { $0.start < cut }
                if let s = silenceStart, s < cut {
                    silenceStart = cut
                    silenceRun = max(0, frame.end - cut)
                }
            }
            trimRecentFrames(now: frame.end)
            return events
        }

        // Idle.
        if probability >= config.speechThreshold {
            if candidateStart == nil { candidateStart = frame.start }
            candidateSpeech += Int64(frame.length)
            if candidateSpeech >= minSpeechSamples, let cStart = candidateStart {
                let start = max(lastStretchEnd, max(0, cStart - preRollSamples))
                stretchStart = start
                silenceStart = nil
                silenceRun = 0
                recentFrames = [frame]
                candidateStart = nil
                candidateSpeech = 0
                events.append(.stretchStarted(atSample: start))
                // A single very long frame could already exceed the max length.
                if frame.end - start >= maxStretchSamples {
                    let cut = frame.start > start ? frame.start : frame.end
                    events.append(.stretchEnded(startSample: start, endSample: cut, reason: .maxLength))
                    if cut < frame.end {
                        events.append(.stretchStarted(atSample: cut))
                        lastStretchEnd = cut
                        stretchStart = cut
                        recentFrames = [frame]
                    } else {
                        closeStretch(at: cut)
                    }
                }
            }
        } else if probability < config.negativeThreshold || candidateStart == nil {
            candidateStart = nil
            candidateSpeech = 0
        }
        return events
    }

    /// Closes the open stretch (pause, interruption, stop). Drops a too-short speech candidate.
    public mutating func flush(atSample sample: Int64) -> [SegmenterEvent] {
        processedEnd = max(processedEnd, sample)
        candidateStart = nil
        candidateSpeech = 0
        guard let start = stretchStart else { return [] }
        var end = sample
        if let s = silenceStart { end = min(sample, s + preRollSamples) }
        end = max(end, start)
        closeStretch(at: end)
        guard end > start else { return [] }
        return [.stretchEnded(startSample: start, endSample: end, reason: .flush)]
    }

    private mutating func closeStretch(at end: Int64) {
        lastStretchEnd = end
        stretchStart = nil
        silenceStart = nil
        silenceRun = 0
        recentFrames.removeAll()
        candidateStart = nil
        candidateSpeech = 0
    }

    /// Start of the quietest frame in the last `cutSearchWindow`, after the stretch start.
    private func quietestCutPoint(stretchStart: Int64, now: Int64) -> Int64 {
        let windowStart = now - cutWindowSamples
        var best: Frame?
        for frame in recentFrames where frame.start >= windowStart && frame.start > stretchStart {
            if best == nil || frame.rms < best!.rms { best = frame }
        }
        if let best { return best.start }
        return recentFrames.last.map { max($0.start, stretchStart + 1) } ?? now
    }

    private mutating func trimRecentFrames(now: Int64) {
        let keepFrom = now - cutWindowSamples - Int64(AudioSpec.sampleRate)
        if let first = recentFrames.first, first.start < keepFrom {
            recentFrames.removeAll { $0.end < keepFrom }
        }
    }
}

/// Root mean square of a block of samples.
public func rootMeanSquare(_ samples: [Float]) -> Float {
    guard !samples.isEmpty else { return 0 }
    var sum: Float = 0
    for s in samples { sum += s * s }
    return (sum / Float(samples.count)).squareRoot()
}
