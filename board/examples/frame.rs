//! Renders one frame to standard output as raw RGBA bytes, for comparison with the WASM build.
//!
//! Arguments: FEN, size in pixels, and flags as a number. The overlays are fixed.

use std::io::{self, Write};

/// Panics on missing or invalid arguments, as this is only a test tool.
fn main() {
    let args: Vec<_> = std::env::args().collect();
    let mut data = [0u8; 144];
    let fen = args[1].split_whitespace().next().unwrap().as_bytes();
    data[..fen.len()].copy_from_slice(fen);
    // (square, mark) pairs; see `eb_render_v1` for the marks.
    for (square, mask) in [(0, 1), (20, 1), (52, 2), (36, 2), (4, 4), (60, 8)] {
        data[80 + square] |= mask
    }
    let n: i32 = args[2].parse().unwrap();
    let mut pixels = vec![0; (n * n * 4) as usize];
    // SAFETY: both arrays cover the exact FFI layout and do not overlap.
    assert_eq!(
        unsafe {
            epsilon_board::eb_render_v1(
                data.as_ptr(),
                pixels.as_mut_ptr(),
                n,
                args[3].parse().unwrap(),
                0xede6d1,
                0x769656,
            )
        },
        1
    );
    io::stdout().write_all(&pixels).unwrap();
}
