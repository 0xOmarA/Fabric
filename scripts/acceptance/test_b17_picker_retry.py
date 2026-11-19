"""B17's sticker picker tries (`rows_b16_b17.shows_within`): a try that sees the sticker answers True; a try whose own
5 s pass without it answers None, so the wait around it opens the picker again, where until 2026-11-18 its own wait
raised and ended the row at the first try.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b17_picker_retry.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import rows_b16_b17 as b17  # noqa: E402


class Row:
    """A row whose wait asks once and raises Fail when the answer is none, as kit's does at its deadline."""

    def wait(self, what, predicate, timeout, interval=0.5):  # type: ignore[no-untyped-def]
        found = predicate()
        if not found:
            raise kit.Fail(f"{what} did not happen within {timeout:g} s")
        return found


class TryTests(unittest.TestCase):
    def test_a_try_that_sees_the_sticker_answers_true(self) -> None:
        self.assertTrue(b17.shows_within(Row(), "the sticker", lambda: True, 5))  # type: ignore[arg-type]

    def test_a_try_that_does_not_answers_none_so_the_outer_wait_tries_again(self) -> None:
        self.assertIsNone(b17.shows_within(Row(), "the sticker", lambda: False, 5))  # type: ignore[arg-type]

    def test_the_outer_wait_reaches_a_sticker_that_shows_at_the_second_try(self) -> None:
        tries = iter([False, True])
        outer = [b17.shows_within(Row(), "the sticker", lambda: next(tries), 5) for _ in range(2)]  # type: ignore[arg-type]
        self.assertEqual(outer, [None, True])



class LeakCallTests(unittest.TestCase):
    """Every call of rows_b16_b17's `leaked` passes what it takes, the row and the texts: a call written for its older
    form (with the app's pid) ended B17 in a TypeError on develop 4ddd5c3ea2, after both stickers were sent."""

    def test_every_call_of_leaked_matches_its_signature(self) -> None:
        import ast
        import inspect
        import rows_b16_b17
        taken = len(inspect.signature(rows_b16_b17.leaked).parameters)
        tree = ast.parse(Path(rows_b16_b17.__file__).read_text())
        calls = [node for node in ast.walk(tree) if isinstance(node, ast.Call)
                 and isinstance(node.func, ast.Name) and node.func.id == "leaked"]
        self.assertGreaterEqual(len(calls), 3)
        for call in calls:
            self.assertEqual(len(call.args) + len(call.keywords), taken, f"line {call.lineno}")

if __name__ == "__main__":
    unittest.main()
