import Foundation

/// A session ready for copying, sharing or exporting (FR-44, FR-47).
public struct TranscriptDocument: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        /// Seconds from the start of the session's audio.
        public var offsetSeconds: Double
        public var text: String

        public init(offsetSeconds: Double, text: String) {
            self.offsetSeconds = offsetSeconds
            self.text = text
        }
    }

    public var title: String
    public var startedAt: Date
    public var durationSeconds: Double
    public var segments: [Entry]

    public init(title: String, startedAt: Date, durationSeconds: Double, segments: [Entry]) {
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.segments = segments
    }

    public var wordCount: Int { segments.reduce(0) { $0 + TranscriptStats.wordCount($1.text) } }

    /// Renders the document. The header is in Polish (D10).
    /// In Markdown the title and the text are escaped, so they're shown as they were said or typed.
    public func render(format: ExportFormat, options: ExportOptions = ExportOptions(), timeZone: TimeZone = .current) -> String {
        let meta = "Nagrano: \(TranscriptStats.formatDate(startedAt, timeZone: timeZone)) · Czas: \(TranscriptStats.formatDuration(durationSeconds)) · Słowa: \(wordCount)"
        var lines: [String] = []
        switch format {
        case .markdown:
            lines.append("# \(MarkdownEscaper.heading(title))")
            lines.append("")
            lines.append("*\(meta)*")
        case .plainText:
            lines.append(title)
            lines.append(meta)
        }
        for entry in segments {
            lines.append("")
            var text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if format == .markdown {
                text = MarkdownEscaper.text(text, afterPrefix: options.includeTimestamps)
            }
            guard options.includeTimestamps else { lines.append(text); continue }
            let stamp = "[\(TranscriptStats.formatTimestamp(entry.offsetSeconds))]"
            lines.append(format == .markdown ? "**\(stamp)** \(text)" : "\(stamp) \(text)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

public enum ExportFormat: Sendable, Equatable, CaseIterable {
    case plainText, markdown

    public var fileExtension: String { self == .markdown ? "md" : "txt" }
}

public struct ExportOptions: Sendable, Equatable {
    public var includeTimestamps: Bool

    public init(includeTimestamps: Bool = true) {
        self.includeTimestamps = includeTimestamps
    }
}

public enum TranscriptStats {
    /// Words = whitespace-separated tokens containing at least one letter or digit.
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace })
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
            .count
    }

    /// Session title from its first words (FR-41); "Nowa sesja" when there's no text.
    public static func title(fromFirstWords text: String, maxWords: Int = 6) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).prefix(maxWords)
        var title = words.joined(separator: " ")
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "…", "-", "–", "—", "\"", "'", "„", "”"]
        while let last = title.last, trailing.contains(last) { title.removeLast() }
        return title.isEmpty ? "Nowa sesja" : title
    }

    /// Polish-style duration: "12 s", "4 min 05 s", "1 h 02 min".
    public static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min \(pad2(total % 60)) s" }
        return "\(total / 3600) h \(pad2((total % 3600) / 60)) min"
    }

    /// "hh:mm:ss" from seconds.
    public static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return "\(pad2(total / 3600)):\(pad2((total % 3600) / 60)):\(pad2(total % 60))"
    }

    /// "yyyy-MM-dd HH:mm" in a fixed Gregorian calendar, independent of locale data.
    public static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return "\(c.year ?? 0)-\(pad2(c.month ?? 0))-\(pad2(c.day ?? 0)) \(pad2(c.hour ?? 0)):\(pad2(c.minute ?? 0))"
    }

    private static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
}
