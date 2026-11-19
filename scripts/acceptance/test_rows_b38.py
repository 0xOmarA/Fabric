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


class TonightsSheet(unittest.TestCase):
    """The sheet as the window read it on 2026-11-18 12:21 (develop 6960c4add6): every reader row is an outer cell that
    holds an inner cell, both labelled, and the label isolates the name and the time."""

    SHEET = {"path": "w1", "role": "AXSheet", "title": "Seen by 2"}
    TREE = [SHEET,
            {"path": "w1/0/0", "role": "AXRow"},
            {"path": "w1/0/0/0", "role": "AXCell", "description": "\u2068Ann Ash\u2069, \u2068at \u20689:14 AM\u2069\u2069"},
            {"path": "w1/0/0/0/0", "role": "AXCell", "description": "\u2068Ann Ash\u2069, \u2068at \u20689:14 AM\u2069\u2069"},
            {"path": "w1/0/1", "role": "AXRow"},
            {"path": "w1/0/1/0", "role": "AXCell", "description": "\u2068Cy Cedar\u2069, \u2068by \u206812:21 PM\u2069\u2069"},
            {"path": "w1/0/1/0/0", "role": "AXCell", "description": "\u2068Cy Cedar\u2069, \u2068by \u206812:21 PM\u2069\u2069"}]

    def test_a_label_with_direction_marks_reads_as_its_name_and_word(self) -> None:
        self.assertEqual(b38.parse_cell("\u2068Reader 23 47d1\u2069, \u2068by \u206812:21 PM\u2069\u2069"), ("Reader 23 47d1", "by"))

    def test_a_row_and_its_cell_count_once(self) -> None:
        cells = [b38.label(n) for n in b38.reader_cells(self.TREE, self.SHEET)]
        self.assertEqual(len(cells), 2)
        self.assertEqual(b38.judge_cells(cells, {"Ann Ash": "at", "Cy Cedar": "by"}), [])

    def test_a_reader_the_sheet_lists_twice_still_counts_twice(self) -> None:
        tree = self.TREE + [{"path": "w1/0/2", "role": "AXRow"},
                            {"path": "w1/0/2/0", "role": "AXCell", "description": "Ann Ash, at 9:14 AM"}]
        cells = [b38.label(n) for n in b38.reader_cells(tree, self.SHEET)]
        problems = b38.judge_cells(cells, {"Ann Ash": "at", "Cy Cedar": "by"})
        self.assertTrue(any("listed 2 times" in p for p in problems), problems)



class AfterReload(unittest.TestCase):
    """The sheet as the window read it after Reload on develop a37558b8ca (2026-11-19 01:47, instance 12): its heading
    (an AXHeading) reads "Seen by 26", its own element still "Seen by 25"."""

    TREE = [{"path": "w0", "role": "AXWindow", "title": "Seen by everyone 2358", "description": ""},
            {"path": "w0/7", "role": "AXSheet", "title": "Seen by 25", "description": "Seen by 25"},
            {"path": "w0/7/0", "role": "AXHeading", "title": "", "description": "", "value": "Seen by 26"}]

    class Copy:
        def __init__(self, tree: list) -> None:
            self.nodes = tree

        def tree(self) -> list:
            return self.nodes

    def test_the_sheet_is_found_by_its_heading(self) -> None:
        self.assertEqual(b38.sheet_node(self.Copy(self.TREE), 26)["path"], "w0/7")  # type: ignore[arg-type,index]
        self.assertEqual(b38.sheet_node(self.Copy(self.TREE), 25)["path"], "w0/7")  # type: ignore[arg-type,index]
        self.assertIsNone(b38.sheet_node(self.Copy(self.TREE), 27))  # type: ignore[arg-type]

    def test_a_stale_own_name_is_a_problem_and_a_current_one_is_not(self) -> None:
        self.assertIn("still says “Seen by 25”", b38.stale_name(self.TREE[1], 26) or "")
        self.assertIsNone(b38.stale_name(dict(self.TREE[1], title="Seen by 26", description="Seen by 26"), 26))
        self.assertIsNone(b38.stale_name({"path": "w0/7", "role": "AXSheet", "title": "", "description": ""}, 26))

if __name__ == "__main__":
    unittest.main()
