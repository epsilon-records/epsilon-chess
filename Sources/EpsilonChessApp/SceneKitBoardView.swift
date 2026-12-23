import ChessCore
import SceneKit
import SwiftUI
#if os(macOS)
import AppKit
private typealias ScenePlatformColor = NSColor
#else
import UIKit
private typealias ScenePlatformColor = UIColor
#endif

/// Read the live camera when placing SwiftUI controls over a rotated or zoomed board.
@MainActor
final class BoardProjection {
    weak var view: SCNView?

    /// Intersect the camera ray with the tile tops, independent of pieces and overlays.
    static func annotationSquare(near: SCNVector3, far: SCNVector3, whiteAtBottom: Bool) -> Int? {
        let dy = far.y - near.y
        guard dy != 0 else { return nil }
        let t = (0.06 - near.y) / dy
        guard (0...1).contains(t) else { return nil }
        let x = near.x + t * (far.x - near.x)
        let z = near.z + t * (far.z - near.z)
        guard (-4..<4).contains(x), (-4..<4).contains(z) else { return nil }
        return BoardCoordinates.square(row: Int(z + 4), column: Int(x + 4), whiteAtBottom: whiteAtBottom)
    }

    func center(_ square: BoardGridCoordinate, size: CGFloat) -> CGPoint? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let point = view.projectPoint(SCNVector3(Float(square.column) - 3.5, 0.06, Float(square.row) - 3.5))
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.z) else { return nil }
        var y = CGFloat(point.y) / view.bounds.height
        #if os(macOS)
        if !view.isFlipped { y = 1 - y }
        #endif
        return CGPoint(x: CGFloat(point.x) / view.bounds.width * size, y: y * size)
    }
}

/// A lightweight SceneKit board. SceneKit supplies real geometry and native orbit/zoom controls.
struct SceneKitBoardView: View {
    let projection: BoardProjection
    let spokenSquare: AccessibilityFocusState<Int?>.Binding
    let pieces: [Piece?]
    let whiteAtBottom: Bool
    let theme: BoardTheme
    let perspective: BoardPerspective
    let overlays: BoardOverlayState
    let onSquareTap: (Int) -> Void
    let onBeginDrag: (Int) -> Bool
    let onDrop: (Int, Int?) -> Void

    private func squareDescription(_ square: Int) -> String {
        var label = Sq.name(square) + ", " + (pieces[square]?.label ?? "empty")
        if square == overlays.badgeSquare, let badge = overlays.badge {
            label += ", " + badge.explanation
        }
        for move in overlays.premoves { label += move.premoveDescription(at: square) }
        return label
            + BoardAnnotationLabel.suffix(for: square, squares: overlays.annotationSquares, arrows: overlays.arrows)
    }

    var body: some View {
        SceneKitBoardRepresentable(
            projection: projection,
            pieces: pieces,
            whiteAtBottom: whiteAtBottom,
            theme: theme,
            perspective: perspective,
            overlays: overlays,
            onSquareTap: onSquareTap,
            onBeginDrag: onBeginDrag,
            onDrop: onDrop
        )
        .id(perspective.rawValue)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel(
            "Three-dimensional chess board. Tap to select, drag pieces to move, drag the board to rotate, and scroll or pinch to zoom."
        )
        .accessibilityRepresentation {
            Grid {
                ForEach(0..<8, id: \.self) { row in
                    GridRow {
                        ForEach(0..<8, id: \.self) { column in
                            let square =
                                BoardCoordinates.square(row: row, column: column, whiteAtBottom: whiteAtBottom) ?? 0
                            Button {
                                onSquareTap(square)
                            } label: {
                                Text(Sq.name(square))
                            }
                            .accessibilityFocused(spokenSquare, equals: square)
                            .accessibilityLabel(squareDescription(square))
                            .accessibilityHint("Double-tap to select this square or move the selected piece here.")
                        }
                    }
                }
            }
        }
    }
}

// Only solid geometry participates in board hits. SceneKit assigns bit 0 by default.
enum BoardSceneCategory {
    static let solid = 1
    static let shadow = 1 << 1
    static let polished = 1 << 2
}

func scenePieceSquare(at point: CGPoint, in view: SCNView) -> Int? {
    for hit in view.hitTest(point, options: [.categoryBitMask: BoardSceneCategory.solid]) {
        var node: SCNNode? = hit.node
        while let current = node {
            if let name = current.name, name.hasPrefix("piece_") {
                let parts = name.split(separator: "_")
                if parts.count == 3, let row = Int(parts[1]), let column = Int(parts[2]),
                    (0..<8).contains(row), (0..<8).contains(column)
                {
                    return row * 8 + column
                }
            }
            node = current.parent
        }
    }
    return nil
}

