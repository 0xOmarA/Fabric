"""Where row C7 finds Load for a picture the app leaves to the person (rows_owner_1116.load_offer): a Load button in
the picture's row, or the row's own custom action "Load". The cell is the window's read of 2026-11-18 12:59 on develop
6960c4add6 (/private/tmp/fabric-acceptance/153/C7/c7-large-tree.jsonl): the media box's button is no element of its own
and the message lists Load among its actions, so the row's old lookup of a button found nothing.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_c7_load.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_owner_1116 as owner  # noqa: E402

ACTIONS = ["AXShowMenu", "AXPress", "Name:Open\nTarget:0x0\nSelector:(null)", "Name:Reply\nTarget:0x0\nSelector:(null)",
           "Name:Save to File…\nTarget:0x0\nSelector:(null)", "Name:Load\nTarget:0x0\nSelector:(null)",
           "Name:Show Profile\nTarget:0x0\nSelector:(null)"]
ROW = {"path": "w0/1/6/0/6/0/0", "role": "AXCell", "actions": ACTIONS,
       "description": "bob, Photo, not loaded, ⁨5.9 MB⁩"}


class LoadOffer(unittest.TestCase):
    def test_tonights_row_offers_load_as_its_own_action(self) -> None:
        offer = owner.load_offer([ROW], ROW)
        self.assertIs(offer, ROW)
        self.assertEqual(owner.load_action(offer), "Name:Load\nTarget:0x0\nSelector:(null)")

    def test_a_load_button_inside_the_row_is_taken_first(self) -> None:
        button = {"path": ROW["path"] + "/0", "role": "AXButton", "description": "Load"}
        self.assertIs(owner.load_offer([ROW, button], ROW), button)

    def test_a_row_offering_neither_has_no_load(self) -> None:
        plain = dict(ROW, actions=[a for a in ACTIONS if not a.startswith("Name:Load")])
        self.assertIsNone(owner.load_offer([plain], plain))

    def test_an_action_that_only_starts_with_load_is_not_load(self) -> None:
        self.assertIsNone(owner.load_action({"actions": ["Name:Load More\nTarget:0x0\nSelector:(null)"]}))


if __name__ == "__main__":
    unittest.main()
