import Foundation

/// Where the bundled models live and which files must be there.
///
/// Layout inside the app bundle (folder reference `Models`), mirroring the Hugging Face
/// repo folder names FluidAudio 0.17.7 uses (`Repo.folderName`):
///
///     Models/parakeet-ultra-coreml/Preprocessor.mlmodelc
///     Models/parakeet-ultra-coreml/Encoder.mlmodelc
///     Models/parakeet-ultra-coreml/Decoder.mlmodelc
///     Models/parakeet-ultra-coreml/JointDecisionv3.mlmodelc
///     Models/parakeet-ultra-coreml/parakeet_vocab.json
///     Models/silero-vad-coreml/silero-vad-unified-256ms-v6.2.1.mlmodelc
public enum ModelCatalog {
    public static let parakeetUltraFolder = "parakeet-ultra-coreml"
    /// ModelNames.ASR for `.ultra` (v3 contract, single int8 encoder build).
    public static let parakeetUltraFiles = [
        "Preprocessor.mlmodelc",
        "Encoder.mlmodelc",
        "Decoder.mlmodelc",
        "JointDecisionv3.mlmodelc",
        "parakeet_vocab.json",
    ]

    public static let sileroVadFolder = "silero-vad-coreml"
    /// ModelNames.VAD.sileroVadFile in FluidAudio 0.17.7.
    public static let sileroVadFile = "silero-vad-unified-256ms-v6.2.1.mlmodelc"

    /// The `Models` folder reference in the main bundle.
    public static var bundledModelsDirectory: URL {
        Bundle.main.url(forResource: "Models", withExtension: nil)
            ?? Bundle.main.bundleURL.appendingPathComponent("Models", isDirectory: true)
    }

    /// Relative paths of required files that are missing under `modelsDirectory`.
    public static func missingFiles(in modelsDirectory: URL) -> [String] {
        let required = parakeetUltraFiles.map { "\(parakeetUltraFolder)/\($0)" }
            + ["\(sileroVadFolder)/\(sileroVadFile)"]
        return required.filter {
            !FileManager.default.fileExists(atPath: modelsDirectory.appendingPathComponent($0).path)
        }
    }
}