func sceneBoardSquare(at point: CGPoint, in view: SCNView, whiteAtBottom: Bool) -> Int? {
    guard
        let hit = view.hitTest(point, options: [.categoryBitMask: BoardSceneCategory.solid]).first(where: {
            (-4.0...4.0).contains($0.worldCoordinates.x) && (-4.0...4.0).contains($0.worldCoordinates.z)
        })
    else { return nil }
    let column = Int(floor(hit.worldCoordinates.x + 4))
    let row = Int(floor(hit.worldCoordinates.z + 4))
    guard (0..<8).contains(row), (0..<8).contains(column) else { return nil }
    return BoardCoordinates.square(row: row, column: column, whiteAtBottom: whiteAtBottom)
}

#if os(macOS)
struct SceneKitBoardRepresentable: NSViewRepresentable {
    let projection: BoardProjection
    let pieces: [Piece?]
    let whiteAtBottom: Bool
    let theme: BoardTheme
    let perspective: BoardPerspective
    let overlays: BoardOverlayState
    let onSquareTap: (Int) -> Void
    let onBeginDrag: (Int) -> Bool
    let onDrop: (Int, Int?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        projection.view = view
        view.scene = context.coordinator.scene
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = true
        view.allowsCameraControl = true
        view.cameraControlConfiguration.allowsTranslation = false
        let click = NSClickGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleClick(_:)))
        view.addGestureRecognizer(click)
        let drag = NSPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDrag(_:)))
        drag.delegate = context.coordinator
        view.addGestureRecognizer(drag)
        let input = BoardMouseInput()
        input.attach(to: view) { point, host, whiteAtBottom in
            guard let scene = host as? SCNView else { return nil }
            let x = Float(point.x), y = Float(point.y)
            return BoardProjection.annotationSquare(
                near: scene.unprojectPoint(SCNVector3(x, y, 0)),
                far: scene.unprojectPoint(SCNVector3(x, y, 1)),
                whiteAtBottom: whiteAtBottom
            )
        }
        input.target = overlays.annotationTarget
        context.coordinator.input = input
        context.coordinator.onSquareTap = onSquareTap
        context.coordinator.onBeginDrag = onBeginDrag
        context.coordinator.onDrop = onDrop
        context.coordinator.whiteAtBottom = whiteAtBottom
        updatePieces(in: context.coordinator.scene.rootNode, coordinator: context.coordinator)
        let root = context.coordinator.scene.rootNode
        SceneKitBoardRepresentable.updateCamera(root: root, perspective: perspective)
        view.pointOfView = root.childNode(withName: "board_camera", recursively: false)
        view.defaultCameraController.target = SCNVector3(0, 0, 0)
        SceneKitBoardRepresentable.updateOverlays(
            root: root, coordinator: context.coordinator, overlays: overlays, whiteAtBottom: whiteAtBottom)
        return view
    }

    static func dismantleNSView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.input?.detach()
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.input?.target = overlays.annotationTarget
        context.coordinator.onSquareTap = onSquareTap
        context.coordinator.onBeginDrag = onBeginDrag
        context.coordinator.onDrop = onDrop
        context.coordinator.whiteAtBottom = whiteAtBottom
        updatePieces(in: context.coordinator.scene.rootNode, coordinator: context.coordinator)
        SceneKitBoardRepresentable.updateOverlays(
            root: context.coordinator.scene.rootNode, coordinator: context.coordinator, overlays: overlays,
            whiteAtBottom: whiteAtBottom)
    }

    func updatePieces(in root: SCNNode, coordinator: Coordinator) {
        if coordinator.lastThemeRawValue != theme.rawValue {
            SceneKitBoardRepresentable.updateBoard(root: root, theme: theme)
            coordinator.lastThemeRawValue = theme.rawValue
        }
        if coordinator.contextPerspective != perspective {
            SceneKitBoardRepresentable.updateCamera(root: root, perspective: perspective)
            coordinator.contextPerspective = perspective
        }
        let pieceSignature =
            pieces.map { $0?.label ?? "-" }.joined(separator: "|") + (whiteAtBottom ? ":white" : ":black")
        let motion = overlays.motion?.playback(
            reduceMotion: overlays.reduceMotion || coordinator.lastPieceSignature == nil,
            alreadyShown: coordinator.lastMotionID)
        // Final-ply review clears travel without necessarily changing any squares.
        let motionCleared = coordinator.lastMotionID != nil && overlays.motion == nil
        coordinator.lastMotionID = overlays.motion?.id
        let motionPreferenceChanged = coordinator.reduceMotion != overlays.reduceMotion
        coordinator.reduceMotion = overlays.reduceMotion
        guard coordinator.lastPieceSignature != pieceSignature || motionPreferenceChanged || motionCleared else {
            return
        }
        for node in root.childNodes where node.name?.hasPrefix("piece_") == true {
            node.removeAllActions()
            node.removeFromParentNode()
        }
        for index in pieces.indices {
            guard let piece = pieces[index] else { continue }
            let row = index / 8
            let column = index % 8
            guard let display = BoardCoordinates.displayPosition(for: index, whiteAtBottom: whiteAtBottom) else {
                continue
            }
            let node = coordinator.pieceSet.node(for: piece)
            node.name = "piece_\(row)_\(column)"
            node.position = SCNVector3(Float(display.column) - 3.5, 0.06, Float(display.row) - 3.5)
            root.addChildNode(node)
            if let leg = motion?.legs.first(where: { $0.to == index }),
                let origin = BoardCoordinates.displayPosition(for: leg.from, whiteAtBottom: whiteAtBottom)
            {
                let travel = SCNAction.move(to: node.position, duration: BoardMotion.duration)
                travel.timingMode = .easeInEaseOut
                let start = SCNVector3(Float(origin.column) - 3.5, 0.06, Float(origin.row) - 3.5)
                if leg.piece == piece {
                    node.position = start
                    node.runAction(travel)
                } else {
                    // Travel as a pawn and reveal the promoted piece at the destination.
                    let pawn = coordinator.pieceSet.node(for: leg.piece)
                    pawn.name = node.name
                    pawn.position = start
                    root.addChildNode(pawn)
                    node.opacity = 0
                    node.runAction(.sequence([.wait(duration: BoardMotion.duration), .fadeIn(duration: 0)]))
                    pawn.runAction(.sequence([travel, .removeFromParentNode()]))
                }
            }
        }
        coordinator.lastPieceSignature = pieceSignature
    }

    final class Coordinator: NSObject, NSGestureRecognizerDelegate {
        let pieceSet = StauntonSet()
        var input: BoardMouseInput?
        var lastMotionID: UUID?
        var reduceMotion = false
        let scene = SceneKitBoardRepresentable.makeScene(theme: .green)
        var onSquareTap: ((Int) -> Void)?
        var onBeginDrag: ((Int) -> Bool)?
        var onDrop: ((Int, Int?) -> Void)?
        var dragFromSquare: Int?
        var whiteAtBottom = true
        var contextPerspective: BoardPerspective = .cinematic
        var lastThemeRawValue: String?
        var lastPieceSignature: String?
        var lastOverlaySignature: String?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? NSPanGestureRecognizer,
                let view = pan.view as? SCNView
            else { return true }
            let point = pan.location(in: view)
            let translation = pan.translation(in: view)
            let origin = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            guard let from = scenePieceSquare(at: origin, in: view),
                onBeginDrag?(from) == true
            else { return false }
            dragFromSquare = from
            return true
        }

        @objc func handleDrag(_ gesture: NSPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            switch gesture.state {
            case .ended:
                if let from = dragFromSquare {
                    onDrop?(
                        from, sceneBoardSquare(at: gesture.location(in: view), in: view, whiteAtBottom: whiteAtBottom))
                }
                dragFromSquare = nil
            case .cancelled, .failed:
                dragFromSquare = nil
            default:
                break
            }
        }

        @objc func handleClick(_ gesture: NSClickGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            if let square = sceneBoardSquare(at: point, in: view, whiteAtBottom: whiteAtBottom) {
                onSquareTap?(square)
            }
        }
    }
}
#else
private struct SceneKitBoardRepresentable: UIViewRepresentable {
    let projection: BoardProjection
    let pieces: [Piece?]
    let whiteAtBottom: Bool
    let theme: BoardTheme
    let perspective: BoardPerspective
    let overlays: BoardOverlayState
    let onSquareTap: (Int) -> Void
    let onBeginDrag: (Int) -> Bool
    let onDrop: (Int, Int?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        projection.view = view
        view.scene = context.coordinator.scene
        view.backgroundColor = .clear
        view.autoenablesDefaultLighting = true
        view.allowsCameraControl = true
        view.cameraControlConfiguration.allowsTranslation = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)
        let drag = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDrag(_:)))
        drag.minimumNumberOfTouches = 1
        drag.maximumNumberOfTouches = 1
        drag.delegate = context.coordinator
        view.addGestureRecognizer(drag)
        context.coordinator.onSquareTap = onSquareTap
        context.coordinator.onBeginDrag = onBeginDrag
        context.coordinator.onDrop = onDrop
        context.coordinator.whiteAtBottom = whiteAtBottom
        updatePieces(in: context.coordinator.scene.rootNode, coordinator: context.coordinator)
        let root = context.coordinator.scene.rootNode
        SceneKitBoardRepresentable.updateCamera(root: root, perspective: perspective)
        view.pointOfView = root.childNode(withName: "board_camera", recursively: false)
        view.defaultCameraController.target = SCNVector3(0, 0, 0)
        SceneKitBoardRepresentable.updateOverlays(
            root: root, coordinator: context.coordinator, overlays: overlays, whiteAtBottom: whiteAtBottom)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.onSquareTap = onSquareTap
        context.coordinator.onBeginDrag = onBeginDrag
        context.coordinator.onDrop = onDrop
        context.coordinator.whiteAtBottom = whiteAtBottom
        updatePieces(in: context.coordinator.scene.rootNode, coordinator: context.coordinator)
        SceneKitBoardRepresentable.updateOverlays(
            root: context.coordinator.scene.rootNode, coordinator: context.coordinator, overlays: overlays,
            whiteAtBottom: whiteAtBottom)
    }

    private func updatePieces(in root: SCNNode, coordinator: Coordinator) {
        if coordinator.lastThemeRawValue != theme.rawValue {
            SceneKitBoardRepresentable.updateBoard(root: root, theme: theme)
            coordinator.lastThemeRawValue = theme.rawValue
        }
        if coordinator.contextPerspective != perspective {
            SceneKitBoardRepresentable.updateCamera(root: root, perspective: perspective)
            coordinator.contextPerspective = perspective
        }
        let pieceSignature =
            pieces.map { $0?.label ?? "-" }.joined(separator: "|") + (whiteAtBottom ? ":white" : ":black")
        guard coordinator.lastPieceSignature != pieceSignature else { return }
        root.childNodes.filter { $0.name?.hasPrefix("piece_") == true }.forEach { $0.removeFromParentNode() }
        for index in pieces.indices {
            guard let piece = pieces[index] else { continue }
            let row = index / 8
            let column = index % 8
            guard let display = BoardCoordinates.displayPosition(for: index, whiteAtBottom: whiteAtBottom) else {
                continue
            }
            let node = SceneKitBoardRepresentable.makePiece(piece)
            node.name = "piece_\(row)_\(column)"
            node.position = SCNVector3(Float(display.column) - 3.5, 0.06, Float(display.row) - 3.5)
            root.addChildNode(node)
        }
        coordinator.lastPieceSignature = pieceSignature
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let scene = SceneKitBoardRepresentable.makeScene(theme: .green)
        var onSquareTap: ((Int) -> Void)?
        var onBeginDrag: ((Int) -> Bool)?
        var onDrop: ((Int, Int?) -> Void)?
        var dragFromSquare: Int?
        var whiteAtBottom = true
        var contextPerspective: BoardPerspective = .cinematic
        var lastThemeRawValue: String?
        var lastPieceSignature: String?
        var lastOverlaySignature: String?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                let view = pan.view as? SCNView
            else { return true }
            let point = pan.location(in: view)
            let translation = pan.translation(in: view)
            let origin = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
            guard let from = scenePieceSquare(at: origin, in: view),
                onBeginDrag?(from) == true
            else { return false }
            dragFromSquare = from
            return true
        }

        @objc func handleDrag(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            switch gesture.state {
            case .ended:
                if let from = dragFromSquare {
                    onDrop?(
                        from, sceneBoardSquare(at: gesture.location(in: view), in: view, whiteAtBottom: whiteAtBottom))
                }
                dragFromSquare = nil
            case .cancelled, .failed:
                dragFromSquare = nil
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            if let square = sceneBoardSquare(at: point, in: view, whiteAtBottom: whiteAtBottom) {
                onSquareTap?(square)
            }
        }
    }
}
#endif

