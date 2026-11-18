"""How row B38 judges the Seen by sheet (rows_b38.py): who the server holds as a reader of the message, and whether the
sheet's cells list each of them exactly once with the right word ("at" for a receipt on the message itself, "by" for
one on a later message).

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b38.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b38 as b38  # noqa: E402

MESSAGE, LATER, ELSEWHERE = "$message", "$later", "$earlier"
EXPECTED = {"Ann Ash": "at", "Ben Birch": "at", "Cy Cedar": "by"}
CELLS = ["Cy Cedar, by 9:20 AM", "Ben Birch, at 9:15 AM", "Ann Ash, at Yesterday 9:14 AM"]


class ServerReaders(unittest.TestCase):
    def test_the_message_and_a_later_one_count_and_nothing_else(self) -> None:
        # Arrange
        receipts = {
            MESSAGE: {"m.read": {"@ann:x": {"ts": 1}, "@ben:x": {"ts": 2}, "@alice:x": {"ts": 3}},
                      "m.read.private": {"@dan:x": {"ts": 4}}},
            LATER: {"m.read": {"@cy:x": {"ts": 5}}},
            ELSEWHERE: {"m.read": {"@eve:x": {"ts": 6}}},
        }

        # Act
        readers = b38.server_readers(receipts, MESSAGE, LATER, ["@alice:x"])

        # Assert
        self.assertEqual(readers, {"@ann:x": "at", "@ben:x": "at", "@cy:x": "by"})


class Cells(unittest.TestCase):
    def test_a_cell_reads_as_its_name_and_word(self) -> None:
        self.assertEqual(b38.parse_cell("Ann Ash, at 9:14 AM"), ("Ann Ash", "at"))
        self.assertEqual(b38.parse_cell("Cy Cedar, by Tuesday 9:14 AM"), ("Cy Cedar", "by"))
        self.assertIsNone(b38.parse_cell("Ann Ash"))
        self.assertIsNone(b38.parse_cell("Ann Ash, seen 9:14 AM"))

    def test_every_reader_once_with_the_right_word_passes(self) -> None:
        self.assertEqual(b38.judge_cells(CELLS, EXPECTED), [])

    def test_a_reader_listed_twice_fails(self) -> None:
        problems = b38.judge_cells(CELLS + ["Ann Ash, at 9:14 AM"], EXPECTED)
        self.assertTrue(any("listed 2 times" in p for p in problems), problems)
        self.assertTrue(any("lists 4 cell(s)" in p for p in problems), problems)

    def test_a_missing_reader_fails(self) -> None:
        problems = b38.judge_cells(CELLS[:2], EXPECTED)
        self.assertTrue(any("not listed" in p and "Ann Ash" in p for p in problems), problems)

    def test_the_wrong_word_fails(self) -> None:
        problems = b38.judge_cells(["Cy Cedar, at 9:20 AM"] + CELLS[1:], EXPECTED)
        self.assertTrue(any("“Cy Cedar” reads “at”" in p for p in problems), problems)

    def test_a_name_the_server_holds_no_receipt_for_fails(self) -> None:
        problems = b38.judge_cells(CELLS + ["Dan Dogwood, at 9:30 AM"], EXPECTED)
        self.assertTrue(any("Dan Dogwood" in p for p in problems), problems)

    def test_a_cell_that_is_no_reader_fails(self) -> None:
        problems = b38.judge_cells(CELLS + ["Loading…"], EXPECTED)
        self.assertTrue(any("“Loading…”" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
