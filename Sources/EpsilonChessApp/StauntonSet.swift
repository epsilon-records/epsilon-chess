#if os(macOS)
import AppKit
import ChessCore
import SceneKit

/// One set per board. Clones share meshes and materials but move independently.
final class StauntonSet {
    private var prototypes: [Piece: SCNNode] = [:]
    private lazy var shadow = makeShadow()

    func node(for piece: Piece) -> SCNNode {
        if let model = prototypes[piece] { return model.clone() }
        let model = sculpt(piece)
        prototypes[piece] = model
        return model.clone()
    }

    private func sculpt(_ piece: Piece) -> SCNNode {
        let light = piece.color == .white
        let finish = SCNMaterial()
        finish.lightingModel = .blinn
        finish.diffuse.contents =
            light
            ? NSColor(srgbRed: 0.88, green: 0.795, blue: 0.68, alpha: 1)
            : NSColor(srgbRed: 0.135, green: 0.174, blue: 0.225, alpha: 1)
        finish.specular.contents = NSColor(white: light ? 0.52 : 0.72, alpha: 1)
        finish.shininess = 0.31
        // Grazing reflections keep the back rank readable on a dark window.
        finish.reflective.contents = NSColor(white: light ? 0.16 : 0.55, alpha: 1)
        finish.fresnelExponent = 2.4
        let body = SCNNode()
        func add(
            _ geometry: SCNGeometry, x: CGFloat = 0, y: CGFloat = 0,
            z: CGFloat = 0, yaw: CGFloat = 0
        ) {
            geometry.materials = [finish]
            let node = SCNNode(geometry: geometry)
            node.position = SCNVector3(x, y, z)
            node.eulerAngles.y = yaw
            body.addChildNode(node)
        }
        func bead(_ radius: CGFloat, _ y: CGFloat) {
            let ball = SCNSphere(radius: radius)
            ball.segmentCount = 24
            add(ball, y: y)
        }

        // Radius and height in squares. The paired steps leave a fine recessed
        // line between the broad foot and the curved shoulder of the base.
        var profile: [(CGFloat, CGFloat)] = [
            (0, 0), (0.295, 0), (0.323, 0.015), (0.335, 0.042), (0.335, 0.069),
            (0.325, 0.086), (0.299, 0.096), (0.298, 0.11), (0.316, 0.119),
            (0.312, 0.137), (0.287, 0.16), (0.235, 0.184), (0.214, 0.205),
            (0.219, 0.22), (0.218, 0.235), (0.193, 0.246),
        ]
        func stem(to h: CGFloat) {
            profile += [
                (0.157, 0.27), (0.131, 0.31), (0.108, 0.31 + (h - 0.31) * 0.5),
                (0.102, h - 0.05), (0.116, h - 0.022), (0.17, h - 0.012),
                (0.201, h), (0.205, h + 0.018), (0.188, h + 0.035),
                (0.146, h + 0.044), (0.152, h + 0.065), (0.133, h + 0.08),
            ]
        }
        switch piece.kind {
        case .pawn:
            stem(to: 0.445)
            bead(0.18, 0.63)
            body.scale = SCNVector3(0.8, 0.79, 0.8)
        case .rook:
            profile += [
                (0.183, 0.31), (0.171, 0.494), (0.19, 0.519), (0.226, 0.531),
                (0.228, 0.552), (0.213, 0.565), (0.25, 0.606), (0.25, 0.673),
                (0.165, 0.673), (0.165, 0.605), (0, 0.605),
            ]
            for i in 0..<6 {
                let a = CGFloat(i) * .pi / 3
                add(
                    SCNBox(width: 0.141, height: 0.123, length: 0.086, chamferRadius: 0.012),
                    x: 0.199 * sin(a), y: 0.72, z: 0.199 * cos(a), yaw: a)
            }
        case .knight:
            profile += [(0.185, 0.268), (0.237, 0.285), (0.238, 0.315), (0.20, 0.333)]
            // Swept neck, lower jaw, muzzle, brow, ears and a scalloped mane.
            let horse = NSBezierPath()
            horse.flatness = 0.002
            horse.move(to: NSPoint(x: -0.216, y: 0.313))
            func curve(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat, _ s: CGFloat, _ t: CGFloat) {
                horse.curve(
                    to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: u, y: v),
                    controlPoint2: NSPoint(x: s, y: t))
            }
            curve(0.17, 0.315, -0.12, 0.302, 0.085, 0.305)
            curve(0.054, 0.621, 0.202, 0.458, -0.027, 0.512)
            curve(0.265, 0.569, 0.134, 0.659, 0.204, 0.538)
            curve(0.303, 0.679, 0.315, 0.575, 0.339, 0.656)
            curve(0.106, 0.864, 0.247, 0.735, 0.161, 0.807)
            for (x, y) in [
                (0.087, 0.964), (0.022, 0.898), (-0.042, 0.965), (-0.061, 0.875),
                (-0.15, 0.836), (-0.225, 0.75), (-0.175, 0.752), (-0.26, 0.64),
                (-0.206, 0.655), (-0.28, 0.53), (-0.226, 0.547), (-0.273, 0.40),
            ] {
                horse.line(to: NSPoint(x: x, y: y))
            }
            horse.close()
            let head = SCNShape(path: horse, extrusionDepth: 0.175)
            head.chamferRadius = 0.018
            add(head)
            for sign: CGFloat in [-1, 1] {
                let cheek = SCNSphere(radius: 0.092)
                cheek.segmentCount = 12
                add(cheek, x: 0.003, y: 0.706, z: sign * 0.045)
                for (x, y, radius) in [(0.108, 0.787, 0.026), (0.28, 0.646, 0.017)] {
                    let detail = SCNSphere(radius: radius)
                    detail.segmentCount = 10
                    add(detail, x: x, y: y, z: sign * 0.093)
                }
            }
            body.eulerAngles.y = light ? 0.38 : .pi + 0.38
        case .bishop:
            stem(to: 0.555)
            let mitre = NSBezierPath()
            mitre.flatness = 0.002
            mitre.move(to: NSPoint(x: 0, y: 0.6))
            mitre.curve(
                to: NSPoint(x: 0.157, y: 0.825),
                controlPoint1: NSPoint(x: 0.16, y: 0.6), controlPoint2: NSPoint(x: 0.204, y: 0.733))
            mitre.line(to: NSPoint(x: -0.02, y: 0.703))
            mitre.line(to: NSPoint(x: -0.046, y: 0.74))
            mitre.line(to: NSPoint(x: 0.133, y: 0.869))
            mitre.line(to: NSPoint(x: 0, y: 1.0))
            mitre.curve(
                to: NSPoint(x: 0, y: 0.6),
                controlPoint1: NSPoint(x: -0.22, y: 0.82), controlPoint2: NSPoint(x: -0.24, y: 0.64))
            mitre.close()
            let top = SCNShape(path: mitre, extrusionDepth: 0.22)
            top.chamferRadius = 0.02
            add(top)
            bead(0.046, 1.0)
        case .queen:
            stem(to: 0.652)
            profile += [
                (0.142, 0.766), (0.189, 0.845), (0.222, 0.877), (0.218, 0.899),
                (0.15, 0.89), (0.098, 0.948),
            ]
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                add(
                    SCNCone(topRadius: 0.026, bottomRadius: 0.064, height: 0.143),
                    x: 0.19 * cos(a), y: 0.928, z: 0.19 * sin(a))
            }
            bead(0.086, 1.002)
        case .king:
            stem(to: 0.693)
            profile += [
                (0.123, 0.806), (0.183, 0.902), (0.2, 0.919), (0.199, 0.951),
                (0.162, 0.975), (0.083, 0.997),
            ]
            add(SCNBox(width: 0.073, height: 0.289, length: 0.082, chamferRadius: 0.01), y: 1.12)
            add(SCNBox(width: 0.244, height: 0.073, length: 0.082, chamferRadius: 0.01), y: 1.159)
        }
        if let last = profile.last, last.0 > 0 { profile.append((0, last.1)) }
        add(Self.turn(profile))
        let root = SCNNode()
        let carving = body.flattenedClone()
        carving.categoryBitMask = BoardSceneCategory.solid | BoardSceneCategory.polished
        root.addChildNode(carving)
        let contact = shadow.clone()
        contact.scale = body.scale
        root.addChildNode(contact)
        return root
    }

    /// Revolve a profile around Y, averaging adjacent slopes for continuous highlights.
    private static func turn(_ profile: [(CGFloat, CGFloat)]) -> SCNGeometry {
        let sides = 32
        var points = [SCNVector3]()
        var normals = [SCNVector3]()
        var triangles = [Int32]()
        for (i, ring) in profile.enumerated() {
            let previous = profile[max(i - 1, 0)]
            let next = profile[min(i + 1, profile.count - 1)]
            let dy = next.1 - previous.1
            let dr = next.0 - previous.0
            let length = hypot(dy, dr)
            for j in 0..<sides {
                let angle = 2 * CGFloat.pi * CGFloat(j) / CGFloat(sides)
                let x = cos(angle), z = sin(angle)
                points.append(SCNVector3(ring.0 * x, ring.1, ring.0 * z))
                normals.append(SCNVector3(dy * x / length, -dr / length, dy * z / length))
                guard i > 0 else { continue }
                let a = Int32((i - 1) * sides + j)
                let b = Int32((i - 1) * sides + (j + 1) % sides)
                let c = a + Int32(sides), d = b + Int32(sides)
                if previous.0 > 0 { triangles += [a, c, b] }
                if ring.0 > 0 { triangles += [b, c, d] }
            }
        }
        return SCNGeometry(
            sources: [.init(vertices: points), .init(normals: normals)],
            elements: [.init(indices: triangles, primitiveType: .triangles)])
    }

    private func makeShadow() -> SCNNode {
        let size = NSSize(width: 96, height: 96)
        let texture = NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [.black, NSColor(white: 0, alpha: 0.52), .clear])?
                .draw(in: rect, relativeCenterPosition: .zero)
            return true
        }
        let disc = SCNPlane(width: 0.97, height: 0.97)
        let ink = SCNMaterial()
        ink.lightingModel = .constant
        ink.diffuse.contents = texture
        ink.writesToDepthBuffer = false
        disc.materials = [ink]
        let node = SCNNode(geometry: disc)
        node.eulerAngles.x = -.pi / 2
        node.position.y = 0.002
        node.categoryBitMask = BoardSceneCategory.shadow
        return node
    }
}
#endif
