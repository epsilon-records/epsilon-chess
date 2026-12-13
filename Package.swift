// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EpsilonChess",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "EpsilonChess", targets: ["EpsilonChessApp"]),
        .library(name: "ChessCore", targets: ["ChessCore"]),
    ],
    targets: [
        .target(name: "ChessCore"),
        .executableTarget(name: "EpsilonChessApp", dependencies: ["ChessCore"]),
        .testTarget(name: "ChessCoreTests", dependencies: ["ChessCore"]),
    ]
)
