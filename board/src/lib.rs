//! Integer, opaque sRGB board. See README for the v1 buffer layout.
const ATLAS: &[u8] = include_bytes!("atlas.bin");
const PIECES: &[u8] = b"pnbrqk";

fn valid(n: i32) -> bool {
    (128..=2048).contains(&n)
}

#[no_mangle]
pub extern "C" fn eb_hit_v1(x: i32, y: i32, n: i32, flip: i32) -> i32 {
    if !valid(n) || !(0..n).contains(&x) || !(0..n).contains(&y) {
        return -1;
    }
    let index = y * 8 / n * 8 + x * 8 / n;
    index ^ if flip == 0 { 56 } else { 7 }
}

fn parse(input: &[u8]) -> Option<[u8; 64]> {
    let mut board = [0; 64];
    let (mut row, mut col) = (0, 0);
    for &c in input.iter().take_while(|&&c| c != 0) {
        match c {
            b'/' if col == 8 && row < 7 => {
                row += 1;
                col = 0
            }
            b'1'..=b'8' => col += (c - b'0') as usize,
            _ if col < 8 && PIECES.contains(&c.to_ascii_lowercase()) => {
                board[(7 - row) * 8 + col] = c;
                col += 1
            }
            _ => return None,
        }
    }
    (row == 7 && col == 8).then_some(board)
}

fn mix(bg: u32, fg: u32, a: u32) -> u32 {
    let channel =
        |shift: u32| (((bg >> shift & 255) * (255 - a) + (fg >> shift & 255) * a) / 255) << shift;
    channel(16) | channel(8) | channel(0)
}

fn mask(id: usize, x: i32, y: i32) -> u32 {
    let (base, w) = if id < 6 {
        (id * 192 * 192, 192)
    } else {
        (6 * 192 * 192 + (id - 6) * 1024, 32)
    };
    if !(0..256).contains(&x) || !(0..256).contains(&y) {
        return 0;
    }
    ATLAS[base + y as usize * w / 256 * w + x as usize * w / 256] as u32
}

fn pixel(mut color: u32, ink: u32, piece: u8, marks: u8, s: usize, x: i32, y: i32) -> u32 {
    let d = (x - 128).pow(2) + (y - 128).pow(2);
    if marks & 2 != 0 {
        color = mix(color, 0xffdb00, 89)
    }
    if marks & 4 != 0 {
        color = mix(color, 0xff9400, 115)
    }
    if marks & 8 != 0 {
        color = mix(color, 0xff6500, (225 - d / 100).max(0) as u32)
    }
    if let Some(id) = PIECES.iter().position(|&p| p == piece.to_ascii_lowercase()) {
        let white = piece.is_ascii_uppercase();
        let (x, y) = ((x - 28) * 256 / 200, (y - 28) * 256 / 200);
        let edge = mask(id, x - 5, y)
            .max(mask(id, x + 5, y))
            .max(mask(id, x, y - 5))
            .max(mask(id, x, y + 5));
        color = mix(color, if white { 0 } else { 0xffffff }, edge * 3 / 4);
        color = mix(color, if white { 0xffffff } else { 0 }, mask(id, x, y));
    }
    if marks & 1 != 0 {
        if piece == 0 && d < 38 * 38 {
            color = mix(color, 0, 56)
        }
        if piece != 0 && (107 * 107..128 * 128).contains(&d) {
            color = mix(color, 0, 77)
        }
    }
    if marks & 16 != 0 {
        color = mix(color, ink, mask(14 + s / 8, (x - 7) * 5, (y - 7) * 5))
    }
    if marks & 32 != 0 {
        color = mix(color, ink, mask(6 + s % 8, (x - 199) * 5, (y - 199) * 5))
    }
    color
}

// Coordinates are Q8 backing pixels. Integrate a 3pt rounded grid and a
// separate 5pt outer / 4pt inner stroke over the classic frame. Only the
// corners need 16x16 sampling. Straight edges have analytic coverage.
fn classic(color: u32, x: i32, y: i32, scale: i32, dark_mode: bool) -> u32 {
    let (x, y) = (x * 256, y * 256);
    let primary = if dark_mode { 0xffffff } else { 0 };
    let frame = if dark_mode { 0x080710 } else { 0x17131e };
    // Classic secondary edge: primary ink at 85% times 16% opacity.
    let stroke = 136;
    let edge = x.min(y);
    if edge >= 5 * scale {
        return color;
    }
    let inside = |u: i32, v: i32, center: i32, r: i32| {
        (center - u).max(0).pow(2) + (center - v).max(0).pow(2) <= r * r
    };
    let (mut coverage, mut line) = (256, (scale - edge).clamp(0, 256));
    if x.max(y) < 5 * scale {
        coverage = 0;
        line = 0;
        for i in 0..16 {
            for j in 0..16 {
                let (u, v) = (x + 16 * i + 8, y + 16 * j + 8);
                coverage += i32::from(inside(u, v, 3 * scale, 3 * scale));
                line += i32::from(
                    inside(u, v, 5 * scale, 5 * scale) && !inside(u, v, 5 * scale, 4 * scale),
                );
            }
        }
    }
    let channel = |shift: u32| {
        let c = |rgb: u32| (rgb >> shift & 255) as i32;
        let base = c(frame) * (256 - coverage) + c(color) * coverage;
        let value = base * 1000 + (c(primary) - c(color)) * line * stroke;
        (((value + 128000) / 256000) as u32) << shift
    };
    channel(16) | channel(8) | channel(0)
}

/// # Safety
/// Input must cover 144 readable bytes and output must exclusively cover n*n*4 bytes.
#[no_mangle]
pub unsafe extern "C" fn eb_render_v1(
    input: *const u8,
    out: *mut u8,
    n: i32,
    flags: i32,
    light: u32,
    dark: u32,
) -> i32 {
    if !valid(n) || input.is_null() || out.is_null() {
        return 0;
    }
    let data = unsafe { std::slice::from_raw_parts(input, 144) };
    let Some(board) = parse(&data[..80]) else {
        return 0;
    };
    let rgba = unsafe { std::slice::from_raw_parts_mut(out, (n * n * 4) as usize) };
    let scale = (flags >> 8) & 0xfff;
    for y in 0..n {
        for x in 0..n {
            let s = eb_hit_v1(x, y, n, flags & 1) as usize;
            let (bg, ink) = if (s + s / 8) % 2 == 1 {
                (light, dark)
            } else {
                (dark, light)
            };
            let mut marks = data[80 + s] & 15;
            if flags & 2 != 0 {
                if x * 8 < n {
                    marks |= 16
                }
                if y * 8 >= 7 * n {
                    marks |= 32
                }
            }
            let local = |v: i32| ((v * 8 % n) * 256 + 1024) / n;
            let c = pixel(bg, ink, board[s], marks, s, local(x), local(y));
            let c = if (128..=1024).contains(&scale) {
                classic(c, x.min(n - 1 - x), y.min(n - 1 - y), scale, flags & 4 != 0)
            } else {
                c
            };
            let i = ((y * n + x) * 4) as usize;
            rgba[i..i + 4].copy_from_slice(&((c << 8) | 255).to_be_bytes());
        }
    }
    1
}

// One persistent staging area per single-threaded browser instance.
#[cfg(target_arch = "wasm32")]
#[no_mangle]
pub extern "C" fn eb_buffer_v1() -> *mut u8 {
    static mut BUFFER: [u8; 144 + 2048 * 2048 * 4] = [0; 144 + 2048 * 2048 * 4];
    std::ptr::addr_of_mut!(BUFFER).cast()
}
