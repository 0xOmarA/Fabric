"""Row A17 performs a failed message's Try Again and Delete Message by the names Accessibility lists them under: a
custom action reads "Name:<name>\\nTarget:…\\nSelector:…", and the row once looked for the bare title, found none and
failed step 1 after the refused click (b9428ddae, 2026-11-16).

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_a17_actions.py
"""

from __future__ import annotations

import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a17  # noqa: E402

TRY_AGAIN = "Name:Try Again\nTarget:0x0\nSelector:(null)"
DELETE = "Name:Delete Message\nTarget:0x0\nSelector:(null)"
CELL = {"path": "w0/1/3/2", "role": "AXCell", "title": "first click refused 1", "actions": ["AXShowMenu", TRY_AGAIN, DELETE]}


class CustomActions(unittest.TestCase):
    def test_a_custom_action_is_found_under_the_name_accessibility_lists(self) -> None:
        self.assertEqual(rows_a17.custom_action(CELL, "Try Again"), TRY_AGAIN)
        self.assertEqual(rows_a17.custom_action(CELL, "Delete Message"), DELETE)
        self.assertIsNone(rows_a17.custom_action(CELL, "Try"))
        self.assertIsNone(rows_a17.custom_action(None, "Try Again"))

    def test_a_message_left_failed_is_deleted_by_its_listed_action(self) -> None:
        calls: list = []
        line = {"path": CELL["path"] + "/0", "role": "AXGroup", "description": "Not delivered, The server refused the request."}
        nodes = [{"path": "w0/1/3", "role": "AXTable"}, CELL, line]

        def act(*arguments, check=True):
            calls.append(arguments)
            nodes[:] = nodes[:1]  # the deleted message leaves the transcript

        def wait(what, done, timeout=0):
            found = done()
            if not found:
                raise AssertionError(f"{what} did not happen")
            return found

        app = types.SimpleNamespace(tree=lambda: list(nodes), ax=act)
        row = types.SimpleNamespace(note=lambda text: None, wait=wait)
        with mock.patch.object(rows_a17, "messages_table", lambda a: "w0/1/3"):
            rows_a17.leave_nothing_failed(row, app, "first click refused")
        self.assertEqual(calls, [("action", f"path={CELL['path']}", DELETE)])


if __name__ == "__main__":
    unittest.main()
