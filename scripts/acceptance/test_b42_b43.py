"""B42 judges Show Devices… from the line about unverified devices (the owner's R2) and B43 the sidebar's count (R18), on
stand-in reads: the filtered Members tab naming bob and his device and not carol passes, and each missing part fails;
a count of the main timeline messages passes and one that adds any plain thread replies fails; a bar saying the followed replies are new
passes and one that does not fails.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b42_b43.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b42 as b42  # noqa: E402
import rows_b43 as b43  # noqa: E402

FILTER = {"role": "AXStaticText", "path": "w0/7/1", "title": "", "description": "",
          "value": "People with devices they haven't verified. Only they can verify them. · Show Everyone", "frame": [980.0, 120.0, 280.0, 30.0]}
TAB = [FILTER,
       {"role": "AXCell", "path": "w0/7/2", "title": "", "description": "Bob Jarvis, Not verified: unsigned nio device", "frame": [980.0, 160.0, 280.0, 40.0]}]
CONVERSATION = [{"role": "AXStaticText", "path": "w0/3/4", "title": "", "description": "Carol Wynn joined", "frame": [990.0, 400.0, 260.0, 20.0]}]  # behind the card
# The window and the details card over the conversation, which the Members tab is read from since the details open as a
# card (11-27): the card is the widest ancestor of the filter line still narrower than three quarters of the window.
WINDOW = [{"role": "AXWindow", "path": "w0", "title": "Fabric", "description": "", "frame": [0.0, 0.0, 1280.0, 800.0]},
          {"role": "AXGroup", "path": "w0/7", "title": "", "description": "", "frame": [960.0, 100.0, 320.0, 600.0]}]


class MembersTests(unittest.TestCase):
    def test_the_filtered_tab_with_bob_and_his_device_passes(self) -> None:
        texts = b42.tab_texts(WINDOW + CONVERSATION + TAB)
        self.assertNotIn("Carol Wynn joined", texts)
        self.assertEqual(b42.judge_members(texts, "Bob Jarvis", "Carol Wynn"), [])

    def test_each_missing_part_and_carol_listed_fail(self) -> None:
        problems = b42.judge_members(["Members", "Carol Wynn"], "Bob Jarvis", "Carol Wynn")
        self.assertEqual(len(problems), 5)


class CountTests(unittest.TestCase):
    def test_the_main_timeline_count_passes(self) -> None:
        labels = ["The counted room, 3 unread, the one new message"]
        self.assertEqual(b43.count_of(labels), 3)
        self.assertEqual(b43.judge_count(b43.count_of(labels)), [])

    def test_a_count_with_plain_followed_or_unfollowed_replies_fails(self) -> None:
        for count in (6, 15, 18):
            self.assertIn("expected 3", b43.judge_count(count)[0])

    def test_a_missing_count_fails(self) -> None:
        self.assertIn("no count", b43.judge_count(None)[0])
        self.assertIsNone(b43.count_of(["The counted room, the one new message"]))

    def test_the_bar_says_how_many_replies_are_new(self) -> None:
        self.assertEqual(b43.judge_bar("bob, the thread alice follows, 4 replies, 3 new replies"), [])
        self.assertIn("does not say", b43.judge_bar("bob, the thread alice follows, 4 replies")[0])


if __name__ == "__main__":
    unittest.main()
