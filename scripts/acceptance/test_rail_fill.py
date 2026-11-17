"""How row K13 tells the rail's chosen fill from the hover fill and from none (rows_owner_1116.py).

Run: cd scripts/acceptance && /usr/bin/python3 -m unittest test_rail_fill
"""

from __future__ import annotations

import unittest

import rows_owner_1116 as rows


class RailFillTests(unittest.TestCase):
    def test_the_chosen_fill_in_every_appearance_is_chosen(self) -> None:
        for alpha in (0.24, 0.22, 0.32, 0.26):
            self.assertTrue(rows.is_selected_fill([1, 1, 1, alpha]), alpha)

    def test_a_hover_fill_a_clear_one_and_none_are_not(self) -> None:
        for alpha in (0.14, 0.12, 0.2, 0.18, 0):
            self.assertFalse(rows.is_selected_fill([1, 1, 1, alpha]), alpha)
        self.assertFalse(rows.is_selected_fill(None))
        self.assertFalse(rows.is_selected_fill([0, 0, 0, 0.22]))


if __name__ == "__main__":
    unittest.main()
