import Combine
import SwiftUI
import SwiftData
import MowaCore

/// The library: all sessions, newest first, with accent-insensitive search
/// (FR-41, FR-43, FR-46).
struct SessionListView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.modelContext) private var context
    @Query(sort: \SessionRecord.startedAt, order: .reverse) private var sessions: [SessionRecord]

    @State private var query = ""
    @State private var sessionToDelete: SessionRecord?
    @State private var showRecording = false
    @State private var showSettings = false

    // Library search (FR-43).
    @State private var search = SearchState.idle
    /// Bumped when the library is saved during a search, so the search runs again.
    @State private var libraryVersion = 0

    /// Every save of the library, from any context: the recorder has its own.
    /// No `map` here: its closure would belong to the main actor, but run on the
    /// thread that saved, and Swift stops the app for that.
    private static let librarySaves = NotificationCenter.default
        .publisher(for: ModelContext.didSave)
        .receive(on: DispatchQueue.main)

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchKey: LibrarySearchKey {
        LibrarySearchKey(query: SearchQuery(query), libraryVersion: libraryVersion)
    }

    /// What to show for the current text. The last results stay until the next
    /// search finishes, and the whole list until the first one does.
    private var shownSearch: SearchState {
        searchKey.query.isEmpty ? .idle : search
    }

    private func visibleSessions(for search: SearchState) -> [SessionRecord] {
        switch search {
        case .idle: sessions
        case .finished(_, let results): sessions.filter { results.sessionIDs.contains($0.id) }
        case .failed: []
        }
    }

    var body: some View {
        let shownSearch = self.shownSearch
        let visibleSessions = self.visibleSessions(for: shownSearch)
        NavigationStack {
            List {
                if let message = controller.recoveryMessage {
                    Label(message, systemImage: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                }
                ForEach(visibleSessions) { session in
                    NavigationLink(value: session) {
                        SessionRow(
                            session: session,
                            isActive: session.id == controller.activeSessionID,
                            isBusy: controller.isBusy(session.id),
                            query: trimmedQuery,
                            excerpt: shownSearch.excerpt(for: session.id)
                        )
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        let isBusy = controller.isBusy(session.id)
                        Button(role: .destructive) {
                            sessionToDelete = session
                        } label: {
                            Label("Usuń", systemImage: "trash")
                        }
                        .disabled(isBusy)
                        .accessibilityHint(isBusy ? LibraryEditor.busyHint : "")
                    }
                }
            }
            .overlay {
                if sessions.isEmpty {
                    ContentUnavailableView(
                        "Brak sesji",
                        systemImage: "waveform",
                        description: Text("Naciśnij „Nagrywaj”, aby zacząć dyktować.")
                    )
                } else if case .failed(let message) = shownSearch {
                    ContentUnavailableView(
                        "Nie udało się wyszukać",
                        systemImage: "exclamationmark.triangle",
                        description: Text(message)
                    )
                } else if case .finished(let text, _) = shownSearch, visibleSessions.isEmpty {
                    ContentUnavailableView.search(text: text)
                }
            }
            .task(id: searchKey) {
                await updateSearch(for: searchKey.query, text: trimmedQuery)
            }
            .onReceive(Self.librarySaves) { _ in
                if !searchKey.query.isEmpty { libraryVersion += 1 }
            }
            .navigationTitle("Mowa")
            .navigationDestination(for: SessionRecord.self) { session in
                // Opened from a search: the transcript starts with the same query
                // filled in and its first match highlighted.
                SessionDetailView(session: session, initialQuery: trimmedQuery)
            }
            .searchable(text: $query, prompt: "Szukaj w transkrypcjach")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Ustawienia")
                }
            }
            .safeAreaInset(edge: .bottom) {
                recordButton
                    .padding()
            }
            .confirmationDialog(
                "Usunąć tę sesję?",
                isPresented: Binding(
                    get: { sessionToDelete != nil },
                    set: { if !$0 { sessionToDelete = nil } }
                ),
                titleVisibility: .visible,
                presenting: sessionToDelete
            ) { session in
                Button("Usuń sesję", role: .destructive) {
                    sessionToDelete = nil
                    delete(session.id)
                }
            } message: { _ in
                Text("Transkrypcja zostanie trwale usunięta. Tej operacji nie można cofnąć.")
            }
            .fullScreenCover(isPresented: $showRecording) {
                RecordingView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert(
                "Uwaga",
                isPresented: Binding(
                    // The recording screen shows its own alert while it is open.
                    get: { controller.errorMessage != nil && !showRecording },
                    set: { if !$0 { controller.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.errorMessage ?? "")
            }
        }
    }

    private func delete(_ sessionID: UUID) {
        do {
            try LibraryEditor(controller: controller).delete(sessionID)
        } catch {
            controller.errorMessage = "Nie udało się usunąć sesji: \(error.localizedDescription)"
        }
    }

    /// Searches after a short pause in typing, off the main thread. A new keystroke
    /// cancels the search before it.
    private func updateSearch(for query: SearchQuery, text: String) async {
        guard !query.isEmpty else {
            search = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }

        let outcome: SearchState
        do {
            outcome = .finished(text: text, try await LibrarySearch.results(for: query, in: context.container))
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled else { return }
        search = outcome
    }

    private var recordButton: some View {
        Button {
            showRecording = true
            if !controller.isSessionActive {
                Task { await controller.startSession() }
            }
        } label: {
            Label(
                controller.isSessionActive ? "Wróć do nagrywania" : "Nagrywaj",
                systemImage: controller.isSessionActive ? "waveform" : "mic.fill"
            )
            .font(.title3.bold())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(controller.isSessionActive ? .orange : .red)
    }
}

private struct LibrarySearchKey: Equatable {
    var query: SearchQuery
    var libraryVersion: Int
}

private enum SearchState {
    /// Not searching, or the first search hasn't finished yet.
    case idle
    /// The text that was searched for, and what was found.
    case finished(text: String, LibrarySearchResults)
    case failed(String)

    func excerpt(for sessionID: UUID) -> AttributedString? {
        guard case .finished(_, let results) = self else { return nil }
        return results.excerpts[sessionID]
    }
}

private struct SessionRow: View {
    let session: SessionRecord
    let isActive: Bool
    /// Being recorded or recovered, so it can't be changed yet.
    let isBusy: Bool
    /// Trimmed list search query; empty when not searching.
    let query: String
    /// Highlighted excerpt of the first stretch matching the query, if any.
    let excerpt: AttributedString?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(query.isEmpty
                 ? AttributedString(session.displayTitle)
                 : SearchHighlight.highlighted(session.displayTitle, query: query))
                .font(.headline)
                .lineLimit(2)
            if let excerpt {
                Text(excerpt)
                    .font(.subheadline)
                    .lineLimit(3)
            }
            Text(PolishFormat.shortDateTime(session.startedAt))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text(PolishFormat.duration(session.durationSeconds))
                Text(PolishFormat.words(session.wordCount))
                if isActive {
                    Label("Nagrywanie", systemImage: "record.circle")
                        .foregroundStyle(.red)
                } else if isBusy {
                    Label(LibraryEditor.busyHint, systemImage: "hourglass")
                } else if !session.isComplete {
                    Label("Przerwana", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
