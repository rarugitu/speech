import Foundation
import MowaCore
import MowaEngine

/// Every call into MowaCore's helpers goes through here, so a change in their
/// signatures is fixed in one place.
enum CoreBridge {
    /// How many words the auto title is built from (FR-41).
    static let titleWordTarget = 6

    static func normalizeForSearch(_ text: String) -> String {
        SearchNormalizer.normalize(text)
    }

    /// Accent-insensitive search over the title and every segment (FR-43).
    static func matches(query: String, session: SessionRecord) -> Bool {
        if SearchNormalizer.matches(query: query, in: normalizeForSearch(session.title)) {
            return true
        }
        return session.segments.contains { SearchNormalizer.matches(query: query, in: $0.normalizedText) }
    }

    static func wordCount(_ text: String) -> Int {
        TranscriptStats.wordCount(text)
    }

    static func title(fromFirstWords text: String) -> String {
        TranscriptStats.title(fromFirstWords: text)
    }

    /// "00:12:34" offset of a segment from the start of the session.
    static func formatTimestamp(_ seconds: Double) -> String {
        TranscriptStats.formatTimestamp(seconds)
    }

    /// Plain text or Markdown export of a session (FR-44).
    static func exportText(for session: SessionRecord, format: ShareFormat, includeTimestamps: Bool) -> String {
        let entries = session.orderedSegments.map {
            TranscriptDocument.Entry(offsetSeconds: $0.startSeconds, text: $0.text)
        }
        let document = TranscriptDocument(
            title: session.displayTitle,
            startedAt: session.startedAt,
            durationSeconds: session.durationSeconds,
            segments: entries
        )
        let coreFormat: ExportFormat = switch format {
        case .plainText: .plainText
        case .markdown: .markdown
        }
        return document.render(format: coreFormat, options: ExportOptions(includeTimestamps: includeTimestamps))
    }

    /// The rolling on-disk audio buffer (D4): Application Support/AudioBuffer,
    /// data protection "until first unlock" so it works while locked (NFR-7),
    /// excluded from device backups.
    static func makeAudioBuffer() -> AudioBufferStore {
        let root = URL.applicationSupportDirectory.appending(path: "AudioBuffer", directoryHint: .isDirectory)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: protection)
        excludeFromBackup(root)
        return AudioBufferStore(rootDirectory: root, prepareFile: { url in
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
            CoreBridge.excludeFromBackup(url)
        })
    }

    nonisolated static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

enum ShareFormat: String, CaseIterable, Identifiable {
    case plainText, markdown

    var id: String { rawValue }

    var label: String {
        switch self {
        case .plainText: "Zwykły tekst"
        case .markdown: "Markdown"
        }
    }
}

extension EnginePreparationStep {
    var polishDescription: String {
        switch self {
        case .loadingSpeechModel: "Ładowanie modelu mowy…"
        case .loadingVoiceDetector: "Ładowanie wykrywania mowy…"
        case .ready: "Gotowe"
        }
    }
}
