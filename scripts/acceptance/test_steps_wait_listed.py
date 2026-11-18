"""`steps.wait_listed`: a row selects a new conversation only once the conversation list holds its cell. On 2026-11-18
B10 and L1 waited for the name to show anywhere, which a header or a notice satisfied first, then selected a cell the
list did not hold yet and failed with "no element matches role=AXCell;label=Plans 22d6".

The window is a stand-in: each read returns the next of a list of trees.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_steps_wait_listed.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import steps  # noqa: E402

HEADING = {"path": "w0/1/24/1", "role": "AXHeading", "description": "Plans 22d6"}
CELL = {"path": "w0/1/3/0/2/0/0", "role": "AXCell", "description": "Plans 22d6, bob was invited"}


class Row:
    """`kit.Row.wait` without sleeping: asks `predicate` up to `reads` times."""

    def __init__(self, reads: int):
        self.reads = reads

    def wait(self, what: str, predicate: Callable[[], Any], timeout: float, interval: float = 0.25) -> Any:
        for _ in range(self.reads):
            value = predicate()
            if value:
                return value
        raise kit.Fail(f"{what} did not happen within {timeout:g} s")


class Window:
    """An app whose window is read as `trees[0]`, then `trees[1]`, … (the last one stays)."""

    def __init__(self, trees: List[List[Dict[str, Any]]], reads: int = 10):
        self.trees = trees
        self.row = Row(reads)
        self.read = 0

    def tree(self) -> List[Dict[str, Any]]:
        tree = self.trees[min(self.read, len(self.trees) - 1)]
        self.read += 1
        return tree

    def texts(self) -> List[str]:
        return [n.get("description", "") for n in self.tree()]

    def find(self, role: Optional[str] = None, label: Optional[str] = None, **_: Any) -> Optional[Dict[str, Any]]:
        return next((n for n in self.tree() if (role is None or n["role"] == role)
                     and (label is None or label.lower() in n.get("description", "").lower())), None)

    wait_for = kit.App.wait_for


class WaitListed(unittest.TestCase):
    def test_a_name_in_the_header_alone_is_not_listed_yet(self) -> None:
        # Arrange
        app = Window([[HEADING], [HEADING], [HEADING, CELL]])

        # Act
        shown_at_once = steps.shows_anywhere(Window([[HEADING]]), "Plans 22d6")  # type: ignore[arg-type]
        cell = steps.wait_listed(None, app, "Plans 22d6")  # type: ignore[arg-type]

        # Assert
        self.assertTrue(shown_at_once)
        self.assertEqual(cell, CELL)
        self.assertEqual(app.read, 3)

    def test_a_conversation_never_listed_fails_with_its_name(self) -> None:
        # Arrange
        app = Window([[HEADING]], reads=3)

        # Act / Assert
        with self.assertRaises(kit.Fail) as raised:
            steps.wait_listed(None, app, "Plans 22d6")  # type: ignore[arg-type]
        self.assertIn("the conversation list to hold “Plans 22d6”", str(raised.exception))


if __name__ == "__main__":
    unittest.main()
