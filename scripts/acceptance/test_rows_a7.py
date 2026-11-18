"""Row A7 finds Create an Account's Continue by the name VoiceOver reads, its title or its description
(`rows_a7.sheet_continue`).

On 2026-11-17 A7 failed with "Create an Account's Continue stayed disabled after the password was typed" while the
window's own elements, kept at the failure (`/private/tmp/fabric-acceptance/4/A7/tree-0.jsonl`), showed the sheet's
Continue enabled and 21 characters in each password field: the button is SwiftUI's, whose accessibility label is its
AXDescription with an empty AXTitle, and the row looked for the title only, so it never found the button. The nodes below
are the sheet's, copied from that tree.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_rows_a7.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_a7  # noqa: E402


def node(path: str, role: str, subrole: str = "", title: str = "", description: str = "", enabled: bool = True) -> Dict[str, Any]:
    """One element of a window tree, with the fields the runner's tree gives."""
    return {"path": path, "role": role, "subrole": subrole, "title": title, "description": description, "enabled": enabled,
            "value": "", "focused": False, "identifier": "", "placeholder": "", "actions": [], "children": 0}


def sheet(continue_enabled: bool, other_windows: bool = True) -> List[Dict[str, Any]]:
    """Create an Account in the Settings window (w0) as the real app exposed it, beside the main window (w1), whose
    composer has its own buttons."""
    nodes = [
        node("w0", "AXWindow", "AXStandardWindow", title="Accounts"),
        node("w0/3", "AXSheet", title="Create an Account"),
        node("w0/3/0/4", "AXTextField", "AXSecureTextField", description="New password"),
        node("w0/3/0/7", "AXTextField", "AXSecureTextField", description="Verify password"),
        node("w0/3/0/8", "AXButton", description="Cancel"),
        node("w0/3/0/9", "AXButton", description="Continue", enabled=continue_enabled),
    ]
    if other_windows:
        nodes += [node("w1/1/22", "AXButton", description="Send", enabled=False), node("w1/9", "AXButton", title="Continue", enabled=False)]
    return nodes


class TreeApp:
    """An app whose window tree is `nodes`."""

    def __init__(self, nodes: List[Dict[str, Any]]) -> None:
        self.nodes = nodes

    def tree(self) -> List[Dict[str, Any]]:
        return self.nodes


class SheetContinueTests(unittest.TestCase):
    def test_a_described_continue_is_found_with_its_state(self) -> None:
        enabled = rows_a7.sheet_continue(TreeApp(sheet(continue_enabled=True)))
        disabled = rows_a7.sheet_continue(TreeApp(sheet(continue_enabled=False)))
        self.assertEqual(enabled.get("path"), "w0/3/0/9")
        self.assertTrue(enabled.get("enabled"))
        self.assertEqual(disabled.get("path"), "w0/3/0/9")
        self.assertFalse(disabled.get("enabled"))

    def test_a_titled_continue_is_found_too_and_only_in_the_sheets_window(self) -> None:
        nodes = sheet(continue_enabled=True, other_windows=False)
        nodes[-1] = node("w0/3/0/9", "AXButton", title="Continue")
        nodes.append(node("w1/9", "AXButton", title="Continue", enabled=False))
        found = rows_a7.sheet_continue(TreeApp(nodes))
        self.assertEqual(found.get("path"), "w0/3/0/9")

    def test_no_password_field_finds_nothing(self) -> None:
        nodes = [n for n in sheet(continue_enabled=True) if n["subrole"] != "AXSecureTextField"]
        self.assertEqual(rows_a7.sheet_continue(TreeApp(nodes)), {})

    def test_names_reads_title_or_description(self) -> None:
        self.assertTrue(rows_a7.names(node("p", "AXButton", title="Continue"), "Continue"))
        self.assertTrue(rows_a7.names(node("p", "AXButton", description="Continue"), "Continue"))
        self.assertFalse(rows_a7.names(node("p", "AXButton", title="Cancel", description="Cancel"), "Continue"))


if __name__ == "__main__":
    unittest.main()
