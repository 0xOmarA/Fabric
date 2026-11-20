"""B39 judges the line about unverified devices (the owner's R1 and R2), B40 a sender's name and picture (R9 and R14) and B41 a return to a conversation,
on stand-in reads: names first, one line and a Close pass; the old two-sentence line or no Close fails; a name and a
photo in the message's own row pass; a Matrix ID or a generated picture fails, and a picture of another row is never
taken for this one's.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b39_b41.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import rows_b39 as b39  # noqa: E402
import rows_b40 as b40  # noqa: E402
import rows_b41 as b41  # noqa: E402

LINE = {"role": "AXStaticText", "path": "w0/5/1", "title": "", "description": "",
        "value": "Bob Jarvis has a device they haven't verified", "frame": [300.0, 700.0, 400.0, 20.0]}
CLOSE = {"role": "AXButton", "path": "w0/5/3", "title": "", "description": "Close", "frame": [900.0, 698.0, 24.0, 24.0]}
FAR_CLOSE = {"role": "AXButton", "path": "w0/2/9", "title": "Close", "description": "", "frame": [900.0, 100.0, 24.0, 24.0]}


class LineTests(unittest.TestCase):
    def test_one_line_with_the_name_first_and_its_close_passes(self) -> None:
        tree = [FAR_CLOSE, LINE, CLOSE]
        self.assertEqual(b39.close_of(tree, LINE), CLOSE)
        self.assertEqual(b39.judge_line(b39.line_words(LINE), CLOSE, "Bob Jarvis"), [])

    def test_the_old_line_and_a_missing_close_fail(self) -> None:
        old = "1 person here has devices they haven't verified, so those devices can't read what you send here. Ask them to verify the devices."
        problems = b39.judge_line(old, None, "Bob Jarvis")
        self.assertEqual(len(problems), 3)
        self.assertIsNone(b39.close_of([FAR_CLOSE, LINE], LINE))


ERIN_ROW = {"view": "1", "label": "Erin Vale, erin said this long ago, 10:02", "frame": [260.0, 400.0, 700.0, 56.0], "window": 7}
DAVE_ROW = {"view": "2", "label": "Dave Fern, dave said this long ago, 10:03", "frame": [260.0, 340.0, 700.0, 56.0], "window": 7}


def picture(kind: str, y: float, owner: str = "") -> dict:
    return {"kind": kind, "owner": owner, "frame": [276.0, y, 36.0, 36.0], "window": 7}


class SenderTests(unittest.TestCase):
    def test_the_picture_is_the_one_in_the_messages_own_row(self) -> None:
        found = [picture("generated", 350.0, "@dave:localhost"), picture("photo", 410.0)]
        self.assertEqual(b40.picture_beside(found, [ERIN_ROW, DAVE_ROW], "erin said")["kind"], "photo")  # type: ignore[index]
        self.assertEqual(b40.picture_beside(found, [ERIN_ROW, DAVE_ROW], "dave said")["kind"], "generated")  # type: ignore[index]
        self.assertIsNone(b40.picture_beside(found, [ERIN_ROW], "nobody said"))

    def test_older_messages_count_only_once_the_copy_draws_them(self) -> None:
        newest = [{"label": "bob, the newest message 9b7b", "shown": True}]
        texts = ["erin said this long ago 59da", "dave said this long ago 59da"]
        self.assertFalse(b40.drawn(newest, texts))
        self.assertFalse(b40.drawn(newest + [{"label": "Erin Vale, erin said this long ago 59da", "shown": True}], texts))
        hidden = [{"label": "Dave Fern, dave said this long ago 59da", "shown": False}]
        self.assertFalse(b40.drawn(newest + [{"label": "Erin Vale, erin said this long ago 59da"}] + hidden, texts))
        self.assertTrue(b40.drawn([{"label": "Erin Vale, erin said this long ago 59da", "shown": True},
                                   {"label": "Dave Fern, dave said this long ago 59da", "shown": True}], texts))

    def test_a_name_and_a_photo_pass(self) -> None:
        self.assertEqual(b40.judge_sender("Erin Vale", "@erin:localhost", ERIN_ROW["label"], picture("photo", 410.0)), [])

    def test_a_matrix_id_or_a_generated_picture_fails(self) -> None:
        problems = b40.judge_sender("Dave Fern", "@dave:localhost", "@dave:localhost, dave said this", picture("generated", 350.0, "@dave:localhost"))
        self.assertEqual(len(problems), 2)
        self.assertIn("not under the name", problems[0])
        self.assertIn("generated picture", problems[1])


def tick(number: int, mine: int, theirs: int) -> dict:
    rows = [{"event": f"$message{i}", "room": "!mine:example.org", "label": f"bob, message {i} before the stretch ab12"} for i in range(mine)]
    rows += [{"event": "$other", "room": "!other:example.org", "label": "bob, a word in the other room ab12"} for _ in range(theirs)]
    return {"tick": number, "rows": rows}


class ReturnTests(unittest.TestCase):
    MINE, THEIRS = "before the stretch ab12", "a word in the other room ab12"
    ROOMS = ("!mine:example.org", "!other:example.org")

    def test_a_return_that_draws_its_messages_in_every_frame_passes(self) -> None:
        ticks = [tick(1, 0, 1), tick(2, 0, 1), tick(3, 7, 0), tick(4, 7, 0), tick(5, 7, 0)]
        self.assertEqual(b41.judge(ticks, self.MINE, self.THEIRS, *self.ROOMS)[0], [])

    def test_a_flash_to_the_folded_line_fails(self) -> None:
        ticks = [tick(1, 0, 1), tick(2, 7, 0), tick(3, 0, 0), tick(4, 0, 0), tick(5, 7, 0)]
        problems = b41.judge(ticks, self.MINE, self.THEIRS, *self.ROOMS)[0]
        self.assertEqual(len(problems), 1)
        self.assertIn("2 of the 4 frames", problems[0])

    def test_a_failure_says_what_each_failing_frame_drew(self) -> None:
        fold = {"label": "10 people joined and changed their names 450 times", "kind": "timeline.fold"}
        ticks = [tick(1, 0, 1), {"tick": 2, "rows": []}, {"tick": 3, "rows": [fold]}, tick(4, 7, 0)]
        problem = b41.judge(ticks, self.MINE, self.THEIRS, *self.ROOMS)[0][0]
        self.assertIn("tick 2 drew no row at all", problem)
        self.assertIn("tick 3 drew ['timeline.fold: 10 people joined", problem)

    def test_a_return_that_starts_on_the_folded_line_fails(self) -> None:
        ticks = [tick(1, 0, 1), tick(2, 0, 0), tick(3, 7, 0)]
        self.assertIn("1 of the 2 frames", b41.judge(ticks, self.MINE, self.THEIRS, *self.ROOMS)[0][0])

    def test_a_return_that_never_draws_its_messages_fails(self) -> None:
        self.assertIn("none drew", b41.judge([tick(1, 0, 1), tick(2, 0, 0)], self.MINE, self.THEIRS, *self.ROOMS)[0][0])

    def test_a_thread_copy_does_not_hide_a_flash(self) -> None:
        copied = tick(3, 1, 0)
        copied["rows"][0]["thread"] = "$thread:example.org"
        ticks = [tick(1, 0, 1), tick(2, 7, 0), copied, tick(4, 7, 0)]
        self.assertIn("1 of the 3 frames", b41.judge(ticks, self.MINE, self.THEIRS, *self.ROOMS)[0][0])


if __name__ == "__main__":
    unittest.main()
