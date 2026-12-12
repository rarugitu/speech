import XCTest
@testable import MowaCore

final class SegmenterTests: XCTestCase {
    /// Pushes frames of 512 samples with the given per-frame probability and rms.
    private func run(_ seg: inout Segmenter, frames: [(Float, Float)], from start: Int64 = 0) -> [SegmenterEvent] {
        var events: [SegmenterEvent] = []
        var pos = start
        for (p, rms) in frames {
            events += seg.push(probability: p, frameStart: pos, frameLength: 512, rms: rms)
            pos += 512
        }
        return events
    }

    private func frames(_ seconds: Double, speech: Bool) -> [(Float, Float)] {
        Array(repeating: speech ? (0.9, 0.2) : (0.05, 0.0), count: Int(seconds * 16000 / 512))
    }

    func testPauseEndsStretchWithPreRoll() {
        var seg = Segmenter()
        let events = run(&seg, frames: frames(1, speech: false) + frames(2, speech: true) + frames(1, speech: false))
        XCTAssertEqual(events.count, 2)
        guard case .stretchStarted(let s) = events[0],
              case .stretchEnded(let start, let end, let reason) = events[1] else { return XCTFail("\(events)") }
        let speechStart: Int64 = 31 * 512 // first speech frame
        XCTAssertEqual(s, speechStart - 3200)
        XCTAssertEqual(start, s)
        XCTAssertEqual(reason, .pause)
        let silenceStart: Int64 = (31 + 62) * 512
        XCTAssertEqual(end, silenceStart + 3200)
    }

    func testShortBurstIgnored() {
        var seg = Segmenter()
        let burst = Array(repeating: (Float(0.9), Float(0.2)), count: 3) // 96 ms < 250 ms
        let events = run(&seg, frames: frames(1, speech: false) + burst + frames(1, speech: false))
        XCTAssertTrue(events.isEmpty, "\(events)")
        XCTAssertFalse(seg.isInStretch)
    }

    func testMaxLengthCutsAtQuietestFrame() {
        var seg = Segmenter()
        var f = frames(20, speech: true)
        let quietIndex = Int(13.0 * 16000 / 512) // ~13 s, inside the last 2 s before 14 s
        f[quietIndex] = (0.9, 0.01)
        let events = run(&seg, frames: f)
        guard events.count >= 3,
              case .stretchStarted(0) = events[0],
              case .stretchEnded(0, let cut, .maxLength) = events[1],
              case .stretchStarted(let next) = events[2] else { return XCTFail("\(events)") }
        XCTAssertEqual(cut, Int64(quietIndex * 512))
        XCTAssertEqual(next, cut)
        XCTAssertLessThanOrEqual(cut, 14 * 16000)
    }

    func testEveryStretchAtMostMaxLengthAndContiguous() {
        var seg = Segmenter()
        var events = run(&seg, frames: frames(50, speech: true))
        events += seg.flush(atSample: Int64(Int(50.0 * 16000 / 512) * 512))
        var ends: [(Int64, Int64)] = []
        for e in events { if case .stretchEnded(let s, let en, _) = e { ends.append((s, en)) } }
        XCTAssertGreaterThanOrEqual(ends.count, 4)
        for (i, (s, e)) in ends.enumerated() {
            XCTAssertLessThanOrEqual(e - s, 14 * 16000)
            if i > 0 { XCTAssertEqual(s, ends[i - 1].1, "no gap, no overlap") }
        }
    }

    func testFlushClosesOpenStretch() {
        var seg = Segmenter()
        _ = run(&seg, frames: frames(1, speech: true))
        let events = seg.flush(atSample: 16000)
        XCTAssertEqual(events, [.stretchEnded(startSample: 0, endSample: 16000, reason: .flush)])
        XCTAssertFalse(seg.isInStretch)
    }

    func testPreRollDoesNotReachIntoPreviousStretch() {
        var seg = Segmenter()
        let f = frames(1, speech: true) + frames(0.8, speech: false) + frames(1, speech: true) + frames(1, speech: false)
        let events = run(&seg, frames: f)
        var stretches: [(Int64, Int64)] = []
        for e in events { if case .stretchEnded(let s, let en, _) = e { stretches.append((s, en)) } }
        XCTAssertEqual(stretches.count, 2)
        XCTAssertGreaterThanOrEqual(stretches[1].0, stretches[0].1)
    }
}
