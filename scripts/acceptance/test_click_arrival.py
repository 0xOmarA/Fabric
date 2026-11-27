"""The driver knows whether its click arrived (DECISIONS.md, "Clicks in window checks", 2026-11-26): after every click,
right click and drag it reads the copy's own count of the presses and releases it took off its event queue (`axdrive
clicks`). A press the system swallowed is sent once more and the row's note says so; a press still missing, or a
release missing after its press, ends the row as ClickNotDelivered (SETUP FAILED), never as a fault of the app. The copy
is a stand-in: its count changes only by what each case lets through.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_click_arrival.py
"""

from __future__ import annotations

import subprocess
import sys
import types
import unittest
from pathlib import Path
from typing import List
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import backends  # noqa: E402
import kit  # noqa: E402


class StandInCopy:
    """A copy that receives each click's presses and releases as `deliver` says: one (press, release) pair of booleans
    per click sent, in order; clicks beyond the list arrive whole."""

    def __init__(self, deliver: List[tuple]):
        self.deliver = list(deliver)
        self.counts = {"left-down": 0, "left-up": 0, "right-down": 0, "right-up": 0}
        self.sent: List[str] = []

    def ax(self, *arguments: str, check: bool = True, backend=None, **_: object) -> subprocess.CompletedProcess:
        command = arguments[0]
        if command == "clicks":
            line = " ".join(f"{name} {value}" for name, value in self.counts.items())
            return subprocess.CompletedProcess(["axdrive"], 0, line + "\n", "")
        self.sent.append(command)
        button = "right" if command == "right-click" else "left"
        count = int(arguments[arguments.index("--count") + 1]) if "--count" in arguments else 1
        press, release = self.deliver.pop(0) if self.deliver else (True, True)
        self.counts[f"{button}-down"] += count if press else 0
        self.counts[f"{button}-up"] += count if release else 0
        return subprocess.CompletedProcess(["axdrive"], 0, "", "")


class ClickArrival(unittest.TestCase):
    def app(self, deliver: List[tuple]) -> tuple:
        copy = StandInCopy(deliver)
        notes: List[str] = []
        app = kit.App.__new__(kit.App)
        app.row = types.SimpleNamespace(driver=backends.OUTSIDE, note=notes.append, measures=False, id="T1")
        app.socket = Path("/tmp/stand-in.sock")
        app.pid = 4321
        app.ax = copy.ax
        patch = mock.patch.object(kit, "CLICK_ARRIVAL_BOUND", 0.05)
        patch.start()
        self.addCleanup(patch.stop)
        return app, copy, notes

    def test_a_click_that_arrives_whole_is_sent_once_and_says_nothing(self) -> None:
        app, copy, notes = self.app([(True, True)])
        app.click("role=AXButton;title=Send")
        self.assertEqual(copy.sent, ["click"])
        self.assertEqual(notes, [])

    def test_a_swallowed_press_is_sent_once_more_and_the_note_says_so(self) -> None:
        app, copy, notes = self.app([(False, True), (True, True)])
        app.click("role=AXButton;title=Send")
        self.assertEqual(copy.sent, ["click", "click"])
        self.assertEqual(len(notes), 1)
        self.assertIn("did not reach the app; sent once more", notes[0])

    def test_a_press_swallowed_twice_ends_the_row_as_not_delivered(self) -> None:
        app, copy, _ = self.app([(False, True), (False, True)])
        with self.assertRaises(kit.ClickNotDelivered) as raised:
            app.click("role=AXButton;title=Send")
        self.assertIn("the press did not reach the app", str(raised.exception))
        self.assertIsInstance(raised.exception, kit.SetupError)
        self.assertNotIsInstance(raised.exception, kit.Fail)
        self.assertEqual(copy.sent, ["click", "click"])

    def test_a_swallowed_release_is_not_sent_again(self) -> None:
        app, copy, _ = self.app([(True, False)])
        with self.assertRaises(kit.ClickNotDelivered) as raised:
            app.click("role=AXButton;title=Send")
        self.assertIn("the release did not reach the app", str(raised.exception))
        self.assertEqual(copy.sent, ["click"])

    def test_a_double_click_needs_both_presses(self) -> None:
        app, copy, _ = self.app([(False, False), (False, False)])
        with self.assertRaises(kit.ClickNotDelivered):
            app.click("role=AXCell;title=Photo", count=2)
        self.assertEqual(copy.counts["left-down"], 0)

    def test_right_clicks_and_drags_are_checked_on_their_own_button(self) -> None:
        app, copy, _ = self.app([(False, True), (False, True)])
        with self.assertRaises(kit.ClickNotDelivered):
            app.right_click("role=AXRow;title=Room")
        app2, copy2, notes2 = self.app([(True, True)])
        app2.drag("role=AXSlider", (2, 2), (40, 2))
        self.assertEqual(copy2.sent, ["drag"])
        self.assertEqual(notes2, [])

    def test_a_copy_without_the_count_is_clicked_as_before(self) -> None:
        app, copy, notes = self.app([(False, False)])
        app.ax = lambda *arguments, **_: (subprocess.CompletedProcess(["axdrive"], 1, "", "unknown command clicks")
                                          if arguments[0] == "clicks" else copy.ax(*arguments))
        app.click("role=AXButton;title=Send")
        self.assertEqual(copy.sent, ["click"])
        self.assertEqual(notes, [])


if __name__ == "__main__":
    unittest.main()
