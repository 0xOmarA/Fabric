"""How row H19 finds the results' sort (rows_h19.sort_controls): elements naming Most relevant, Newest, Oldest or Sort;
the scope and kind filters develop shows are no sort.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_h19.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_h19 as h19  # noqa: E402


class SortControls(unittest.TestCase):
    def test_tonights_filters_are_no_sort(self) -> None:
        tree = [{"path": "a", "role": "AXRadioButton", "description": "Everywhere"},
                {"path": "b", "role": "AXRadioButton", "description": "Messages  5"}]
        self.assertEqual(h19.sort_controls(tree), [])

    def test_a_sort_menu_and_sort_buttons_are_found(self) -> None:
        tree = [{"path": "a", "role": "AXPopUpButton", "description": "Most relevant"},
                {"path": "b", "role": "AXRadioButton", "description": "Newest"}]
        self.assertEqual([n["path"] for n in h19.sort_controls(tree)], ["a", "b"])


if __name__ == "__main__":
    unittest.main()
