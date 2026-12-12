// swift-tools-version: 6.2
import PackageDescription

// MowaEngine: Apple-only adapters that plug FluidAudio (Parakeet Ultra, Silero VAD)
// and the microphone into MowaCore's contracts.
//
// FluidAudio is pulled with `traits: []`, which opts out of its default
// `NemoTextProcessing` trait (the NeMo text-normalisation engine, used only by
// TTS/ITN and with no Polish). Traits need Swift 6.2 / Xcode 26. FluidAudio has no
// separate ASR-only or Diarizer trait in 0.17.7: ASR, VAD and diarization are
// always compiled.
let package = Package(
    name: "MowaEngine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MowaEngine", targets: ["MowaEngine"]),
    ],
    dependencies: [
        .package(path: "../MowaCore"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: []),
    ],
    targets: [
        .target(
            name: "MowaEngine",
            dependencies: [
                .product(name: "MowaCore", package: "MowaCore"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
    ]
)
