import SwiftUI
import SwiftData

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

    private var filteredSessions: [SessionRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessions }
        return sessions.filter { CoreBridge.matches(query: trimmed, session: $0) }
    }

    var body: some View {
        NavigationStack {
            List {
                if let message = controller.recoveryMessage {
                    Label(message, systemImage: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                }
                ForEach(filteredSessions) { session in
                    NavigationLink(value: session) {
                        SessionRow(session: session, isActive: session.id == controller.activeSessionID)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if session.id != controller.activeSessionID {
                            Button(role: .destructive) {
                                sessionToDelete = session
                            } label: {
                                Label("Usuń", systemImage: "trash")
                            }
                        }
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
                } else if filteredSessions.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Mowa")
            .navigationDestination(for: SessionRecord.self) { session in
                SessionDetailView(session: session)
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
                    context.delete(session)
                    try? context.save()
                    sessionToDelete = nil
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

private struct SessionRow: View {
    let session: SessionRecord
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.displayTitle)
                .font(.headline)
                .lineLimit(2)
            Text(PolishFormat.shortDateTime(session.startedAt))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Text(PolishFormat.duration(session.durationSeconds))
                Text(PolishFormat.words(session.wordCount))
                if isActive {
                    Label("Nagrywanie", systemImage: "record.circle")
                        .foregroundStyle(.red)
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
