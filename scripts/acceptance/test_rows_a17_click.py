"""Row A17's click on Try Again (OWNER rows, 2026-11-17): the failure line is found again just before the click, by the
message it belongs to, so a line whose place in the window's tree changed while the fix point was probed is still
clicked; a line that went away is said so. No app runs: a stand-in answers the line's lookups and the clicks.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_a17_click.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a17 as a17  # noqa: E402
from kit import Fail  # noqa: E402


class App:
    """Answers clicks by path: a path in `gone` names no element, as the driver says."""

    def __init__(self, gone: List[str]):
        self.gone = gone
        self.clicked: List[str] = []

    def click(self, query: str, at: Any = None) -> None:
        path = query.removeprefix("path=")
        if path in self.gone:
            raise Fail(f"axdrive click {query} --at 136,9.75: no element matches {query}")
        self.clicked.append(path)


class Row:
    def __init__(self) -> None:
        self.notes: List[str] = []

    def note(self, words: str) -> None:
        self.notes.append(words)


class ClickTryAgain(unittest.TestCase):
    def setUp(self) -> None:
        self.saved = a17.failure_line

    def tearDown(self) -> None:
        a17.failure_line = self.saved

    def lines(self, *paths: Optional[str]) -> None:
        answers = [None if p is None else {"path": p, "role": "AXGroup"} for p in paths]
        a17.failure_line = lambda app, text: answers.pop(0) if len(answers) > 1 else answers[0]

    def test_the_line_is_found_again_at_its_new_place_and_clicked(self) -> None:
        # The 21:33 run: the path read when "Not delivered" appeared names no element at the click.
        self.lines("w0/1/6/0/3/0/0/0", "w0/1/6/0/4/0/0/0")
        app, row = App(gone=["w0/1/6/0/3/0/0/0"]), Row()
        a17.click_try_again(row, app, "first click refused 1", (136, 9.75))
        self.assertEqual(app.clicked, ["w0/1/6/0/4/0/0/0"])
        self.assertTrue(any("moved in the window's tree" for n in row.notes))

    def test_a_fresh_line_is_clicked_without_a_second_try(self) -> None:
        self.lines("w0/1/6/0/3/0/0/0")
        app = App(gone=[])
        a17.click_try_again(Row(), app, "t", (136, 9.75))
        self.assertEqual(app.clicked, ["w0/1/6/0/3/0/0/0"])

    def test_a_line_that_went_away_is_said_so(self) -> None:
        self.lines(None)
        with self.assertRaises(Fail) as raised:
            a17.click_try_again(Row(), App(gone=[]), "t", (136, 9.75))
        self.assertIn("went away before the click on Try Again", str(raised.exception))

    def test_a_line_that_keeps_moving_fails_after_the_second_try(self) -> None:
        self.lines("a", "b")
        with self.assertRaises(Fail):
            a17.click_try_again(Row(), App(gone=["a", "b"]), "t", (136, 9.75))


if __name__ == "__main__":
    unittest.main()
