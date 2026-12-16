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
from unittest.mock import Mock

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


class SheetContinueTests(unittest.TestCase):
    def test_a_described_continue_is_found_with_its_state(self) -> None:
        enabled = rows_a7.sheet_continue(sheet(continue_enabled=True))
        disabled = rows_a7.sheet_continue(sheet(continue_enabled=False))
        self.assertEqual(enabled.get("path"), "w0/3/0/9")
        self.assertTrue(enabled.get("enabled"))
        self.assertEqual(disabled.get("path"), "w0/3/0/9")
        self.assertFalse(disabled.get("enabled"))

    def test_a_titled_continue_is_found_too_and_only_in_the_sheets_window(self) -> None:
        nodes = sheet(continue_enabled=True, other_windows=False)
        nodes[-1] = node("w0/3/0/9", "AXButton", title="Continue")
        nodes.append(node("w1/9", "AXButton", title="Continue", enabled=False))
        found = rows_a7.sheet_continue(nodes)
        self.assertEqual(found.get("path"), "w0/3/0/9")

    def test_no_password_field_finds_nothing(self) -> None:
        nodes = [n for n in sheet(continue_enabled=True) if n["subrole"] != "AXSecureTextField"]
        self.assertEqual(rows_a7.sheet_continue(nodes), {})

    def test_token_stage_ignores_the_account_and_other_windows_buttons(self) -> None:
        app, row = Mock(), Mock()
        app.find.return_value = node("w0/7/1", "AXTextField", description="Registration token")
        app.tree.return_value = sheet(continue_enabled=True) + [
            node("w0/7/2", "AXButton", title="Continue", enabled=False),
            node("w0/7/3", "AXButton", description="Continue"),
        ]
        row.wait.side_effect = lambda _, find, timeout: find()
        rows_a7.answer_token_stage(row, app)
        app.tree.assert_called_once_with()
        app.press.assert_called_once_with("path=w0/7/3")


if __name__ == "__main__":
    unittest.main()
