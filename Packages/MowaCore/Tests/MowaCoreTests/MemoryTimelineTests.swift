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
        // Baseline and recent value are each the highest sample of a minute: within a
        // minute's growth (~7 MB) of the straight difference.
        XCTAssertEqual(timeline.growthSinceWarmMB ?? 0, 400 * (81 - 5) / 60, accuracy: 7)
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

    /// 2026-12-17: ~700 MB for the whole hour, then 66 MB right after stopping (one of the
    /// system's drops). The post-stop sample is kept apart and doesn't turn growth or the
    /// rate negative.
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

    /// The locked hour of 2026-12-17: 51 MB, ~668 MB once the model runs, and about 20
    /// drops to ~60 MB (most shorter than a minute, one of ~5 minutes near the end) while
    /// recognition went on. Least squares read −87 MB/h. The drops are counted and shown as
    /// each minute's low; growth and the rate stay at ~0.
    func testDropsWithTheScreenLockedAreNotGrowth() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 67) { t in
            if t < 30 { return 51 }
            if t >= 60 * 60, t < 65 * 60 { return 60 }        // the long drop
            if t >= 360, Int(t) % 180 < 40 { return 60 }      // 40 s every 3 minutes
            return 668
        }
        XCTAssertEqual(timeline.startMB, 51)
        XCTAssertEqual(timeline.peakMB, 668)
        XCTAssertEqual(timeline.warmMB, 668)
        XCTAssertEqual(timeline.growthSinceWarmMB, 0)
        XCTAssertEqual(timeline.growthPerHourMB ?? 99, 0, accuracy: 0.001)
        // 18 short drops (minutes 6 to 57), the long one at minute 60, one more at minute 66.
        XCTAssertEqual(timeline.dropCount, 20)
        XCTAssertTrue(timeline.points.contains { $0.megabytes == 668 && $0.lowestMB == 60 })
        XCTAssertTrue(timeline.points.contains { $0.megabytes == 60 }) // inside the long drop
    }

    /// A real leak still reads as one when the system's drops come on top of it.
    func testLeakIsFoundThroughDrops() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 120) { t in
            Int(t) % 300 < 30 ? 60 : 600 + 100 * t / 3600
        }
        XCTAssertEqual(timeline.growthPerHourMB ?? 0, 100, accuracy: 2)
        XCTAssertGreaterThan(timeline.growthPerHourMB ?? 0, MemoryTimeline.growthRateWarningMBPerHour)
        XCTAssertEqual(timeline.growthSinceWarmMB ?? 0, 100 * (120 - 5) / 60, accuracy: 3)
        XCTAssertEqual(timeline.dropCount, 24)
    }

    /// Merging points past the cap keeps each pair's highest and lowest sample.
    func testMergingKeepsTheRange() {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 600) { t in Int(t) % 3600 < 10 ? 60 : 600 }
        XCTAssertEqual(timeline.pointInterval, 120)
        XCTAssertTrue(timeline.points.allSatisfy { $0.megabytes == 600 || $0.seconds == 0 })
        XCTAssertEqual(timeline.points.filter { $0.lowestMB == 60 }.count, 11) // hours 0…10
    }

    /// A timeline saved by the previous build (single-sample points, no drop count) still
    /// decodes, so the last session's diagnostics survive the update.
    func testDecodesTimelinesFromThePreviousBuild() throws {
        let json = """
        {"startMB":52,"peakMB":700,"latestMB":690,"latestSeconds":600,"warmMB":690,
         "points":[{"seconds":0,"megabytes":52},{"seconds":60,"megabytes":690}],
         "afterSessionMB":66,"pointInterval":60}
        """
        let timeline = try JSONDecoder().decode(MemoryTimeline.self, from: Data(json.utf8))
        XCTAssertEqual(timeline.dropCount, 0)
        XCTAssertEqual(timeline.points.map(\.lowestMB), [52, 690])
        XCTAssertEqual(timeline.afterSessionMB, 66)
    }

    /// Stored with the last session's metrics in UserDefaults.
    func testCodableRoundTrip() throws {
        var timeline = MemoryTimeline()
        record(&timeline, minutes: 30) { t in 500 + t / 60 }
        let data = try JSONEncoder().encode(timeline)
        XCTAssertEqual(try JSONDecoder().decode(MemoryTimeline.self, from: data), timeline)
    }
}
