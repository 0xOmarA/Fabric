"""A control is found by the name an assistive tool reads, its title or its description (`kit.named`, `kit.find_named`).

On 2026-11-17 row A7 never found the guest sheet's Continue: it matched the title, and a SwiftUI button with an
accessibility label has an empty title and carries its name as the description. The Photo sheet's Save (B20, K11) was
missed the same way.

Run: /usr/bin/python3 -B -m unittest discover -s scripts/acceptance -p test_kit_names.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from typing import Any, Dict

sys.path.insert(0, str(Path(__file__).resolve().parent))

import kit  # noqa: E402


def button(path: str, title: str = "", description: str = "") -> Dict[str, Any]:
    return {"path": path, "role": "AXButton", "title": title, "description": description}


class NamedTests(unittest.TestCase):
    def test_a_name_in_the_description_or_the_title_is_the_controls_name(self) -> None:
        self.assertTrue(kit.named(button("w0/1", description="Save"), "Save"))
        self.assertTrue(kit.named(button("w0/1", title="Save"), "Save"))
        self.assertTrue(kit.named(button("w0/1", description="⁨Continue⁩"), "Continue"))
        self.assertEqual(kit.name_of(button("w0/1", description="Save")), "Save")

    def test_another_name_or_a_longer_one_is_not(self) -> None:
        self.assertFalse(kit.named(button("w0/1", description="Save Changes"), "Save"))
        self.assertFalse(kit.named(button("w0/1"), "Save"))

    def test_find_named_keeps_to_its_role_and_its_part_of_the_window(self) -> None:
        nodes = [{"path": "w0/2", "role": "AXStaticText", "title": "", "description": "Save"},
                 button("w0/3/1", description="Save"), button("w1/0", description="Save")]
        self.assertEqual(kit.find_named(nodes, "AXButton", "Save")["path"], "w0/3/1")
        self.assertEqual(kit.find_named(nodes, "AXButton", "Save", within="w1")["path"], "w1/0")
        self.assertIsNone(kit.find_named(nodes, "AXButton", "Save", within="w0/2"))


if __name__ == "__main__":
    unittest.main()