extension SceneKitBoardRepresentable {

    static func updateOverlays(
        root: SCNNode,
        coordinator: Coordinator,
        overlays: BoardOverlayState,
        whiteAtBottom: Bool
    ) {
        var signatureParts: [String] = []
        signatureParts.append(overlays.reduceMotion ? "static" : "animated")
        signatureParts.append(overlays.badge?.label ?? "")
        signatureParts.append(String(overlays.badgeSquare ?? -1))
        signatureParts.append(String(overlays.selectedSquare ?? -1))
        signatureParts.append(String(overlays.keyboardSquare ?? -1))
        signatureParts.append(overlays.showLegalMoves ? "1" : "0")
        signatureParts.append(overlays.legalTargets.sorted().map { String($0) }.joined(separator: ","))
        signatureParts.append(overlays.lastMoveSquares.sorted().map { String($0) }.joined(separator: ","))
        signatureParts.append(String(overlays.checkedKing ?? -1))
        signatureParts.append(String(overlays.checkmateKing ?? -1))
        signatureParts.append(overlays.hintSquares.sorted().map { String($0) }.joined(separator: ","))
        let arrowSignature = overlays.arrows.map { String($0.from) + "-" + String($0.to) }.joined(separator: ",")
        signatureParts.append(arrowSignature)
        signatureParts.append(overlays.premoves.map { $0.uci }.joined(separator: ","))
        signatureParts.append(overlays.annotationSquares.sorted().map { String($0) }.joined(separator: ","))
        signatureParts.append(coordinator.lastPieceSignature ?? "")
        signatureParts.append(whiteAtBottom ? "white" : "black")
        let signature = signatureParts.joined(separator: "|")
        guard coordinator.lastOverlaySignature != signature else { return }
        coordinator.lastOverlaySignature = signature
        root.childNodes.filter { $0.name?.hasPrefix("overlay_") == true }.forEach { $0.removeFromParentNode() }
        var arrows = overlays.arrows
        for move in overlays.premoves { arrows.append((from: move.from, to: move.to)) }
        for (index, arrow) in arrows.enumerated() {
            let queued = index >= overlays.arrows.count
            guard let from = BoardCoordinates.displayPosition(for: arrow.from, whiteAtBottom: whiteAtBottom),
                let to = BoardCoordinates.displayPosition(for: arrow.to, whiteAtBottom: whiteAtBottom)
            else { continue }
            let start = SCNVector3(Float(from.column) - 3.5, 0.17, Float(from.row) - 3.5)
            let end = SCNVector3(Float(to.column) - 3.5, 0.17, Float(to.row) - 3.5)
            let dx = end.x - start.x
            let dz = end.z - start.z
            let length = sqrt(dx * dx + dz * dz)
            if length > 0 {
                let ux = dx / length
                let uz = dz / length
                let baseX = end.x - ux * 0.28
                let baseZ = end.z - uz * 0.28
                let px = -uz * 0.13
                let pz = ux * 0.13
                let color =
                    queued
                    ? platformColor(red: 1, green: 0.15, blue: 0.22, alpha: 1)
                    : platformColor(red: 1.0, green: 0.48, blue: 0.05, alpha: 0.92)
                if queued {
                    let shaft = SCNBox(width: 0.08, height: 0.012, length: CGFloat(length - 0.28), chamferRadius: 0)
                    let material = SCNMaterial()
                    material.lightingModel = .constant
                    material.diffuse.contents = color
                    shaft.materials = [material]
                    let node = SCNNode(geometry: shaft)
                    node.name = "overlay_premove_shaft"
                    node.position = SCNVector3((start.x + baseX) / 2, 0.17, (start.z + baseZ) / 2)
                    node.eulerAngles.y = atan2(dx, dz)
                    root.addChildNode(node)
                }

                let lineSource = SCNGeometrySource(vertices: [start, end])
                let lineElement = SCNGeometryElement(indices: [Int32(0), 1], primitiveType: .line)
                let lineGeometry = SCNGeometry(sources: [lineSource], elements: [lineElement])
                let lineMaterial = SCNMaterial()
                lineMaterial.diffuse.contents = color
                lineMaterial.emission.contents = color
                lineGeometry.materials = [lineMaterial]
                let lineNode = SCNNode(geometry: lineGeometry)
                lineNode.name = "overlay_arrow_line_\(index)"
                root.addChildNode(lineNode)

                let vertices = [
                    end, SCNVector3(baseX + px, 0.17, baseZ + pz), SCNVector3(baseX - px, 0.17, baseZ - pz),
                ]
                let headSource = SCNGeometrySource(vertices: vertices)
                let headElement = SCNGeometryElement(indices: [Int32(0), 1, 2], primitiveType: .triangles)
                let headGeometry = SCNGeometry(sources: [headSource], elements: [headElement])
                let headMaterial = SCNMaterial()
                headMaterial.diffuse.contents = color
                headMaterial.emission.contents = color
                headMaterial.isDoubleSided = true
                headGeometry.materials = [headMaterial]
                let headNode = SCNNode(geometry: headGeometry)
                headNode.name = "overlay_arrow_head_\(index)"
                root.addChildNode(headNode)
            }
        }
        for square in 0..<64 {
            let rank = square / 8
            let file = square % 8
            guard let display = BoardCoordinates.displayPosition(for: square, whiteAtBottom: whiteAtBottom) else {
                continue
            }
            let x = Float(display.column) - 3.5
            let z = Float(display.row) - 3.5
            if square == overlays.badgeSquare, let quality = overlays.badge {
                let badge = SCNNode(geometry: SCNPlane(width: 0.42, height: 0.42))
                badge.name = "overlay_quality"
                badge.geometry?.firstMaterial?.diffuse.contents = ScenePlatformColor(MoveLegend.color(quality.label))
                badge.geometry?.firstMaterial?.lightingModel = .constant
                badge.geometry?.firstMaterial?.readsFromDepthBuffer = false
                badge.renderingOrder = 100
                badge.constraints = [SCNBillboardConstraint()]
                badge.position = SCNVector3(x + 0.28, 0.85, z - 0.18)
                let text = SCNText(string: quality.symbol, extrusionDepth: 0)
                text.firstMaterial?.diffuse.contents = ScenePlatformColor.white
                text.firstMaterial?.lightingModel = .constant
                text.firstMaterial?.readsFromDepthBuffer = false
                let glyph = SCNNode(geometry: text)
                let (low, high) = glyph.boundingBox
                let scale = 0.34 / max(1, max(high.x - low.x, high.y - low.y))
                glyph.scale = SCNVector3(scale, scale, scale)
                glyph.pivot = SCNMatrix4MakeTranslation((low.x + high.x) / 2, (low.y + high.y) / 2, 0)
                glyph.renderingOrder = 101
                badge.addChildNode(glyph)
                root.addChildNode(badge)
                if !overlays.reduceMotion {
                    badge.opacity = 0
                    badge.runAction(.fadeIn(duration: 0.16))
                }
            }
            // Layer in the same order as the 2D board so independent overlays can coexist.
            let highlights: [(Bool, ScenePlatformColor, String)] = [
                (
                    overlays.lastMoveSquares.contains(square),
                    platformColor(red: 1.0, green: 0.82, blue: 0.08, alpha: 0.38), "last"
                ),
                (
                    overlays.annotationSquares.contains(square),
                    platformColor(red: 0.62, green: 0.30, blue: 0.82, alpha: 0.42), "annotation"
                ),
                (
                    overlays.hintSquares.contains(square),
                    platformColor(red: 0.12, green: 0.48, blue: 0.95, alpha: 0.38), "hint"
                ),
                (
                    overlays.selectedSquare == square, platformColor(red: 1.0, green: 0.48, blue: 0.08, alpha: 0.48),
                    "selected"
                ),
                (
                    overlays.premoves.contains(where: { $0.from == square }),
                    platformColor(red: 1, green: 0.15, blue: 0.22, alpha: 0.52), "premove_from"
                ),
                (
                    overlays.premoves.contains(where: { $0.to == square }),
                    platformColor(red: 1, green: 0.15, blue: 0.22, alpha: 0.85), "premove_to"
                ),
                (
                    overlays.checkedKing == square, platformColor(red: 1.0, green: 0.48, blue: 0.04, alpha: 0.62),
                    "check"
                ),
                (
                    overlays.checkmateKing == square, platformColor(red: 0.88, green: 0.02, blue: 0.08, alpha: 0.82),
                    "checkmate"
                ),
            ]
            for (layer, highlight) in highlights.enumerated() where highlight.0 {
                let geometry = SCNBox(width: 0.96, height: 0.001, length: 0.96, chamferRadius: 0)
                let material = SCNMaterial()
                material.diffuse.contents = highlight.1
                material.lightingModel = .constant
                material.blendMode = .alpha
                material.writesToDepthBuffer = false
                geometry.materials = [material]
                let node = SCNNode(geometry: geometry)
                node.name = "overlay_\(highlight.2)_\(square)"
                node.position = SCNVector3(x, 0.066 + Float(layer) * 0.0015, z)
                root.addChildNode(node)
            }
            if overlays.annotationSquares.contains(square) {
                // Flat, unlit bands keep their contrast under the board lights.
                let ink = platformColor(red: 0.19, green: 0.04, blue: 0.32, alpha: 1)
                let bands: [(CGFloat, CGFloat, ScenePlatformColor)] = [
                    (0.35, 0.42, ink), (0.305, 0.35, .white),
                ]
                for (inner, outer, color) in bands {
                    let ring = SCNTube(innerRadius: inner, outerRadius: outer, height: 0.004)
                    let material = SCNMaterial()
                    material.lightingModel = .constant
                    material.diffuse.contents = color
                    ring.materials = [material]
                    let node = SCNNode(geometry: ring)
                    node.name = "overlay_annotation_ring_\(square)"
                    node.position = SCNVector3(x, 0.085, z)
                    root.addChildNode(node)
                }
            }
            if overlays.keyboardSquare == square {
                let material = SCNMaterial()
                material.diffuse.contents = platformColor(red: 0.24, green: 0.66, blue: 1.0, alpha: 0.96)
                material.emission.contents = material.diffuse.contents
                material.lightingModel = .constant
                let edgeSpecs: [(CGFloat, CGFloat, Float, Float)] = [
                    (0.96, 0.035, x, z - 0.462),
                    (0.96, 0.035, x, z + 0.462),
                    (0.035, 0.96, x - 0.462, z),
                    (0.035, 0.96, x + 0.462, z),
                ]
                for (edge, spec) in edgeSpecs.enumerated() {
                    let geometry = SCNBox(width: spec.0, height: 0.004, length: spec.1, chamferRadius: 0)
                    geometry.materials = [material]
                    let node = SCNNode(geometry: geometry)
                    node.name = "overlay_keyboard_\(square)_\(edge)"
                    node.position = SCNVector3(spec.2, 0.064, spec.3)
                    root.addChildNode(node)
                }
            }
            if overlays.showLegalMoves && overlays.legalTargets.contains(square) {
                if root.childNode(withName: "piece_\(rank)_\(file)", recursively: false) == nil {
                    let geometry = SCNSphere(radius: 0.13)
                    let material = SCNMaterial()
                    material.diffuse.contents = platformGray(0.08, alpha: 0.32)
                    material.lightingModel = .constant
                    geometry.materials = [material]
                    let node = SCNNode(geometry: geometry)
                    node.name = "overlay_target_\(square)"
                    node.position = SCNVector3(x, 0.11, z)
                    root.addChildNode(node)
                } else {
                    let geometry = SCNTorus(ringRadius: 0.31, pipeRadius: 0.035)
                    geometry.firstMaterial?.diffuse.contents = platformGray(0.08, alpha: 0.55)
                    geometry.firstMaterial?.lightingModel = .constant
                    let node = SCNNode(geometry: geometry)
                    node.name = "overlay_target_\(square)"
                    node.position = SCNVector3(x, 0.105, z)
                    node.eulerAngles.x = .pi / 2
                    root.addChildNode(node)
                }
            }
        }
    }

