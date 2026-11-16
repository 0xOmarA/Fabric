"""C1 finds the uploading message's cell and its Cancel Upload however AppKit orders the cell's actions.

A message with a menu lists AppKit's AXShowMenu before its custom actions (`TimelineMessageElement.menu`, 2026-11-15).
C1 took a cell only when its first action was a custom one, so it found no cell for the uploading file and failed with
"nothing in the window cancels the running upload" although the cell offered Cancel Upload (the whole-table run on
develop e6cc887e9). The check runs on a window tree as the outside driver prints it, with no app.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_c1_cell.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_c1  # noqa: E402


class Tree:
    """A window tree the driver printed."""

    def __init__(self, nodes: List[Dict[str, Any]]) -> None:
        self.nodes = nodes

    def tree(self) -> List[Dict[str, Any]]:
        return self.nodes


TARGET = "\nTarget:<TimelineMessageElement>\nSelector:(null)"


class C1Cell(unittest.TestCase):
    def test_the_uploading_cell_with_show_menu_first_offers_cancel_upload(self) -> None:
        # Arrange
        uploading = {"path": "w1/1/2/0/9/0/0", "role": "AXCell", "description": "Alice, 1:20 PM, cancel.bin, sending",
                     "actions": ["AXShowMenu", "Name:Copy" + TARGET, "Name:Cancel Upload" + TARGET]}
        appkit_cell = {"path": "w1/1/2/0/9/0", "role": "AXCell", "description": "", "actions": []}
        window = Tree([appkit_cell, uploading])

        # Act
        found = rows_c1.cell(window, "cancel.bin")
        cancels = [a for a in rows_c1.custom_actions(found or {}) if rows_c1.CANCEL_WORDS.match(a)]

        # Assert
        self.assertEqual(found, uploading)
        self.assertEqual(cancels, ["Cancel Upload"])

    def test_a_cell_with_no_custom_action_is_not_the_message(self) -> None:
        # Arrange
        window = Tree([{"path": "w1/1/2/0/9/0", "role": "AXCell", "description": "Alice, 1:20 PM, cancel.bin",
                        "actions": ["AXShowMenu"]}])

        # Act
        found = rows_c1.cell(window, "cancel.bin")

        # Assert
        self.assertIsNone(found)


if __name__ == "__main__":
    unittest.main()
