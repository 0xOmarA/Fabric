"""B38 judges the Seen by list after a Reload by the list's order since 11-24: the minute read, newest first, and people
who read in the same minute by name. The reader who read last stands among the newest minute's readers, which are in
name order, and never after a reader of an earlier minute.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b38_order.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b38 as b38  # noqa: E402


def cell(name: str, time: str, word: str = "at") -> str:
    """A reader cell's label as the app writes it, its name and time isolated."""
    return f"⁨{name}⁩, ⁨{word} ⁨{time}⁩⁩"


class NewestFirst(unittest.TestCase):
    def test_a_new_reader_of_the_same_minute_stands_in_name_order(self) -> None:
        cells = [cell("Reader 00 f321", "10:00 PM"), cell("Reader 01 f321", "10:00 PM"), cell("Reader 25 f321", "10:00 PM"),
                 cell("Reader 02 f321", "9:59 PM")]
        self.assertIsNone(b38.newest_first(cells, "Reader 25 f321"))

    def test_a_new_reader_of_a_later_minute_stands_first(self) -> None:
        cells = [cell("Reader 25 f321", "10:01 PM"), cell("Reader 00 f321", "10:00 PM")]
        self.assertIsNone(b38.newest_first(cells, "Reader 25 f321"))

    def test_a_new_reader_after_an_earlier_minute_fails(self) -> None:
        cells = [cell("Reader 00 f321", "10:01 PM"), cell("Reader 01 f321", "10:00 PM"), cell("Reader 25 f321", "10:01 PM")]
        self.assertIsNotNone(b38.newest_first(cells, "Reader 25 f321"))

    def test_a_new_reader_left_out_of_the_newest_minute_fails(self) -> None:
        cells = [cell("Reader 00 f321", "10:01 PM"), cell("Reader 25 f321", "10:00 PM")]
        self.assertIn("not among the newest minute", b38.newest_first(cells, "Reader 25 f321") or "")

    def test_the_newest_minute_out_of_name_order_fails(self) -> None:
        cells = [cell("Reader 25 f321", "10:00 PM"), cell("Reader 00 f321", "10:00 PM")]
        self.assertIn("not in name order", b38.newest_first(cells, "Reader 25 f321") or "")

    def test_names_compare_by_their_numbers_as_the_app_does(self) -> None:
        cells = [cell("Reader 2", "10:00 PM"), cell("Reader 10", "10:00 PM")]
        self.assertIsNone(b38.newest_first(cells, "Reader 10"))

    def test_a_new_reader_who_is_not_listed_fails(self) -> None:
        cells = [cell("Reader 00 f321", "10:00 PM")]
        self.assertIn("is not listed", b38.newest_first(cells, "Reader 25 f321") or "")


if __name__ == "__main__":
    unittest.main()
