"""Row D7 finds the recovery key Settings shows once in the rebuilt key card, which draws it in three lines of four
groups under the accessible name "Recovery key", as it found it in the earlier one-line text; words that are not a
whole key are never taken for one.

Run: /usr/bin/python3 -B -m unittest test_recovery_key_shown (in scripts/acceptance)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parent))
import rows_d7  # noqa: E402

KEY = "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd"


def node(role: str, description: str = "", value: str = "", title: str = "") -> Dict[str, Any]:
    return {"path": "w1/0/3", "role": role, "subrole": "", "title": title, "description": description, "value": value}


class RecoveryKeyShownTests(unittest.TestCase):
    def test_the_card_shows_the_key_in_three_lines_under_its_name(self) -> None:
        # Arrange
        lines = "\n".join(" ".join(KEY.split()[i:i + 4]) for i in range(0, 12, 4))
        nodes = [node("AXStaticText", value="Recovery is set up."), node("AXStaticText", description="Recovery key", value=lines)]
        # Act
        shown = rows_d7.shown_recovery_key(nodes)
        # Assert
        self.assertEqual(shown, KEY)

    def test_the_earlier_one_line_text_is_still_found(self) -> None:
        # Arrange
        nodes = [node("AXStaticText", value=KEY)]
        # Act
        shown = rows_d7.shown_recovery_key(nodes)
        # Assert
        self.assertEqual(shown, KEY)

    def test_words_that_are_not_a_whole_key_are_not_taken(self) -> None:
        # Arrange
        nodes = [node("AXStaticText", description="Recovery key"), node("AXStaticText", value=" ".join(KEY.split()[:8])),
                 node("AXTextField", title="Last group of the key", value="jXEd")]
        # Act
        shown = rows_d7.shown_recovery_key(nodes)
        # Assert
        self.assertIsNone(shown)


if __name__ == "__main__":
    unittest.main()
