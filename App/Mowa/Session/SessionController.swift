import Foundation
import Observation
import SwiftData
import UIKit
import MowaCore
import MowaEngine

/// Owns the running dictation session and the engines. The UI observes it.
@MainActor
@Observable
final class SessionController {
    enum EngineState: Equatable {
        case notPrepared
        case preparing(String)
        case ready
        case failed(String)
    }

    private(set) var engineState: EngineState = .notPrepared
    private(set) var status = PipelineStatus(state: .idle)
    private(set) var activeSessionID: UUID?
    private(set) var isStopping = false
    /// Shown as a banner while an interrupted session is being completed (NFR-8).
    private(set) var recoveryMessage: String?
    var errorMessage: String?

    var isSessionActive: Bool { activeSessionID != nil }
    var isEngineReady: Bool { engineState == .ready }

    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let sink: SwiftDataTranscriptSink
    @ObservationIgnored private let buffer: AudioBufferStore
    @ObservationIgnored private var pipeline: DictationPipeline?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var didRunRecovery = false

    init(container: ModelContainer) {
        self.container = container
        self.sink = SwiftDataTranscriptSink(modelContainer: container)
        self.buffer = CoreBridge.makeAudioBuffer()
    }

    // MARK: - Engines

    /// Loads the models (first launch compiles them for the Neural Engine,
    /// FR-60; later launches load them when the app opens, NFR-9).
    func prepareEngines() async {
        switch engineState {
        case .ready, .preparing: return
        case .notPrepared, .failed: break
        }
        engineState = .preparing("Przygotowywanie modeli…")
        do {
            try await EngineProvider.shared.prepare { [weak self] step in
                Task { @MainActor in
                    guard let self, case .preparing = self.engineState else { return }
                    self.engineState = .preparing(step.polishDescription)
                }
            }
            engineState = .ready
        } catch {
            engineState = .failed(error.localizedDescription)
        }
    }

    // MARK: - Session lifecycle

    func startSession() async {
        guard activeSessionID == nil, !isStopping else { return }
        errorMessage = nil
        if !isEngineReady { await prepareEngines() }
        guard isEngineReady else {
            errorMessage = "Modele nie są gotowe. Spróbuj ponownie za chwilę."
            return
        }
        guard await MicrophonePermission.request() else {
            errorMessage = "Mowa nie ma dostępu do mikrofonu. Włącz go w Ustawieniach iPhone’a."
            return
        }

        let context = container.mainContext
        let session = SessionRecord(startedAt: .now)
        context.insert(session)
        do {
            try context.save()
        } catch {
            errorMessage = "Nie udało się utworzyć sesji: \(error.localizedDescription)"
            return
        }

        do {
            let vad = try await EngineProvider.shared.makeVoiceActivityDetector()
            let recognizer = try await EngineProvider.shared.recognizer()
            let pipeline = DictationPipeline(
                sessionID: session.id,
                startedAt: session.startedAt,
                source: MicrophoneAudioSource(),
                vad: vad,
                recognizer: recognizer,
                buffer: buffer,
                sink: sink,
                config: .default
            )
            self.pipeline = pipeline
            activeSessionID = session.id
            status = PipelineStatus(state: .recording)
            observe(pipeline)
            try await pipeline.start()
            refreshIdleTimer()
        } catch {
            errorMessage = "Nie udało się rozpocząć nagrywania: \(error.localizedDescription)"
            await tearDown(sessionID: session.id, recordedSeconds: nil)
        }
    }

    func pause() async {
        guard let pipeline else { return }
        await pipeline.pause()
    }

    func resume() async {
        guard let pipeline else { return }
        do {
            try await pipeline.resume()
        } catch {
            errorMessage = "Nie udało się wznowić nagrywania: \(error.localizedDescription)"
        }
    }

    /// Stops recording and waits until all recorded audio is transcribed.
    func stop() async {
        guard let pipeline, let id = activeSessionID, !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        do {
            try await pipeline.stop()
            await tearDown(sessionID: id, recordedSeconds: status.recordedSeconds)
        } catch {
            // Leftover audio stays in the buffer; recovery finishes it next launch.
            errorMessage = "Sesja zatrzymana, ale część tekstu zostanie dokończona przy następnym uruchomieniu: \(error.localizedDescription)"
            finishObserving()
        }
    }

    private func tearDown(sessionID: UUID, recordedSeconds: Double?) async {
        finishObserving()
        do {
            try await sink.finishSession(sessionID, recordedSeconds: recordedSeconds)
        } catch {
            errorMessage = "Nie udało się zapisać sesji: \(error.localizedDescription)"
        }
    }

    private func finishObserving() {
        statusTask?.cancel()
        statusTask = nil
        pipeline = nil
        activeSessionID = nil
        status = PipelineStatus(state: .idle)
        refreshIdleTimer()
    }

    private func observe(_ pipeline: DictationPipeline) {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            let updates = await pipeline.statusUpdates()
            for await update in updates {
                guard let self, !Task.isCancelled else { return }
                self.status = update
                if case .failed(let message) = update.state {
                    self.errorMessage = message
                }
            }
        }
    }

    /// Keeps the screen on during a session when the setting is on (FR-61).
    func refreshIdleTimer() {
        let keepOn = UserDefaults.standard.bool(forKey: SettingsKey.keepScreenOn)
        UIApplication.shared.isIdleTimerDisabled = keepOn && activeSessionID != nil
    }

    // MARK: - Recovery (NFR-8)

    /// Transcribes audio left behind by a session that was killed, then deletes
    /// it. Runs once per launch, after the engines are ready.
    func recoverInterruptedSessions() async {
        guard !didRunRecovery, isEngineReady else { return }
        didRunRecovery = true

        let pending: [UUID]
        do {
            pending = try buffer.pendingSessionIDs().filter { $0 != activeSessionID }
        } catch {
            errorMessage = "Nie udało się sprawdzić przerwanych sesji: \(error.localizedDescription)"
            return
        }

        if !pending.isEmpty {
            recoveryMessage = pending.count == 1
                ? "Odzyskiwanie przerwanej sesji…"
                : "Odzyskiwanie przerwanych sesji (\(pending.count))…"
        }
        for id in pending {
            guard let session = fetchSession(id) else {
                // Audio without a session record cannot be attached anywhere.
                try? buffer.removeSession(id)
                continue
            }
            do {
                let vad = try await EngineProvider.shared.makeVoiceActivityDetector()
                let recognizer = try await EngineProvider.shared.recognizer()
                try await DictationPipeline.recover(
                    sessionID: id,
                    startedAt: session.startedAt,
                    vad: vad,
                    recognizer: recognizer,
                    buffer: buffer,
                    sink: sink,
                    config: .default
                )
                try await sink.finishSession(id, recordedSeconds: nil)
            } catch {
                errorMessage = "Nie udało się odzyskać sesji: \(error.localizedDescription)"
            }
        }
        recoveryMessage = nil

        // Sessions killed with no audio left (everything was already confirmed).
        let pendingSet = Set(pending)
        for session in incompleteSessions() where session.id != activeSessionID && !pendingSet.contains(session.id) {
            try? await sink.finishSession(session.id, recordedSeconds: nil)
        }
    }

    private func fetchSession(_ id: UUID) -> SessionRecord? {
        var descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? container.mainContext.fetch(descriptor).first
    }

    private func incompleteSessions() -> [SessionRecord] {
        let descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { !$0.isComplete })
        return (try? container.mainContext.fetch(descriptor)) ?? []
    }
}
