"""B29's watch ends in three reads and a verdict however slow a read is, up to its ceiling: with the thread card's read
times of 2026-11-17 (6.2, 6.3 and 6.1 s while a check compiled beside it) it makes three reads and passes a still list,
fails a list one read of which differs, and reads too slow to make three before the ceiling are not met.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b29_watch.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Callable, List, Tuple
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b29 as b29  # noqa: E402


def timed(answers: List[Any], took: List[float]) -> Tuple[Callable[[], Any], Callable[[], float], Callable[[float], None]]:
    """A read that gives `answers` in turn, each taking the next of `took` seconds on a clock of its own, and that
    clock's pause."""
    now = [0.0]
    count = [0]

    def read() -> Any:
        index = count[0]
        count[0] += 1
        now[0] += took[index % len(took)]
        return answers[min(index, len(answers) - 1)]

    def pause(seconds: float) -> None:
        now[0] += seconds

    return read, lambda: now[0], pause


class WatchTests(unittest.TestCase):
    def test_the_watch_compares_events_from_the_requested_list(self) -> None:
        room, thread = "!room:example.org", "$root:example.org"
        transcript = {"label": "the root", "room": room, "event": thread, "shown": True}
        duplicate = dict(transcript, thread=thread)
        second = dict(transcript, event="$another:example.org")
        app = SimpleNamespace(row=SimpleNamespace(in_app_steps=[]))
        with patch.object(b29.b30, "record_now", side_effect=[[transcript, duplicate], [second, duplicate], [second, duplicate]]):
            before = b29.drawn_rows(app, room, None)
            after = b29.drawn_rows(app, room, None)
            card = b29.drawn_rows(app, room, thread)
        self.assertEqual(len(before), 1)
        self.assertNotEqual(before, after)
        self.assertEqual(before, card)

    def test_tonights_read_times_make_three_reads_and_pass_a_still_list(self) -> None:
        read, clock, pause = timed(["same"] * 5, [6.2, 6.3, 6.1])

        samples, durations, lasted = b29.watch(read, clock, pause)

        self.assertEqual(len(samples), 3)
        self.assertEqual([round(d, 1) for d in durations], [6.2, 6.3, 6.1])
        self.assertLess(lasted, b29.WATCH_CEILING)
        self.assertEqual(b29.verdict("the thread card", samples, durations, lasted), [])

    def test_a_read_that_differs_fails(self) -> None:
        read, clock, pause = timed(["same", "other", "same"], [6.2, 6.3, 6.1])

        samples, durations, lasted = b29.watch(read, clock, pause)
        problems = b29.verdict("the thread card", samples, durations, lasted)

        self.assertEqual(len(samples), 3)
        self.assertEqual(len(problems), 1)
        self.assertIn("changed with nothing arriving", problems[0])

    def test_quick_reads_still_watch_for_the_whole_minimum(self) -> None:
        read, clock, pause = timed(["same"] * 100, [0.1])

        samples, _, lasted = b29.watch(read, clock, pause)

        self.assertGreaterEqual(lasted, b29.WATCH)
        self.assertGreater(len(samples), b29.LEAST_READS)

    def test_reads_too_slow_for_three_before_the_ceiling_are_not_met(self) -> None:
        read, clock, pause = timed(["same"] * 5, [30.0])

        samples, durations, lasted = b29.watch(read, clock, pause)
        problems = b29.verdict("the thread card", samples, durations, lasted)

        self.assertEqual(len(samples), 2)
        self.assertGreaterEqual(lasted, b29.WATCH_CEILING)
        self.assertTrue(any("NOT MET" in p and "30.0, 30.0" in p for p in problems), problems)



class WholeReadTests(unittest.TestCase):
    """The thread card's full reads in the lead's gate of 2026-11-18: about 1 s whole, 16.4 s with elements lost."""

    def test_a_read_that_took_the_messaging_timeout_is_taken_again(self) -> None:
        read, clock, _ = timed([("Messages", "Send", "1", 162), ("Messages", "Send", "1", 172)], [16.4, 1.0])
        value, took = b29.whole_read(read, clock)
        self.assertEqual(value, ("Messages", "Send", "1", 172))
        self.assertEqual(took, [16.4, 1.0])

    def test_a_quick_read_is_taken_once(self) -> None:
        read, clock, _ = timed([("Messages", "Send", "1", 172)], [1.2])
        self.assertEqual(b29.whole_read(read, clock), (("Messages", "Send", "1", 172), [1.2]))

    def test_no_quick_read_in_three_tries_gives_no_read(self) -> None:
        read, clock, _ = timed([("Messages", "Send", "1", 169)], [17.3, 6.0, 5.0])
        value, took = b29.whole_read(read, clock)
        self.assertIsNone(value)
        self.assertEqual(len(took), 3)

if __name__ == "__main__":
    unittest.main()
