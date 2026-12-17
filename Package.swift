// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EpsilonChess",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "EpsilonChess", targets: ["EpsilonChessApp"]),
        .library(name: "ChessCore", targets: ["ChessCore"]),
    ],
    targets: [
        .binaryTarget(name: "EpsilonEngineFFI", path: "Frameworks/EpsilonEngine.xcframework"),
        .target(name: "ChessCore", dependencies: ["EpsilonEngineFFI"], resources: [.process("Resources")]),
        .executableTarget(name: "EpsilonChessApp", dependencies: ["ChessCore"]),
        .testTarget(name: "EpsilonChessAppTests", dependencies: ["EpsilonChessApp", "ChessCore"]),
        .testTarget(name: "ChessCoreTests", dependencies: ["ChessCore"]),
        .testTarget(name: "EpsilonChessAppTests", dependencies: ["EpsilonChessApp", "ChessCore"]),
    ]
)
