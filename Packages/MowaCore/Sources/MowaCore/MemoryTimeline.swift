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
/// - the growth rate after those 5 minutes, as a least-squares fit in MB per hour, which a
///   single high or low sample at either end doesn't skew.
///
/// The number of points is bounded: past `maxPoints`, every other point is dropped and the
/// interval doubles, so a session of any length keeps a full-length picture in a few KB.
public struct MemoryTimeline: Codable, Sendable, Equatable {
    public struct Point: Codable, Sendable, Equatable {
        /// Seconds since the session started.
        public var seconds: Double
        public var megabytes: Double

        public init(seconds: Double, megabytes: Double) {
            self.seconds = seconds
            self.megabytes = megabytes
        }
    }

    /// The baseline for growth is taken this long into the session.
    public static let warmUpSeconds: Double = 300
    /// A rate is given only once this much time after the baseline is covered.
    public static let minimumTrendSeconds: Double = 900
    /// Six hours at one point per minute before the resolution halves.
    public static let maxPoints = 360
    /// Provisional: above this, the diagnostics screen marks the rate in orange. NFR-5 has
    /// no number; 25 MB/h would add 75 MB over a 3-hour session.
    public static let growthRateWarningMBPerHour: Double = 25

    public private(set) var startMB: Double?
    public private(set) var peakMB: Double?
    public private(set) var latestMB: Double?
    public private(set) var latestSeconds: Double = 0
    /// The first sample at or after `warmUpSeconds`.
    public private(set) var warmMB: Double?
    /// Oldest first. The first point is the first sample.
    public private(set) var points: [Point] = []
    /// The footprint once the session has stopped. Kept apart from the session's own
    /// samples: on 2026-12-17 it fell from ~700 MB to 66 MB right after stopping, and
    /// counting it as the session's last sample made growth read −628 MB and −67 MB/h.
    public private(set) var afterSessionMB: Double?
    /// Seconds between points. Starts at 60 and doubles each time the cap is reached.
    public private(set) var pointInterval: Double

    public init(pointInterval: Double = 60) {
        self.pointInterval = pointInterval
    }

    /// Adds a sample. Call it regularly (the app samples every 2 s); samples between
    /// points update only the peak and the latest value.
    public mutating func record(megabytes: Double, atSeconds seconds: Double) {
        if startMB == nil { startMB = megabytes }
        peakMB = max(peakMB ?? megabytes, megabytes)
        latestMB = megabytes
        latestSeconds = seconds
        if warmMB == nil, seconds >= Self.warmUpSeconds { warmMB = megabytes }

        if let last = points.last, seconds < last.seconds + pointInterval { return }
        points.append(Point(seconds: seconds, megabytes: megabytes))
        if points.count > Self.maxPoints {
            points = stride(from: 0, to: points.count, by: 2).map { points[$0] }
            pointInterval *= 2
        }
    }

    /// Records the footprint after the session stopped. It doesn't change the session's
    /// latest value, peak, points or growth.
    public mutating func recordAfterSession(megabytes: Double) {
        afterSessionMB = megabytes
    }

    /// Latest minus the 5-minute baseline; nil before 5 minutes.
    public var growthSinceWarmMB: Double? {
        guard let warmMB, let latestMB else { return nil }
        return latestMB - warmMB
    }

    /// Growth after the first 5 minutes in MB per hour: the slope of a least-squares line
    /// through the points from 5 minutes on, plus the latest sample. Nil until
    /// `minimumTrendSeconds` of that span is covered.
    public var growthPerHourMB: Double? {
        var trend = points.filter { $0.seconds >= Self.warmUpSeconds }
        if let latestMB, let last = trend.last, latestSeconds > last.seconds {
            trend.append(Point(seconds: latestSeconds, megabytes: latestMB))
        }
        guard trend.count >= 3, let first = trend.first, let last = trend.last,
              last.seconds - first.seconds >= Self.minimumTrendSeconds else { return nil }
        let n = Double(trend.count)
        let meanX = trend.reduce(0) { $0 + $1.seconds } / n
        let meanY = trend.reduce(0) { $0 + $1.megabytes } / n
        var covariance = 0.0, variance = 0.0
        for point in trend {
            covariance += (point.seconds - meanX) * (point.megabytes - meanY)
            variance += (point.seconds - meanX) * (point.seconds - meanX)
        }
        guard variance > 0 else { return nil }
        return covariance / variance * 3600
    }
}
