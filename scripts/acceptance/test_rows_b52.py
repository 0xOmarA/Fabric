"""How row B52 judges a mention (rows_b52.mention_problems): a link named with the person's name passes; the address
as its name, or in the message's words, fails.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_b52.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_b52 as b52  # noqa: E402

NAME, ADDRESS = "Carol Example", "@carol:localhost"


class Mention(unittest.TestCase):
    def test_a_mention_named_for_the_person_passes(self) -> None:
        self.assertEqual(b52.mention_problems("bob, now, Carol Example: please ask", [f"@{NAME}"], NAME, ADDRESS), [])

    def test_a_link_with_spoofed_text_fails(self) -> None:
        problems = b52.mention_problems("bob, now, First person: please ask", ["First person"], NAME, ADDRESS)
        self.assertTrue(any(f"@{NAME}" in p for p in problems), problems)

    def test_a_mention_named_with_the_address_fails(self) -> None:
        problems = b52.mention_problems("bob, now, Carol Example: please ask", [ADDRESS], NAME, ADDRESS)
        self.assertTrue(any("address" in p for p in problems), problems)

    def test_the_address_in_the_words_fails(self) -> None:
        problems = b52.mention_problems(f"bob, now, {ADDRESS}: please ask", [f"@{NAME}"], NAME, ADDRESS)
        self.assertTrue(any("words show" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
