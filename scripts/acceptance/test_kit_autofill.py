"""A row stops at once when the system's password AutoFill list is up beside the test copy (`kit.autofill_seen`,
`kit.AutofillUp`): it offers the owner's own password manager, so nothing is pressed in it and no row goes on beside it.
On 2026-11-17 row K11's tree held "Auto-Complete 2 Results | 1Password… | Passwords…" beside its password sheet.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_kit_autofill.py
"""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402


def line(**node: Any) -> str:
    return json.dumps(dict({"path": "w1/0", "role": "AXRow", "title": "", "description": "", "value": ""}, **node))


class SeenTests(unittest.TestCase):
    def test_the_lists_names_are_seen_in_tree_lines_and_texts(self) -> None:
        self.assertEqual(kit.autofill_seen(line(description="Auto-Complete 2 Results")), "Auto-Complete 2 Results")
        self.assertEqual(kit.autofill_seen(line(title="1Password…")), "1Password…")
        self.assertEqual(kit.autofill_seen("Passwords…\nsomething else"), "Passwords…")

    def test_the_apps_own_password_words_are_not(self) -> None:
        self.assertIsNone(kit.autofill_seen(line(description="Password", role="AXTextField")))
        self.assertIsNone(kit.autofill_seen(line(title="Change Password…")))
        self.assertIsNone(kit.autofill_seen(line(value="Passwords… a message's words", description="bob, 4:12 AM")))

    def test_no_except_exception_in_a_row_can_swallow_the_stop(self) -> None:
        self.assertFalse(issubclass(kit.AutofillUp, Exception))
        self.assertTrue(issubclass(kit.AutofillUp, BaseException))


class ReadTests(unittest.TestCase):
    def test_a_read_that_names_the_list_stops_the_row_before_anything_else(self) -> None:
        app = kit.App.__new__(kit.App)
        app.pid, app.socket = 4242, None
        app.row = mock.Mock(measures=False, driver="outside")
        app.in_app = lambda command: False  # type: ignore[assignment]
        answer = subprocess.CompletedProcess([], 0, stdout=line(description="Auto-Complete 2 Results") + "\n", stderr="")
        with mock.patch.object(kit, "drive", return_value=answer):
            with self.assertRaises(kit.AutofillUp) as stopped:
                app.ax("tree", "60")
        self.assertIn(kit.AUTOFILL_STOP, str(stopped.exception))

    def test_an_action_is_not_searched(self) -> None:
        app = kit.App.__new__(kit.App)
        app.pid, app.socket = 4242, None
        app.row = mock.Mock(measures=False, driver="outside")
        app.in_app = lambda command: False  # type: ignore[assignment]
        answer = subprocess.CompletedProcess([], 0, stdout="Passwords…\n", stderr="")
        with mock.patch.object(kit, "drive", return_value=answer):
            app.ax("press", "path=w0/1")


if __name__ == "__main__":
    unittest.main()
