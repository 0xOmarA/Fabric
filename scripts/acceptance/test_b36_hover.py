"""B36 judges a reaction's hover (the owner's R5 and R3) and the module that posts the pointer only to the copy
(`pointer.py`): new words naming a reactor pass and none fail; every name reached passes and a missing one fails; a
changed render of Add Reaction passes and an unchanged one fails; a move ends on its target and is refused for a
process the row did not launch.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b36_hover.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
import pointer  # noqa: E402
import rows_b36 as b36  # noqa: E402

NAMES = ["bob", "Ada Quill", "Ben Ortiz"]


class HoverTests(unittest.TestCase):
    def test_new_words_are_what_appeared_or_changed(self) -> None:
        before = {("AXButton", "w0/1"): "Thumbs Up, 3", ("AXStaticText", "w0/2"): "hello"}
        after = {**before, ("AXGroup", "w0/9"): "bob, Ada Quill and Ben Ortiz reacted with Thumbs Up"}
        self.assertEqual(b36.new_words(before, after), ["bob, Ada Quill and Ben Ortiz reacted with Thumbs Up"])

    def test_a_hover_that_names_a_reactor_passes_and_one_that_shows_nothing_fails(self) -> None:
        self.assertEqual(b36.judge_hover(["Ada Quill and 2 others reacted"], NAMES), [])
        self.assertIn("showed nothing", b36.judge_hover([], NAMES)[0])

    def test_everyone_reached_passes_and_a_missing_name_fails(self) -> None:
        self.assertEqual(b36.judge_everyone(["bob, Ada Quill", "Ben Ortiz"], NAMES), [])
        self.assertIn("['Ben Ortiz']", b36.judge_everyone(["bob, Ada Quill and 1 other"], NAMES)[0])

    def test_a_changed_look_passes_and_an_unchanged_one_fails(self) -> None:
        self.assertEqual(b36.judge_look({"digest": "a"}, {"digest": "b"}), [])
        self.assertIn("does not change", b36.judge_look({"digest": "a", "mean": [1]}, {"digest": "a"})[0])
        self.assertIn("could not be read", b36.judge_look(None, {"digest": "a"})[0])


class PillTests(unittest.TestCase):
    def test_the_pill_is_the_one_under_the_messages_own_words_in_the_transcript(self) -> None:
        class Window:
            def tree(self) -> list:
                return [
                    {"role": "AXCell", "path": "w0/0/0", "title": "", "description": "Reactions, bob, the launch plan"},
                    {"role": "AXButton", "path": "w0/0/0/1", "title": "", "description": "Thumbs Up, 9", "actions": ["AXPress"]},
                    {"role": "AXTable", "path": "w0/1", "title": "", "description": "Messages"},
                    {"role": "AXCell", "path": "w0/1/0", "title": "", "description": "carol, an older note, 9:58"},
                    {"role": "AXButton", "path": "w0/1/0/2", "title": "", "description": "Thumbs Up, 2", "actions": ["AXPress"]},
                    {"role": "AXCell", "path": "w0/1/1", "title": "", "description": "bob, the launch plan, 10:02"},
                    {"role": "AXButton", "path": "w0/1/1/2", "title": "", "description": "Thumbs Up, 8", "actions": ["AXPress"]},
                ]

        self.assertEqual(b36.pill_of(Window(), "the launch plan")["path"], "w0/1/1/2")  # type: ignore[arg-type,index]
        self.assertIsNone(b36.pill_of(Window(), "a message nobody sent"))  # type: ignore[arg-type]


class PointerTests(unittest.TestCase):
    def test_a_move_travels_in_steps_and_ends_on_its_target(self) -> None:
        steps = pointer.path([0.0, 0.0], [60.0, 30.0])
        self.assertEqual(len(steps), pointer.STEPS)
        self.assertEqual(steps[-1], [60.0, 30.0])
        self.assertEqual(pointer.centre([10.0, 20.0, 30.0, 40.0]), [25.0, 40.0])

    def test_a_process_the_row_did_not_launch_gets_nothing(self) -> None:
        class Stranger:
            pid = 1
            launched = False

        with self.assertRaises(kit.Fail):
            pointer.move(Stranger(), [10.0, 10.0])  # type: ignore[arg-type]


if __name__ == "__main__":
    unittest.main()
