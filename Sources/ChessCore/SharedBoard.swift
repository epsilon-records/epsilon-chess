#if os(macOS)
import CoreGraphics
import Foundation
import EpsilonEngineFFI

public enum SharedBoard {
    public static func image(fen: String, size: Int, flipped: Bool, coordinates: Bool,
                             light: UInt32, dark: UInt32, selected: Int?, legal: Set<Int>,
                             last: [Int], check: Int?, classicScale: CGFloat = 0, darkMode: Bool = false) -> CGImage? {
        guard classicScale == 0 || (0.5...4).contains(classicScale),
              (128...2048).contains(size), let placement = fen.split(separator: " ").first,
              placement.utf8.count <= 71 else { return nil }
        var input = [UInt8](repeating: 0, count: 144)
        input.replaceSubrange(0..<placement.utf8.count, with: placement.utf8)
        for s in legal where (0..<64).contains(s) { input[80+s] |= 1 }
        for s in last where (0..<64).contains(s) { input[80+s] |= 2 }
        if let s = selected, (0..<64).contains(s) { input[80+s] |= 4 }
        if let s = check, (0..<64).contains(s) { input[80+s] |= 8 }
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var flags: Int32 = (flipped ? 1 : 0) | (coordinates ? 2 : 0)
        flags |= Int32((classicScale * 256).rounded()) << 8
        if darkMode { flags |= 4 }
        guard eb_render_v1(input, &pixels, Int32(size), flags, light, dark) == 1,
              let source = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: size * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
#endif
