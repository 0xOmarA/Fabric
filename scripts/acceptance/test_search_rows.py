"""How the owner's search rows read the results (search_rows): the message cards that hold the row's words, in the
list's order, only from the table "Search results".

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_search_rows.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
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


if __name__ == "__main__":
    unittest.main()
