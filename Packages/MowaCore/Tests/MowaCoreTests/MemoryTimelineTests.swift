import XCTest
@testable import MowaCore

final class MemoryTimelineTests: XCTestCase {
    /// Samples every 2 s, as the app does, from 0 to `minutes` inclusive.
    private func record(_ timeline: inout MemoryTimeline, minutes: Double, footprint: (Double) -> Double) {
        var t = 0.0
        while t <= minutes * 60 {
            timeline.record(megabytes: footprint(t), atSeconds: t)
            t += 2
        }
    }

    /// The 2026-12-14 shape if it is a one-time model load: 52 MB, then ~650 MB from the
    /// first minute on. Growth after warm-up and its rate are ~0.
    func testJumpThenFlatIsNoGrowth() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 81) { t in
            t < 30 ? 52 : 650 + 10 * sin(t / 97) // small wobble
        }
        XCTAssertEqual(timeline.startMB, 52)
        XCTAssertEqual(timeline.peakMB ?? 0, 660, accuracy: 0.5)
        XCTAssertEqual(timeline.warmMB ?? 0, 650, accuracy: 10)
        XCTAssertEqual(timeline.growthSinceWarmMB ?? 99, 0, accuracy: 20)
        XCTAssertEqual(timeline.growthPerHourMB ?? 99, 0, accuracy: 5)
        XCTAssertEqual(timeline.points.count, 82) // minute 0…81
        XCTAssertEqual(timeline.points.first?.megabytes, 52)
    }

    /// A steady leak of 400 MB/h after the warm-up is reported at that rate.
    func testSteadyClimbReportsRate() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 81) { t in 100 + 400 * t / 3600 }
        XCTAssertEqual(timeline.growthPerHourMB ?? 0, 400, accuracy: 1)
        XCTAssertEqual(timeline.growthSinceWarmMB ?? 0, 400 * (81 - 5) / 60, accuracy: 1)
        XCTAssertGreaterThan(timeline.growthPerHourMB ?? 0, MemoryTimeline.growthRateWarningMBPerHour)
    }

    /// Before 5 minutes there is no baseline; before 5 + 15 minutes there is no rate.
    func testShortSessionsHaveNoBaselineOrRate() {
        var short = MemoryTimeline()
        record(&short, minutes: 4) { _ in 600 }
        XCTAssertNil(short.warmMB)
        XCTAssertNil(short.growthSinceWarmMB)
        XCTAssertNil(short.growthPerHourMB)

        var medium = MemoryTimeline()
        record(&medium, minutes: 19) { _ in 600 }
        XCTAssertEqual(medium.warmMB, 600)
        XCTAssertNil(medium.growthPerHourMB)

        var long = MemoryTimeline()
        record(&long, minutes: 21) { _ in 600 }
        XCTAssertEqual(long.growthPerHourMB ?? 99, 0, accuracy: 0.001)
    }

    /// Past the cap, every other point is dropped and the interval doubles: a 10-hour
    /// session stays bounded and still spans the whole session.
    func testPointsStayBoundedOverLongSessions() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 600) { _ in 600 }
        XCTAssertLessThanOrEqual(timeline.points.count, MemoryTimeline.maxPoints)
        XCTAssertEqual(timeline.pointInterval, 120)
        XCTAssertEqual(timeline.points.first?.seconds, 0)
        XCTAssertGreaterThan(timeline.points.last?.seconds ?? 0, 590 * 60)
    }

    /// 2026-12-17: ~700 MB for the whole hour, then 66 MB right after stopping. The
    /// post-stop sample is kept apart and doesn't turn growth or the rate negative.
    func testAfterSessionSampleDoesNotCountAsSessionMemory() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 60) { t in t < 30 ? 39 : 694 }
        timeline.recordAfterSession(megabytes: 66)
        XCTAssertEqual(timeline.afterSessionMB, 66)
        XCTAssertEqual(timeline.latestMB, 694)
        XCTAssertEqual(timeline.peakMB, 694)
        XCTAssertEqual(timeline.growthSinceWarmMB, 0)
        XCTAssertEqual(timeline.growthPerHourMB ?? 99, 0, accuracy: 0.001)
    }

    /// Stored with the last session's metrics in UserDefaults.
    func testCodableRoundTrip() throws {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 30) { t in 500 + t / 60 }
        let data = try JSONEncoder().encode(timeline)
        XCTAssertEqual(try JSONDecoder().decode(MemoryTimeline.self, from: data), timeline)
    }
}
