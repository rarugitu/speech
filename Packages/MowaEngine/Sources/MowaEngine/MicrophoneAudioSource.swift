@preconcurrency import AVFoundation
import Foundation
import MowaCore

/// Microphone capture as 16 kHz mono Float32 (`AudioSpec.sampleRate`).
///
/// Audio session (iOS): category `.record`, mode `.default`, Bluetooth HFP allowed so
/// AirPods and other headset microphones work (PRD D7). `.record` rather than
/// `.playAndRecord` because Mowa never plays audio. Combined with the `audio`
/// background mode (set in the app's Info.plist) capture continues while locked.
///
/// Whenever capture stops unexpectedly (phone call, Siri, alarm, media services reset,
/// a restart that failed) the stream yields `.interruptionBegan`; when capture runs
/// again it yields `.interruptionEnded`. The stream itself only finishes on `stop()`.
///
/// Threading: all control state lives on `queue`. The tap converts on the audio
/// thread through a per-engine `TapConverter`, and yields into the continuation,
/// which is thread-safe.
public final class MicrophoneAudioSource: AudioSource, @unchecked Sendable {
    /// Apple voice processing (echo cancellation, AGC, noise suppression) on the input.
    /// Off by default; tuned in M1 (PRD §9). Read once per engine start.
    public let voiceProcessingEnabled: Bool

