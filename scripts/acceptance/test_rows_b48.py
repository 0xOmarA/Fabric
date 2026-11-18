"""How row B48 reads a Threads card (rows_b48): the times it says as how long ago, and where its New line stands among
the replies.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b48.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b48 as b48  # noqa: E402

REPLIES = ["reply 1", "reply 2", "reply 3", "reply 4"]


class CardReading(unittest.TestCase):
    def test_the_new_line_after_the_second_reply(self) -> None:
        labels = ["the plan, alice, now", "reply 1, bob, now", "reply 2, bob, now", "New messages", "reply 3, bob, now", "reply 4, bob, now"]
        self.assertEqual(b48.card_order(labels, REPLIES), 2)

    def test_no_new_line(self) -> None:
        self.assertIsNone(b48.card_order(["reply 1", "reply 2", "reply 3", "reply 4"], REPLIES))

    def test_the_words_new_inside_a_message_are_no_new_line(self) -> None:
        self.assertIsNone(b48.card_order(["reply 1", "New plans, bob", "reply 2"], REPLIES))

    def test_times_said_as_how_long_ago(self) -> None:
        self.assertEqual(b48.times_in(["reply 1, bob, now", "reply 2, bob, 1 minute ago", "x, 8 minutes ago"]),
                         ["now", "1 minute ago", "8 minutes ago"])
        self.assertEqual(b48.times_in(["reply 1, bob, 4:12 PM"]), [])
        self.assertTrue(b48.CLOCK.search("reply 1, bob, 4:12 PM".translate({0x202f: " "})))


if __name__ == "__main__":
    unittest.main()
