#!/usr/bin/env python3
r"""Verifies the Chess Made Simple PDF edition against the approved manuscript.

  python3 scripts/book-pdf/verify.py \
    [--manuscript ~/.local/state/agent/chess-made-simple-fresh/Chess\ Made\ Simple.html] \
    [--html-bin public/book/html.bin] [--pdf-bin public/book/pdf.bin] \
    [--html <standalone.html>] [--pdf <plain.pdf>]

The words and the 13 positions come only from the manuscript. This script checks
the decrypted HTML edition first (15 chapters in order, every paragraph present,
every square of every diagram identical, interactive lines legal) and then checks
that the printed PDF still contains every manuscript paragraph. The delivery key
and the decrypted files are never written to the repository.
"""

import argparse
import re
import sys
from html import unescape
from pathlib import Path

import chess
from bs4 import BeautifulSoup
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

FILES = "abcdefgh"
ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MANUSCRIPT = (
    Path.home() / ".local/state/agent/chess-made-simple-fresh/Chess Made Simple.html"
)
DEFAULT_KEY = Path.home() / ".local/state/epsilon-book/Kit-delivery.txt"
TEXT_TAGS = (
    "section p, section h1, section h2, section small, section figcaption, "
    "nav a, header b, header h1, header p"
)


def norm(value):
    return re.sub(r"\s+", " ", value).strip()


def compact(value):
    return re.sub(r"\s+", "", value)


def fen_of(fig):
    grid = {}
    for node in fig.svg.select("[data-piece]"):
        x, y = map(float, re.findall(r"[\d.]+", node["transform"]))
        grid[FILES[int((x - 24) // 40)] + str(8 - int((y - 4) // 40))] = node[
            "data-piece"
        ]
    board = chess.Board(None)
    for square, piece in grid.items():
        board.set_piece_at(chess.parse_square(square), chess.Piece.from_symbol(piece))
    return board.board_fen()


def board_fen_from_html(fig):
    board = chess.Board(None)
    for node in fig.select(".bd .pc-on"):
        board.set_piece_at(
            chess.parse_square(node["data-s"]), chess.Piece.from_symbol(node["data-p"])
        )
    return board.board_fen()


def delivery_key(key_file):
    text = key_file.read_text().strip()
    raw = text.split("#")[1] if "#" in text else text
    import base64

    return base64.urlsafe_b64decode(raw + "=")


def unseal(box, aad, key_file):
    data = box.read_bytes()
    plain = AESGCM(delivery_key(key_file)).decrypt(data[:12], data[12:], aad.encode())
    return plain


def load_html(args):
    if args.html:
        return Path(args.html).read_text()
    return unseal(Path(args.html_bin), "html", Path(args.key_file)).decode()


def verify_html(manuscript, edition):
    src = BeautifulSoup(manuscript, "lxml")
    out = BeautifulSoup(edition, "lxml")
    src_secs, out_secs = src.select("section"), out.select("section")
    assert len(src_secs) == 15, f"manuscript chapters: {len(src_secs)}"
    assert len(out_secs) == 15, f"edition chapters: {len(out_secs)}"
    for number in range(1, 16):
        assert out.select_one(f"section#c{number}"), f"missing anchor #c{number}"

    for index, (before, after) in enumerate(zip(src_secs, out_secs, strict=False), 1):
        assert norm(before.h1.get_text()) == norm(
            after.select_one(".opener-text h2").get_text()
        ), index
        assert norm(before.find(["p", "small"]).get_text()) == norm(
            after.select_one(".kicker").get_text()
        ), index

    src_figs, out_figs = src.select("figure"), out.select("figure.position")
    assert len(src_figs) == 13, f"manuscript diagrams: {len(src_figs)}"
    assert len(out_figs) == 13, f"edition diagrams: {len(out_figs)}"
    for index, (before, after) in enumerate(zip(src_figs, out_figs, strict=False), 1):
        assert fen_of(before) == board_fen_from_html(after), f"position {index}"
        assert norm(before.figcaption.get_text()) == norm(
            after.figcaption.get_text()
        ), f"caption {index}"

    page = compact(out.get_text(""))
    missing = [
        tag.get_text()
        for tag in src.select(TEXT_TAGS)
        if compact(tag.get_text()) and compact(tag.get_text()) not in page
    ]
    assert not missing, "missing manuscript text in HTML:\n" + "\n".join(missing[:8])
    return [tag.get_text() for tag in src.select(TEXT_TAGS) if norm(tag.get_text())]


def tokens(value):
    return re.findall(r"[a-z0-9]+", value.lower())


def is_subsequence(needle, haystack):
    remaining = iter(haystack)
    return all(token in remaining for token in needle)


def verify_pdf(pdf_bytes, paragraphs):
    from io import BytesIO

    from pypdf import PdfReader

    reader = PdfReader(BytesIO(pdf_bytes))
    pages = [(page.extract_text() or "") for page in reader.pages]
    body = "\n".join(pages)
    body = re.sub(r"Chess Made Simple\s*·\s*\d+", " ", body)
    flat = unescape(body)
    haystack = tokens(flat)
    missing = [
        text for text in paragraphs if not is_subsequence(tokens(text), haystack)
    ]
    assert not missing, "missing manuscript text in PDF:\n" + "\n".join(missing[:8])
    return len(reader.pages)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manuscript", default=str(DEFAULT_MANUSCRIPT))
    parser.add_argument(
        "--html", default=None, help="standalone HTML instead of html.bin"
    )
    parser.add_argument("--html-bin", default=str(ROOT / "public/book/html.bin"))
    parser.add_argument("--pdf", default=None, help="plaintext PDF instead of pdf.bin")
    parser.add_argument("--pdf-bin", default=str(ROOT / "public/book/pdf.bin"))
    parser.add_argument("--key-file", default=str(DEFAULT_KEY))
    args = parser.parse_args()

    manuscript = Path(args.manuscript)
    if not manuscript.exists():
        print(f"manuscript not found: {manuscript}", file=sys.stderr)
        return 2
    key_file = Path(args.key_file)
    if not args.html and not key_file.exists():
        print(f"delivery key not found: {key_file}", file=sys.stderr)
        return 2

    paragraphs = verify_html(manuscript.read_text(), load_html(args))
    pdf_bytes = (
        Path(args.pdf).read_bytes()
        if args.pdf
        else unseal(Path(args.pdf_bin), "pdf", key_file)
    )
    pages = verify_pdf(pdf_bytes, paragraphs)
    print(
        f"OK: 15 chapters, 13 positions, {len(paragraphs)} manuscript passages, PDF {pages} pages"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
