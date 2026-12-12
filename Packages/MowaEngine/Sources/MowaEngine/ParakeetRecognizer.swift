import FluidAudio
import Foundation
import MowaCore

/// Final-pass recognizer: Parakeet Ultra through FluidAudio's `AsrManager`.
///
/// Each stretch is transcribed on its own with a fresh decoder state (stretches are
/// independent utterances cut at pauses). Calls are queued one at a time so two
/// stretches never run through the models concurrently.
public actor ParakeetRecognizer: SpeechRecognizer {
    private let manager: AsrManager
    private var tail: Task<Void, Never>?

    init(manager: AsrManager) {
        self.manager = manager
    }

    public func transcribe(samples: [Float]) async throws -> String {
        let previous = tail
        let manager = self.manager
        let job = Task<String, Error> {
            await previous?.value
            return try await Self.run(manager: manager, samples: samples)
        }
        tail = Task { _ = try? await job.value }
        return try await job.value
    }

    private static func run(manager: AsrManager, samples: [Float]) async throws -> String {
        guard !samples.isEmpty else { return "" }
        // AsrManager rejects audio shorter than ASRConstants.minimumAudioDurationSeconds
        // (0.3 s) with ASRError.invalidAudioData. Pad very short stretches with silence;
        // it pads every window to 15 s internally anyway.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: AudioSpec.sampleRate)
        var audio = samples
        if audio.count < minimum {
            audio.append(contentsOf: [Float](repeating: 0, count: minimum - audio.count))
        }
        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        // `.polish` turns on FluidAudio's TokenLanguageFilter for the Latin alphabet: it
        // stops short Polish clips from coming out partly in Cyrillic (FluidAudio #512).
        // It filters by alphabet only, so English words (also Latin) are unaffected.
        let result = try await manager.transcribe(audio, decoderState: &decoderState, language: .polish)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
