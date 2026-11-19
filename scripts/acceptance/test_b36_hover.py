"""B36 judges a reaction's hover (the owner's R5 and R3): new words naming a reactor pass and none fail; every name
reached passes and a missing one fails; a changed render of Add Reaction passes and an unchanged one fails; the hover
parts move the pointer through `App.hover` (events naming the copy's window) onto the pill and Add Reaction, resting on
the room's row in the conversation list between them.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_b36_hover.py
"""

from __future__ import annotations

import sys
import unittest
from typing import List
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402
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



class HoverPartsTests(unittest.TestCase):
    """`hover_parts` with a stand-in copy: a card naming who reacted shows while the pointer is on the pill, and Add
    Reaction's render changes while the pointer is on it."""

    def test_the_pointer_goes_to_the_pill_then_to_add_reaction_through_app_hover(self) -> None:
        import subprocess
        away = "role=AXCell;label=Reactions ab12"

        class Copy:
            def __init__(self) -> None:
                self.hovers: List[str] = []

            def tree(self) -> list:
                nodes = [{"role": "AXTable", "path": "w0/1", "title": "", "description": "Messages"},
                         {"role": "AXCell", "path": "w0/1/1", "title": "", "description": "bob, the launch plan ab12, 10:02"},
                         {"role": "AXButton", "path": "w0/1/1/2", "title": "", "description": "Thumbs Up, 8",
                          "actions": ["AXPress"], "frame": [400, 300, 40, 20]},
                         {"role": "AXButton", "path": "w0/1/1/3", "title": "", "description": "Add Reaction",
                          "actions": ["AXPress"], "frame": [444, 300, 24, 20]}]
                if self.hovers and self.hovers[-1] == "path=w0/1/1/2":
                    nodes.append({"role": "AXStaticText", "path": "w0/9", "title": "", "description": "",
                                  "value": "bob, Ada Quill and 6 others reacted"})
                return nodes

            def hover(self, query: str) -> None:
                self.hovers.append(query)

            def ax(self, command: str, query: str, check: bool = False, backend: str = "") -> subprocess.CompletedProcess:
                lit = self.hovers and self.hovers[-1] == query
                return subprocess.CompletedProcess([command], 0, '{"digest": "%s"}\n' % ("lit" if lit else "rest"), "")

        class Notes:
            def note(self, text: str) -> None:
                pass

            def wait(self, what: str, check: object, timeout: float, interval: float = 0.5) -> object:
                value = check()  # type: ignore[operator]
                if not value:
                    raise b36.Fail(what)
                return value

        copy = Copy()
        problems = b36.hover_parts(Notes(), copy, "the launch plan ab12", ["bob", "Ada Quill"], away)  # type: ignore[arg-type]
        self.assertEqual(problems, [])
        self.assertEqual(copy.hovers, [away, "path=w0/1/1/2", away, "path=w0/1/1/3"])

if __name__ == "__main__":
    unittest.main()
