import CoreGraphics

// The hosted runner can start at 1024×768. Pick the smallest non-Retina
// desktop that fits the larger window plus menu bar and Dock.
let display = CGMainDisplayID()
let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
let candidates = modes.filter {
    $0.width >= 1280 && $0.height >= 920 && $0.pixelWidth == $0.width
}.sorted { $0.width * $0.height < $1.width * $1.height }
for mode in candidates {
    if CGDisplaySetDisplayMode(display, mode, nil) == .success { break }
}
print("Capture desktop", CGDisplayBounds(display))
