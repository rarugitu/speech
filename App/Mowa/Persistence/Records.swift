import Foundation
import SwiftData
import MowaCore

/// One dictation session. Only text is stored (PRD D4, D6).
@Model
final class SessionRecord {
    @Attribute(.unique) var id: UUID
    /// Auto title from the first words, until the user edits it (FR-41).
    var title: String
    var titleEdited: Bool
    var startedAt: Date
    /// Recorded audio in seconds (paused time not counted).
    var durationSeconds: Double
    var wordCount: Int
    /// False while recording, or if the app was killed before the session
    /// finished (then recovery completes it at the next launch, NFR-8).
    var isComplete: Bool
    @Relationship(deleteRule: .cascade, inverse: \SegmentRecord.session)
    var segments: [SegmentRecord] = []

    init(id: UUID = UUID(), startedAt: Date = .now) {
        self.id = id
        self.title = ""
        self.titleEdited = false
        self.startedAt = startedAt
        self.durationSeconds = 0
        self.wordCount = 0
        self.isComplete = false
    }

    var orderedSegments: [SegmentRecord] {
        segments.sorted { $0.startSample < $1.startSample }
    }

    var displayTitle: String {
        title.isEmpty ? "Bez tytułu" : title
    }

    /// Made from the first words of the current (possibly corrected) text (FR-41).
    var automaticTitle: String {
        CoreBridge.title(fromFirstWords: orderedSegments.map(\.text).joined(separator: " "))
    }

    /// Recomputes the word count from the current (possibly edited) text.
    func recountWords() {
        wordCount = segments.reduce(0) { $0 + CoreBridge.wordCount($1.text) }
    }
}

/// One confirmed stretch of text (FR-3, FR-40).
@Model
final class SegmentRecord {
    /// Duplicated from the relationship so live views can query by session cheaply.
    var sessionID: UUID
    var startSample: Int64
    var endSample: Int64
    var spokenAt: Date
    /// Current text, possibly corrected by the user (FR-45).
    var text: String
    /// What Parakeet produced, kept when the user corrects the text.
    var originalText: String
    /// Lower case, accents removed, ł→l (FR-43). Kept in step with `text`.
    var normalizedText: String
    var session: SessionRecord?

    init(_ segment: ConfirmedSegment) {
        self.sessionID = segment.sessionID
        self.startSample = segment.startSample
        self.endSample = segment.endSample
        self.spokenAt = segment.spokenAt
        self.text = segment.text
        self.originalText = segment.text
        self.normalizedText = CoreBridge.normalizeForSearch(segment.text)
    }

    var isEdited: Bool { text != originalText }

    var startSeconds: Double { Double(startSample) / Double(AudioSpec.sampleRate) }

    func updateText(_ newText: String) {
        text = newText
        normalizedText = CoreBridge.normalizeForSearch(newText)
    }
}
