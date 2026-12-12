import Foundation

/// Accent- and case-insensitive search text (FR-43).
///
/// Letters like "ł" have no Unicode decomposition, so stripping combining marks alone
/// leaves them unchanged; they're mapped explicitly. Same result on Linux and Apple.
public enum SearchNormalizer {
    private static let explicitMap: [Character: String] = [
        "ł": "l", "đ": "d", "ø": "o", "ß": "ss", "æ": "ae", "œ": "oe", "ı": "i", "ħ": "h", "þ": "th",
    ]

    /// Lower case, accents removed, ł→l (and similar), whitespace collapsed to single spaces.
    public static func normalize(_ s: String) -> String {
        var mapped = ""
        mapped.reserveCapacity(s.utf8.count)
        for ch in s.lowercased() {
            if let replacement = explicitMap[ch] { mapped += replacement } else { mapped.append(ch) }
        }
        var stripped = String.UnicodeScalarView()
        for scalar in mapped.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: stripped.append(scalar)
            }
        }
        return String(stripped)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// True if every word of the query occurs in the (already normalised) text.
    /// An empty query matches everything.
    public static func matches(query: String, in normalizedText: String) -> Bool {
        let words = normalize(query).split(separator: " ")
        return words.allSatisfy { normalizedText.contains($0) }
    }
}
