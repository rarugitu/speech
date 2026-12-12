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

    /// Battery percentage points used per hour; nil for sessions too short to say.
    var percentPerHour: Double? {
        guard durationSeconds >= 300, !wasCharging else { return nil }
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
    var recordedAt: Date
    /// App memory footprint in MB during the session (NFR-5). Optional so metrics
    /// saved by older builds still decode.
    var memoryStartMB: Double?
    var memoryPeakMB: Double?
    var memoryLatestMB: Double?

    init(_ m: PipelineMetrics, memory: MemoryTracker.Snapshot? = nil, at date: Date = .now) {
        draftLatencyP50 = m.draftLatencyP50
        draftLatencyP90 = m.draftLatencyP90
        finalLatencyP50 = m.finalLatencyP50
        finalLatencyP90 = m.finalLatencyP90
        realTimeFactor = m.realTimeFactor
        draftRuns = m.draftRuns
        draftSkips = m.draftSkips
        finalRuns = m.finalRuns
        recordedAt = date
        memoryStartMB = memory?.startMB
        memoryPeakMB = memory?.peakMB
        memoryLatestMB = memory?.latestMB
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

/// Memory over one session: at the start, the highest seen, and the latest sample.
struct MemoryTracker {
    struct Snapshot: Equatable {
        var startMB: Double
        var peakMB: Double
        var latestMB: Double
    }

    private(set) var snapshot: Snapshot?

    mutating func sample() {
        guard let mb = MemoryUsage.footprintMB() else { return }
        if var s = snapshot {
            s.peakMB = max(s.peakMB, mb)
            s.latestMB = mb
            snapshot = s
        } else {
            snapshot = Snapshot(startMB: mb, peakMB: mb, latestMB: mb)
        }
    }
}
