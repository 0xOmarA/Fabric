"""How row I2 finds the link to message 00001 in "LA links" (rows_i1_i3.message_link): by the words the sender wrote or
by the room the window names the link after, in the transcript's table only.

The tree is the window's read of 2026-11-18 04:20 on develop 9d4efa4601 (instance 153, /private/tmp/fabric-acceptance/
153/I2/links-tree.jsonl, cut to the parts that matter): the window draws the link as a pill named "LA ten thousand
messages" and the message's label reads the room's name, not "the first message of the big room", so the row's old
lookup by the words found nothing for 60 s while pressing the pill opened 00001 in 2.2 s.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_i2_link.py
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_i1_i3 as i  # noqa: E402

WORDS = "the first message of the big room"
ROOM = "LA ten thousand messages"
TONIGHT = [
    {"path": "w0", "role": "AXWindow", "title": "LA links"},
    {"path": "w0/1/3/0", "role": "AXTable", "description": "Rooms"},
    {"path": "w0/1/3/0/1/0/0", "role": "AXCell", "description": "LA links, ⁨1⁩ unread, the first message of the big room"},
    {"path": "w0/1/6/0", "role": "AXTable", "description": "Messages"},
    {"path": "w0/1/6/0/3/0/0", "role": "AXCell", "description": "⁨main 💕⁩ joined."},
    {"path": "w0/1/6/0/5", "role": "AXRow", "description": ""},
    {"path": "w0/1/6/0/5/0/0", "role": "AXCell", "description": "peer 💕, 4:12 AM, LA ten thousand messages"},
    {"path": "w0/1/6/0/5/0/0/0", "role": "AXLink", "description": "LA ten thousand messages"},
    {"path": "w0/2/0", "role": "AXLink", "title": "Turn on notifications"},
]


class MessageLink(unittest.TestCase):
    def test_tonights_pill_named_for_the_room_is_found(self) -> None:
        found = i.message_link(TONIGHT, WORDS, ROOM)
        self.assertIsNotNone(found)
        cell, link = found
        self.assertEqual(cell["path"], "w0/1/6/0/5/0/0")
        self.assertEqual(link and link["path"], "w0/1/6/0/5/0/0/0")

    def test_a_link_drawn_with_the_senders_words_is_found(self) -> None:
        tree = copy.deepcopy(TONIGHT)
        tree[6]["description"] = f"peer 💕, 4:12 AM, {WORDS}"
        tree[7]["description"] = WORDS
        cell, link = i.message_link(tree, WORDS, ROOM)
        self.assertEqual(link and link["description"], WORDS)

    def test_the_sidebars_quote_of_the_message_is_never_taken(self) -> None:
        tree = [n for n in TONIGHT if not n["path"].startswith("w0/1/6/0/5")]
        self.assertIsNone(i.message_link(tree, WORDS, ROOM))

    def test_a_message_without_a_link_answers_its_cell_and_no_link(self) -> None:
        tree = [n for n in TONIGHT if n["path"] != "w0/1/6/0/5/0/0/0"]
        cell, link = i.message_link(tree, WORDS, ROOM)
        self.assertEqual(cell["path"], "w0/1/6/0/5/0/0")
        self.assertIsNone(link)

    def test_no_transcript_answers_none(self) -> None:
        self.assertIsNone(i.message_link([n for n in TONIGHT if n["path"] != "w0/1/6/0"], WORDS, ROOM))


if __name__ == "__main__":
    unittest.main()
