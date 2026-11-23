"""The verification sheet's method choice is found by either sentence it says: "Choose how to verify." or, while it
shows its own QR code, "Scan this code with …". A sheet on another step is not taken for it.

Run: /usr/bin/python3 -B -m unittest test_method_choice (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict, List

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_d3  # noqa: E402


def node(path: str, role: str, description: str = "", value: str = "") -> Dict[str, Any]:
    return {"path": path, "role": role, "subrole": "", "title": "", "description": description, "value": value}


class FakeApp:
    def __init__(self, sentence: str) -> None:
        self.nodes: List[Dict[str, Any]] = [
            node("w0", "AXWindow", "Quay notes"),
            node("w0/5", "AXSheet", "Verify This Mac"),
            node("w0/5/0", "AXStaticText", value=sentence),
            node("w0/5/1", "AXButton", "Compare Emoji"),
        ]

    def tree(self, *args: Any) -> List[Dict[str, Any]]:
        return self.nodes


class MethodChoiceTests(unittest.TestCase):
    def test_the_qr_step_is_the_method_choice(self) -> None:
        # Arrange
        app = FakeApp("Scan this code with your other device.")
        # Act
        shown = rows_d3.method_choice_shown(app)
        # Assert
        self.assertIsNotNone(shown)

    def test_the_older_sentence_still_counts(self) -> None:
        # Arrange
        app = FakeApp("Choose how to verify.")
        # Act
        shown = rows_d3.method_choice_shown(app)
        # Assert
        self.assertIsNotNone(shown)

    def test_waiting_for_the_other_device_is_not_it(self) -> None:
        # Arrange
        app = FakeApp("Waiting for alice's phone to accept…")
        # Act
        shown = rows_d3.method_choice_shown(app)
        # Assert
        self.assertIsNone(shown)


class HiddenGlyphTests(unittest.TestCase):
    def test_seven_names_give_the_emoji_when_the_glyphs_are_hidden(self) -> None:
        # Arrange
        table = [("🐶", "Dog"), ("🐱", "Cat"), ("🦁", "Lion"), ("🐎", "Horse"), ("🦄", "Unicorn"), ("🐷", "Pig"), ("🐘", "Elephant"),
                 ("🐰", "Rabbit")]
        app = FakeApp("Check that these symbols are the same on your other device's screen.")
        app.nodes += [node(f"w0/5/{i + 2}", "AXStaticText", value=name) for i, name in
                      enumerate(["Cat", "Dog", "Pig", "Lion", "Horse", "Elephant", "Unicorn"])]
        # Act
        shown = rows_d3.sheet_emoji(app, table)
        # Assert
        self.assertEqual(shown and shown[0], ["🐱", "🐶", "🐷", "🦁", "🐎", "🐘", "🦄"])


class SpecNameTests(unittest.TestCase):
    def test_the_apps_spanner_and_aeroplane_read_as_nios_wrench_and_airplane(self) -> None:
        # Arrange
        nio = [(f"g{i}", f"Name {i}") for i in range(64)]
        nio[34], nio[53] = ("🔧", "Wrench"), ("✈️", "Airplane")
        app = FakeApp("Check that these symbols are the same on your other device's screen.")
        app.nodes += [node(f"w0/5/{i + 2}", "AXStaticText", value=name) for i, name in
                      enumerate(["Spanner", "Name 1", "Aeroplane", "Name 2", "Name 3", "Name 4", "Name 5"])]
        # Act
        shown = rows_d3.sheet_emoji(app, nio)
        # Assert
        self.assertEqual(shown and shown[0][:3], ["🔧", "g1", "✈️"])


if __name__ == "__main__":
    unittest.main()
