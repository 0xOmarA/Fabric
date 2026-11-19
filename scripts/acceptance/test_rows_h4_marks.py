"""Where row H4 reads a search card's marks (rows_h4_h5_h16.drawn_marks): from the view that draws the card. A table
row's element is drawn by no view of its own; its cell is (H4 on 2026-11-18, develop 4d7ede66f4: "the element
path=w0/1/0/0/4 matches is drawn by no view"; the window's tree in /private/tmp/fabric-acceptance/153/H4/).

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_h4_marks.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import rows_h4_h5_h16 as h4  # noqa: E402

ROW = {"path": "w0/1/0/0/4", "role": "AXRow", "subrole": "AXTableRow"}
TREE = [ROW, {"path": "w0/1/0/0/4/0", "role": "AXCell"}, {"path": "w0/1/0/0/4/0/0", "role": "AXStaticText"},
        {"path": "w0/1/0/0/4/0/1", "role": "AXStaticText"},
        {"path": "w0/1/0/0/4/0/4", "role": "AXCell", "description": "Word room, bob, 1:38 PM, we search daily"}]
NAME = [{"text": "Word room", "marked": []}]
PANEL = [  # the suggestions panel as the window read it on 2026-11-18 at 14:00 (develop 4d7ede66f4)
    {"path": "w0/3", "role": "AXList", "description": "Search suggestions"},
    {"path": "w0/3/0", "role": "AXScrollArea"},
    {"path": "w0/3/0/0", "role": "AXRow", "description": "search, Search messages, conversations and files"},
    {"path": "w0/3/0/0/1", "role": "AXStaticText", "description": "search"},
    {"path": "w0/3/0/1", "role": "AXStaticText", "description": "Conversations"},
    {"path": "w0/3/0/1/0", "role": "AXStaticText", "description": "Conversations"},
    {"path": "w0/3/0/2", "role": "AXRow", "description": "Searchlight crew 254d"},
    {"path": "w0/3/0/2/1", "role": "AXStaticText", "description": "Searchlight crew 254d"}]
FIELDS = [{"text": "we search daily", "marked": [{"start": 3, "length": 6, "text": "search"}]}]


class Window:
    """The in-app marks read: the row's path is drawn by no view, the outer cell's is; `answers` overrides that."""

    def __init__(self, answers: Dict[str, Any]):
        self.answers = answers
        self.asked: List[str] = []

    def tree(self) -> List[Dict[str, Any]]:
        return TREE

    def marks(self, query: str, what: str) -> List[Dict[str, Any]]:
        self.asked.append(query)
        answer = self.answers.get(query, "drawn by no view")
        if isinstance(answer, str):
            raise kit.Fail(f"read in-app the marks of {what}: the element {query} matches is {answer}")
        return answer


class DrawnMarks(unittest.TestCase):
    def test_a_cards_marks_are_read_from_its_texts(self) -> None:
        # Tonight: the row and its outer cell are drawn by no view, the labelled inner cell's view holds no text field.
        app = Window({"path=w0/1/0/0/4/0/0": NAME, "path=w0/1/0/0/4/0/1": FIELDS, "path=w0/1/0/0/4/0/4": []})
        self.assertEqual(h4.drawn_marks(app, ROW, "the card"), NAME + FIELDS)  # type: ignore[arg-type]
        self.assertEqual(app.asked, ["path=w0/1/0/0/4", "path=w0/1/0/0/4/0/0", "path=w0/1/0/0/4/0/1"])

    def test_a_card_whose_texts_hold_no_field_is_read_from_a_cell(self) -> None:
        app = Window({"path=w0/1/0/0/4/0/4": FIELDS})
        self.assertEqual(h4.drawn_marks(app, ROW, "the card"), FIELDS)  # type: ignore[arg-type]

    def test_a_row_drawn_by_a_view_is_read_itself(self) -> None:
        app = Window({"path=w0/1/0/0/4": FIELDS})
        self.assertEqual(h4.drawn_marks(app, ROW, "the card"), FIELDS)  # type: ignore[arg-type]
        self.assertEqual(app.asked, ["path=w0/1/0/0/4"])

    def test_another_failure_is_not_passed_over(self) -> None:
        app = Window({"path=w0/1/0/0/4": "gone from the window"})
        with self.assertRaises(kit.Fail):
            h4.drawn_marks(app, ROW, "the card")  # type: ignore[arg-type]
        self.assertEqual(app.asked, ["path=w0/1/0/0/4"])

    def test_a_card_no_view_draws_fails(self) -> None:
        with self.assertRaises(kit.Fail):
            h4.drawn_marks(Window({}), ROW, "the card")  # type: ignore[arg-type]


class PanelRows(unittest.TestCase):
    def test_the_panels_rows_in_a_scroll_area_are_read_with_their_section(self) -> None:
        self.assertEqual(h4.panel_rows(PANEL), [("Conversations", "Searchlight crew 254d")])

    def test_rows_right_under_the_list_still_read(self) -> None:
        flat = [{**n, "path": n["path"].replace("w0/3/0/", "w0/3/")} for n in PANEL if n["role"] != "AXScrollArea"]
        self.assertEqual(h4.panel_rows(flat), [("Conversations", "Searchlight crew 254d")])


if __name__ == "__main__":
    unittest.main()
