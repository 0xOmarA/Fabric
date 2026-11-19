"""The outside driver's `tree` (axdrive.swift), read as source: an answer of the app's that did not come within the
messaging timeout (kAXErrorCannotComplete) is counted, an element whose attributes or children timed out is marked,
and the tree then ends in status 7 naming how many answers timed out and which elements lost their children, so no
reader takes a partial tree for the window (row B29, 2026-11-18: two slow reads of the thread card lost 10 and 3 of
its 172 elements and said nothing). `kit.PARTIAL_TREE` is that status.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_axdrive_partial_tree.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402

SOURCE = (Path(__file__).resolve().parent / "axdrive.swift").read_text()


def between(start: str, end: str) -> str:
    begin = SOURCE.index(start)
    return SOURCE[begin:SOURCE.index(end, begin)]


class PartialTreeSource(unittest.TestCase):
    def test_every_timed_out_answer_is_counted(self) -> None:
        self.assertIn("noteTimeout(answer)", between("func attribute(_ element: AXUIElement", "\n}\n"))
        values = between("struct Values {", "    func value(_ name: String)")
        self.assertIn("noteTimeout(status)", values)
        self.assertIn("timedOut = status == .cannotComplete", values)
        self.assertIn("error == .cannotComplete", values)
        self.assertIn("if name == kAXChildrenAttribute {", values)

    def test_the_tree_counts_from_its_start_and_ends_in_the_partial_status(self) -> None:
        case = between('case "tree":', '\ncase "audit":')
        self.assertLess(case.index("timedOutAnswers = 0"), case.index("readTree("))
        self.assertIn("cut = nodes.filter { $0.values.timedOut }", case)
        self.assertIn("if node.values.timedOut {", case)
        self.assertIn(f"fail({kit.PARTIAL_TREE}, ", case)
        self.assertLess(case.index("print(out.lines"), case.index(f"fail({kit.PARTIAL_TREE}, "))

    def test_no_other_command_ends_in_the_partial_status(self) -> None:
        self.assertEqual(SOURCE.count(f"fail({kit.PARTIAL_TREE}, "), 1)


if __name__ == "__main__":
    unittest.main()