    private let queue = DispatchQueue(label: "app.mowa.microphone")
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(AudioSpec.sampleRate),
        channels: 1,
        interleaved: false
    )!

    // Everything below is touched only on `queue`.
    private var engine: AVAudioEngine?
    private var engineObserver: NSObjectProtocol?
    private var sessionObservers: [NSObjectProtocol] = []
    private var continuation: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation?
    private var running = false
    /// True between a yielded `.interruptionBegan` and the matching `.interruptionEnded`.
    private var suspended = false
    /// The system interruption is still in progress: don't try to restart.
    private var systemInterruption = false
    /// A restart failed (typically: not allowed to start recording from the background);
    /// retry when the app becomes active.
    private var needsRestart = false

    public init(voiceProcessingEnabled: Bool = false) {
        self.voiceProcessingEnabled = voiceProcessingEnabled
    }

    // MARK: - AudioSource

    public func start() async throws -> AsyncThrowingStream<AudioSourceEvent, Error> {
        guard MicrophonePermission.isGranted else { throw EngineError.microphonePermissionDenied }
        let (stream, continuation) = AsyncThrowingStream<AudioSourceEvent, Error>.makeStream(
            bufferingPolicy: .unbounded
        )
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.shutdown() }
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                guard !self.running else {
                    done.resume(throwing: EngineError.audioEngineFailed("Nagrywanie już trwa."))
                    return
                }
                do {
                    self.continuation = continuation
                    try self.activateSession()
                    try self.startEngine()
                    self.installSessionObservers()
                    self.running = true
                    done.resume()
                } catch {
                    self.shutdown()
                    done.resume(throwing: Self.wrap(error))
                }
            }
        }
        return stream
    }

    public func stop() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.shutdown()
                done.resume()
            }
        }
    }

    // MARK: - Engine

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceProcessingEnabled {
            try input.setVoiceProcessingEnabled(true)
        }
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw EngineError.audioEngineFailed("Brak dostępnego mikrofonu.")
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw EngineError.audioEngineFailed("Nieobsługiwany format mikrofonu: \(inputFormat).")
        }
        converter.downmix = true
        guard let continuation else { return }
        let tap = TapConverter(converter: converter, output: targetFormat, continuation: continuation)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            tap.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        // Route changes (AirPods in/out, another mic) reconfigure the engine and stop it.
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.handleConfigurationChange() }
        }
    }

    private func stopEngine() {
        if let engineObserver {
            NotificationCenter.default.removeObserver(engineObserver)
        }
        engineObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    /// Tears the engine down and builds a new one (the input format may have changed).
    /// On failure capture is reported as suspended and retried when the app becomes active.
    private func restartCapture() {
        stopEngine()
        do {
            try activateSession()
            try startEngine()
            needsRestart = false
            markResumed()
        } catch {
            needsRestart = true
            markSuspended()
        }
    }

    private func shutdown() {
        removeSessionObservers()
        stopEngine()
        if running {
            deactivateSession()
        }
        running = false
        suspended = false
        systemInterruption = false
        needsRestart = false
        continuation?.finish()
        continuation = nil
    }

    private func markSuspended() {
        guard !suspended else { return }
        suspended = true
        continuation?.yield(.interruptionBegan)
    }

    private func markResumed() {
        guard suspended else { return }
        suspended = false
        continuation?.yield(.interruptionEnded)
    }

    // MARK: - Events

    private func handleConfigurationChange() {
        guard running, !systemInterruption else { return }
        restartCapture()
    }

    private func handleInterruptionBegan() {
        guard running else { return }
        systemInterruption = true
        stopEngine()
        markSuspended()
    }

    private func handleInterruptionEnded() {
        guard running else { return }
        systemInterruption = false
        // Resume even without `.shouldResume`: a dictation session should continue
        // after a call by itself (PRD FR-5).
        restartCapture()
    }

    private func handleMediaServicesReset() {
        guard running else { return }
        // Every audio object is invalid now: rebuild session and engine from scratch.
        engine = nil
        if let engineObserver {
            NotificationCenter.default.removeObserver(engineObserver)
        }
        engineObserver = nil
        systemInterruption = false
        restartCapture()
    }

    private func handleAppBecameActive() {
        guard running, needsRestart, !systemInterruption else { return }
        restartCapture()
    }

    // MARK: - Audio session (iOS only)

    private func activateSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // AirPods and other Bluetooth headsets as microphone (hands-free profile).
        let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
        try session.setCategory(.record, mode: .default, options: options)
        try session.setActive(true)
        #endif
    }

    private func deactivateSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func installSessionObservers() {
        removeSessionObservers()
        let center = NotificationCenter.default
        #if os(iOS)
        sessionObservers.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: nil
            ) { [weak self] note in
                guard let self,
                    let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                    let type = AVAudioSession.InterruptionType(rawValue: raw)
                else { return }
                self.queue.async {
                    switch type {
                    case .began: self.handleInterruptionBegan()
                    case .ended: self.handleInterruptionEnded()
                    @unknown default: break
                    }
                }
            })
        sessionObservers.append(
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.handleMediaServicesReset() }
            })
        #endif
        // UIApplication.didBecomeActiveNotification, by its raw name to avoid a UIKit
        // dependency (and its main-actor isolation) in this package.
        sessionObservers.append(
            center.addObserver(
                forName: Notification.Name("UIApplicationDidBecomeActiveNotification"),
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.handleAppBecameActive() }
            })
    }

    private func removeSessionObservers() {
        for observer in sessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        sessionObservers.removeAll()
    }

    private static func wrap(_ error: Error) -> Error {
        if error is EngineError { return error }
        return EngineError.audioEngineFailed(error.localizedDescription)
    }
}

/// Converts tap buffers to 16 kHz mono Float32 on the audio thread. One per engine
/// instance; only ever used from that engine's tap block.
private final class TapConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let continuation: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation
    private let ratio: Double

    init(
        converter: AVAudioConverter,
        output: AVAudioFormat,
        continuation: AsyncThrowingStream<AudioSourceEvent, Error>.Continuation
    ) {
        self.converter = converter
        self.output = output
        self.continuation = continuation
        self.ratio = output.sampleRate / converter.inputFormat.sampleRate
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        let supplied = SuppliedFlag()
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if supplied.value {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied.value = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, converted.frameLength > 0,
            let channel = converted.floatChannelData
        else { return }
        let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength)))
        continuation.yield(.samples(samples))
    }
}

private final class SuppliedFlag: @unchecked Sendable {
    var value = false
}
