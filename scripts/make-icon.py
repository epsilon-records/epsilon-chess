"""Draws the legacy yellow Epsilon Chess icon (1024x1024 PNG) in the Epsilon neobrutalist look:
flat colour, thick black outlines, hard offset shadows, a bold epsilon over a chessboard.
Needs cairocffi, fontTools and the Inter Display Black font.
The current green master is Resources/AppIcon.png.
Usage: python3 scripts/make-icon.py LegacyAppIcon.png
"""

import sys

import cairocffi as cairo
from fontTools.pens.basePen import BasePen
from fontTools.ttLib import TTFont

FONT = "/usr/share/fonts/opentype/inter/InterDisplay-Black.otf"
INK = (0.04, 0.04, 0.04)
ACCENT = (1.0, 0.80, 0.16)  # Epsilon yellow
AMBER = (0.96, 0.62, 0.04)  # darker squares
WHITE = (1.0, 1.0, 1.0)


def rounded(ctx, x, y, w, h, r):
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -1.5708, 0)
    ctx.arc(x + w - r, y + h - r, r, 0, 1.5708)
    ctx.arc(x + r, y + h - r, r, 1.5708, 3.14159)
    ctx.arc(x + r, y + r, r, 3.14159, 4.71239)
    ctx.close_path()


class CairoPen(BasePen):
    def __init__(self, glyphset, ctx, tf):
        super().__init__(glyphset)
        self.ctx = ctx
        self.tf = tf

    def _moveTo(self, p):
        self.ctx.move_to(*self.tf(p))

    def _lineTo(self, p):
        self.ctx.line_to(*self.tf(p))

    def _curveToOne(self, a, b, c):
        self.ctx.curve_to(*self.tf(a), *self.tf(b), *self.tf(c))

    def _qCurveToOne(self, a, b):
        x0, y0 = self.ctx.get_current_point()
        ax, ay = self.tf(a)
        bx, by = self.tf(b)
        self.ctx.curve_to(
            x0 + 2 / 3 * (ax - x0),
            y0 + 2 / 3 * (ay - y0),
            bx + 2 / 3 * (ax - bx),
            by + 2 / 3 * (ay - by),
            bx,
            by,
        )

    def _closePath(self):
        self.ctx.close_path()


def glyph_path(ctx, char, cx, cy, height):
    font = TTFont(FONT)
    gs = font.getGlyphSet()
    name = font.getBestCmap()[ord(char)]
    from fontTools.pens.boundsPen import BoundsPen

    bp = BoundsPen(gs)
    gs[name].draw(bp)
    x0, y0, x1, y1 = bp.bounds
    s = height / (y1 - y0)
    ox = cx - (x0 + x1) / 2 * s
    oy = cy + (y0 + y1) / 2 * s
    gs[name].draw(CairoPen(gs, ctx, lambda p: (ox + p[0] * s, oy - p[1] * s)))


def main(out):
    W = 1024
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, W)
    ctx = cairo.Context(surf)
    ctx.set_line_join(cairo.LINE_JOIN_ROUND)

    # Body: macOS icon grid (824 px square, ~185 px corners) with a hard shadow.
    x, s, r, sh = 92, 824, 185, 28
    rounded(ctx, x + sh, x + sh, s, s, r)
    ctx.set_source_rgb(*INK)
    ctx.fill()

    # The body itself is a 4x4 chessboard in two warm yellows, clipped to the icon shape.
    ctx.save()
    rounded(ctx, x, x, s, s, r)
    ctx.clip()
    n = 4
    q = s / n
    for i in range(n):
        for j in range(n):
            ctx.rectangle(x + i * q, x + j * q, q + 1, q + 1)
            ctx.set_source_rgb(*(ACCENT if (i + j) % 2 == 0 else AMBER))
            ctx.fill()
    ctx.restore()
    rounded(ctx, x, x, s, s, r)
    ctx.set_line_width(26)
    ctx.set_source_rgb(*INK)
    ctx.stroke()

    # Epsilon: white, black outline, hard shadow, over the board.
    h, gsh = 500, 22
    ctx.save()
    ctx.translate(gsh, gsh)
    glyph_path(ctx, "ε", 504, 500, h)
    ctx.set_source_rgb(*INK)
    ctx.fill()
    ctx.restore()
    glyph_path(ctx, "ε", 504, 500, h)
    ctx.set_source_rgb(*WHITE)
    ctx.fill_preserve()
    ctx.set_line_width(24)
    ctx.set_source_rgb(*INK)
    ctx.stroke()

    surf.write_to_png(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "LegacyAppIcon.png")
