import SwiftUI
import SwiftData
import MowaCore

/// The live session screen: controls, elapsed time, confirmed text and live
/// grey words (FR-1, FR-2, FR-3, FR-8, FR-9).
struct RecordingView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                    .padding()
                Divider()
                if let id = controller.activeSessionID {
                    LiveTranscriptView(sessionID: id, draft: controller.draft)
                } else {
                    Spacer()
                    idleMessage
                        .padding()
                    Spacer()
                }
                Divider()
                controls
                    .padding()
            }
            .navigationTitle("Sesja")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Zamknij") { dismiss() }
                        .disabled(controller.isStopping)
                }
            }
            .alert(
                "Uwaga",
                isPresented: Binding(
                    get: { controller.errorMessage != nil },
                    set: { if !$0 { controller.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(controller.errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(controller.isStopping)
        // The draft runs only while this screen is shown (FR-2).
        .onAppear { controller.setRecordingViewVisible(true) }
        .onDisappear { controller.setRecordingViewVisible(false) }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 8) {
            Text(PolishFormat.clock(controller.status.recordedSeconds))
                .font(.system(size: 48, weight: .semibold, design: .rounded).monospacedDigit())
                .accessibilityLabel("Czas nagrania \(PolishFormat.duration(controller.status.recordedSeconds))")
            stateLabel
            if controller.status.backlogSeconds > 3 {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Nadrabianie tekstu…")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if controller.isDraftSlowedByHeat {
                Label(heatMessage, systemImage: "thermometer.sun")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var heatMessage: String {
        controller.draftMode == .off
            ? "Telefon jest gorący – tekst na żywo wstrzymany. Nagrywanie trwa dalej."
            : "Telefon jest ciepły – tekst na żywo odświeża się rzadziej."
    }

    @ViewBuilder
    private var stateLabel: some View {
        switch controller.status.state {
        case .recording:
            Label(controller.status.inSpeech ? "Słucham – mówisz" : "Słucham", systemImage: "mic.fill")
                .foregroundStyle(.red)
        case .paused:
            Label("Wstrzymano", systemImage: "pause.fill")
                .foregroundStyle(.secondary)
        case .interrupted:
            Label("Przerwane przez połączenie lub inny dźwięk – wznowi się samo", systemImage: "phone.fill")
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
        case .finishing:
            Label("Kończenie – zamiana reszty mowy na tekst…", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        case .finished, .idle:
            EmptyView()
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var idleMessage: some View {
        switch controller.engineState {
        case .preparing(let text):
            VStack(spacing: 8) {
                ProgressView()
                Text(text).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text("Modele nie są gotowe: \(message)")
                .foregroundStyle(.secondary)
        case .notPrepared, .ready:
            Text(controller.isStopping ? "Zapisywanie…" : "Sesja zakończona.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        if controller.isStopping {
            HStack(spacing: 8) {
                ProgressView()
                Text("Zapisywanie sesji…")
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        } else if controller.isSessionActive {
            HStack(spacing: 16) {
                if controller.status.state == .paused {
                    Button {
                        Task { await controller.resume() }
                    } label: {
                        Label("Wznów", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        Task { await controller.pause() }
                    } label: {
                        Label("Pauza", systemImage: "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.status.state != .recording)
                }
                Button {
                    Task {
                        await controller.stop()
                        dismiss()
                    }
                } label: {
                    Label("Zakończ", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .controlSize(.large)
        } else {
            Button {
                Task { await controller.startSession() }
            } label: {
                Label("Nowa sesja", systemImage: "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.red)
            .disabled(!controller.isEngineReady)
        }
    }
}

/// Confirmed text of the running session followed by the live grey draft,
/// auto-scrolling while the user is at the bottom; "Na żywo" jumps back after
/// scrolling up (FR-2, FR-8).
private struct LiveTranscriptView: View {
    @Query private var segments: [SegmentRecord]
    let draft: DraftSnapshot
    @State private var isAtBottom = true

    init(sessionID: UUID, draft: DraftSnapshot) {
        self.draft = draft
        _segments = Query(
            filter: #Predicate<SegmentRecord> { $0.sessionID == sessionID },
            sort: \SegmentRecord.startSample
        )
    }

    /// Changes whenever confirmed text or the draft grows, to drive auto-scroll.
    private var contentVersion: Int {
        var hasher = Hasher()
        hasher.combine(segments.count)
        for item in draft.items {
            hasher.combine(item.startSample)
            hasher.combine(item.text.count)
        }
        return hasher.finalize()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if segments.isEmpty && draft.items.isEmpty {
                        Text("Mów – tekst pojawi się tutaj.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(segments) { segment in
                        Text(segment.text)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    ForEach(draft.items, id: \.startSample) { item in
                        DraftItemView(item: item)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .padding()
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40
            } action: { _, atBottom in
                isAtBottom = atBottom
            }
            .onChange(of: contentVersion) {
                guard isAtBottom else { return }
                withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !isAtBottom {
                    Button {
                        withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    } label: {
                        Label("Na żywo", systemImage: "arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding()
                }
            }
        }
    }

    private static let bottomID = "bottom"
}

/// One stretch of live draft text: grey, may still change (FR-2). The stretch
/// still being spoken gets a small pulsing marker.
private struct DraftItemView: View {
    let item: DraftSnapshot.Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(item.text.isEmpty ? "…" : item.text)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.isOpen {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .symbolEffect(.pulse)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Wstępny tekst: \(item.text)")
        .accessibilityHint("Może się jeszcze zmienić")
    }
}
