import FluidAudio
import Foundation
import MowaCore

/// Streaming Silero VAD through FluidAudio's `VadManager`.
///
/// Returns the raw per-chunk speech probability; MowaCore's segmenter applies its own
/// thresholds and timing (0.75 s pause, 14 s cap). FluidAudio's own hysteresis events
/// are ignored. One instance per session: it holds the model's stream state.
public actor SileroVoiceActivityDetector: VoiceActivityDetector {
    /// 4096 samples (256 ms at 16 kHz): `VadManager.chunkSize` in FluidAudio 0.17.7.
    public nonisolated let frameLength: Int = VadManager.chunkSize

    private let manager: VadManager
    private var state = VadStreamState.initial()

    init(manager: VadManager) {
        self.manager = manager
    }

    public func speechProbability(frame: [Float]) async throws -> Float {
        let result = try await manager.processStreamingChunk(frame, state: state)
        state = result.state
        return result.probability
    }

    public func reset() async {
        state = VadStreamState.initial()
    }
}
