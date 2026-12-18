use super::{State, color, piece, square};
use rune::{El, LineCap, Shape, TextStyle, canvas, el, text};

#[derive(Clone, Copy)]
pub(super) struct Preview {
    pub from: usize,
    pub point: [f32; 2],
    pub arrow: bool,
}

pub(super) fn center(index: usize) -> [f32; 2] {
    [
        (index % 8) as f32 * 72. + 36.,
        (index / 8) as f32 * 72. + 36.,
    ]
}

fn arrow(shape: Shape, start: [f32; 2], end: [f32; 2]) -> Shape {
    let (dx, dy) = (end[0] - start[0], end[1] - start[1]);
    let length = dx.hypot(dy);
    if length < 20. {
        return shape;
    }
    let (x, y) = (dx / length, dy / length);
    let ink = color(0xe39122);
    let mut shape = shape.line(start, end, 7., LineCap::Round, ink);
    for side in [-10., 10.] {
        let tail = [end[0] - 16. * x + side * y, end[1] - 16. * y - side * x];
        shape = shape.line(tail, end, 7., LineCap::Round, ink);
    }
    shape
}

pub(super) fn draw(mut grid: El, state: &State) -> El {
    let g = &state.game;
    let at = |sq| center(square(sq, g.white));
    let mut lines = Shape::new();
    for &[from, to] in &g.arrows {
        lines = arrow(lines, at(from), at(to));
    }
    if let Some(preview) = state.preview.filter(|p| p.arrow) {
        lines = arrow(lines, at(preview.from), preview.point);
    }
    if !g.arrows.is_empty() || state.preview.is_some_and(|p| p.arrow) {
        grid = grid.child(
            canvas(lines)
                .key("annotations")
                .size(576., 576.)
                .absolute(0., 0.),
        );
    }
    if let Some(preview) = state.preview.filter(|p| !p.arrow) {
        let [x, y] = preview.point;
        grid = grid.child(
            el().key("drag-piece")
                .size(72., 72.)
                .absolute(x - 36., y - 36.)
                .center()
                .child(
                    text(piece(&g.pieces[preview.from]))
                        .font(TextStyle::new(46., 400.))
                        .color(color(0x10232b)),
                ),
        );
    }
    grid
}
