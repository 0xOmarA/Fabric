"""The conversation header's title button, found by the conversation's name: it reads the name first, then the kind and
whether the conversation is encrypted (ConversationHeaderView since C-383), or the name alone. A button of another
conversation whose name starts the same, or a button outside the header, is never taken for it.

Run: /usr/bin/python3 -B -m unittest test_header_title (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import steps  # noqa: E402


def node(path: str, role: str, description: str = "") -> Dict[str, Any]:
    return {"path": path, "role": role, "subrole": "", "title": "", "description": description, "value": ""}


def window(title: str) -> List[Dict[str, Any]]:
    return [
        node("w0", "AXWindow"),
        node("w0/1", "AXGroup", "Conversation header"),
        node("w0/1/0", "AXButton", title),
        node("w0/1/1", "AXButton", "More"),
        node("w0/2", "AXButton", "Drop room f855"),
    ]


class HeaderTitleTests(unittest.TestCase):
    def test_the_spoken_title_with_kind_and_encryption_is_the_conversations(self) -> None:
        # Arrange
        nodes = window("⁨Drop room f855⁩, Private channel, Encrypted")
        # Act
        found = steps.header_title(nodes, "Drop room f855")
        # Assert
        self.assertEqual(found and found["path"], "w0/1/0")

    def test_the_name_alone_still_counts(self) -> None:
        # Arrange
        nodes = window("Drop room f855")
        # Act
        found = steps.header_title(nodes, "Drop room f855")
        # Assert
        self.assertEqual(found and found["path"], "w0/1/0")

    def test_another_conversation_that_starts_the_same_is_not_it(self) -> None:
        # Arrange
        nodes = window("Drop room f8550, Private channel")
        # Act
        found = steps.header_title(nodes, "Drop room f855")
        # Assert
        self.assertIsNone(found)


if __name__ == "__main__":
    unittest.main()
