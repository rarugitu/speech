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
    /// The session the recorder writes to, from creating its record until its last save.
    /// `activeSessionID` is set later and cleared earlier.
    private var recordingSessionID: UUID?
    /// Sessions whose leftover audio is being transcribed or waits for it, also while
    /// the engines load. Each one leaves when its recovery ends, even if it failed.
    private var awaitingRecovery: Set<UUID> = []
    /// Interrupted sessions without any text, which recovery deletes. Set before the
    /// delete, so that an open session view stops reading the record.
    private(set) var removedSessionIDs: Set<UUID> = []
    /// Shown as a banner while an interrupted session is being completed (NFR-8).
    private(set) var recoveryMessage: String?
    var errorMessage: String?

    // MARK: Live draft (M2, FR-2, NFR-4)

    /// Grey text for speech without confirmed text yet. Empty when the draft is off.
    private(set) var draft = DraftSnapshot.empty
    /// The mode last sent to the pipeline.
    private(set) var draftMode: DraftMode = .off
    /// Phone thermal state; the draft slows down when it rises (NFR-4).
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    /// Metrics of the running session, or of the last one after it stopped (NFR-1).
    private(set) var metrics: StoredMetrics? = StoredMetrics.load()

    /// Draft inputs: the app is in the foreground, the recording screen is shown.
    @ObservationIgnored private var isAppActive = true
    @ObservationIgnored private var isRecordingViewVisible = false
    @ObservationIgnored private var liveTextUsedThisSession = false
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var draftModeTask: Task<Void, Never>?
    @ObservationIgnored private var metricsTask: Task<Void, Never>?
    @ObservationIgnored private var batteryStart: (date: Date, level: Float, charging: Bool)?
    @ObservationIgnored private var memory = MemoryTracker()

    /// True when live text would be on but heat makes it slower or stops it.
    var isDraftSlowedByHeat: Bool {
        isSessionActive && wantsDraft && thermalState != .nominal
    }

    private var liveTextEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKey.liveText) as? Bool ?? true
    }

    private var wantsDraft: Bool {
        isAppActive && isRecordingViewVisible && liveTextEnabled
    }

    var isSessionActive: Bool { activeSessionID != nil }
    var isEngineReady: Bool { engineState == .ready }

    /// True while the recorder or the recovery may write to the session, which then
    /// can't be renamed, corrected or deleted (decision C4).
    func isBusy(_ id: UUID) -> Bool {
        id == recordingSessionID || awaitingRecovery.contains(id)
    }

    @ObservationIgnored let container: ModelContainer
    @ObservationIgnored private let sink: SwiftDataTranscriptSink
    @ObservationIgnored private let buffer: AudioBufferStore
    @ObservationIgnored private var pipeline: DictationPipeline?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var didRunRecovery = false

    init(container: ModelContainer, buffer: AudioBufferStore = CoreBridge.makeAudioBuffer()) {
        self.container = container
        self.sink = SwiftDataTranscriptSink(modelContainer: container)
        self.buffer = buffer
        self.awaitingRecovery = Set((try? buffer.pendingSessionIDs()) ?? [])
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thermalStateChanged()
            }
        }
    }

    // MARK: - Live draft inputs

    /// Called by the app on every scene phase change.
    func setAppActive(_ active: Bool) {
        isAppActive = active
        applyDraftMode()
    }

    /// Called by the recording screen on appear/disappear.
    func setRecordingViewVisible(_ visible: Bool) {
        isRecordingViewVisible = visible
        applyDraftMode()
    }

    /// Called when the "Tekst na żywo" setting changes.
    func liveTextSettingChanged() {
        applyDraftMode()
    }

    private func thermalStateChanged() {
        thermalState = ProcessInfo.processInfo.thermalState
        applyDraftMode()
    }

    /// Draft only while someone can see it (FR-2); slower as the phone heats up,
    /// off at critical heat. The session itself never stops for heat (NFR-4).
    private func desiredDraftMode() -> DraftMode {
        guard isSessionActive, wantsDraft else { return .off }
        switch thermalState {
        case .nominal: return .normal
        case .fair: return .reduced
        case .serious: return .minimal
        case .critical: return .off
        @unknown default: return .reduced
        }
    }

    private func applyDraftMode(force: Bool = false) {
        let mode = desiredDraftMode()
        guard force || mode != draftMode else { return }
        draftMode = mode
        if mode != .off { liveTextUsedThisSession = true }
        if mode == .off { draft = .empty }
        guard let pipeline else { return }
        // Chain the calls so the pipeline always ends up with the newest mode.
        let previous = draftModeTask
        draftModeTask = Task {
            await previous?.value
            await pipeline.setDraftMode(mode)
        }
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

        // Another start may have got here first while this one waited.
        guard recordingSessionID == nil else { return }
        let context = container.mainContext
        let session = SessionRecord(startedAt: .now)
        context.insert(session)
        do {
            try context.save()
            recordingSessionID = session.id
        } catch {
            context.rollback()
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
            draft = .empty
            draftMode = .off
            liveTextUsedThisSession = false
            metrics = nil
            memory = MemoryTracker()
            memory.sample()
            startBatteryMeasurement()
            observe(pipeline)
            try await pipeline.start()
            applyDraftMode(force: true)
            refreshIdleTimer()
        } catch {
            errorMessage = "Nie udało się rozpocząć nagrywania: \(error.localizedDescription)"
            // "Zakończ" tapped meanwhile: stop() ends the session itself.
            guard recordingSessionID == session.id, !isStopping else { return }
            await tearDown(sessionID: session.id, recordedSeconds: nil)
            recordingSessionID = nil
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
        defer {
            isStopping = false
            recordingSessionID = nil
        }
        // The session's last memory sample is taken while it still runs. Once the
        // pipeline stops, the app gives the speech model's memory back (2026-12-17:
        // ~700 → 66 MB), and that isn't the session's memory; see captureFinalMetrics.
        memory.sample()
        do {
            try await pipeline.stop()
            await captureFinalMetrics(from: pipeline)
            await tearDown(sessionID: id, recordedSeconds: status.recordedSeconds)
        } catch {
            // Leftover audio stays in the buffer; recovery finishes it next launch.
            errorMessage = "Sesja zatrzymana, ale część tekstu zostanie dokończona przy następnym uruchomieniu: \(error.localizedDescription)"
            await captureFinalMetrics(from: pipeline)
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
        draftTask?.cancel()
        draftTask = nil
        metricsTask?.cancel()
        metricsTask = nil
        finishBatteryMeasurement()
        draft = .empty
        draftMode = .off
        draftModeTask = nil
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
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            let updates = await pipeline.draftUpdates()
            for await snapshot in updates {
                guard let self, !Task.isCancelled else { return }
                // A late snapshot after the draft was turned off must not reappear.
                self.draft = self.draftMode == .off ? .empty : snapshot
            }
        }
        metricsTask?.cancel()
        metricsTask = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await pipeline.metricsSnapshot()
                guard let self, !Task.isCancelled else { return }
                // While stopping, the memory is no longer the session's (see stop()).
                let addedPoint = self.isStopping ? false : self.memory.sample()
                let stored = StoredMetrics(snapshot, memory: self.memory.timeline)
                self.metrics = stored
                // Saved about once a minute, so a session iOS ends (R13) still leaves
                // its memory timeline for the diagnostics screen.
                if addedPoint { stored.save() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func captureFinalMetrics(from pipeline: DictationPipeline) async {
        let snapshot = await pipeline.metricsSnapshot()
        memory.sampleAfterSession()
        let stored = StoredMetrics(snapshot, memory: memory.timeline)
        metrics = stored
        stored.save()
    }

    // MARK: - Battery (NFR-3)

    private func startBatteryMeasurement() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        if let level = BatteryLog.currentLevel() {
            batteryStart = (Date.now, level, BatteryLog.isCharging())
        } else {
            batteryStart = nil
        }
    }

    /// Logs wall-clock battery use for the session (pauses included).
    private func finishBatteryMeasurement() {
        defer {
            batteryStart = nil
            UIDevice.current.isBatteryMonitoringEnabled = false
        }
        guard let start = batteryStart, let level = BatteryLog.currentLevel() else { return }
        let duration = Date.now.timeIntervalSince(start.date)
        guard duration >= 60 else { return }
        BatteryLog.append(BatteryMeasurement(
            startedAt: start.date,
            durationSeconds: duration,
            startLevel: start.level,
            endLevel: level,
            liveTextUsed: liveTextUsedThisSession,
            wasCharging: start.charging || BatteryLog.isCharging()
        ))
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
        guard !didRunRecovery else { return }
        guard isEngineReady else {
            // No recovery without the models: the sessions must not stay blocked.
            awaitingRecovery = []
            return
        }
        didRunRecovery = true

        let pending: [UUID]
        do {
            pending = try buffer.pendingSessionIDs().filter { $0 != recordingSessionID }
        } catch {
            awaitingRecovery = []
            errorMessage = "Nie udało się sprawdzić przerwanych sesji: \(error.localizedDescription)"
            return
        }

        awaitingRecovery = Set(pending)
        if !pending.isEmpty {
            recoveryMessage = pending.count == 1
                ? "Odzyskiwanie przerwanej sesji…"
                : "Odzyskiwanie przerwanych sesji (\(pending.count))…"
        }
        for id in pending {
            defer { awaitingRecovery.remove(id) }
            do {
                guard let session = try fetchSession(id) else {
                    // Audio without a session record cannot be attached anywhere.
                    try? buffer.removeSession(id)
                    continue
                }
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
                try await finishRecovered(id)
            } catch {
                errorMessage = "Nie udało się odzyskać sesji: \(error.localizedDescription)"
            }
        }
        recoveryMessage = nil

        // Sessions killed with no audio left (everything was already confirmed).
        // The folder is read again: a session recorded meanwhile may have left audio too.
        guard let withAudio = try? Set(buffer.pendingSessionIDs()) else { return }
        let unfinished = incompleteSessions().map(\.id).filter { !isBusy($0) && !withAudio.contains($0) }
        awaitingRecovery = Set(unfinished)
        for id in unfinished {
            try? await finishRecovered(id)
            awaitingRecovery.remove(id)
        }
    }

    /// Marks a recovered session finished, or deletes it if nothing was said.
    private func finishRecovered(_ id: UUID) async throws {
        let segments = FetchDescriptor<SegmentRecord>(predicate: #Predicate { $0.sessionID == id })
        if try container.mainContext.fetchCount(segments) == 0 { removedSessionIDs.insert(id) }
        do {
            let isKept = try await sink.finishSession(id, recordedSeconds: nil)
            if isKept { removedSessionIDs.remove(id) }
        } catch {
            removedSessionIDs.remove(id)
            throw error
        }
    }

    /// Called after the session was deleted. If this fails, the next launch deletes the
    /// audio, because it no longer belongs to any session.
    func removeLeftoverAudio(of id: UUID) {
        try? buffer.removeSession(id)
    }

    private func fetchSession(_ id: UUID) throws -> SessionRecord? {
        var descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try container.mainContext.fetch(descriptor).first
    }

    private func incompleteSessions() -> [SessionRecord] {
        let descriptor = FetchDescriptor<SessionRecord>(predicate: #Predicate { !$0.isComplete })
        return (try? container.mainContext.fetch(descriptor)) ?? []
    }
}
