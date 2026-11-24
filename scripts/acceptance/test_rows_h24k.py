"""Row H24K's read of the chosen result: from the cells' AXSelected in `axdrive audit`, never from tree lines, which
carry no selection from the outside driver (the row failed on the rebuilt UI while Command-G chose each result)."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_h24k as h24k  # noqa: E402

SAID = {"apple": "shortcutfindab apple", "berry": "shortcutfindab berry", "cherry": "shortcutfindab cherry"}
CARDS = [
    {"path": "w0/1/0/4", "role": "AXCell", "description": "Shortcut room ab, bob, 7:11 PM, shortcutfindab cherry"},
    {"path": "w0/1/0/5", "role": "AXCell", "description": "Shortcut room ab, bob, 7:11 PM, shortcutfindab berry"},
    {"path": "w0/1/0/6", "role": "AXCell", "description": "Shortcut room ab, bob, 7:11 PM, shortcutfindab apple"},
]


class StandIn:
    """An app whose `axdrive audit` reports `audit` and whose tree lines are `tree`, as the outside driver's: no
    selection in them."""

    def __init__(self, audit, tree):
        self.audit = audit
        self.lines = tree

    def ax(self, *arguments, check=True):
        assert arguments[0] == "audit"
        return subprocess.CompletedProcess(["axdrive", *arguments], 0, "\n".join(json.dumps(n) for n in self.audit), "")

    def tree(self):
        return self.lines


class ChosenResult(unittest.TestCase):
    def test_the_chosen_result_is_read_from_the_cells_selection(self) -> None:
        # Arrange
        audit = [dict(card, selected=(card["path"] == "w0/1/0/4")) for card in CARDS]
        app = StandIn(audit, CARDS)

        # Act
        chosen = h24k.selected_results(app, SAID)

        # Assert
        self.assertEqual(chosen, ["cherry"])

    def test_nothing_chosen_reads_none(self) -> None:
        # Arrange
        app = StandIn([dict(card, selected=False) for card in CARDS], CARDS)

        # Act
        chosen = h24k.selected_results(app, SAID)

        # Assert
        self.assertEqual(chosen, [])


if __name__ == "__main__":
    unittest.main()
