import SwiftUI
import SwiftData
import UIKit

/// One session: transcript with optional timestamps, in-transcript search with
/// highlighted matches, corrections, renaming, copy/share as plain text or
/// Markdown, deleting (FR-42–46).
struct SessionDetailView: View {
    let session: SessionRecord

    init(session: SessionRecord, initialQuery: String = "") {
        self.session = session
        _searchText = State(initialValue: initialQuery)
    }

    @Environment(SessionController.self) private var controller
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.showTimestamps) private var showTimestamps = true

    @State private var editingSegment: SegmentRecord?
    @State private var isRenaming = false
    @State private var newTitle = ""
    @State private var isConfirmingDelete = false
    @State private var shareFormat: ShareFormat = .plainText
    @State private var shareTimestamps = true
    @State private var didCopy = false
    @State private var shareError: String?
    /// Why a rename or a delete failed.
    @State private var editError: String?
    @State private var isDeleted = false

    // In-transcript search (FR-43).
    @State private var searchText: String
    /// Every match, in transcript order.
    @State private var matches: [TranscriptMatch] = []
    /// Matches per segment, with the text they were computed on (stale ranges are ignored).
    @State private var matchesBySegment: [PersistentIdentifier: SegmentMatches] = [:]
    @State private var currentIndex = 0
    /// Bumped after a segment is edited, so matches are recomputed.
    @State private var textVersion = 0
    @State private var lastSearchedQuery = ""

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentMatch: TranscriptMatch? {
        matches.indices.contains(currentIndex) ? matches[currentIndex] : nil
    }

    private var searchKey: SearchKey {
        SearchKey(query: trimmedQuery, segmentCount: session.segments.count, textVersion: textVersion)
    }

    /// Being recorded or recovered: it can be read and searched, but not changed (C4).
    private var isBusy: Bool { controller.isBusy(session.id) }

    /// Only describes what to share: the text is read when the user shares it.
    private var transcriptFile: TranscriptFile {
        TranscriptFile(
            container: context.container,
            sessionID: session.id,
            format: shareFormat,
            includeTimestamps: shareTimestamps,
            onError: { shareError = $0 }
        )
    }

    var body: some View {
        // A deleted session must not be read again while this view closes.
        if isDeleted {
            Color.clear
        } else if controller.removedSessionIDs.contains(session.id) {
            // Recovery found no text and deletes the session.
            Color.clear.onAppear { dismiss() }
        } else {
            content
        }
    }

    private var content: some View {
        ScrollViewReader { proxy in
            transcriptList
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Szukaj w tej transkrypcji"
                )
                .onSubmit(of: .search) { move(by: 1, proxy: proxy) }
                .safeAreaInset(edge: .bottom) {
                    if let shareError {
                        shareErrorBar(shareError)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !trimmedQuery.isEmpty {
                        searchBar(proxy: proxy)
                    }
                }
                .task(id: searchKey) {
                    await updateMatches(for: searchKey, proxy: proxy)
                }
        }
        .navigationTitle(session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .sheet(item: $editingSegment, onDismiss: { textVersion += 1 }) { segment in
            SegmentEditor(segment: segment, sessionID: session.id)
        }
        .alert("Zmień tytuł", isPresented: $isRenaming) {
            TextField("Tytuł", text: $newTitle)
            Button("Zapisz") { rename() }
            Button("Anuluj", role: .cancel) {}
        }
        .alert(
            "Uwaga",
            isPresented: Binding(
                get: { editError != nil },
                set: { if !$0 { editError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
        .alert("Skopiowano", isPresented: $didCopy) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Usunąć tę sesję?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Usuń sesję", role: .destructive) { delete() }
        } message: {
            Text("Transkrypcja zostanie trwale usunięta. Tej operacji nie można cofnąć.")
        }
        .onAppear {
            shareTimestamps = showTimestamps
            TranscriptFile.removeOldCopies()
        }
        .onDisappear { TranscriptFile.removeOldCopies() }
    }

    private var transcriptList: some View {
        List {
            Section {
                LabeledContent("Rozpoczęto", value: PolishFormat.dateTime(session.startedAt))
                LabeledContent("Czas trwania", value: PolishFormat.duration(session.durationSeconds))
                LabeledContent("Liczba słów", value: "\(session.wordCount)")
                if isBusy {
                    Label("Poprawianie, zmiana tytułu i usuwanie: dostępne po zakończeniu sesji.", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                } else if !session.isComplete {
                    Label("Sesja przerwana – zostanie dokończona przy następnym uruchomieniu.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.footnote)
                }
            }

            Section("Transkrypcja") {
                if session.segments.isEmpty {
                    Text("Brak tekstu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(session.orderedSegments) { segment in
                    segmentRow(segment)
                        .id(segment.persistentModelID)
                }
            }
        }
    }

    /// Not a disabled button while the session is busy: that would grey out the text.
    @ViewBuilder
    private func segmentRow(_ segment: SegmentRecord) -> some View {
        let row = SegmentRow(
            segment: segment,
            showTimestamp: showTimestamps,
            highlightedText: highlightedText(for: segment)
        )
        if isBusy {
            row
        } else {
            Button {
                editingSegment = segment
            } label: {
                row
            }
            .buttonStyle(.plain)
            .accessibilityHint("Stuknij, aby poprawić tekst")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Format", selection: $shareFormat) {
                        ForEach(ShareFormat.allCases) { format in
                            Text(format.label).tag(format)
                        }
                    }
                    Toggle("Ze znacznikami czasu", isOn: $shareTimestamps)
                    ShareLink(item: transcriptFile, preview: SharePreview(session.displayTitle)) {
                        Label("Udostępnij", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = CoreBridge.exportText(
                            for: session, format: shareFormat, includeTimestamps: shareTimestamps
                        )
                        didCopy = true
                    } label: {
                        Label("Kopiuj", systemImage: "doc.on.doc")
                    }
                    Divider()
                    if isBusy {
                        Text(LibraryEditor.busyHint)
                    }
                    Button {
                        newTitle = session.title
                        isRenaming = true
                    } label: {
                        Label("Zmień tytuł", systemImage: "pencil")
                    }
                    .disabled(isBusy)
                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("Usuń sesję", systemImage: "trash")
                    }
                    .disabled(isBusy)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Więcej")
            }
    }

    /// A bar and not an alert: the share sheet is still open when preparing the file
    /// fails, and an alert can't be shown over it.
    private func shareErrorBar(_ message: String) -> some View {
        HStack(spacing: 16) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
            Spacer()
            Button {
                shareError = nil
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Zamknij")
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - In-transcript search

    /// Match counter and previous/next buttons, shown while searching.
    private func searchBar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 16) {
            Text(matches.isEmpty ? "Brak wyników" : "\(currentIndex + 1) z \(matches.count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                move(by: -1, proxy: proxy)
            } label: {
                Image(systemName: "chevron.up")
            }
            .accessibilityLabel("Poprzedni wynik")
            .disabled(matches.isEmpty)
            Button {
                move(by: 1, proxy: proxy)
            } label: {
                Image(systemName: "chevron.down")
            }
            .accessibilityLabel("Następny wynik")
            .disabled(matches.isEmpty)
        }
        .font(.title3)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// Highlighted text for a row, or nil when it has no (current) matches.
    private func highlightedText(for segment: SegmentRecord) -> AttributedString? {
        guard let hit = matchesBySegment[segment.persistentModelID], hit.text == segment.text else { return nil }
        let current = currentMatch?.segmentID == segment.persistentModelID ? currentMatch?.range : nil
        return SearchHighlight.highlighted(segment.text, ranges: hit.ranges, current: current)
    }

    private func move(by step: Int, proxy: ScrollViewProxy) {
        guard !matches.isEmpty else { return }
        currentIndex = (currentIndex + step + matches.count) % matches.count
        scrollToCurrent(proxy: proxy)
    }

    private func scrollToCurrent(proxy: ScrollViewProxy) {
        guard let match = currentMatch else { return }
        withAnimation {
            proxy.scrollTo(match.segmentID, anchor: .center)
        }
    }

    /// Recomputes matches after a short pause in typing, off the main thread, so
    /// long transcripts stay responsive.
    private func updateMatches(for key: SearchKey, proxy: ScrollViewProxy) async {
        guard !key.query.isEmpty else {
            matches = []
            matchesBySegment = [:]
            currentIndex = 0
            lastSearchedQuery = ""
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }

        let items = session.orderedSegments.map { SegmentText(id: $0.persistentModelID, text: $0.text) }
        let query = key.query
        let result = await Task.detached(priority: .userInitiated) {
            Self.findMatches(in: items, query: query)
        }.value
        guard !Task.isCancelled else { return }

        let queryChanged = query != lastSearchedQuery
        lastSearchedQuery = query
        matches = result.matches
        matchesBySegment = result.bySegment
        if queryChanged {
            // New search: start at the first match and show it.
            currentIndex = 0
            scrollToCurrent(proxy: proxy)
        } else {
            // Same search after an edit: keep the position.
            currentIndex = result.matches.isEmpty ? 0 : min(currentIndex, result.matches.count - 1)
        }
    }

    nonisolated private static func findMatches(in items: [SegmentText], query: String)
        -> (matches: [TranscriptMatch], bySegment: [PersistentIdentifier: SegmentMatches])
    {
        var matches: [TranscriptMatch] = []
        var bySegment: [PersistentIdentifier: SegmentMatches] = [:]
        for item in items {
            let ranges = SearchHighlight.ranges(of: query, in: item.text)
            guard !ranges.isEmpty else { continue }
            bySegment[item.id] = SegmentMatches(text: item.text, ranges: ranges)
            for range in ranges {
                matches.append(TranscriptMatch(segmentID: item.id, range: range))
            }
        }
        return (matches, bySegment)
    }

    private func rename() {
        do {
            try LibraryEditor(controller: controller).rename(session.id, to: newTitle)
        } catch {
            editError = "Nie udało się zmienić tytułu: \(error.localizedDescription)"
        }
    }

    private func delete() {
        do {
            try LibraryEditor(controller: controller).delete(session.id)
            isDeleted = true
            dismiss()
        } catch {
            editError = "Nie udało się usunąć sesji: \(error.localizedDescription)"
        }
    }
}

private struct SearchKey: Equatable {
    var query: String
    var segmentCount: Int
    var textVersion: Int
}

private struct SegmentText: Sendable {
    var id: PersistentIdentifier
    var text: String
}

private struct TranscriptMatch: Sendable, Equatable {
    var segmentID: PersistentIdentifier
    /// Range in the segment's text at the time of the search.
    var range: Range<String.Index>
}

private struct SegmentMatches: Sendable {
    var text: String
    var ranges: [Range<String.Index>]
}

private struct SegmentRow: View {
    let segment: SegmentRecord
    let showTimestamp: Bool
    /// The text with search matches marked, when searching.
    var highlightedText: AttributedString? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showTimestamp {
                Text(CoreBridge.formatTimestamp(segment.startSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(highlightedText ?? AttributedString(segment.text))
                .frame(maxWidth: .infinity, alignment: .leading)
            if segment.isEdited {
                Label("Poprawione", systemImage: "pencil")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Corrects one stretch; the model's original text is kept (FR-45).
private struct SegmentEditor: View {
    let segment: SegmentRecord
    let sessionID: UUID

    @Environment(SessionController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var saveError: String?

    private var isBusy: Bool { controller.isBusy(sessionID) }

    init(segment: SegmentRecord, sessionID: UUID) {
        self.segment = segment
        self.sessionID = sessionID
        _draft = State(initialValue: segment.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $draft)
                        .frame(minHeight: 160)
                } footer: {
                    if isBusy {
                        Text(LibraryEditor.busyHint)
                    }
                }
                if draft != segment.originalText {
                    Section("Oryginał") {
                        Text(segment.originalText)
                            .foregroundStyle(.secondary)
                        Button("Przywróć oryginał") {
                            draft = segment.originalText
                        }
                    }
                }
            }
            .navigationTitle("Popraw tekst")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anuluj") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Zapisz") { save() }
                        .disabled(isBusy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert(
                "Uwaga",
                isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func save() {
        do {
            try LibraryEditor(controller: controller).correct(segment.persistentModelID, in: sessionID, to: draft)
            dismiss()
        } catch {
            // The editor stays open, so the correction isn't lost.
            saveError = "Nie udało się zapisać poprawki: \(error.localizedDescription)"
        }
    }
}
