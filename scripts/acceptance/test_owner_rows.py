"""How rows C6 and K14 judge what the app draws (rows_owner_1116.py, rows_owner_1117.py): a media box past its column or
at the wrong proportions fails C6; a clear colour is no fill for K14.

Run: cd scripts/acceptance && /usr/bin/python3 -m unittest test_owner_rows
"""

from __future__ import annotations

import unittest

import rows_owner_1116 as c6
import rows_owner_1117 as k14


class FitTests(unittest.TestCase):
    COLUMN = (100.0, 50.0, 320.0, 600.0)

    def test_boxes_inside_at_their_proportions_pass(self) -> None:
        problems, _ = c6.fit_problems([(110.0, 60.0, 300.0, 75.0), (110.0, 200.0, 300.0, 168.75)], self.COLUMN,
                                      [4.0, 1920 / 1080], "now", "the card")
        self.assertEqual(problems, [])

    def test_a_box_past_the_column_fails(self) -> None:
        problems, _ = c6.fit_problems([(110.0, 60.0, 400.0, 100.0)], self.COLUMN, [4.0], "now", "the card")
        self.assertEqual(len(problems), 1)
        self.assertIn("reaches 90 pt past the card's edge", problems[0])

    def test_a_squeezed_box_and_no_box_fail(self) -> None:
        squeezed, _ = c6.fit_problems([(110.0, 60.0, 300.0, 100.0)], self.COLUMN, [4.0], "now", "the card")
        none, _ = c6.fit_problems([], self.COLUMN, [4.0], "now", "the card")
        self.assertEqual(len(squeezed), 1)
        self.assertEqual(none, ["now: no picture or video box drawn in the card"])


class PaintedTests(unittest.TestCase):
    def test_only_a_visible_colour_paints(self) -> None:
        self.assertTrue(k14.painted([0.1, 0.2, 0.3, 0.5]))
        self.assertFalse(k14.painted([0, 0, 0, 0]))
        self.assertFalse(k14.painted(None))


if __name__ == "__main__":
    unittest.main()
