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
        tree = [{"path": ROW + "/0", "role": "AXStaticText", "value": "now"}]
        self.assertIsNone(b51.time_element(tree, ROW))


class ReplyDestination(unittest.TestCase):
    def test_the_thread_table_cannot_supply_the_missing_conversation(self) -> None:
        header = {"path": "w0/1", "role": "AXGroup", "description": "Conversation header", "value": "Plans"}
        card = {"path": "w0/3", "role": "AXGroup", "description": "Thread"}
        thread_table = {"path": "w0/3/1", "role": "AXTable", "description": "Messages"}
        reply = {"path": "w0/3/1/2", "role": "AXCell", "description": "a reply"}
        now = [header, card, thread_table, reply]
        self.assertFalse(b51.opened_at_reply(now, "Plans", "a reply"))
        transcript = {"path": "w0/2", "role": "AXTable", "description": "Messages"}
        self.assertTrue(b51.opened_at_reply(now + [transcript], "Plans", "a reply"))


if __name__ == "__main__":
    unittest.main()
