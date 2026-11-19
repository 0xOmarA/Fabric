"""How row B49 judges the Threads card's ⋯ (rows_b49): on the card's top edge, near its trailing edge, and the card
top's VoiceOver actions read by name.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b49.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b49 as b49  # noqa: E402

CARD = [700.0, 200.0, 360.0, 120.0]


class OnTopEdge(unittest.TestCase):
    def test_centred_on_the_top_edge_near_the_trailing_edge(self) -> None:
        self.assertEqual(b49.on_top_edge([1010.0, 186.0, 32.0, 28.0], CARD), [])

    def test_below_the_top_edge_fails(self) -> None:
        self.assertTrue(b49.on_top_edge([1010.0, 260.0, 32.0, 28.0], CARD))

    def test_past_the_trailing_edge_fails(self) -> None:
        self.assertTrue(any("sides" in p for p in b49.on_top_edge([1050.0, 186.0, 32.0, 28.0], CARD)))

    def test_in_the_leading_half_fails(self) -> None:
        self.assertTrue(any("leading half" in p for p in b49.on_top_edge([710.0, 186.0, 32.0, 28.0], CARD)))


class CardTop(unittest.TestCase):
    def test_the_card_top_and_not_the_sidebars_preview(self) -> None:
        self.assertTrue(b49.card_top("the plan for the week c02d\n1 reply · Unread replies", "the plan for the week c02d"))
        self.assertFalse(b49.card_top("Threads room c02d, \u20681\u2069 unread, the plan for the week c02d", "the plan for the week c02d"))


class ActionNames(unittest.TestCase):
    def test_custom_actions_are_read_by_name(self) -> None:
        node = {"actions": ["AXPress", "Name:View thread\nTarget:0x0\nSelector:(null)", "Name:Copy Link\nTarget:0x0\nSelector:(null)"]}
        self.assertEqual(b49.action_names(node), ["View thread", "Copy Link"])


if __name__ == "__main__":
    unittest.main()
