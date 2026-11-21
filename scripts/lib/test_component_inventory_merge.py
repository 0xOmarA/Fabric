"""Exercise the tracked inventory merge rules with real Git merges."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
DRIVER = ROOT / "scripts/lib/merge-component-inventory.py"
INVENTORY = "docs/design/component-inventory.json"
PYTHON = "/usr/bin/python3"


class InventoryMergeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="inventory-merge-")
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name) / "fresh clone"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "develop")
        self.git("config", "user.name", "Inventory fixture")
        self.git("config", "user.email", "inventory@example.invalid")
        self.git("config", "commit.gpgsign", "false")
        self.git("config", "core.hooksPath", "/dev/null")
        driver = self.repo / "scripts/lib" / DRIVER.name
        driver.parent.mkdir(parents=True)
        shutil.copy2(DRIVER, driver)
        shutil.copy2(ROOT / ".gitattributes", self.repo / ".gitattributes")
        self.run_command(PYTHON, "-I", "-B", str(driver), "--install")
        self.path = self.repo / INVENTORY
        self.path.parent.mkdir(parents=True)
        self.base = self.commit([self.entry("Existing")], "Set up the inventory")

    def run_command(self, *args, check=True):
        return subprocess.run(args, cwd=self.repo, check=check, text=True, capture_output=True)

    def git(self, *args, check=True):
        return self.run_command("git", *args, check=check)

    def entry(self, name, **changes):
        return {"name": name, "owners": ["Sources/Old.swift"], "call": name,
                "bypass": "old", "callers": {"Sources/Caller.swift": 3}, **changes}

    def commit(self, entries, message):
        self.path.write_text(json.dumps(entries, indent=2) + "\n", encoding="utf-8")
        self.git("add", ".")
        self.git("commit", "-q", "-m", message)
        return self.git("rev-parse", "HEAD").stdout.strip()

    def branch(self, name, entries):
        self.git("switch", "-q", "-c", name, self.base)
        return self.commit(entries, "Change the inventory")

    def test_two_existing_hand_in_appends_merge_in_a_fresh_clone(self):
        # Arrange
        base = self.entry("Existing")
        self.branch("left", [base, self.entry("Left")])
        self.branch("right", [base, self.entry("Right")])

        # Act
        tree = self.git("merge-tree", "--write-tree", "left", "right").stdout.strip()

        # Assert
        entries = json.loads(self.git("show", f"{tree}:{INVENTORY}").stdout)
        self.assertEqual([entry["name"] for entry in entries], ["Existing", "Left", "Right"])
        self.assertIn("merge: component-inventory", self.git("check-attr", "merge", "--", INVENTORY).stdout)

    def test_same_entry_keeps_independent_fields_owners_and_caller_deltas(self):
        # Arrange
        path = "Sources/Caller.swift"
        self.branch("left", [self.entry("Existing", owners=["Sources/Left.swift", "Sources/Old.swift"],
                                      callers={path: 4}, call="new call")])
        self.branch("right", [self.entry("Existing", owners=["Sources/Old.swift", "Sources/Right.swift"],
                                       callers={path: 5}, bypass="new bypass")])

        # Act
        tree = self.git("merge-tree", "--write-tree", "left", "right").stdout.strip()

        # Assert
        entry, = json.loads(self.git("show", f"{tree}:{INVENTORY}").stdout)
        self.assertEqual(entry, self.entry("Existing", owners=["Sources/Left.swift", "Sources/Old.swift",
                                                               "Sources/Right.swift"],
                                           callers={path: 6}, call="new call", bypass="new bypass"))

    def test_incompatible_definition_remains_a_git_conflict(self):
        # Arrange
        self.branch("left", [self.entry("Existing", call="first expression")])
        self.branch("right", [self.entry("Existing", call="second expression")])

        # Act
        merge = self.git("merge-tree", "--write-tree", "left", "right", check=False)

        # Assert
        self.assertEqual(merge.returncode, 1, merge.stdout)
        self.assertIn("Existing: call:", merge.stderr)
        self.assertIn("CONFLICT", merge.stdout)


if __name__ == "__main__":
    unittest.main()
