// swift-tools-version: 6.0
// build.sh builds this and wraps the binary into Waffle.app.
import PackageDescription

let package = Package(
    name: "Waffle",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Speech recognition (Parakeet), voice detection and speaker diarization, all Core ML on the Neural Engine.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.5"),
    ],
    targets: [
        .executableTarget(
            name: "Waffle",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), "LocalVQEAECFrontend"],
            path: "Sources/Waffle",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // CI's end-to-end check with the real models (`swift run -c release WaffleCheck`); shares the app's Logic.swift and Engine.swift.
        .executableTarget(
            name: "WaffleCheck",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/WaffleCheck",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The echo bench (`swift run -c release WaffleBench <set dir> <cache dir>`, see Tools/echo/main.swift); shares Logic.swift, Engine.swift and Echo.swift.
        .executableTarget(
            name: "WaffleBench",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), "LocalVQEAECFrontend"],
            path: "Tools/echo",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // LocalVQE's echo filter (delay estimation, adaptive filter) in C++, from soniqo/speech-swift: see assets/localvqe/README.md.
        .target(name: "LocalVQEAECFrontend", path: "Sources/LocalVQEAECFrontend", publicHeadersPath: "include"),
    ]
)
