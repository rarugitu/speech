import SwiftUI
import UIKit
import MowaCore

/// Search highlighting: marker colours and highlighted text (FR-43).
///
/// All matches get a yellow marker, the current one (in-transcript navigation) an
/// orange one. Text on a marker is always black, so it stays readable in both
/// light and dark mode.
enum SearchHighlight {
    /// All matches: soft marker yellow in light mode, system yellow in dark mode.
    static let matchBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255, alpha: 1)  // #FFD60A
            : UIColor(red: 0xFF / 255, green: 0xE4 / 255, blue: 0x5C / 255, alpha: 1)  // #FFE45C
    })

    /// The current match: orange.
    static let currentBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255, alpha: 1)  // #FF9F0A
            : UIColor(red: 0xFF / 255, green: 0x95 / 255, blue: 0x00 / 255, alpha: 1)  // #FF9500
    })

    static let matchForeground = Color.black

    /// Ranges of the query in `text` (accent- and case-insensitive, partial words).
    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return SearchHighlighter.ranges(of: trimmed, in: text)
    }

    /// `text` with every match of `query` highlighted; `current` (a range in `text`)
    /// gets the orange marker.
    static func highlighted(_ text: String, query: String, current: Range<String.Index>? = nil) -> AttributedString {
        highlighted(text, ranges: ranges(of: query, in: text), current: current)
    }

    /// `text` with the given ranges (ranges in `text`) highlighted.
    static func highlighted(_ text: String, ranges: [Range<String.Index>], current: Range<String.Index>? = nil) -> AttributedString {
        var attributed = AttributedString(text)
        for range in ranges {
            guard range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex,
                  let target = Range<AttributedString.Index>(range, in: attributed)
            else { continue }
            attributed[target].backgroundColor = range == current ? currentBackground : matchBackground
            attributed[target].foregroundColor = matchForeground
        }
        return attributed
    }

    /// Excerpt around the first match in `text`, highlighted, or nil if no match.
    static func snippet(of text: String, query: String) -> AttributedString? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let snippet = SearchHighlighter.snippet(of: text, query: trimmed) else { return nil }
        return highlighted(snippet.text, ranges: snippet.ranges)
    }

    /// True if every query word occurs in the (already normalised) text.
    static func matchesAll(query: String, normalizedText: String) -> Bool {
        SearchNormalizer.matches(query: query, in: normalizedText)
    }
}
