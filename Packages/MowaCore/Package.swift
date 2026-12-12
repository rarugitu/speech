// swift-tools-version: 6.0
import PackageDescription

// MowaCore: platform-independent dictation logic (segmentation, on-disk audio
// buffer, pipeline, search normalisation, export). No Apple-only frameworks,
// so it builds and tests on Linux as well as macOS/iOS.
let package = Package(
    name: "MowaCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MowaCore", targets: ["MowaCore"]),
    ],
    targets: [
        .target(name: "MowaCore"),
        .testTarget(name: "MowaCoreTests", dependencies: ["MowaCore"]),
    ]
)
