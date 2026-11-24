"""The read-back after an act on a message: the same place in the same window counts as the same, also when one read
of the window's title came back empty; another window or another place does not.

Run: /usr/bin/python3 -B -m unittest test_same_place (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402


class SamePlaceTests(unittest.TestCase):
    def test_an_empty_title_read_is_the_same_window(self) -> None:
        # Arrange
        before, after = ("Plans d85b", "1/3/0/5/0/0"), ("", "1/3/0/5/0/0")
        # Act
        same = kit.same_place(before, after)
        # Assert
        self.assertTrue(same)

    def test_another_window_is_not(self) -> None:
        # Arrange
        before, after = ("Plans d85b", "1/3/0/5/0/0"), ("Launch notes", "1/3/0/5/0/0")
        # Act
        same = kit.same_place(before, after)
        # Assert
        self.assertFalse(same)

    def test_another_place_in_a_window_without_title_is_not(self) -> None:
        # Arrange
        before, after = ("Plans d85b", "1/3/0/5/0/0"), ("", "1/3/0/5/0/1")
        # Act
        same = kit.same_place(before, after)
        # Assert
        self.assertFalse(same)


if __name__ == "__main__":
    unittest.main()
