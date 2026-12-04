// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterVoice2",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    dependencies: [
        // Pinned to the tested revision (main as of 0.9.2); bump deliberately, not via branch tracking.
        .package(url: "https://github.com/FluidInference/FluidAudio", revision: "a95ec26ee05f19b5f6e69c62e1d4fae420537730"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        // Whisper (large-v3, large-v3-turbo) on MLX, in-process. Exact: the Whisper sources are
        // what we depend on, and a bump must be re-measured. Needs a Swift >= 6.3 toolchain to read
        // the MLX manifests (this manifest can stay at tools 6.2) and the Xcode Metal Toolchain
        // component, because `swift build` compiles MLX's shaders into mlx-swift_Cmlx.bundle.
        .package(url: "https://github.com/Blaizzy/mlx-audio-swift", exact: "0.2.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.33.0")
    ],
    targets: [
        // Foundation-only pure-logic library so it can be unit-tested without the
        // FluidAudio/CoreAudio/AppKit surface or TCC permissions.
        .target(
            name: "BetterVoiceCore",
            path: "Sources/BetterVoiceCore"
        ),
        .executableTarget(
            name: "BetterVoice2",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLX", package: "mlx-swift"),
                "BetterVoiceCore"
            ],
            path: "Sources",
            exclude: ["BetterVoiceCore"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [.define("BENCH", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "BetterVoiceCoreTests",
            dependencies: ["BetterVoiceCore"],
            path: "Tests/BetterVoiceCoreTests"
        )
    ]
)
