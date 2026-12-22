# Epsilon board v1

Run from the repository root with Rust stable, the wasm32-unknown-unknown target
and Node 20+. No npm install or bindgen required.

```sh
rustup target add wasm32-unknown-unknown
sh board/build.sh test
python3 -m http.server 8000 --bind 127.0.0.1 --directory board/web
```

Open http://127.0.0.1:8000. For epsilon-chess-web, pin the full Git SHA
of this change in the consumer, build with the checked-in lockfile, and ship
web/board.mjs and web/epsilon_board.wasm from that same checkout with NOTICE
and the project's GPL source and license information. No hosted artifact is required.

```js
import { loadBoard } from "./board.mjs";
const board = await loadBoard(); // optional URL override for the sibling wasm
const frame = board.render({
  fen: "4k3/8/8/8/8/8/4R3/r3K3 b - - 0 1", size: 512,
  flipped: false, coordinates: true, selected: 4, legal: [0,20],
  last: [52,36], check: 60, light: 0xede6d1, dark: 0x769656
});
canvas.width = canvas.height = frame.width;
canvas.getContext("2d").putImageData(frame, 0, 0);
const square = board.hit(0, 0, frame.width, false); // a8 = 56
```

Only fen and size are required. The caller supplies rules and overlays.
Only FEN placement is read. Invalid layout or size throws. Marks default to
empty arrays or -1. All other defaults are shown above. Size is an integer
128 through 2048 in backing pixels. Scale pointer coordinates by size divided
by the CSS content width before hit testing a square canvas. Outside [0,size)
returns -1. Pixels belong to floor(pixel * 8 / size) from the top left.
Square IDs run from a1=0 to h8=63. Flip rotates 180 degrees. Each render
returns an independent opaque sRGB RGBA8 ImageData, top row first.

The v1 C ABI takes 80 zero-padded ASCII placement bytes followed by 64 mark
bytes indexed by square (legal 1, last 2, selected 4, check 8), a separate
size² × 4 output buffer, size, flags (flip 1, coordinates 2) and RGB24 light
and dark. Success returns 1. Browser instances own a reusable staging buffer.

## Mac preview and rendering choice

Rebuild with scripts/build-engine.sh and launch with EPSILON_SHARED_BOARD=1.
The flat classic board keeps native buttons, focus, gestures and overlays.
Drag, animation, annotations, hints, mate, ink, other styles and unsupported
sizes use the existing artwork. The renderer is compiled into the macOS
engine library from the same source without changing engine dependencies.
Run swift test --filter SharedBoardTests for offscreen SwiftUI captures.

The Mac reference uses system glyphs, corner labels, translucent highlights
and capture rings. Epsilon masks come from Debian DejaVu Sans (see NOTICE
and atlas.py). No Apple glyphs are redistributed. The renderer approximates
the reference rather than matching OS font rasterization. The v1 parity
test compares native Rust and WASM RGBA before OS/browser composition.

wgpu offers GPU batching but involves adapter availability, texture filtering,
blending and color conversion across Metal and browser backends. Integer CPU
compositing gives directly comparable bytes without GPU readback or shader
precision assumptions. This is a design comparison, with no GPU benchmark.
The tradeoffs are CPU work on redraw and a 16 MiB WASM frame reservation.

## Composed classic grid

For a live classic board pass `classicScale: window.devicePixelRatio`,
`light: 0xede5d1`, `dark: 0x708f7a` and optionally `darkMode: true` to
render. The scale is backing pixels per point (0.5 through 4). Omitting
classicScale or passing zero retains the original unframed v1 output.
The C flags carry scale rounded to Q8 in bits 8 through 19 and dark mode
in bit 2. The 144-byte buffer is unchanged.

Rust integrates the 3-point rounded grid and 1-point inner stroke with a
5-point outer radius. It composites against opaque frame ink (#17131e
in light mode, #080710 in dark mode). The host supplies the surrounding
frame and shadow. Display the entire ImageData at backing resolution.
Remove the shared canvas CSS radius and shared ::after border. Ensure
the parent does not clip the grid corners, retaining its exterior frame,
DOM buttons, keyboard focus and fallback styles. On Mac, review retains
its native orange border. The existing interaction and style fallbacks
continue to draw their own edges.
