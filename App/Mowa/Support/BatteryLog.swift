import Foundation
import UIKit
import MowaCore

/// Battery use per session, for NFR-3 (M0/M2). Keeps the last 10 sessions in
/// UserDefaults as JSON, so no SwiftData schema change is needed.
struct BatteryMeasurement: Codable, Identifiable, Equatable {
    var id = UUID()
    var startedAt: Date
    var durationSeconds: Double
    /// 0...1, as reported by UIDevice.
    var startLevel: Float
    var endLevel: Float
    /// True if live grey words were on at any time during the session.
    var liveTextUsed: Bool
    var wasCharging: Bool

    /// Sessions shorter than this show "za krótka" instead of a rate. iOS reports the
    /// level in whole percent, so 10 minutes at ~7 %/h moves it by 0–2 points and could
    /// read as "0,0%/h" (seen on 2026-12-13 for a 9-minute session).
    static let minimumSecondsForRate: Double = 1800

    /// Battery percentage points used per hour; nil for sessions too short to say.
    var percentPerHour: Double? {
        guard durationSeconds >= Self.minimumSecondsForRate, !wasCharging else { return nil }
        let used = Double(startLevel - endLevel) * 100
        return used / (durationSeconds / 3600)
    }
}

@MainActor
enum BatteryLog {
    static let maxEntries = 10

    static func load() -> [BatteryMeasurement] {
        guard let data = UserDefaults.standard.data(forKey: SettingsKey.batteryLog),
              let entries = try? JSONDecoder().decode([BatteryMeasurement].self, from: data)
        else { return [] }
        return entries
    }

    static func append(_ entry: BatteryMeasurement) {
        var entries = load()
        entries.insert(entry, at: 0)
        entries = Array(entries.prefix(maxEntries))
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: SettingsKey.batteryLog)
        }
    }

    /// Current level 0...1, or nil when unknown (simulator, monitoring off).
    static func currentLevel() -> Float? {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? nil : level
    }

    static func isCharging() -> Bool {
        switch UIDevice.current.batteryState {
        case .charging, .full: true
        default: false
        }
    }
}

/// Last session's pipeline metrics, kept after stop for the diagnostics screen.
struct StoredMetrics: Codable, Equatable {
    var draftLatencyP50: Double?
    var draftLatencyP90: Double?
    var finalLatencyP50: Double?
    var finalLatencyP90: Double?
    var realTimeFactor: Double?
    var draftRuns: Int
    var draftSkips: Int
    var finalRuns: Int
    /// How stretches ended (pause / cut at 14 s). Optional so older metrics still decode.
    var stretchesEndedByPause: Int?
    var stretchesCutAtMaxLength: Int?
    var recordedAt: Date
    /// App memory footprint over the session (NFR-5). Optional so metrics saved by
    /// older builds still decode (their start/peak/latest fields are ignored).
    var memory: MemoryTimeline?

    init(_ m: PipelineMetrics, memory: MemoryTimeline? = nil, at date: Date = .now) {
        draftLatencyP50 = m.draftLatencyP50
        draftLatencyP90 = m.draftLatencyP90
        finalLatencyP50 = m.finalLatencyP50
        finalLatencyP90 = m.finalLatencyP90
        realTimeFactor = m.realTimeFactor
        draftRuns = m.draftRuns
        draftSkips = m.draftSkips
        finalRuns = m.finalRuns
        stretchesEndedByPause = m.stretchesEndedByPause
        stretchesCutAtMaxLength = m.stretchesCutAtMaxLength
        recordedAt = date
        self.memory = memory
    }

    @MainActor static func load() -> StoredMetrics? {
        guard let data = UserDefaults.standard.data(forKey: SettingsKey.lastMetrics) else { return nil }
        return try? JSONDecoder().decode(StoredMetrics.self, from: data)
    }

    @MainActor func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: SettingsKey.lastMetrics)
        }
    }
}

/// Samples the app's footprint into a `MemoryTimeline`, timed from the session start.
struct MemoryTracker {
    private let startedAt: Date
    private(set) var timeline = MemoryTimeline()

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    /// Returns true when the sample added a point to the timeline (about once a minute).
    @discardableResult
    mutating func sample(at date: Date = .now) -> Bool {
        guard let mb = MemoryUsage.footprintMB() else { return false }
        let before = timeline.points.count
        timeline.record(megabytes: mb, atSeconds: date.timeIntervalSince(startedAt))
        return timeline.points.count != before
    }

    /// The footprint once the session has stopped, kept apart from the session's samples.
    mutating func sampleAfterSession() {
        guard let mb = MemoryUsage.footprintMB() else { return }
        timeline.recordAfterSession(megabytes: mb)
    }
}
