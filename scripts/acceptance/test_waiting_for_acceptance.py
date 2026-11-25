"""Row A15 finds the verification sheet's waiting step by its sentence whatever name it gives the side it waits for
("Waiting for Your other device to accept…" on the rebuilt sheet, "Waiting for the other device to accept…" before),
and nothing else is taken for it.

Run: /usr/bin/python3 -B -m unittest test_waiting_for_acceptance (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_a  # noqa: E402


class WaitingForAcceptanceTests(unittest.TestCase):
    def test_the_rebuilt_sheet_names_your_other_device(self) -> None:
        # Arrange
        texts = ["Verify This Mac", "Waiting for Your other device to accept…", "Cancel"]
        # Act
        found = rows_a.waiting_for_acceptance(texts)
        # Assert
        self.assertEqual(found, "Waiting for Your other device to accept")

    def test_the_earlier_sentence_is_still_found(self) -> None:
        # Arrange
        texts = ["Waiting for the other device to accept…"]
        # Act
        found = rows_a.waiting_for_acceptance(texts)
        # Assert
        self.assertEqual(found, "Waiting for the other device to accept")

    def test_other_waiting_lines_are_not_taken(self) -> None:
        # Arrange
        texts = ["Waiting for the other device to confirm…", "Waiting for the other device to answer. The buttons come back when it does.", None]
        # Act
        found = rows_a.waiting_for_acceptance(texts)
        # Assert
        self.assertIsNone(found)


if __name__ == "__main__":
    unittest.main()
