"""B6's replies-bar words (`rows_b6.one_reply`, `rows_b6.one_new_reply`): a thread the person follows reads "1 new reply"
until they open it and "1 reply" after; a thread they do not follow reads "1 reply" (the owner's report R18,
DESIGN.md "New replies"). Until 2026-11-23 the row took any "1 repl…" as the count and waited for "1 reply" where the
app rightly said "1 new reply".

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b6_reply_words.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b6 as b6  # noqa: E402


def node(words: str) -> dict:
    """An element whose description is `words`."""
    return {"path": "/row", "description": words}


class ReplyWordsTests(unittest.TestCase):
    def test_a_followed_thread_with_an_unread_reply_reads_as_new(self) -> None:
        self.assertIsNotNone(b6.one_new_reply(node("alice, root for bob, 1 new reply, Last reply today at 9:12 AM")))

    def test_a_read_or_unfollowed_thread_is_not_new(self) -> None:
        self.assertIsNone(b6.one_new_reply(node("bob, his root, 1 reply, Last reply today at 9:12 AM")))

    def test_one_reply_takes_the_plain_count_and_the_accessible_form(self) -> None:
        self.assertIsNotNone(b6.one_reply(node("bob, his root, 1 reply")))
        self.assertIsNotNone(b6.one_reply(node("bob, his root, 1 replies in thread")))

    def test_one_reply_refuses_a_new_count(self) -> None:
        self.assertIsNone(b6.one_reply(node("alice, root for bob, 1 new reply")))

    def test_neither_takes_another_count_or_no_element(self) -> None:
        self.assertIsNone(b6.one_reply(node("bob, his root, 11 replies")))
        self.assertIsNone(b6.one_new_reply(node("alice, root, 2 new replies")))
        self.assertIsNone(b6.one_reply(None))
        self.assertIsNone(b6.one_new_reply(None))


if __name__ == "__main__":
    unittest.main()
