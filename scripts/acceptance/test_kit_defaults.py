"""A row starts from clean settings (kit.clear_defaults, called by kit.Row before the copy's first launch): a copy keeps
its user defaults under its bundle identifier, not in its data root, so a value one row wrote (Settings' last pane,
FabricSettingsRow) reached every later row on the same identity. Only a test copy's identity is cleared; the owner's
identities and every other domain are refused, and nothing but that one domain's defaults is touched.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_defaults.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

DEFAULTS = "/usr/bin/defaults"


class RowDefaults(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-defaults-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        # A prefix of the test's own stands in for the instance identities, so no real copy's defaults are touched.
        self.prefix = f"org.fabric.tooling.rowdefaults{os.getpid()}."
        self.identity = f"{self.prefix}7"
        self.addCleanup(subprocess.run, [DEFAULTS, "delete", self.identity], capture_output=True)
        for name, value in (("PARALLEL_PREFIX", self.prefix), ("SCRATCH", self.base / "fabric-acceptance")):
            patch = mock.patch.object(kit, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.instance = types.SimpleNamespace(folder=self.base / "fabric-acceptance" / "7", number=7,
                                              label="org.fabric.tooling.rowdefaults.agent", launchd=None)
        self.source = self.base / "shared" / "Fabric.app"
        (self.source / "Contents").mkdir(parents=True)

    def setting(self) -> str:
        read = subprocess.run([DEFAULTS, "read", self.identity, "FabricSettingsRow"], capture_output=True, text=True)
        return read.stdout.strip() if read.returncode == 0 else ""

    def test_a_value_one_row_wrote_is_gone_at_the_next_rows_start(self) -> None:
        kit.Row(self.instance, "R1", self.identity, {self.identity: self.source})
        subprocess.run([DEFAULTS, "write", self.identity, "FabricSettingsRow", "appearance"], check=True)
        written = self.setting()
        kit.Row(self.instance, "R2", self.identity, {self.identity: self.source})
        self.assertEqual((written, self.setting()), ("appearance", ""))

    def test_only_a_test_copys_identity_is_cleared(self) -> None:
        commands: list = []

        def recorded(command, check=True, **options):
            commands.append(command)
            return types.SimpleNamespace(returncode=1, stdout="", stderr="")

        refused = ["app.fabric.mac", "app.fabric.mac.dev", f"{self.prefix}shared", f"{self.prefix}7.agent", "com.apple.dock", ""]
        with mock.patch.object(kit, "run", side_effect=recorded):
            for identity in refused:
                with self.assertRaises(kit.SetupError, msg=identity):
                    kit.clear_defaults(identity)
            self.assertEqual(commands, [])
            kit.clear_defaults(self.identity)
            kit.clear_defaults(kit.NOTIFYING)
        self.assertEqual(commands, [[DEFAULTS, "delete", self.identity], [DEFAULTS, "read", self.identity],
                                    [DEFAULTS, "delete", kit.NOTIFYING], [DEFAULTS, "read", kit.NOTIFYING]])

    def test_defaults_that_survive_the_delete_stop_the_row(self) -> None:
        def stubborn(command, check=True, **options):
            return types.SimpleNamespace(returncode=0, stdout='{ FabricSettingsRow = appearance; }', stderr="")

        with mock.patch.object(kit, "run", side_effect=stubborn):
            with self.assertRaises(kit.SetupError):
                kit.clear_defaults(self.identity)


if __name__ == "__main__":
    unittest.main()
