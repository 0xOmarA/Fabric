"""How rows C10 to C12 judge the message box's lines (rows_c10_c12.judge_lines): lines whose text and attributes match
pass; a missing number, a wrong level, a quote or a code font that stays on a line typed after the block, a line that
reads other words, and too few lines each fail by name.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_rows_c10_c12.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_c10_c12 as c  # noqa: E402

NUMBERED = [("first", {"prefix": "1.", "level": 1}), ("second", {"prefix": "2.", "level": 1}), ("after", {"prefix": None})]


class JudgeLines(unittest.TestCase):
    def test_a_drawn_list_ended_by_keyboard_passes(self) -> None:
        found = [{"text": "first", "prefix": "1. ", "level": 1}, {"text": "second", "prefix": "2. ", "level": 1},
                 {"text": "after"}]
        self.assertEqual(c.judge_lines(found, NUMBERED), [])

    def test_a_list_without_numbers_fails(self) -> None:
        found = [{"text": "first"}, {"text": "second"}, {"text": "after"}]
        problems = c.judge_lines(found, NUMBERED)
        self.assertEqual(len(problems), 4)
        self.assertIn("“first” reads prefix None, not '1.'", problems[0])

    def test_a_list_not_ended_fails(self) -> None:
        found = [{"text": "first", "prefix": "1.", "level": 1}, {"text": "second", "prefix": "2.", "level": 1},
                 {"text": "after", "prefix": "3.", "level": 1}]
        self.assertEqual(c.judge_lines(found, NUMBERED), ["“after” reads prefix '3.', not None"])

    def test_a_code_font_kept_after_the_block_fails(self) -> None:
        expected = [("x = 3", {"font": "RobotoMono"}), ("after", {"nofont": "RobotoMono"})]
        self.assertEqual(c.judge_lines([{"text": "x = 3", "fonts": ["RobotoMono"]}, {"text": "after", "fonts": ["SFNS"]}], expected), [])
        problems = c.judge_lines([{"text": "x = 3", "fonts": ["RobotoMono"]}, {"text": "after", "fonts": ["RobotoMono"]}], expected)
        self.assertEqual(len(problems), 1)
        self.assertIn("out of the block", problems[0])

    def test_other_words_and_too_few_lines_fail(self) -> None:
        self.assertIn("where “first” was typed", c.judge_lines([{"text": "frist"}, {"text": "second"}, {"text": "after"}],
                                                              NUMBERED)[0])
        self.assertIn("holds 1 line(s), 3 expected", c.judge_lines([{"text": "first"}], NUMBERED)[0])


if __name__ == "__main__":
    unittest.main()
