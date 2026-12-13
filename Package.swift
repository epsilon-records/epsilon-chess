// swift-tools-version:5.9
import PackageDescription

// The engine is the Rust crate in engine/. Run scripts/build-engine.sh first: it builds
// Frameworks/EpsilonEngine.xcframework, which ChessCore links.
let package = Package(
    name: "EpsilonChess",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "EpsilonChess", targets: ["EpsilonChessApp"]),
        .library(name: "ChessCore", targets: ["ChessCore"]),
    ],
    targets: [
        .binaryTarget(name: "EpsilonEngineFFI", path: "Frameworks/EpsilonEngine.xcframework"),
        .target(name: "ChessCore", dependencies: ["EpsilonEngineFFI"]),
        .executableTarget(name: "EpsilonChessApp", dependencies: ["ChessCore"]),
        .testTarget(name: "ChessCoreTests", dependencies: ["ChessCore"]),
    ]
)
