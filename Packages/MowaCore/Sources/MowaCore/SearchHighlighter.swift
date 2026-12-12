import Foundation

/// Finds where a search query occurs in the original text, using the same
/// accent- and case-insensitive rules as `SearchNormalizer` (so "zolw" highlights
/// "Żółw"). Ranges are in the original string, ready for highlighting.
public enum SearchHighlighter {
    /// Ranges of every occurrence of every query word, sorted, overlaps merged.
    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let words = SearchNormalizer.normalize(query).split(separator: " ").map { Array($0) }
        guard !words.isEmpty, !text.isEmpty else { return [] }

        // Normalised characters, each remembering which original character it came from.
        let originalIndices = Array(text.indices)
        var normalized: [Character] = []
        var owner: [Int] = []
        for (i, index) in originalIndices.enumerated() {
            let ch = text[index]
            let folded: String = ch.isWhitespace ? " " : SearchNormalizer.normalize(String(ch))
            for f in folded {
                normalized.append(f)
                owner.append(i)
            }
        }

        var found: [(Int, Int)] = []  // original character offsets [start, end)
        for word in words where !word.isEmpty && word.count <= normalized.count {
            var i = 0
            while i + word.count <= normalized.count {
                if normalized[i] == word[0], Array(normalized[i..<(i + word.count)]) == word {
                    found.append((owner[i], owner[i + word.count - 1] + 1))
                    i += word.count
                } else {
                    i += 1
                }
            }
        }
        found.sort { $0.0 < $1.0 }

        var merged: [(Int, Int)] = []
        for r in found {
            if let last = merged.last, r.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, r.1)
            } else {
                merged.append(r)
            }
        }
        return merged.map { start, end in
            let upper = end < originalIndices.count ? originalIndices[end] : text.endIndex
            return originalIndices[start]..<upper
        }
    }

    /// A short excerpt around the first match, for search results lists.
    /// Returns the excerpt and the match ranges inside it ("…" marks cut ends).
    public static func snippet(of text: String, query: String, radius: Int = 40)
        -> (text: String, ranges: [Range<String.Index>])?
    {
        guard let first = ranges(of: query, in: text).first else { return nil }
        var start = text.index(first.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(first.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        // Don't cut words in half.
        while start > text.startIndex, !text[text.index(before: start)].isWhitespace { start = text.index(before: start) }
        while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
        var excerpt = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
        if start > text.startIndex { excerpt = "…" + excerpt }
        if end < text.endIndex { excerpt += "…" }
        return (excerpt, ranges(of: query, in: excerpt))
    }
}