    static func updateCamera(root: SCNNode, perspective: BoardPerspective) {
        guard let camera = root.childNode(withName: "board_camera", recursively: false),
            let projection = camera.camera
        else { return }
        switch perspective {
        case .flat:
            break
        case .cinematic:
            // A low, centered perspective emphasizes foreground depth.
            projection.usesOrthographicProjection = false
            projection.fieldOfView = 46
            camera.position = SCNVector3(0, 8, 14)
        }
        camera.look(at: SCNVector3(0, 0, 0))
    }

}

private extension SceneKitBoardRepresentable {
    static func updateBoard(root: SCNNode, theme: BoardTheme) {
        let colors = boardColors(theme)
        for row in 0..<8 {
            for column in 0..<8 {
                guard let node = root.childNode(withName: "square_\\(row)_\\(column)", recursively: false),
                    let material = node.geometry?.firstMaterial
                else { continue }
                material.diffuse.contents = (row + column).isMultiple(of: 2) ? colors.0 : colors.1
            }
        }
    }

    static func makeScene(theme: BoardTheme) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = ScenePlatformColor.clear
        let colors = boardColors(theme)
        for row in 0..<8 {
            for column in 0..<8 {
                let tile = SCNBox(width: 1, height: 0.12, length: 1, chamferRadius: 0.015)
                let material = SCNMaterial()
                material.diffuse.contents = (row + column).isMultiple(of: 2) ? colors.0 : colors.1
                tile.materials = [material]
                let node = SCNNode(geometry: tile)
                node.name = "square_\(row)_\(column)"
                node.position = SCNVector3(Float(column) - 3.5, 0, Float(row) - 3.5)
                scene.rootNode.addChildNode(node)
            }
        }

