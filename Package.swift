// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ProcedureChess",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ProcedureChess", targets: ["ProcedureChessApp"]),
        .library(name: "ChessCore", targets: ["ChessCore"]),
    ],
    targets: [
        .target(name: "ChessCore"),
        .executableTarget(name: "ProcedureChessApp", dependencies: ["ChessCore"]),
        .testTarget(name: "ChessCoreTests", dependencies: ["ChessCore"]),
    ]
)
