"""Row A9 says which window is on screen (OWNER A9, 2026-11-17: a test copy launched hidden had one window on screen
0.7 s after launch, and the count alone named none). `onscreen_window_report` matches the window server's on-screen
windows of the copy to the windows of its own tree by frame, and lists what it cannot match; A9 reads twice, 0.5 s and
3 s after the hidden launch. The window server's list is stood in for, never read.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_onscreen_report.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

SHOWN = [
    {"number": 4242, "layer": 0, "bounds": {"X": 200, "Y": 120, "Width": 1280, "Height": 800}, "alpha": 1},
    {"number": 4243, "layer": 0, "bounds": {"X": 640, "Y": 300, "Width": 400, "Height": 200}, "alpha": 1},
    {"number": 4244, "layer": 25, "bounds": {"X": 0, "Y": 0, "Width": 28, "Height": 22}, "alpha": 1},
]
TREE = [
    {"path": "w0", "role": "AXWindow", "subrole": "AXStandardWindow", "title": "Fabric", "frame": [200, 120, 1280, 800]},
    {"path": "w0/1", "role": "AXButton", "title": "Done", "frame": [210, 130, 60, 24]},
    {"path": "w1", "role": "AXWindow", "subrole": "AXDialog", "title": "Settings", "frame": [900, 400, 600, 500]},
]


class OnscreenReportTests(unittest.TestCase):
    def test_each_window_on_screen_is_named_from_the_tree_by_its_frame(self) -> None:
        state = {"hidden": True, "active": False, "policy": 0, "front": "com.example.other"}
        with mock.patch.object(kit, "window_server_windows", return_value=SHOWN), mock.patch.object(kit, "application_state", return_value=state):
            lines = kit.onscreen_window_report(777, TREE, 2)
        self.assertEqual(len(lines), 4, lines)
        self.assertIn('"hidden": true', lines[0])
        self.assertIn('"front": "com.example.other"', lines[0])
        self.assertIn("number 4242", lines[1])
        self.assertIn("title “Fabric”", lines[1])
        self.assertIn("subrole AXStandardWindow", lines[1])
        self.assertIn("number 4243", lines[2])
        self.assertIn("no window of the app's tree has that frame", lines[2])
        self.assertIn("w1 title “Settings”", lines[3])
        self.assertFalse(any("4244" in line for line in lines), "only the normal layer, as the count")

    def test_a_count_the_window_servers_list_does_not_hold_is_said(self) -> None:
        with mock.patch.object(kit, "window_server_windows", return_value=[]), mock.patch.object(kit, "application_state", return_value={}):
            lines = kit.onscreen_window_report(777, TREE[:1], 1)
        self.assertTrue(any("holds no window of pid 777" in line and "count read 1" in line for line in lines), lines)
        self.assertTrue(any("w0 title “Fabric”" in line for line in lines), lines)

    def test_the_real_scripts_keep_their_keys_and_take_the_pid_once(self) -> None:
        for script in (kit.WINDOW_SERVER_LIST, kit.APPLICATION_STATE):
            text = kit.with_pid(script, 31337)
            self.assertEqual(text.count("31337"), 1, text)
            self.assertNotIn(kit.PID_PLACEHOLDER, text)
        self.assertIn("w.kCGWindowOwnerPID == 31337", kit.with_pid(kit.WINDOW_SERVER_LIST, 31337))
        self.assertIn("kCGWindowIsOnscreen", kit.WINDOW_SERVER_LIST)
        self.assertIn("runningApplicationWithProcessIdentifier(31337)", kit.with_pid(kit.APPLICATION_STATE, 31337))

    def test_the_window_server_list_is_read_for_the_one_process(self) -> None:
        caught = []

        def run(command, **_):
            caught.append(command)
            return mock.Mock(stdout='{"number": 1, "layer": 0}\n', returncode=0)

        with mock.patch.object(kit, "run", side_effect=run):
            windows = kit.window_server_windows(31337)
        self.assertEqual(windows, [{"number": 1, "layer": 0}])
        self.assertEqual(caught[0][:3], ["/usr/bin/osascript", "-l", "JavaScript"])
        self.assertIn("w.kCGWindowOwnerPID == 31337", caught[0][-1])
        self.assertNotIn("PID", caught[0][-1])

    def test_a9_reads_twice_and_its_failure_line_carries_the_readings(self) -> None:
        source = (Path(__file__).resolve().parent / "rows_a.py").read_text()
        body = source[source.index("def a9(t: Row) -> None:"):]
        early = body.index("hidden_screen_reading(t, hidden, launched, 0.5)")
        late = body.index("hidden_screen_reading(t, hidden, launched, 3.0)")
        self.assertLess(body.index("t.launch(agent=False, hidden=True)"), early)
        self.assertLess(early, body.index("the hidden app to hold the account store"))
        self.assertLess(early, late)
        self.assertIn("early[0] == 0 and late[0] == 0", body)


if __name__ == "__main__":
    unittest.main()
