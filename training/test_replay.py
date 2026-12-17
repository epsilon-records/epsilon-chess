import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

import chess

from replay import add, initialize, next_card, review


class ReplayTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        initialize(self.db)
        add(self.db, chess.STARTING_FEN, "f2f3", "e2e4", 100)

    def test_spacing_cap_and_lapse(self):
        now = 100
        for days in (1, 3, 7, 14, 30, 30):
            card = next_card(self.db, now)
            self.assertEqual(review(self.db, card, "e2e4", now), (True, days * 86400))
            now += days * 86400
            self.assertIsNone(next_card(self.db, now - 1))
        self.assertEqual(review(self.db, next_card(self.db, now), "f2f3", now), (False, 600))
        self.assertIsNone(next_card(self.db, now + 599))
        now += 600
        self.assertEqual(review(self.db, next_card(self.db, now), "e2e4", now), (True, 86400))

    def test_invalid_moves_and_stale_reviews_preserve_progress(self):
        card = next_card(self.db, 100)
        for move in ("0000", "e2e5", "bad"):
            with self.assertRaises(ValueError):
                review(self.db, card, move, 100)
        review(self.db, card, "e2e4", 100)
        with self.assertRaises(ValueError):
            review(self.db, card, "f2f3", 101)
        self.assertFalse(add(self.db, chess.STARTING_FEN[:-1] + "5", "f2f3", "e2e4", 101))
        for answer in ("d2d4", "f2f3", "e2e5"):
            with self.assertRaises(ValueError):
                add(self.db, chess.STARTING_FEN, "f2f3", answer, 101)
        self.assertIsNone(next_card(self.db, 101))
        self.assertEqual(next_card(self.db, 86500)[3:], (1, 86500))

    def test_oldest_due_first(self):
        board = chess.Board()
        board.push_uci("e2e4")
        add(self.db, board.fen(), "f7f6", "e7e5", 101)
        card = next_card(self.db, 102)
        self.assertEqual(card[2], "e2e4")
        review(self.db, card, "f2f3", 102)
        self.assertEqual(next_card(self.db, 102)[2], "e7e5")

    def test_reopened_deck_rejects_stale_answer_even_when_due_again(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "deck.sqlite3"
            with closing(sqlite3.connect(path)) as first:
                initialize(first)
                add(first, chess.STARTING_FEN, "f2f3", "e2e4", 100)
                stale = next_card(first, 100)
                with closing(sqlite3.connect(path)) as second:
                    review(second, next_card(second, 200), "e2e4", 200)
                due = 200 + 86400
                with self.assertRaises(ValueError):
                    review(first, stale, "f2f3", due)

            with closing(sqlite3.connect(path)) as reopened:
                initialize(reopened)
                self.assertIsNone(next_card(reopened, due - 1))
                card = next_card(reopened, due)
                self.assertEqual(review(reopened, card, "e2e4", due), (True, 3 * 86400))

    def test_early_review_cannot_change_schedule(self):
        card = next_card(self.db, 100)
        with self.assertRaises(ValueError):
            review(self.db, card, "e2e4", 99)
        self.assertEqual(next_card(self.db, 100), card)
