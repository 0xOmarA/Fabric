"""B31 judges an update by the transcript's placement line and the messages on screen (`rows_b31.judge`): a row view off
its row fails, a message on screen that moved fails, and an update that leaves both as they were passes. Stand-in reads
in the shape `axdrive rows` answers.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b31_placement.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b31 as b31  # noqa: E402

WORDS = ["older 58 x", "older 59 x", "older 60 x"]


def lines(off: int = 0, largest: float = 0.0, shift: float = 0.0, missing: str = "") -> List[Dict[str, Any]]:
    rows: List[Dict[str, Any]] = [
        {"view": f"v{i}", "label": f"bob, 4:12 AM, {w}", "shown": True, "frame": [332.0, 900.0 - 40 * i + shift, 944.0, 40.0]}
        for i, w in enumerate(WORDS) if w != missing]
    rows.append({"table": "TimelineTableView", "tableLabel": "Messages", "loaded": 20, "off": off, "largest": largest, "window": 1})
    rows.append({"table": "SidebarTableView", "tableLabel": "Rooms", "loaded": 12, "off": 0, "largest": 0.0, "window": 1})
    return rows


class JudgeTests(unittest.TestCase):
    def test_an_update_that_leaves_every_view_on_its_row_passes(self) -> None:
        problems, summary = b31.judge(lines(), lines(), WORDS)
        self.assertEqual(problems, [])
        self.assertIn("placement 0 of 20 off", summary)

    def test_row_views_off_their_rows_fail_with_the_count_and_the_offset(self) -> None:
        problems, _ = b31.judge(lines(), lines(off=14, largest=23.0), WORDS)
        self.assertEqual(len(problems), 1)
        self.assertIn("14 of 20 row views are off their rows, the largest by 23 pt", problems[0])

    def test_messages_that_moved_or_left_the_screen_fail(self) -> None:
        moved, _ = b31.judge(lines(), lines(shift=23.0), WORDS)
        self.assertTrue(any("3 of 3 messages on screen moved" in p for p in moved))
        gone, _ = b31.judge(lines(), lines(missing="older 60 x"), WORDS)
        self.assertTrue(any("no longer shown" in p for p in gone))

    def test_a_read_without_the_transcripts_placement_fails(self) -> None:
        after = [line for line in lines() if line.get("table") != "TimelineTableView"]
        problems, _ = b31.judge(lines(), after, WORDS)
        self.assertTrue(any("reported no placement" in p for p in problems))

    def test_placement_lines_are_never_read_as_messages(self) -> None:
        self.assertEqual(sorted(b31.shown_frames(lines(), ["Messages", "Rooms"])), [])


if __name__ == "__main__":
    unittest.main()
