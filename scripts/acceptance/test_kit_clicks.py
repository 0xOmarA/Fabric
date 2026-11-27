"""A row's real clicks (`App.click`, `App.right_click`, `App.drag`, `App.press(real_click=True)`): what each asks the
outside driver to post, that the in-app driver (a locked screen) skips the row instead of posting, that wrong arguments
post nothing, and that a click meeting no window waits for the next one as every action does. The driver is a
stand-in for `kit.drive` here: nothing is posted. What a posted click reaches is proved by click_probe.py.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_clicks.py
"""

from __future__ import annotations

import subprocess
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402


class Clicks(unittest.TestCase):
    def setUp(self) -> None:
        self.calls: list = []
        self.answers = [0]
        self.app = self.make(backends.OUTSIDE)
        for patch in (mock.patch.object(kit, "drive", self.driver), mock.patch.object(kit, "windows_unreachable", lambda: False),
                      mock.patch.object(kit, "alive", lambda pid: True), mock.patch.object(kit.time, "sleep", lambda s: None),
                      # The copy's click count is read through the real in-app driver, which a checkout may not have
                      # built: these checks are of what is posted, so they read no count (test_click_arrival.py has them).
                      mock.patch.object(kit.App, "received_clicks", lambda app: None)):
            patch.start()
            self.addCleanup(patch.stop)

    def make(self, driver: str) -> kit.App:
        row = types.SimpleNamespace(driver=driver, id="R1", measures=False, driver_check=None, comparison=None)
        return kit.App(row, 4242, socket=Path("/Volumes/Scratch/root/driver/socket"))

    def driver(self, argv: list, overrides: object = None, timeout: float = 60, check: bool = False) -> subprocess.CompletedProcess:
        self.calls.append(argv)
        status = self.answers.pop(0) if len(self.answers) > 1 else self.answers[0]
        return subprocess.CompletedProcess(argv, status, "", "no windows" if status == 2 else "")

    def test_a_click_posts_at_the_element_s_middle_or_a_point_with_modifiers_and_count(self) -> None:
        self.app.click("label=Row One")
        self.app.click("role=AXCell", at=(18, 22.5), modifiers=("command", "shift"), count=2)
        self.assertEqual(self.calls, [
            ["click", "4242", "label=Row One"],
            ["click", "4242", "role=AXCell", "--at", "18,22.5", "--modifiers", "command,shift", "--count", "2"],
        ])

    def test_a_right_click_and_a_drag_post_their_own_commands(self) -> None:
        self.app.right_click("role=AXCell", at=(4, 8), modifiers=("option",))
        self.app.drag("role=AXTextArea", (4, 8), (150, 8))
        self.assertEqual(self.calls, [
            ["right-click", "4242", "role=AXCell", "--at", "4,8", "--modifiers", "option"],
            ["drag", "4242", "role=AXTextArea", "--from", "4,8", "--to", "150,8"],
        ])

    def test_a_press_with_a_real_click_is_a_left_click_at_the_middle(self) -> None:
        self.app.press("role=AXButton;exact=Send", real_click=True)
        self.app.press("role=AXButton;exact=Send")
        self.assertEqual(self.calls, [["click", "4242", "role=AXButton;exact=Send"], ["press", "4242", "role=AXButton;exact=Send"]])

    def test_on_the_in_app_driver_a_real_click_skips_the_row_and_posts_nothing(self) -> None:
        app = self.make(backends.IN_APP)
        for act in (lambda: app.click("label=Row One"), lambda: app.right_click("label=Row One"),
                    lambda: app.drag("role=AXTextArea", (1, 1), (9, 1)), lambda: app.press("label=Row One", real_click=True)):
            with self.assertRaises(kit.WindowsUnreachable):
                act()
        self.assertEqual(self.calls, [])

    def test_wrong_arguments_post_nothing(self) -> None:
        for act in (lambda: self.app.click("x", modifiers=("hyper",)), lambda: self.app.click("x", count=4),
                    lambda: self.app.click("x", at=(-1, 3)), lambda: self.app.click("x", at=(1,)),
                    lambda: self.app.drag("x", (1, 1), ("a", 2))):
            with self.assertRaises(kit.SetupError):
                act()
        self.assertEqual(self.calls, [])

    def test_a_click_that_meets_no_window_waits_for_the_next_one(self) -> None:
        self.answers = [2, 0]
        self.app.right_click("label=Row Two")
        self.assertEqual([call[0] for call in self.calls], ["right-click", "right-click"])


if __name__ == "__main__":
    unittest.main()
