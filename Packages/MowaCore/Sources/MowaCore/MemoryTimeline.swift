import Foundation

/// The app's memory footprint over one session, for NFR-5 ("memory doesn't grow with
/// session length").
///
/// "End minus start" can't answer NFR-5 by itself. The first sample is taken before the
/// speech model has run, and iOS counts most of the model's memory only once it is used,
/// so that difference mixes a one-time jump with real growth. On 2026-12-14 an 81-minute
/// session showed 52 MB → 664 MB, about the size of Parakeet Ultra (613 MB), with no way to
/// tell when the memory was taken. This type therefore also keeps:
/// - one point per minute, so the shape is visible (a jump, then flat; or a steady climb);
/// - the footprint 5 minutes in (`warmMB`), as the baseline for growth;
/// - the growth rate after those 5 minutes in MB per hour.
///
/// With the screen locked the footprint doesn't stay put: on 2026-12-17 a locked hour
/// swung between ~670 MB and ~60 MB about 20 times, while recognition never stopped. Mowa
/// doesn't release the model, so these drops come from outside the app's code. Hence:
/// - each point covers a window (a minute at first) and keeps its highest and lowest
///   sample. The highest is what counts against iOS's memory limit and what a leak would
///   raise, so growth and the rate use it; the lowest shows the drops;
/// - the rate is a Theil–Sen slope (the median of the slopes between all pairs of points),
///   which a few low points don't move. The least-squares fit used before read −87 MB/h
///   for that flat hour;
/// - `dropCount` counts the falls below half of the session's peak.
///
/// The number of points is bounded: past `maxPoints`, neighbouring points are merged in
/// pairs and the window doubles, so a session of any length keeps a full-length picture in
/// a few KB.
public struct MemoryTimeline: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        /// Seconds since the session started, at the first sample of this point's window.
        public var seconds: Double
        /// The highest sample in the window.
        public var megabytes: Double
        /// The lowest sample in the window. Nil in timelines saved before windows were
        /// kept, where a point is a single sample.
        public var lowMegabytes: Double?

        public init(seconds: Double, megabytes: Double, lowMegabytes: Double? = nil) {
            self.seconds = seconds
            self.megabytes = megabytes
            self.lowMegabytes = lowMegabytes
        }

        /// The lowest sample in the window, or the only one.
        public var lowestMB: Double { lowMegabytes ?? megabytes }
    }

    /// The baseline for growth is taken this long into the session.
    public static let warmUpSeconds: Double = 300
    /// A rate is given only once this much time after the baseline is covered.
    public static let minimumTrendSeconds: Double = 900
    /// Growth compares the highest sample of this last stretch of the session with the
    /// baseline, so a drop that happens to be under way at the end doesn't read as shrinkage.
    public static let recentSeconds: Double = 300
    /// Six hours at one point per minute before the windows double.
    public static let maxPoints = 360
    /// Provisional: above this, the diagnostics screen marks the rate in orange. NFR-5 has
    /// no number; 25 MB/h would add 75 MB over a 3-hour session.
    public static let growthRateWarningMBPerHour: Double = 25
    /// A drop is a fall below this share of the session's peak so far.
    public static let dropFraction = 0.5

    public private(set) var startMB: Double?
    public private(set) var peakMB: Double?
    public private(set) var latestMB: Double?
    public private(set) var latestSeconds: Double = 0
    /// The highest sample in the first minute from `warmUpSeconds` on.
    public private(set) var warmMB: Double?
    /// When that minute started.
    private var warmStartSeconds: Double?
    /// How many times the footprint fell below `dropFraction` of the peak so far.
    public private(set) var dropCount = 0
    /// Oldest first. The first point is the first sample alone, so the chart starts where
    /// the session did.
    public private(set) var points: [Point] = []
    /// The footprint once the session has stopped, kept apart from the session's own
    /// samples. It has read 66 MB (2026-12-17, screen on) and 669 MB (the same evening,
    /// after a locked hour): Mowa keeps the model loaded after a session, so the low value
    /// was one of the drops, not the app giving memory back.
    public private(set) var afterSessionMB: Double?
    /// Seconds per point window. Starts at 60 and doubles each time the cap is reached.
    public private(set) var pointInterval: Double

    public init(pointInterval: Double = 60) {
        self.pointInterval = pointInterval
    }

    /// Adds a sample. Call it regularly (the app samples every 2 s): a sample opens a new
    /// point once the last point's window is over, and otherwise widens that point's range.
    public mutating func record(megabytes: Double, atSeconds seconds: Double) {
        if startMB == nil { startMB = megabytes }
        if let peakMB, let latestMB {
            let line = peakMB * Self.dropFraction
            if latestMB >= line, megabytes < line { dropCount += 1 }
        }
        peakMB = max(peakMB ?? megabytes, megabytes)
        latestMB = megabytes
        latestSeconds = seconds
        if seconds >= Self.warmUpSeconds {
            let warmStart = warmStartSeconds ?? seconds
            warmStartSeconds = warmStart
            if seconds < warmStart + 60 { warmMB = max(warmMB ?? megabytes, megabytes) }
        }

        if points.count >= 2, let last = points.last, seconds < last.seconds + pointInterval {
            points[points.count - 1].megabytes = max(last.megabytes, megabytes)
            points[points.count - 1].lowMegabytes = min(last.lowestMB, megabytes)
            return
        }
        points.append(Point(seconds: seconds, megabytes: megabytes, lowMegabytes: megabytes))
        if points.count > Self.maxPoints {
            points = stride(from: 0, to: points.count, by: 2).map { i in
                guard i + 1 < points.count else { return points[i] }
                let a = points[i], b = points[i + 1]
                return Point(
                    seconds: a.seconds,
                    megabytes: max(a.megabytes, b.megabytes),
                    lowMegabytes: min(a.lowestMB, b.lowestMB)
                )
            }
            pointInterval *= 2
        }
    }

    /// Records the footprint after the session stopped. It doesn't change the session's
    /// latest value, peak, points or growth.
    public mutating func recordAfterSession(megabytes: Double) {
        afterSessionMB = megabytes
    }

    /// The highest sample in about the last `recentSeconds` (the windows that reach into them).
    public var recentPeakMB: Double? {
        let from = latestSeconds - Self.recentSeconds
        return points.filter { $0.seconds + pointInterval > from }.map(\.megabytes).max()
    }

    /// The recent peak minus the 5-minute baseline; nil before 5 minutes.
    public var growthSinceWarmMB: Double? {
        guard let warmMB, let recentPeakMB else { return nil }
        return recentPeakMB - warmMB
    }

    /// Growth after the first 5 minutes in MB per hour: the Theil–Sen slope through each
    /// window's highest sample from 5 minutes on. Nil until `minimumTrendSeconds` of that
    /// span is covered.
    public var growthPerHourMB: Double? {
        let trend = points.filter { $0.seconds >= Self.warmUpSeconds }
        guard trend.count >= 3, let first = trend.first,
              latestSeconds - first.seconds >= Self.minimumTrendSeconds else { return nil }
        var slopes: [Double] = []
        slopes.reserveCapacity(trend.count * (trend.count - 1) / 2)
        for i in trend.indices {
            for j in trend.indices where j > i {
                let dx = trend[j].seconds - trend[i].seconds
                if dx > 0 { slopes.append((trend[j].megabytes - trend[i].megabytes) / dx) }
            }
        }
        guard !slopes.isEmpty else { return nil }
        slopes.sort()
        let mid = slopes.count / 2
        let median = slopes.count.isMultiple(of: 2) ? (slopes[mid - 1] + slopes[mid]) / 2 : slopes[mid]
        return median * 3600
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case startMB, peakMB, latestMB, latestSeconds, warmMB, warmStartSeconds, dropCount
        case points, afterSessionMB, pointInterval
    }

    /// Timelines saved by earlier builds lack `warmStartSeconds`, `dropCount` and each
    /// point's `lowMegabytes`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startMB = try c.decodeIfPresent(Double.self, forKey: .startMB)
        peakMB = try c.decodeIfPresent(Double.self, forKey: .peakMB)
        latestMB = try c.decodeIfPresent(Double.self, forKey: .latestMB)
        latestSeconds = try c.decodeIfPresent(Double.self, forKey: .latestSeconds) ?? 0
        warmMB = try c.decodeIfPresent(Double.self, forKey: .warmMB)
        warmStartSeconds = try c.decodeIfPresent(Double.self, forKey: .warmStartSeconds)
        dropCount = try c.decodeIfPresent(Int.self, forKey: .dropCount) ?? 0
        points = try c.decodeIfPresent([Point].self, forKey: .points) ?? []
        afterSessionMB = try c.decodeIfPresent(Double.self, forKey: .afterSessionMB)
        pointInterval = try c.decodeIfPresent(Double.self, forKey: .pointInterval) ?? 60
    }
}
