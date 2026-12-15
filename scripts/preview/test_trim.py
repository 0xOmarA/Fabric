"""Release assembly checks the complete staging inputs before stripping their copies."""

import unittest
from pathlib import Path
from unittest.mock import call, patch

import trim


class TrimTests(unittest.TestCase):
    def setUp(self):
        self.app = Path("/build/.staging.example/Fabric.app")

    def test_only_staging_executables_after_both_inspections(self):
        order = []
        with patch.object(trim.check, "check_debug_only", lambda app: order.append("debug")), \
                patch.object(trim.check, "check_k1", lambda app, root: order.append("dependencies")), \
                patch.object(trim.subprocess, "run", side_effect=lambda cmd, check: order.append("strip")) as run:
            self.assertEqual(trim.trim(self.app), 0)
        self.assertEqual(order, ["debug", "dependencies", "strip", "strip"])
        self.assertEqual(run.call_args_list, [
            call(["/usr/bin/xcrun", "strip", "-S", "-x", str(self.app / "Contents" / name)], check=True)
            for name in ("MacOS/Fabric", "Helpers/fabric-mcp")
        ])

    def test_failed_inspection_leaves_both_executables_intact(self):
        with patch.object(trim.check, "check_debug_only"), patch.object(trim.check, "check_k1"), \
                patch.object(trim.check, "failures", ["private symbol"]), patch.object(trim.subprocess, "run") as run:
            self.assertEqual(trim.trim(self.app), 1)
            run.assert_not_called()

    def test_rejects_unstaged_path(self):
        with patch.object(trim.subprocess, "run") as run, patch.object(trim.sys, "stderr"):
            self.assertEqual(trim.trim(Path("/build/Fabric.app")), 64)
            run.assert_not_called()
