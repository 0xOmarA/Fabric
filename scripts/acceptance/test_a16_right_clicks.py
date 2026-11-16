"""Row A16's step 5 posts every real right-click before its first in-app request: that request tells the app an
assistive client reads it, the app lays its windows out again, and a right-click posted at that moment met a menu that
closed at once (b9db11ab9, 2026-11-16). The app and the row are stand-ins here: each call is recorded in order.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_a16_right_clicks.py
"""

from __future__ import annotations

import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a16  # noqa: E402
from kit import Fail  # noqa: E402


class StandInApp:
    """Records the row's calls; a right-click opens a menu, AXCancel closes it, and the in-app read lists `claims`."""

    def __init__(self, claims: list):
        self.calls: list = []
        self.claims = claims
        self.menu_open = False

    def right_click(self, query: str) -> None:
        self.calls.append(("right-click", query))
        self.menu_open = True

    def in_app_menu_items(self, query: str, what: str) -> list:
        self.calls.append(("in-app", query))
        return [{"title": title} for title in self.claims]


class RightClicksComeFirst(unittest.TestCase):
    def setUp(self) -> None:
        self.app = StandInApp(["Edit message", "Copy link"])
        self.checks: list = []
        self.row = types.SimpleNamespace(
            wait=lambda what, probe, timeout: probe() or (_ for _ in ()).throw(Fail(what)),
            note=lambda text: None, check=lambda ok, text: self.checks.append((ok, text)))
        app = self.app
        patches = [
            mock.patch.object(rows_a16, "open_menus", lambda a: ["menu"] if app.menu_open else []),
            mock.patch.object(rows_a16, "menu_items", lambda a: [{"title": t} for t in ("Edit message", "Copy link")]),
            mock.patch.object(rows_a16, "close_menu", lambda t, a: setattr(app, "menu_open", False) or True),
        ]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def test_every_right_click_precedes_the_first_in_app_read(self) -> None:
        failures = rows_a16.right_clicks(self.row, self.app, [("row", "the sidebar row"), ("message", "the message")])
        kinds = [kind for kind, _ in self.app.calls]
        self.assertEqual(failures, [])
        self.assertEqual(kinds, ["right-click", "right-click", "in-app", "in-app"])
        self.assertEqual([query for _, query in self.app.calls], ["row", "message", "row", "message"])
        self.assertTrue(all(ok for ok, _ in self.checks), self.checks)

    def test_a_message_the_row_could_not_find_fails_and_the_other_menu_is_still_checked(self) -> None:
        failures = rows_a16.right_clicks(self.row, self.app, [("row", "the sidebar row"), (None, "the message")])
        self.assertEqual(self.app.calls, [("right-click", "row"), ("in-app", "row")])
        self.assertEqual(failures, ["step 5: the row could not find the message to right-click it"])

    def test_a_menu_that_never_shows_fails_that_target_and_the_next_is_still_clicked(self) -> None:
        app = self.app
        original = app.right_click
        app.right_click = lambda query: app.calls.append(("right-click", query)) if query == "row" else original(query)
        failures = rows_a16.right_clicks(self.row, app, [("row", "the sidebar row"), ("message", "the message")])
        self.assertEqual([kind for kind, _ in app.calls], ["right-click", "right-click", "in-app"])
        self.assertEqual(failures, ["step 5: A person who right-clicked the sidebar row would see no menu"])


if __name__ == "__main__":
    unittest.main()
