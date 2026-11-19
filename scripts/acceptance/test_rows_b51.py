"""How row B51 finds a Threads card message's time (rows_b51.time_element): an element inside the message's row that
is the time alone. On develop 7edf042769 the time is words inside the row's label, so none is found.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b51.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b51 as b51  # noqa: E402

ROW = "w0/1/6/0/5/0/0"


class TimeElement(unittest.TestCase):
    def test_tonights_row_has_no_time_element(self) -> None:
        tree = [{"path": ROW, "role": "AXCell", "description": "bob, now, reply 2 on the plan"}]
        self.assertIsNone(b51.time_element(tree, ROW))

    def test_a_time_of_its_own_is_found(self) -> None:
        for said in ("now", "8 minutes ago", "9:14 AM"):
            tree = [{"path": ROW + "/1", "role": "AXLink", "description": said}]
            self.assertEqual(b51.time_element(tree, ROW)["path"], ROW + "/1", said)

    def test_a_message_that_says_now_is_no_time(self) -> None:
        tree = [{"path": ROW + "/0", "role": "AXStaticText", "value": "do it now"}]
        self.assertIsNone(b51.time_element(tree, ROW))


if __name__ == "__main__":
    unittest.main()
