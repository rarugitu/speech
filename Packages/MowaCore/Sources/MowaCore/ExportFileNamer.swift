import Foundation

/// Names for exported files: "2026-12-12 14.03 Spotkanie.md" (FR-44, FR-47).
/// The date comes first, so the files sort by date. Use one instance per export:
/// it remembers the names it gave and adds " (2)", " (3)"… to repeated ones.
public struct ExportFileNamer: Sendable {
    /// For the whole name. File systems allow 255; the rest is room for what other apps add.
    static let maxBytes = 200
    private static let untitled = "Bez tytułu"

    private let timeZone: TimeZone
    private var used: Set<String> = []

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    /// Unique among all names this instance has returned (case-insensitive), including extension.
    public mutating func fileName(title: String, startedAt: Date, format: ExportFormat) -> String {
        let prefix = Self.stamp(startedAt, timeZone: timeZone) + " "
        let cleaned = Self.clean(title)
        var number = 1
        while true {
            let suffix = (number == 1 ? "" : " (\(number))") + "." + format.fileExtension
            let room = Self.maxBytes - prefix.utf8.count - suffix.utf8.count
            let name = prefix + Self.shorten(cleaned, toBytes: room) + suffix
            if used.insert(Self.caseFolded(name)).inserted { return name }
            number += 1
        }
    }

    /// "Mowa 2026-12-18 14.03"
    public static func folderName(for date: Date, timeZone: TimeZone = .current) -> String {
        "Mowa " + stamp(date, timeZone: timeZone)
    }

    /// "2026-12-12 14.03": a colon isn't allowed in file names everywhere.
    private static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        TranscriptStats.formatDate(date, timeZone: timeZone).replacingOccurrences(of: ":", with: ".")
    }

    /// Separators become "-", control characters and runs of spaces one space. Composed form (NFC).
    private static func clean(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            switch scalar {
            case "/", "\\", ":": scalars.append("-")
            default: scalars.append(scalar.properties.generalCategory == .control ? " " : scalar)
            }
        }
        return trimEnds(String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .precomposedStringWithCanonicalMapping)
    }

    /// The longest start of the title that fits, cut between characters.
    private static func shorten(_ title: String, toBytes limit: Int) -> String {
        var end = title.startIndex
        var bytes = 0
        while end < title.endIndex {
            bytes += title[end].utf8.count
            if bytes > limit { break }
            end = title.index(after: end)
        }
        let short = trimEnds(String(title[..<end]))
        return short.isEmpty ? untitled : short
    }

    private static func trimEnds(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// Upper case first, so that "ß" and "SS" count as the same, as they can on a Mac's disk.
    private static func caseFolded(_ name: String) -> String {
        name.uppercased().lowercased()
    }
}
