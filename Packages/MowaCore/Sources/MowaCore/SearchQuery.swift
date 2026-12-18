import Foundation

/// A search query, normalised once and then compared with many texts (FR-43).
public struct SearchQuery: Sendable, Equatable {
    /// The query's words in the form `SearchNormalizer.normalize` gives them.
    public let words: [String]

    public init(_ text: String) {
        words = SearchNormalizer.normalize(text).split(separator: " ").map(String.init)
    }

    public var isEmpty: Bool { words.isEmpty }

    /// The most selective word, for a first filter in the database. The first one if several are as long.
    public var longestWord: String? {
        words.max { $0.count < $1.count }
    }

    /// True if every word occurs in this one (already normalised) text, in any order.
    /// An empty query matches everything.
    public func matches(_ normalizedText: String) -> Bool {
        words.allSatisfy { normalizedText.contains($0) }
    }
}
