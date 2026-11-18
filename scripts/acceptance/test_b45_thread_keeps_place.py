"""B45 judges the frames of opening and closing a thread (the owner's R13): the thread's message drawn in every frame
with its top within a point passes; a frame that moves it or does not draw it fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b45_thread_keeps_place.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b45 as b45  # noqa: E402

WORDS = "the message with a thread ab12"


def tick(number: int, top: float = 0.0, drawn: bool = True) -> dict:
    rows = [{"label": "bob, a long message", "frame": [260.0, top - 120.0, 700.0, 60.0]}]
    if drawn:
        rows.append({"label": f"bob, {WORDS}, 10:02", "frame": [260.0, top - 40.0, 700.0, 40.0]})
    return {"tick": number, "rows": rows}


class FrameTests(unittest.TestCase):
    def test_a_message_that_stays_within_a_point_passes(self) -> None:
        ticks = [tick(1, 500.0), tick(2, 500.4), tick(3, 499.6)]
        self.assertEqual(b45.top_of(ticks[0], WORDS), 500.0)
        self.assertEqual(b45.judge(ticks, WORDS, 500.0, "opening")[0], [])

    def test_a_message_that_jumps_or_vanishes_fails(self) -> None:
        problems = b45.judge([tick(1, 500.0), tick(2, 380.0), tick(3, drawn=False)], WORDS, 500.0, "opening")[0]
        self.assertEqual(len(problems), 2)
        self.assertIn("not drawn in 1 of 3", problems[0])
        self.assertIn("moved in 1 of 3", problems[1])


if __name__ == "__main__":
    unittest.main()
