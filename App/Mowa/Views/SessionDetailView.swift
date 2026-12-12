import SwiftUI
import SwiftData
import UIKit

/// One session: transcript with optional timestamps, corrections, renaming,
/// copy/share as plain text or Markdown, deleting (FR-42, FR-44–46).
struct SessionDetailView: View {
    let session: SessionRecord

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

    private var isActive: Bool { session.id == controller.activeSessionID }

    private var exportText: String {
        CoreBridge.exportText(for: session, format: shareFormat, includeTimestamps: shareTimestamps)
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Rozpoczęto", value: PolishFormat.dateTime(session.startedAt))
                LabeledContent("Czas trwania", value: PolishFormat.duration(session.durationSeconds))
                LabeledContent("Liczba słów", value: "\(session.wordCount)")
                if !session.isComplete && !isActive {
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
                    Button {
                        editingSegment = segment
                    } label: {
                        SegmentRow(segment: segment, showTimestamp: showTimestamps)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Stuknij, aby poprawić tekst")
                }
            }
        }
        .navigationTitle(session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Format", selection: $shareFormat) {
                        ForEach(ShareFormat.allCases) { format in
                            Text(format.label).tag(format)
                        }
                    }
                    Toggle("Ze znacznikami czasu", isOn: $shareTimestamps)
                    ShareLink(item: exportText) {
                        Label("Udostępnij", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = exportText
                        didCopy = true
                    } label: {
                        Label("Kopiuj", systemImage: "doc.on.doc")
                    }
                    Divider()
                    Button {
                        newTitle = session.title
                        isRenaming = true
                    } label: {
                        Label("Zmień tytuł", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("Usuń sesję", systemImage: "trash")
                    }
                    .disabled(isActive)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Więcej")
            }
        }
        .sheet(item: $editingSegment) { segment in
            SegmentEditor(segment: segment, session: session)
        }
        .alert("Zmień tytuł", isPresented: $isRenaming) {
            TextField("Tytuł", text: $newTitle)
            Button("Zapisz") { rename() }
            Button("Anuluj", role: .cancel) {}
        }
        .alert("Skopiowano", isPresented: $didCopy) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog("Usunąć tę sesję?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Usuń sesję", role: .destructive) {
                context.delete(session)
                try? context.save()
                dismiss()
            }
        } message: {
            Text("Transkrypcja zostanie trwale usunięta. Tej operacji nie można cofnąć.")
        }
        .onAppear { shareTimestamps = showTimestamps }
    }

    private func rename() {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            // Empty title: go back to the automatic one.
            session.titleEdited = false
            session.title = CoreBridge.title(fromFirstWords: session.orderedSegments.map(\.text).joined(separator: " "))
        } else {
            session.title = trimmed
            session.titleEdited = true
        }
        try? context.save()
    }
}

private struct SegmentRow: View {
    let segment: SegmentRecord
    let showTimestamp: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showTimestamp {
                Text(CoreBridge.formatTimestamp(segment.startSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(segment.text)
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
    let session: SessionRecord

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(segment: SegmentRecord, session: SessionRecord) {
        self.segment = segment
        self.session = session
        _draft = State(initialValue: segment.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $draft)
                        .frame(minHeight: 160)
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
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        segment.updateText(draft.trimmingCharacters(in: .whitespacesAndNewlines))
        session.recountWords()
        try? context.save()
        dismiss()
    }
}
