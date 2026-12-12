@preconcurrency import CoreML
import FluidAudio
import Foundation
import MowaCore

public enum EnginePreparationStep: Sendable, Equatable {
    case loadingSpeechModel
    case loadingVoiceDetector
    case ready
}

/// Loads the bundled models once and hands out the recognizer and VAD instances.
///
/// Offline by construction (PRD D2): `ModelHub.offlineMode` is switched on before any
/// FluidAudio loader runs, and models load with `AsrModels.loadLocal(from:)` and
/// `MLModel(contentsOf:)`, which read only the given directory. Compute units are
/// CPU + Neural Engine only, never the GPU (PRD §9): FluidAudio's default ASR
/// configuration is `.cpuAndNeuralEngine` (preprocessor pinned to CPU), and the VAD
/// runs on the CPU.
public actor EngineProvider {
    public static let shared = EngineProvider(modelsDirectory: ModelCatalog.bundledModelsDirectory)

    public let modelsDirectory: URL

    private var recognizerInstance: ParakeetRecognizer?
    private var vadManager: VadManager?
    private var preparation: Task<Void, Error>?

    /// Seconds per step of the last successful `prepare` (for the M0 report):
    /// "speechModel", "voiceDetector", "total". The first launch includes the
    /// Neural Engine compilation.
    public private(set) var lastPreparationTimings: [String: TimeInterval] = [:]

    public init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
    }

    public var isPrepared: Bool {
        recognizerInstance != nil && vadManager != nil
    }

    /// Loads all models. Safe to call repeatedly and concurrently: later callers wait
    /// for the load already in progress.
    public func prepare(progress: @escaping @Sendable (EnginePreparationStep) -> Void) async throws {
        if isPrepared {
            progress(.ready)
            return
        }
        if let preparation {
            try await preparation.value
            progress(.ready)
            return
        }
        let task = Task { try await self.load(progress: progress) }
        preparation = task
        defer { preparation = nil }
        try await task.value
    }

    public func recognizer() async throws -> any SpeechRecognizer {
        guard let recognizerInstance else { throw EngineError.notPrepared }
        return recognizerInstance
    }

    public func makeVoiceActivityDetector() async throws -> any VoiceActivityDetector {
        guard let vadManager else { throw EngineError.notPrepared }
        return SileroVoiceActivityDetector(manager: vadManager)
    }

    // MARK: - Loading

    private func load(progress: @escaping @Sendable (EnginePreparationStep) -> Void) async throws {
        ModelHub.offlineMode = true

        let missing = ModelCatalog.missingFiles(in: modelsDirectory)
        guard missing.isEmpty else { throw EngineError.modelsMissing(missing) }

        let start = Date()
        var timings: [String: TimeInterval] = [:]

        progress(.loadingSpeechModel)
        let asrDirectory = modelsDirectory.appendingPathComponent(ModelCatalog.parakeetUltraFolder, isDirectory: true)
        let asrStart = Date()
        // loadLocal is synchronous and slow on first launch (Neural Engine compilation):
        // keep it off the actor.
        let models = try await Task.detached(priority: .userInitiated) {
            try AsrModels.loadLocal(
                from: asrDirectory,
                version: .ultra,
                configuration: AsrModels.defaultConfiguration()
            )
        }.value
        let asrManager = AsrManager(config: .default)
        try await asrManager.loadModels(models)
        timings["speechModel"] = Date().timeIntervalSince(asrStart)

        progress(.loadingVoiceDetector)
        let vadURL = modelsDirectory
            .appendingPathComponent(ModelCatalog.sileroVadFolder, isDirectory: true)
            .appendingPathComponent(ModelCatalog.sileroVadFile, isDirectory: true)
        let vadStart = Date()
        let vad = try await Task.detached(priority: .userInitiated) {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuOnly
            let model = try MLModel(contentsOf: vadURL, configuration: configuration)
            return VadManager(config: VadConfig(computeUnits: .cpuOnly), vadModel: model)
        }.value
        timings["voiceDetector"] = Date().timeIntervalSince(vadStart)

        timings["total"] = Date().timeIntervalSince(start)
        recognizerInstance = ParakeetRecognizer(manager: asrManager)
        vadManager = vad
        lastPreparationTimings = timings
        progress(.ready)
    }
}
