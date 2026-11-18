"""A row's parts run alone (`rows_reach_others.chosen_parts`, `FABRIC_PARTS`) and the AutoFill list's texts in a window
tree (`rows_reach_others.autofill_texts`), as K11's password part reads them first of all in the gate.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_parts.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_reach_others as ro  # noqa: E402


class ChosenPartsTests(unittest.TestCase):
    def test_the_rows_own_parts_are_chosen(self) -> None:
        self.assertEqual(ro.chosen_parts("K11", "K11:Create Identity"), ["Create Identity"])
        self.assertEqual(ro.chosen_parts("K11", "G2:Video; K11: Allow ;K11:Send Report"), ["Allow", "Send Report"])

    def test_another_rows_parts_or_none_run_every_part(self) -> None:
        self.assertIsNone(ro.chosen_parts("K11", "G2:Video"))
        self.assertIsNone(ro.chosen_parts("K11", None))
        self.assertIsNone(ro.chosen_parts("K11", ""))


class AutofillTextsTests(unittest.TestCase):
    def test_the_lists_names_are_found_by_title_or_description(self) -> None:
        tree = [{"role": "AXWindow", "title": "Fabric", "description": ""},
                {"role": "AXGroup", "title": "", "description": "Auto-Complete 2 Results"},
                {"role": "AXButton", "title": "Passwords…", "description": ""}]
        self.assertEqual(ro.autofill_texts(tree), ["Auto-Complete 2 Results", "Passwords…"])

    def test_a_word_inside_a_label_is_not_the_list(self) -> None:
        tree = [{"role": "AXStaticText", "title": "", "description": "Enter your password to continue"},
                {"role": "AXButton", "title": "Use 1Password", "description": ""}]
        self.assertEqual(ro.autofill_texts(tree), [])


if __name__ == "__main__":
    unittest.main()
