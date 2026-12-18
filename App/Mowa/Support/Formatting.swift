import Foundation

enum SettingsKey {
    static let showTimestamps = "showTimestamps"
    static let keepScreenOn = "keepScreenOn"
    static let didCompleteOnboarding = "didCompleteOnboarding"
    /// Live grey words while recording (FR-2). Default on.
    static let liveText = "liveText"
    static let batteryLog = "batteryLog"
    static let lastMetrics = "lastSessionMetrics"
}

enum PolishFormat {
    static let locale = Locale(identifier: "pl_PL")

    /// A number with a Polish decimal comma: 0,15 / 12,3 / 61.
    static func number(_ value: Double, fractionDigits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }

    /// Seconds with two decimals: "0,15 s".
    static func seconds(_ value: Double) -> String {
        number(value, fractionDigits: 2) + " s"
    }

    /// "1 słowo", "3 słowa", "5 słów", "22 słowa", "12 słów".
    static func words(_ count: Int) -> String {
        "\(count) \(plural(count, one: "słowo", few: "słowa", many: "słów"))"
    }

    static func plural(_ n: Int, one: String, few: String, many: String) -> String {
        if n == 1 { return one }
        let lastDigit = n % 10
        let lastTwo = n % 100
        if (2...4).contains(lastDigit) && !(12...14).contains(lastTwo) { return few }
        return many
    }

    /// "12 grudnia 2026, 16:40".
    static func dateTime(_ date: Date) -> String {
        date.formatted(
            .dateTime.day().month(.wide).year().hour().minute().locale(locale)
        )
    }

    /// "12 gru 2026, 16:40" for list rows.
    static func shortDateTime(_ date: Date) -> String {
        date.formatted(
            .dateTime.day().month(.abbreviated).year().hour().minute().locale(locale)
        )
    }

    /// "1 godz. 05 min", "12 min 30 s", "45 s".
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d godz. %02d min", h, m) }
        if m > 0 { return String(format: "%d min %02d s", m, s) }
        return "\(s) s"
    }

    /// "1:02:03" or "02:03" for the running clock.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
