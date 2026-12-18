// swift-tools-version: 6.2
import PackageDescription

// Mac tool for task T1 in docs/M4-TASKS.md. Not part of the app.
// Open this file in Xcode, choose "My Mac" and press ⌘R.
let package = Package(
    name: "vocabulary-trial",
    platforms: [.macOS(.v14)],
    dependencies: [
        // The same version and traits as Packages/MowaEngine.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "VocabularyTrial",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        ),
    ]
)
