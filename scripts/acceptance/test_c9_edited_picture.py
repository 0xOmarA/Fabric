"""C9 judges an edited picture (`rows_c9.judge`): the new picture fetched and drawn at its proportions passes; no fetch,
the old picture still drawn, or an image named after the new file at the old proportions fails. Stand-in reads.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_c9_edited_picture.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_c9 as c9  # noqa: E402

FIRST, SECOND = "first-picture-x.png", "second-picture-x.png"
FETCHED = ["GET /_matrix/client/v1/media/thumbnail/localhost/abc -> 200"]


def image(name: str, width: float, height: float) -> Dict[str, Any]:
    return {"role": "AXImage", "title": "", "description": name, "frame": [400.0, 600.0, width, height], "path": "w0/1/6/0/3/0/0/1"}


class JudgeTests(unittest.TestCase):
    def test_the_new_picture_fetched_and_drawn_at_its_proportions_passes(self) -> None:
        self.assertEqual(c9.judge(FETCHED, [image(SECOND, 270.0, 360.0)], FIRST, SECOND), [])

    def test_no_fetch_and_the_old_picture_still_drawn_fail(self) -> None:
        problems = c9.judge([], [image(FIRST, 360.0, 270.0)], FIRST, SECOND)
        self.assertEqual(len(problems), 3)
        self.assertIn("asked for no media of the second picture", problems[0])
        self.assertIn("still drawn", problems[2])

    def test_the_new_name_at_the_old_proportions_fails(self) -> None:
        problems = c9.judge(FETCHED, [image(SECOND, 360.0, 270.0)], FIRST, SECOND)
        self.assertEqual(len(problems), 1)
        self.assertIn("not the second picture's 3:4", problems[0])


if __name__ == "__main__":
    unittest.main()
