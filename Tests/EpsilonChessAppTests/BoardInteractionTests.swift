#if os(macOS)
import AppKit
import ChessCore
import SceneKit
import XCTest
@testable import EpsilonChessApp

final class BoardInteractionTests: XCTestCase {
    @MainActor
    func testBoardPerspectiveMigrationAndRelaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(BoardPerspective.allCases.map(\.name), ["Classic 2D", "3D"])
        XCTAssertEqual(AppSettings(defaults: defaults).boardPerspective, .flat)
        defaults.set("future", forKey: "boardPerspective")
        XCTAssertEqual(AppSettings(defaults: defaults).boardPerspective, .flat)
        XCTAssertEqual(defaults.string(forKey: "boardPerspective"), "future")
        let data = Data([1, 2, 3])
        defaults.set(data, forKey: "boardAnnotations.v1")
        for legacy in ["isometric", "cinematic"] {
            defaults.set(legacy, forKey: "boardPerspective")
            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.boardPerspective, .cinematic)
            XCTAssertEqual(defaults.string(forKey: "boardPerspective"), "cinematic")
            XCTAssertEqual(AppSettings(defaults: defaults).boardPerspective, .cinematic)
            settings.boardPerspective = .flat
            XCTAssertEqual(AppSettings(defaults: defaults).boardPerspective, .flat)
            settings.boardPerspective = .cinematic
            XCTAssertEqual(AppSettings(defaults: defaults).boardPerspective, .cinematic)
            XCTAssertEqual(defaults.data(forKey: "boardAnnotations.v1"), data)
        }
    }

    @MainActor
    func test3DCameraAndProjectedSquarePicking() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "SceneKit needs Metal")
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 512, height: 512))
        let scene = SceneKitBoardRepresentable.Coordinator().scene
        let root = scene.rootNode
        SceneKitBoardRepresentable.updateCamera(root: root, perspective: .cinematic)
        let camera = try XCTUnwrap(root.childNode(withName: "board_camera", recursively: false))
        XCTAssertEqual(camera.camera?.usesOrthographicProjection, false)
        XCTAssertEqual(camera.camera?.fieldOfView, 46)
        XCTAssertEqual(camera.position.x, 0)
        XCTAssertEqual(camera.position.y, 8)
        XCTAssertEqual(camera.position.z, 14)
        view.scene = scene
        view.pointOfView = camera
        _ = view.snapshot()
        for row in 0..<8 {
            for column in 0..<8 {
                let point = view.projectPoint(SCNVector3(Float(column) - 3.5, 0.06, Float(row) - 3.5))
                let hit = CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
                XCTAssertTrue(view.bounds.contains(hit))
                for whiteBelow in [true, false] {
                    let expected = whiteBelow ? (7 - row) * 8 + column : row * 8 + 7 - column
                    XCTAssertEqual(sceneBoardSquare(at: hit, in: view, whiteAtBottom: whiteBelow), expected)
                    XCTAssertEqual(
                        BoardProjection.annotationSquare(
                            near: view.unprojectPoint(SCNVector3(point.x, point.y, 0)),
                            far: view.unprojectPoint(SCNVector3(point.x, point.y, 1)),
                            whiteAtBottom: whiteBelow), expected)
                }
            }
        }
    }

    func testSecondaryHitsFollowOrientationAndRejectOutsidePoints() {
        for side: CGFloat in [336, 532, 652, 712, 960] {
            let size = CGSize(width: side, height: side)
            for whiteBelow in [true, false] {
                for row in 0..<8 {
                    for column in 0..<8 {
                        let center = CGPoint(
                            x: (CGFloat(column) + 0.5) * side / 8,
                            y: (CGFloat(row) + 0.5) * side / 8)
                        let expected = whiteBelow ? (7 - row) * 8 + column : row * 8 + 7 - column
                        XCTAssertEqual(
                            BoardAnnotationGesture.square(at: center, size: size, whiteAtBottom: whiteBelow), expected)
                    }
                }
                for point in [CGPoint(x: -1, y: 0), CGPoint(x: side, y: 0), CGPoint(x: 0, y: side)] {
                    XCTAssertNil(BoardAnnotationGesture.square(at: point, size: size, whiteAtBottom: whiteBelow))
                }
            }
        }
        XCTAssertNil(BoardAnnotationGesture.square(at: .zero, size: .zero, whiteAtBottom: true))
    }

    @MainActor
    private func withBoard(_ test: () throws -> Void) rethrows {
        let settings = AppSettings.shared
        let saved = (
            settings.enablePremoves, settings.confirmMove, settings.autoQueen, settings.soundsEnabled,
            settings.learnOpeningMoves, settings.timeControlCode, settings.allowTakebacks
        )
        let defaults = UserDefaults.standard
        let keys = [
            "boardAnnotations.v1", "enablePremoves", "confirmMove", "autoQueen", "soundsEnabled",
            "learnOpeningMoves", "timeControl", "allowTakebacks",
        ]
        let raw = keys.map { defaults.object(forKey: $0) }
        defer {
            (
                settings.enablePremoves, settings.confirmMove, settings.autoQueen, settings.soundsEnabled,
                settings.learnOpeningMoves, settings.timeControlCode, settings.allowTakebacks
            ) = saved
            for (key, value) in zip(keys, raw) { defaults.set(value, forKey: key) }
        }
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.autoQueen = false
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        settings.timeControl = nil
        settings.allowTakebacks = true
        try test()
    }

    @MainActor
    func testStationarySecondaryClickOnE3DuringE2E4() async throws {
        try withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .white) { _ in }
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
            let e3 = Sq.parse("e3")!, e4 = Sq.parse("e4")!
            XCTAssertEqual(model.boardMotion?.legs.first?.to, e4)
            let input = BoardMouseInput()
            for flipped in [false, true] {
                model.flipped = flipped
                input.target = BoardAnnotationTarget(model: model) { _ in }
                // The ray crosses e3 at tile height even while the e4 node is above it.
                let sign: Float = flipped ? -1 : 1
                let hit = BoardProjection.annotationSquare(
                    near: SCNVector3(sign * 0.5, 1.06, sign * 2.5),
                    far: SCNVector3(sign * 0.5, -0.94, sign * 0.5),
                    whiteAtBottom: model.whiteAtBottom)
                XCTAssertEqual(hit, e3)
                XCTAssertTrue(input.handle(.rightMouseDown, at: hit))
                XCTAssertTrue(input.handle(.rightMouseUp, at: hit))
                XCTAssertEqual(model.annotationSquares.contains(e3), !flipped)
                // Even a changed hit without a drag event cannot create an arrow.
                XCTAssertTrue(input.handle(.rightMouseDown, at: e4))
                XCTAssertTrue(input.handle(.rightMouseUp, at: e3))
                XCTAssertFalse(model.annotationSquares.contains(e4))
                XCTAssertTrue(model.annotationArrows.isEmpty)
            }
            XCTAssertNil(
                BoardProjection.annotationSquare(
                    near: SCNVector3(0, 1, 0), far: SCNVector3(1, 1, 1),
                    whiteAtBottom: true))
            XCTAssertNil(
                BoardProjection.annotationSquare(
                    near: SCNVector3(4, 1, 0), far: SCNVector3(4, -1, 0),
                    whiteAtBottom: true))
        }
    }

    @MainActor
    func testFinalPlyReviewClearsSceneTravelButOverlayRedrawKeepsIt() async throws {
        try withBoard {
            let start = try XCTUnwrap(Position(fen: "7k/P7/6K1/8/8/8/8/8 w - - 0 1"))
            let model = GameModel(competitive: true, record: GameRecord(start: start), human: .white) { _ in }
            let coordinator = SceneKitBoardRepresentable.Coordinator()
            coordinator.scene.isPaused = true
            let root = coordinator.scene.rootNode
            @MainActor func redraw(selected: Int? = nil) {
                let overlays = BoardOverlayState(
                    badgeSquare: nil, badge: nil, selectedSquare: selected, keyboardSquare: nil,
                    legalTargets: [], showLegalMoves: false, lastMoveSquares: [], checkedKing: nil,
                    checkmateKing: nil, hintSquares: [], arrows: [], annotationSquares: [],
                    annotationTarget: nil, motion: model.boardMotion, reduceMotion: false)
                let board = SceneKitBoardRepresentable(
                    projection: BoardProjection(), pieces: model.position.board, whiteAtBottom: true,
                    theme: .green, perspective: .cinematic, overlays: overlays,
                    onSquareTap: { _ in }, onBeginDrag: { _ in false }, onDrop: { _, _ in })
                board.updatePieces(in: root, coordinator: coordinator)
            }
            redraw()
            // Promotion delivers mate, so reviewing this ply keeps the same board.
            model.play(try XCTUnwrap(start.legalMoves().first { $0.uci == "a7a8q" }))
            XCTAssertNotNil(model.result)
            redraw()
            let traveling = root.childNodes.filter { $0.name == "piece_7_0" }
            XCTAssertEqual(traveling.count, 2)
            XCTAssertTrue(traveling.contains { $0.opacity == 0 })
            redraw(selected: Sq.parse("a8"))
            XCTAssertTrue(traveling.allSatisfy { $0.parent === root })

            let final = model.position
            model.reviewMove(1)
            XCTAssertEqual(model.reviewPly, 1)
            XCTAssertEqual(model.position, final)
            XCTAssertNil(model.boardMotion)
            redraw()
            XCTAssertTrue(traveling.allSatisfy { $0.parent == nil })
            let committed = root.childNodes.filter { $0.name == "piece_7_0" }
            XCTAssertEqual(committed.count, 1)
            let queen = try XCTUnwrap(committed.first)
            XCTAssertEqual(queen.opacity, 1)
            XCTAssertEqual(queen.position.x, -3.5)
            XCTAssertEqual(queen.position.z, -3.5)
            redraw()
            XCTAssertTrue(queen.parent === root)
        }
    }

    @MainActor
    func testConfirmationCancelsSecondaryDragAndBlocksMarksUntilDismissed() async throws {
        withBoard {
            AppSettings.shared.confirmMove = true
            let model = GameModel(competitive: true, record: GameRecord(), human: .white) { _ in }
            let input = BoardMouseInput()
            var preview: BoardAnnotationArrow?
            input.target = BoardAnnotationTarget(model: model) { preview = $0 }
            let from = Sq.parse("e2")!, to = Sq.parse("e4")!
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
            XCTAssertNotNil(preview)

            model.tap(from)
            model.tap(to)
            XCTAssertFalse(BoardAnnotationTarget.isEnabled(on: model))
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            XCTAssertNil(preview)
            XCTAssertFalse(input.handle(.rightMouseDown, at: to))
            BoardAnnotationGesture(from: to).finish(at: to, on: model)
            var drag = BoardAnnotationGesture(from: from)
            _ = drag.drag(to: to)
            drag.finish(at: to, on: model)
            XCTAssertEqual(model.pendingMove?.uci, "e2e4")
            XCTAssertTrue(model.annotationSquares.isEmpty)
            XCTAssertTrue(model.annotationArrows.isEmpty)

            model.cancelPendingMove()
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            XCTAssertTrue(input.handle(.rightMouseDown, at: to))
            XCTAssertTrue(input.handle(.rightMouseUp, at: to))
            XCTAssertEqual(model.annotationSquares, [to])
            XCTAssertTrue(model.record.moves.isEmpty)
        }
    }

    @MainActor
    func testFinalPlyReviewInvalidatesPreviewWithoutPositionChange() async throws {
        try withBoard {
            var game = try PGNImporter.importGame("1. e4 e5 *").game
            game.agreeDraw()
            let model = GameModel(competitive: true, record: game)
            let live = model.position
            let input = BoardMouseInput()
            var preview: BoardAnnotationArrow?
            let target = BoardAnnotationTarget(model: model) { preview = $0 }
            input.target = target
            XCTAssertTrue(input.handle(.rightMouseDown, at: 0))
            XCTAssertTrue(input.handle(.rightMouseDragged, at: 8))
            XCTAssertNotNil(preview)
            model.reviewMove(game.moves.count)
            XCTAssertEqual(model.position, live)
            XCTAssertEqual(model.reviewPly, game.moves.count)
            // BoardView observes this same context to clear the preview immediately.
            XCTAssertNotEqual(target.context, BoardAnnotationTarget.Context(model))
            XCTAssertFalse(input.handle(.rightMouseUp, at: 8))
            XCTAssertNil(preview)
            XCTAssertTrue(model.annotationArrows.isEmpty)
        }
    }

    @MainActor
    func testShiftRightClickQueuesOnlyDuringEngineTurn() async {
        withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .black) { _ in }
            let input = BoardMouseInput()
            input.target = BoardAnnotationTarget(model: model) { _ in }
            let from = Sq.parse("e7")!, to = Sq.parse("e5")!
            XCTAssertTrue(input.handle(.rightMouseDown, at: from, shift: true))
            XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
            XCTAssertTrue(input.handle(.rightMouseUp, at: from))
            XCTAssertNil(model.selected)
            XCTAssertTrue(input.handle(.rightMouseDown, at: from, shift: true))
            XCTAssertTrue(input.handle(.rightMouseUp, at: from))
            XCTAssertEqual(model.selected, from)
            XCTAssertTrue(input.handle(.rightMouseDown, at: to, shift: true))
            input.escape()
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            XCTAssertNil(model.selected)
            XCTAssertTrue(input.handle(.rightMouseDown, at: to, shift: true))
            XCTAssertTrue(input.handle(.rightMouseUp, at: to))
            XCTAssertNil(model.premove)
            for square in [from, to] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: square, shift: true))
                XCTAssertTrue(input.handle(.rightMouseUp, at: square))
            }
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            input.escape()
            XCTAssertEqual(model.premove?.uci, "e7e5")
            XCTAssertTrue(model.annotationSquares.isEmpty)
            XCTAssertTrue(model.annotationArrows.isEmpty)

            let live = GameModel(competitive: true, record: GameRecord(), human: .white) { _ in }
            input.target = BoardAnnotationTarget(model: live) { _ in }
            live.tap(Sq.parse("e2")!)
            let destination = Sq.parse("e4")!
            XCTAssertTrue(input.handle(.rightMouseDown, at: destination, shift: true))
            XCTAssertTrue(input.handle(.rightMouseUp, at: destination))
            XCTAssertTrue(live.record.moves.isEmpty)
            XCTAssertNil(live.premove)
            XCTAssertTrue(live.annotationSquares.isEmpty)
        }
    }

    @MainActor
    func testSecondaryTogglePreviewAndCancellationPreservePremove() async throws {
        withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .black) { _ in }
            let from = Sq.parse("e7")!, to = Sq.parse("e5")!
            model.tap(from)
            model.tap(to)
            let input = BoardMouseInput()
            var preview: BoardAnnotationArrow?
            input.target = BoardAnnotationTarget(model: model) { preview = $0 }
            XCTAssertFalse(input.handle(.leftMouseDown, at: from))
            XCTAssertFalse(input.handle(.rightMouseDown, at: nil))
            XCTAssertFalse(input.handle(.rightMouseUp, at: from))
            XCTAssertTrue(input.handle(.rightMouseDown, at: to))
            XCTAssertTrue(input.handle(.rightMouseUp, at: to))
            XCTAssertNil(model.premove)
            XCTAssertTrue(model.annotationSquares.isEmpty)
            for marked in [true, false] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: to))
                XCTAssertEqual(model.annotationSquares.contains(to), marked)
            }

            model.tap(from)
            model.tap(to)
            let arrow = BoardAnnotationArrow(from: from, to: to)
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
            XCTAssertEqual(preview, arrow)
            XCTAssertTrue(model.annotationArrows.isEmpty)
            input.cancel()
            XCTAssertNil(preview)
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            for end in [nil, from] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: from))
                XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: end))
                XCTAssertNil(preview)
                XCTAssertTrue(model.annotationSquares.isEmpty)
                XCTAssertTrue(model.annotationArrows.isEmpty)
            }
            for marked in [true, false] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: from))
                XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: to))
                XCTAssertEqual(model.annotationArrows, marked ? [arrow] : [])
            }
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            model.flipped.toggle()
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            XCTAssertTrue(model.annotationArrows.isEmpty)
            XCTAssertEqual(model.premove?.uci, "e7e5")
            XCTAssertTrue(model.record.moves.isEmpty)
        }
    }

    @MainActor
    func testPickerBlocksSecondaryInputAndFlightUntilPromotionCommits() async throws {
        try withBoard {
            for (fen, from, to) in [
                ("4k3/P7/8/8/8/8/8/4K3 w - - 0 1", "a7", "a8"),
                ("4k3/8/8/8/8/8/6p1/4K2R b - - 0 1", "g2", "h1"),
            ] {
                let start = try XCTUnwrap(Position(fen: fen))
                let model = GameModel(competitive: true, record: GameRecord(start: start), human: start.sideToMove) {
                    _ in
                }
                let origin = Sq.parse(from)!, destination = Sq.parse(to)!
                let target = BoardAnnotationTarget(model: model) { _ in }
                model.tap(origin)
                model.tap(destination)
                let choice = try XCTUnwrap(model.promotionChoices)
                XCTAssertFalse(target.isCurrent)
                var drag = BoardAnnotationGesture(from: origin)
                _ = drag.drag(to: destination)
                drag.finish(at: destination, on: model)
                BoardAnnotationGesture(from: destination).finish(at: destination, on: model)
                XCTAssertTrue(model.annotationArrows.isEmpty)
                XCTAssertTrue(model.annotationSquares.isEmpty)
                XCTAssertNil(model.boardMotion)
                PromotionAction.cancel.activate(on: model, for: choice)
                XCTAssertNil(model.boardMotion)
                XCTAssertTrue(model.record.moves.isEmpty)
                model.flipped.toggle()
                model.tap(origin)
                model.tap(destination)
                let current = try XCTUnwrap(model.promotionChoices)
                PromotionAction.piece(.queen).activate(on: model, for: choice)
                XCTAssertNil(model.boardMotion)
                PromotionAction.piece(.knight).activate(on: model, for: current)
                XCTAssertNil(model.promotionChoices)
                XCTAssertEqual(
                    model.boardMotion?.legs,
                    [.init(from: origin, to: destination, piece: Piece(.pawn, start.sideToMove))])
                XCTAssertEqual(model.position.board[destination], Piece(.knight, start.sideToMove))
            }
        }
    }

    @MainActor
    func testPromotionPremoveAnimatesOnlyWhenTheReplyMakesItLegal() async throws {
        try withBoard {
            let start = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/1p6/4K3 w - - 0 1"))
            var reply: GameModel.ReplyHandler?
            let model = GameModel(competitive: true, record: GameRecord(start: start), human: .black) { reply = $0 }
            let from = Sq.parse("b2")!, to = Sq.parse("b1")!
            XCTAssertTrue(model.beginDrag(from))
            model.drop(from: from, to: to)
            let choice = try XCTUnwrap(model.promotionChoices)
            XCTAssertTrue(choice.isPremove)
            PromotionAction.piece(.rook).activate(on: model, for: choice)
            XCTAssertEqual(model.premove?.uci, "b2b1r")
            XCTAssertNil(model.boardMotion)
            let finish = try XCTUnwrap(reply)
            let move = try XCTUnwrap(start.legalMoves().first { $0.uci == "e1f1" })
            finish(
                Decision(
                    move: move, san: start.san(move), source: .quiet, summary: "", notes: [], line: "", evaluation: nil)
            )
            XCTAssertEqual(model.record.moves.map(\.uci), ["e1f1", "b2b1r"])
            XCTAssertEqual(model.boardMotion?.legs, [.init(from: from, to: to, piece: Piece(.pawn, .black))])
            XCTAssertEqual(model.position.board[to], Piece(.rook, .black))
        }
    }

    @MainActor
    func testMotionForCastlingCaptureAndEnPassant() async throws {
        try withBoard {
            let castles = "r3k2r/8/8/8/8/8/8/R3K2R"
            for (fen, uci, paths) in [
                (castles + " w KQkq - 0 1", "e1g1", ["e1g1", "h1f1"]),
                (castles + " b KQkq - 0 1", "e8c8", ["e8c8", "a8d8"]),
                (castles + " w KQkq - 0 1", "a1a8", ["a1a8"]),
                ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", "e5d6", ["e5d6"]),
            ] {
                let start = try XCTUnwrap(Position(fen: fen))
                let model = GameModel(competitive: true, record: GameRecord(start: start), human: start.sideToMove) {
                    _ in
                }
                model.play(try XCTUnwrap(start.legalMoves().first { $0.uci == uci }))
                let motion = try XCTUnwrap(model.boardMotion)
                XCTAssertEqual(motion.legs.map { Sq.name($0.from) + Sq.name($0.to) }, paths)
                for leg in motion.legs {
                    XCTAssertNil(model.position.board[leg.from])
                    XCTAssertEqual(model.position.board[leg.to], leg.piece)
                }
                if uci == "e5d6" { XCTAssertNil(model.position.board[Sq.parse("d5")!]) }
                XCTAssertNil(motion.playback(reduceMotion: true, alreadyShown: nil))
                XCTAssertNil(motion.playback(reduceMotion: false, alreadyShown: motion.id))
                XCTAssertEqual(motion.playback(reduceMotion: false, alreadyShown: nil)?.id, motion.id)
                XCTAssertEqual(model.record.moves.map(\.uci), [uci])
            }
        }
    }

    @MainActor
    func testFlipResetReviewAndUndoInvalidateInputAndMotion() async throws {
        try withBoard {
            let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
            @MainActor func target() -> BoardAnnotationTarget { BoardAnnotationTarget(model: model) { _ in } }
            let initial = target()
            model.flipped.toggle()
            XCTAssertFalse(initial.isCurrent)
            let flipped = target()
            model.newLocalGame()
            XCTAssertFalse(flipped.isCurrent)
            let live = target()
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
            XCTAssertFalse(live.isCurrent)
            XCTAssertNotNil(model.boardMotion)
            let after = target()
            model.reviewMove(0)
            XCTAssertFalse(after.isCurrent)
            XCTAssertNil(model.boardMotion)
            model.reviewMove(nil)
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e7e5" }))
            XCTAssertNotNil(model.boardMotion)
            model.undo()
            XCTAssertNil(model.boardMotion)
            XCTAssertEqual(model.record.moves.count, 1)
        }
    }

    @MainActor
    func testControlClickMenuIgnoresSelectionAfterReply() async throws {
        try withBoard {
            var reply: GameModel.ReplyHandler?
            let model = GameModel(competitive: true, record: GameRecord(), human: .black) { reply = $0 }
            let input = BoardMouseInput()
            var target = BoardAnnotationTarget(model: model) { _ in }
            target.actions = { square in
                [[BoardMenuAction(title: "Highlight") { model.toggleAnnotationSquare(square) }]]
            }
            input.target = target
            let menu = try XCTUnwrap(input.menu(at: Sq.parse("e4"), control: true))
            let finish = try XCTUnwrap(reply)
            let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" })
            finish(Decision(move: move, san: "e4", source: .quiet, summary: "", notes: [], line: "", evaluation: nil))
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            input.target = BoardAnnotationTarget(model: model) { _ in }
            let item = try XCTUnwrap(menu.item(at: 0))
            let selector = try XCTUnwrap(item.action)
            XCTAssertTrue(NSApplication.shared.sendAction(selector, to: item.target, from: item))
            XCTAssertTrue(model.annotationSquares.isEmpty)
        }
    }

    @MainActor
    func testControlClickMenuLeavesOtherButtonsAlone() async {
        withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .white) { _ in }
            let input = BoardMouseInput()
            var chosen: [String] = []
            var target = BoardAnnotationTarget(model: model) { _ in }
            target.actions = { square in
                [
                    [BoardMenuAction(title: "Highlight") { chosen.append(Sq.name(square)) }],
                    [BoardMenuAction(title: "Undo", isEnabled: false) { chosen.append("undo") }],
                ]
            }
            input.target = target
            let e4 = Sq.parse("e4")!
            XCTAssertNil(input.menu(at: e4, control: false))
            XCTAssertNil(input.menu(at: nil, control: true))
            let menu = input.menu(at: e4, control: true)
            XCTAssertEqual(menu?.items.map(\.title), ["Highlight", "", "Undo"])
            XCTAssertEqual(menu?.items.map(\.isEnabled), [true, false, false])
            menu?.performActionForItem(at: 0)
            XCTAssertEqual(chosen, ["e4"])

            // A drag in progress keeps the pointer. A stale position offers nothing.
            XCTAssertTrue(input.handle(.rightMouseDown, at: e4))
            XCTAssertNil(input.menu(at: e4, control: true))
            XCTAssertTrue(input.handle(.rightMouseUp, at: e4))
            XCTAssertEqual(model.annotationSquares, [e4])
            model.flipped.toggle()
            XCTAssertNil(input.menu(at: e4, control: true))
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertNil(model.selected)
        }
    }
}
#endif
