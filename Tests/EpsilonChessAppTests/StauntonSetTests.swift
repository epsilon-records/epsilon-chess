#if os(macOS)
import AppKit
import ChessCore
import SceneKit
import XCTest
@testable import EpsilonChessApp

final class StauntonSetTests: XCTestCase {
    @MainActor
    func testSharedGeometryAndIndependentMotion() async throws {
        let set = StauntonSet()
        var meshes = Set<ObjectIdentifier>()
        for color in PieceColor.allCases {
            for kind in PieceKind.allCases {
                let piece = Piece(kind, color)
                let first = set.node(for: piece)
                let second = set.node(for: piece)
                let mesh = try XCTUnwrap(first.childNodes.first?.geometry)
                XCTAssertTrue(mesh === second.childNodes.first?.geometry)
                XCTAssertTrue(meshes.insert(ObjectIdentifier(mesh)).inserted)
                first.position.x = 2
                first.opacity = 0
                XCTAssertEqual(second.position.x, 0)
                XCTAssertEqual(second.opacity, 1)
            }
        }
    }

    @MainActor
    func testPickingEveryPieceFromBothSidesAndIgnoringShadows() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "SceneKit needs Metal")
        let coordinator = SceneKitBoardRepresentable.Coordinator()
        let root = coordinator.scene.rootNode
        SceneKitBoardRepresentable.updateCamera(root: root, perspective: .cinematic)
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 640, height: 640))
        view.scene = coordinator.scene
        view.pointOfView = try XCTUnwrap(root.childNode(withName: "board_camera", recursively: false))
        for whiteBelow in [true, false] {
            var pieces = [(SCNNode, Int)]()
            for color in PieceColor.allCases {
                let rank = color == .white ? 1 : 6
                for (file, kind) in PieceKind.allCases.enumerated() {
                    let square = rank * 8 + file + 1
                    let tile = try XCTUnwrap(BoardCoordinates.displayPosition(for: square, whiteAtBottom: whiteBelow))
                    let piece = coordinator.pieceSet.node(for: Piece(kind, color))
                    piece.name = "piece_\(rank)_\(file + 1)"
                    piece.position = SCNVector3(Float(tile.column) - 3.5, 0.06, Float(tile.row) - 3.5)
                    root.addChildNode(piece)
                    pieces.append((piece, square))
                }
            }
            _ = view.snapshot()
            for (piece, expected) in pieces {
                let bounds = piece.boundingBox
                XCTAssertLessThanOrEqual(bounds.max.x, 0.5)
                XCTAssertGreaterThanOrEqual(bounds.min.x, -0.5)
                XCTAssertLessThanOrEqual(bounds.max.z, 0.5)
                XCTAssertGreaterThanOrEqual(bounds.min.z, -0.5)
                XCTAssertGreaterThan(bounds.max.y, 0.55)
                XCTAssertLessThan(bounds.max.y, 1.3)

                let p = piece.position
                let base = view.projectPoint(SCNVector3(p.x, 0.2, p.z))
                let hit = CGPoint(x: base.x, y: base.y)
                let square = try XCTUnwrap(scenePieceSquare(at: hit, in: view))
                XCTAssertEqual(square, expected)
                XCTAssertEqual(sceneBoardSquare(at: hit, in: view, whiteAtBottom: whiteBelow), square)
                let shadow = view.projectPoint(SCNVector3(p.x + 0.37, 0.062, p.z + 0.36))
                XCTAssertNil(scenePieceSquare(at: CGPoint(x: shadow.x, y: shadow.y), in: view))
            }
            pieces.forEach { $0.0.removeFromParentNode() }
        }
    }
}
#endif
