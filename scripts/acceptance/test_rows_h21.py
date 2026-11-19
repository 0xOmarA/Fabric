"""How row H21 judges the suggestions panel while a word is typed (rows_h21.judge_typing): a panel that keeps its rows
and their places passes, a query row whose words change with each letter included; an empty or hidden panel between
letters fails; a row that moves with its words unchanged fails; a row that drops out for a tick and comes back fails;
no panel rows at all fails; a tick without panels (a driver that does not read them) is a failure of the read.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_h21.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import rows_h21 as h21  # noqa: E402

ROOM = ("Planning 1a2b, conversation", [10.0, 300.0, 280.0, 28.0])


def query(text: str) -> Tuple[str, List[float]]:
    return (f"{text}, Search messages, conversations and files", [10.0, 340.0, 280.0, 28.0])


def ticks(*rows: List[Tuple[str, List[float]]]) -> List[Dict[str, Any]]:
    return [{"tick": n, "at": n / 60, "rows": [], "panels": ([{"rows": [{"label": l, "frame": f} for l, f in r]}] if r else [])}
            for n, r in enumerate(rows)]


class JudgeTyping(unittest.TestCase):
    def test_first_letter_can_replace_recents_in_one_frame(self) -> None:
        recent = (ROOM[0], [10.0, 364.0, 280.0, 28.0])
        first = ("Search for \u2068P\u2069", query("P")[1])
        broken = ticks([recent], [first], [first, ROOM])
        fixed = ticks([recent], [first, ROOM], [query("Pl"), ROOM])
        self.assertEqual(h21.judge_typing(fixed, first_letter="P")[0], [])
        self.assertEqual(h21.judge_typing(broken, first_letter="P")[0],
                         ["“Planning 1a2b, conversation” dropped out on tick(s) [1] and came back"])

    def test_a_panel_that_keeps_its_rows_passes_as_the_query_row_changes(self) -> None:
        problems, summary = h21.judge_typing(ticks([], [query("P")], [query("P"), ROOM], [query("Pl"), ROOM], [query("Pla"), ROOM]))
        self.assertEqual(problems, [])
        self.assertIn("from tick 1", summary)

    def test_an_empty_panel_between_letters_fails(self) -> None:
        problems, _ = h21.judge_typing(ticks([query("P"), ROOM], [], [query("Pl"), ROOM]))
        self.assertTrue(any("tick 1" in p and "shows no row" in p for p in problems), problems)
        self.assertTrue(any("dropped out on tick(s) [1]" in p for p in problems), problems)

    def test_a_row_that_moves_with_its_words_unchanged_fails(self) -> None:
        moved = (ROOM[0], [10.0, 270.0, 280.0, 28.0])
        problems, _ = h21.judge_typing(ticks([query("P"), ROOM], [query("Pl"), moved]), first_letter="P")
        self.assertEqual(len(problems), 1)
        self.assertIn("moved from", problems[0])

    def test_rounding_is_no_move(self) -> None:
        nudged = (ROOM[0], [10.0, 300.4, 280.0, 28.0])
        self.assertEqual(h21.judge_typing(ticks([ROOM], [nudged]))[0], [])

    def test_a_row_that_drops_out_and_comes_back_fails(self) -> None:
        problems, _ = h21.judge_typing(ticks([query("P"), ROOM], [query("Pl")], [query("Pl"), ROOM]))
        self.assertEqual(problems, ["“Planning 1a2b, conversation” dropped out on tick(s) [1] and came back"])

    def test_no_panel_rows_fails_and_no_panels_is_a_failed_read(self) -> None:
        self.assertIn("no tick of 2", h21.judge_typing(ticks([], []))[0][0])
        with self.assertRaises(kit.Fail):
            h21.judge_typing([{"tick": 0, "at": 0.0, "rows": []}])


if __name__ == "__main__":
    unittest.main()