        let border = SCNBox(width: 8.18, height: 0.22, length: 8.18, chamferRadius: 0.04)
        let borderMaterial = SCNMaterial()
        borderMaterial.diffuse.contents = platformGray(0.18, alpha: 1)
        border.materials = [borderMaterial]
        let borderNode = SCNNode(geometry: border)
        borderNode.position = SCNVector3(0, -0.17, 0)
        scene.rootNode.addChildNode(borderNode)

        let camera = SCNCamera()
        camera.fieldOfView = 42
        let cameraNode = SCNNode()
        cameraNode.name = "board_camera"
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 10.5, 11.5)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cameraNode)

        let key = SCNLight()
        key.type = .directional
        key.intensity = 900
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 4, 0)
        scene.rootNode.addChildNode(keyNode)

        #if os(macOS)
        // Backlight the dark silhouettes without brightening the board surface.
        let rim = SCNLight()
        rim.type = .directional
        rim.categoryBitMask = BoardSceneCategory.polished
        rim.intensity = 740
        rim.color = NSColor(srgbRed: 0.79, green: 0.87, blue: 1, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rim
        rimNode.eulerAngles = SCNVector3(-0.2, 2.85, 0)
        scene.rootNode.addChildNode(rimNode)
        #endif

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 350
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)
        return scene
    }

    fileprivate static func boardColors(_ theme: BoardTheme) -> (ScenePlatformColor, ScenePlatformColor) {
        switch theme {
        case .green:
            return (
                platformColor(red: 0.93, green: 0.90, blue: 0.82, alpha: 1),
                platformColor(red: 0.44, green: 0.56, blue: 0.48, alpha: 1)
            )
        case .wood:
            return (
                platformColor(red: 0.94, green: 0.85, blue: 0.71, alpha: 1),
                platformColor(red: 0.71, green: 0.53, blue: 0.39, alpha: 1)
            )
        case .blue:
            return (
                platformColor(red: 0.87, green: 0.90, blue: 0.94, alpha: 1),
                platformColor(red: 0.45, green: 0.56, blue: 0.69, alpha: 1)
            )
        case .slate:
            return (platformGray(0.86, alpha: 1), platformGray(0.50, alpha: 1))
        case .epsilon:
            return (
                platformColor(red: 1, green: 0.93, blue: 0.62, alpha: 1),
                platformColor(red: 0.96, green: 0.66, blue: 0.13, alpha: 1)
            )
        }
    }

    #if !os(macOS)
    static func makePiece(_ piece: Piece) -> SCNNode {
        let root = SCNNode()
        let white = piece.color == .white
        let material = SCNMaterial()
        material.diffuse.contents =
            white
            ? platformGray(0.94, alpha: 1)
            : platformGray(0.12, alpha: 1)
        material.specular.contents = platformGray(white ? 0.45 : 0.25, alpha: 1)
        material.shininess = 28

        func add(_ geometry: SCNGeometry, y: Float) {
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            #if os(macOS)
            node.position.y = CGFloat(y)
            #else
            node.position.y = y
            #endif
            root.addChildNode(node)
        }
        add(SCNCylinder(radius: 0.29, height: 0.10), y: 0.05)
        switch piece.kind {
        case .pawn:
            add(SCNCylinder(radius: 0.15, height: 0.25), y: 0.22)
            add(SCNSphere(radius: 0.14), y: 0.43)
        case .rook:
            add(SCNCylinder(radius: 0.19, height: 0.34), y: 0.27)
            add(SCNBox(width: 0.38, height: 0.11, length: 0.38, chamferRadius: 0.02), y: 0.49)
        case .knight:
            add(SCNCone(topRadius: 0.07, bottomRadius: 0.21, height: 0.50), y: 0.35)
            add(SCNSphere(radius: 0.13), y: 0.62)
        case .bishop:
            add(SCNCone(topRadius: 0.04, bottomRadius: 0.19, height: 0.52), y: 0.36)
            add(SCNSphere(radius: 0.09), y: 0.66)
        case .queen:
            add(SCNCylinder(radius: 0.17, height: 0.25), y: 0.23)
            add(SCNCone(topRadius: 0.05, bottomRadius: 0.22, height: 0.40), y: 0.56)
            add(SCNSphere(radius: 0.11), y: 0.79)
        case .king:
            add(SCNCylinder(radius: 0.17, height: 0.29), y: 0.25)
            add(SCNCone(topRadius: 0.05, bottomRadius: 0.22, height: 0.40), y: 0.57)
            add(SCNBox(width: 0.07, height: 0.30, length: 0.07, chamferRadius: 0.01), y: 0.88)
            add(SCNBox(width: 0.22, height: 0.06, length: 0.07, chamferRadius: 0.01), y: 0.88)
        }
        return root
    }
    #endif
}

private func platformColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> ScenePlatformColor {
    #if os(macOS)
    return NSColor(calibratedRed: red, green: green, blue: blue, alpha: alpha)
    #else
    return UIColor(red: red, green: green, blue: blue, alpha: alpha)
    #endif
}

private func platformGray(_ white: CGFloat, alpha: CGFloat) -> ScenePlatformColor {
    #if os(macOS)
    return NSColor(calibratedWhite: white, alpha: alpha)
    #else
    return UIColor(white: white, alpha: alpha)
    #endif
}
