"""How row H22 reads the results page and what is shown beside it (rows_h22.card_rooms, shown_beside): the page's
cards in its order, each by the room whose words it holds; the conversation shown beside the page by its message in a
transcript outside the page, never by the page's own card of it.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_h22.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_h22 as h22  # noqa: E402

SAID = {"Step room 1 ab": "the findstepab in room 1", "Step room 2 ab": "the findstepab in room 2",
        "Step room 3 ab": "the findstepab in room 3"}
PAGE = [
    {"path": "w0/1", "role": "AXSplitGroup", "description": ""},
    {"path": "w0/1/0", "role": "AXScrollArea", "description": ""},
    {"path": "w0/1/0/0", "role": "AXStaticText", "value": "Results for: ⁨findstepab⁩"},
    {"path": "w0/1/0/5", "role": "AXCell", "description": "Step room 3 ab, bob, 3:40 AM, the findstepab in room 3"},
    {"path": "w0/1/0/6", "role": "AXCell", "description": "Step room 2 ab, bob, 3:40 AM, the findstepab in room 2"},
    {"path": "w0/1/0/7", "role": "AXCell", "description": "Step room 1 ab, bob, 3:40 AM, the findstepab in room 1"},
]
BESIDE = [
    {"path": "w0/2", "role": "AXTable", "description": "Messages"},
    {"path": "w0/2/0", "role": "AXRow", "description": ""},
    {"path": "w0/2/0/0", "role": "AXCell", "description": "bob, 3:40 AM, the findstepab in room 2"},
]


class Reads(unittest.TestCase):
    def test_the_cards_are_read_in_the_pages_order(self) -> None:
        self.assertEqual(h22.card_rooms(PAGE, SAID), ["Step room 3 ab", "Step room 2 ab", "Step room 1 ab"])

    def test_the_conversation_beside_is_read_from_its_transcript_never_from_the_cards(self) -> None:
        self.assertEqual(h22.shown_beside(PAGE, SAID), [])
        self.assertEqual(h22.shown_beside(PAGE + BESIDE, SAID), ["Step room 2 ab"])


if __name__ == "__main__":
    unittest.main()
