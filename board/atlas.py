"""Regenerate the checked-in Epsilon masks using Pillow and Debian DejaVu Sans."""

from PIL import Image, ImageFont, ImageDraw

with open("src/atlas.bin", "wb") as out:
    for i, char in enumerate("♟♞♝♜♛♚abcdefgh12345678"):
        size = 192 if i < 6 else 32
        font = ImageFont.truetype(
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", size
        )
        tile = Image.new("L", (size, size))
        x, y, r, b = font.getbbox(char)
        assert max(r - x, b - y) <= size
        ImageDraw.Draw(tile).text(
            ((size - r - x) // 2, (size - b - y) // 2), char, 255, font
        )
        out.write(tile.tobytes())
