from io import StringIO
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

import chess

from replay import add, import_pgn, initialize, next_card, review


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
        self.assertEqual(
            review(self.db, next_card(self.db, now), "f2f3", now), (False, 600)
        )
        self.assertIsNone(next_card(self.db, now + 599))
        now += 600
        self.assertEqual(
            review(self.db, next_card(self.db, now), "e2e4", now), (True, 86400)
        )

    def test_invalid_moves_and_stale_reviews_preserve_progress(self):
        card = next_card(self.db, 100)
        for move in ("0000", "e2e5", "bad"):
            with self.assertRaises(ValueError):
                review(self.db, card, move, 100)
        review(self.db, card, "e2e4", 100)
        with self.assertRaises(ValueError):
            review(self.db, card, "f2f3", 101)
        self.assertFalse(
            add(self.db, chess.STARTING_FEN[:-1] + "5", "f2f3", "e2e4", 101)
        )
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


class ImportTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        initialize(self.db)

    def test_black_mistake_and_repeat_after_review(self):
        game = "1. f3 e5 2. g4 Nc6?? {[%correct d8h4]} *"
        self.assertEqual(import_pgn(self.db, StringIO(game), 100), (1, 0, 0, 0))
        card = next_card(self.db, 100)
        self.assertEqual(card[1:3], ("b8c6", "d8h4"))
        review(self.db, card, "d8h4", 100)
        for move, counts in [("d8h4", (0, 1, 0, 0)), ("d7d5", (0, 0, 1, 0))]:
            self.assertEqual(
                import_pgn(self.db, StringIO(game.replace("d8h4", move)), 101), counts
            )
            self.assertIsNone(next_card(self.db, 101))
            self.assertEqual(next_card(self.db, 86500), (*card[:3], 1, 86500))

    def test_missing_ambiguous_malformed_or_illegal(self):
        for value in (
            "",
            "e4",
            "e2e5",
            "f2f3",
            "0000",
            "e2e2",
            "e7e5",
            "e2e4] [%correct d2d4",
        ):
            with self.subTest(value=value):
                game = "1. f3? {[%correct " + value + "]} *"
                self.assertEqual(import_pgn(self.db, StringIO(game), 0), (0, 0, 1, 0))
        game = "1. f3? (1. e4? {[%correct d2d4]}) e5 {[%correct d7d5]} *"
        self.assertEqual(import_pgn(self.db, StringIO(game), 0), (0, 0, 1, 0))
        self.assertIsNone(next_card(self.db, 0))

    def test_automatic_draw_rejects_even_cards_before_and_after_clock_reset(self):
        def game(clock):
            return (
                f'[FEN "{chess.STARTING_BOARD_FEN} w KQkq - {clock} 80"]\n\n'
                "80. Nf3? {[%correct e2e4]} e5 81. d3? {[%correct e2e4]} *"
            )

        self.assertEqual(import_pgn(self.db, StringIO(game(149)), 0), (0, 0, 0, 1))
        self.assertIsNone(next_card(self.db, 0))
        self.assertEqual(import_pgn(self.db, StringIO(game(148)), 0), (2, 0, 0, 0))

    def test_fivefold_repetition_ends_play(self):
        cycle = "Nf3 Nf6 Ng1 Ng8 "
        game = cycle * 4 + "e4? {[%correct d2d4]} *"
        self.assertEqual(import_pgn(self.db, StringIO(game), 0), (0, 0, 0, 1))
        self.assertEqual(
            import_pgn(self.db, StringIO(cycle * 4 + "1/2-1/2"), 0), (0, 0, 0, 0)
        )

    def test_missing_king_and_null_move_reject_game(self):
        for game in [
            '[FEN "8/8/8/8/8/8/4P3/4K3 w - - 0 1"]\n\n1. e3? {[%correct e2e4]} *',
            "1. f3? {[%correct e2e4]} -- *",
        ]:
            with self.subTest(game=game):
                self.assertEqual(import_pgn(self.db, StringIO(game), 0), (0, 0, 0, 1))
        self.assertIsNone(next_card(self.db, 0))

    def test_pinned_rook_cannot_leave_king_exposed(self):
        header = '[FEN "k3r3/8/8/8/8/8/4R3/4K3 w - - 0 1"]\n\n'
        for moves, expected in [
            ("1. Rd2? {[%correct e2e8]} *", (0, 0, 0, 1)),
            ("1. Re3? {[%correct e2d2]} *", (0, 0, 1, 0)),
            ("1. Re3? {[%correct e2e8]} *", (1, 0, 0, 0)),
        ]:
            with self.subTest(moves=moves):
                self.assertEqual(
                    import_pgn(self.db, StringIO(header + moves), 0), expected
                )
        self.assertEqual(next_card(self.db, 0)[1:3], ("e2e3", "e2e8"))

    def test_conflicting_games(self):
        games = "1. f3 $2 {[%correct e2e4]} *\n\n1. g4 $4 {[%correct d2d4]} *"
        self.assertEqual(import_pgn(self.db, StringIO(games), 0), (0, 0, 1, 0))

    def test_invalid_game_discarded_before_next_game(self):
        games = "1. f3? {[%correct e2e4]} e4 *\n\n1. g4 $4 {[%correct d2d4]} *"
        self.assertEqual(import_pgn(self.db, StringIO(games), 0), (1, 0, 0, 1))
        self.assertEqual(next_card(self.db, 0)[1:3], ("g2g4", "d2d4"))

    def test_truncated_or_misplaced_result_rejects_whole_game(self):
        for ending in ("", "}", "} * *", "} * e5", "} (1. d4"):
            with self.subTest(ending=ending):
                game = '[Result "*"]\n\n1. f3? {[%correct e2e4]' + ending
                self.assertEqual(import_pgn(self.db, StringIO(game), 0), (0, 0, 0, 1))
        self.assertIsNone(next_card(self.db, 0))

    def test_duplicate_positions_with_same_answer_keep_first_mistake(self):
        games = "1. f3? {[%correct e2e4]} 0-1\n\n1. g4?? {[%correct e2e4]} *"
        self.assertEqual(import_pgn(self.db, StringIO(games), 100), (1, 0, 0, 0))
        card = next_card(self.db, 100)
        self.assertEqual(card[1:], ("f2f3", "e2e4", 0, 100))
        review(self.db, card, "g2g4", 100)
        self.assertEqual(import_pgn(self.db, StringIO(games), 110), (0, 1, 0, 0))
        self.assertIsNone(next_card(self.db, 699))
        self.assertEqual(next_card(self.db, 700)[1:], ("f2f3", "e2e4", 0, 700))

    def test_trailing_annotations_cannot_create_cards(self):
        games = "1. f3? * {[%correct e2e4]}\n\n1. g4 {[%correct d2d4]} * $2"
        self.assertEqual(import_pgn(self.db, StringIO(games), 0), (0, 0, 1, 0))
        self.assertIsNone(next_card(self.db, 0))
