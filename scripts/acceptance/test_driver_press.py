"""The outside driver refuses to press an element that is not enabled (`axdrive press`, exit status 6), and a selection
the table refused fails (`axdrive select`, exit status 4) instead of passing as done.

AppKit answers a press on a disabled control with kAXErrorFailure, the answer it also gives a press whose control went
away while it acted, which the driver reports as done; so a press on a disabled button read as done and acted on
nothing (2026-11-13: the shared sign-in step pressed the disabled Back every first-run page carries and then waited for
a change that never came). The driver now reads the element's AXEnabled and refuses before it sends anything.

The check uses the runner's own driver binary (`kit.build_driver`), whose Accessibility trust the rows use, against a
window of its own (`press_target.swift`): fully transparent, on the built-in display, in a process that never becomes the
active application, ended through the Popen the check holds. It needs a lit screen (a locked session gives the driver
no windows) and is skipped otherwise, saying so.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_driver_press.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from typing import List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402

HERE = Path(__file__).resolve().parent


class DriverPress(unittest.TestCase):
    def setUp(self) -> None:
        kit.build_driver()
        if kit.windows_unreachable():
            self.skipTest("the screen is locked: the outside driver is given no windows")
        self.folder = Path(os.path.realpath(tempfile.mkdtemp(prefix="driver-press-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.folder, True)
        target = self.folder / "press_target"
        subprocess.run(["/usr/bin/xcrun", "swiftc", "-swift-version", "5", "-o", str(target), str(HERE / "press_target.swift")],
                       check=True, capture_output=True, timeout=300)
        process = subprocess.Popen([str(target), "60"], stdout=subprocess.PIPE, text=True)
        output = process.stdout
        assert output is not None
        self.lines: List[str] = []
        ready = threading.Event()

        def read() -> None:
            for line in output:
                self.lines.append(line.strip())
                if line.startswith("ready"):
                    ready.set()
        reader = threading.Thread(target=read, daemon=True)
        self.addCleanup(output.close)
        self.addCleanup(reader.join, 10)
        self.addCleanup(process.wait, 10)
        self.addCleanup(process.kill)
        reader.start()
        self.assertTrue(ready.wait(30), "the press target never said it was ready")
        self.pid = str(process.pid)
        deadline = time.monotonic() + 30
        while self.drive("find", "role=AXButton;exact=Enabled target").returncode != 0:
            self.assertLess(time.monotonic(), deadline, "the press target's window never reached the driver")
            time.sleep(0.2)

    def drive(self, command: str, query: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(kit.AXDRIVE), command, self.pid, query], capture_output=True, text=True, timeout=60)

    def pressed(self, title: str) -> bool:
        return f"pressed {title}" in self.lines

    def test_a_disabled_button_is_refused_with_status_6_and_nothing_is_pressed(self) -> None:
        # Act
        result = self.drive("press", "role=AXButton;exact=Disabled target")
        later = self.drive("press", "role=AXButton;exact=Enabled target")
        deadline = time.monotonic() + 10
        while not self.pressed("Enabled target") and time.monotonic() < deadline:
            time.sleep(0.1)

        # Assert
        self.assertEqual(result.returncode, 6, result.stderr)
        self.assertIn("press refused: the AXButton “Disabled target” that role=AXButton;exact=Disabled target matches is "
                      "not enabled", result.stderr)
        self.assertEqual(later.returncode, 0, later.stderr)
        self.assertTrue(self.pressed("Enabled target"), self.lines)
        self.assertFalse(self.pressed("Disabled target"), self.lines)

    def test_a_selection_the_table_refuses_fails_with_status_4_and_one_it_takes_passes(self) -> None:
        # Act
        taken = self.drive("select", "role=AXStaticText;label=Open row")
        refused = self.drive("select", "role=AXStaticText;label=Refused row")
        deadline = time.monotonic() + 10
        while "selected Open row" not in self.lines and time.monotonic() < deadline:
            time.sleep(0.1)

        # Assert
        self.assertEqual(taken.returncode, 0, taken.stdout + taken.stderr)
        self.assertIn("the table holds places 0", taken.stdout)
        self.assertIn("selected Open row", self.lines)
        self.assertEqual(refused.returncode, 4, refused.stdout + refused.stderr)
        self.assertIn("select did not take", refused.stderr)
        self.assertIn("the row is place 1 of 2", refused.stderr)
        self.assertNotIn("selected Refused row", self.lines)


if __name__ == "__main__":
    unittest.main()
