"""Search suggestions and message cards in the results list, in order and excluding the room list.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_search_rows.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_h as h  # noqa: E402
import search_rows as s  # noqa: E402

TREE = [
    {"path": "w0/1/3/0", "role": "AXTable", "description": "Rooms"},
    {"path": "w0/1/3/0/1/0/0", "role": "AXCell", "description": "Planning, the third word"},
    {"path": "w0/1/0/0", "role": "AXTable", "description": "Search results"},
    {"path": "w0/1/0/0/3/0/4", "role": "AXCell", "description": "Planning, bob, 6:17 PM, the second word"},
    {"path": "w0/1/0/0/4/0/4", "role": "AXCell", "description": "Planning, bob, 6:17 PM, the first word"},
]


class MessageCards(unittest.TestCase):
    def test_cards_in_the_lists_order_from_the_results_only(self) -> None:
        self.assertEqual(s.message_cards(TREE, ["the first word", "the second word", "the third word"]),
                         ["the second word", "the first word"])

    def test_no_results_table_lists_nothing(self) -> None:
        self.assertEqual(s.message_cards(TREE[:2], ["the third word"]), [])


class SearchSuggestion(unittest.TestCase):
    def test_query_press_finds_its_row_even_after_the_tree_moves(self) -> None:
        query = {"path": "w0/3/0/0", "role": "AXRow", "description": "Show results for: \u2068lantern\u2069",
                 "actions": ["AXPress"]}
        other = dict(query, description="Show results in this channel for: \u2068lantern\u2069")
        panel = {"path": "w0/3/0", "role": "AXList", "description": "Search suggestions"}
        page = {"path": "w0/4/0", "role": "AXGroup", "identifier": h.RESULTS_LIST}
        app = Mock()
        app.tree.side_effect = [[panel, other], [panel, other], [panel, query, dict(other, path="w0/3/0/1")], [page]]
        row = Mock()

        def wait(_what, predicate, _timeout):
            for _ in range(2):
                if value := predicate():
                    return value
            self.fail("the predicate never found its target")

        row.wait.side_effect = wait
        h.open_results(row, app, "lantern")

        app.press.assert_called_once_with("role=AXRow;exact=Show results for: \u2068lantern\u2069")


if __name__ == "__main__":
    unittest.main()
