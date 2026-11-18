"""A row starts from clean settings (kit.clear_defaults, called by kit.Row before the copy's first launch): a copy keeps
its user defaults under its bundle identifier, not in its data root, so a value one row wrote (Settings' last pane,
FabricSettingsRow) reached every later row on the same identity. Only a test copy's identity is cleared; the owner's
identities and every other domain are refused, and nothing but that one domain's defaults is touched.

The real `defaults` tool reads, writes and deletes the domain, but stored as a property list in the test's own folder
(an absolute path as the domain, which `defaults` and CFPreferences take as the file): a named domain lives in
~/Library/Preferences, and deleting it leaves its empty file there for good (2026-11-15: 198 such files of this test).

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
import uuid
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

DEFAULTS = "/usr/bin/defaults"


class RowDefaults(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-defaults-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        # A prefix of the test's own stands in for the instance identities, so no real copy's defaults are touched. It is
        # unique per run, not the process id: earlier versions of this test left empty files named by their process id in
        # ~/Library/Preferences, and a run whose process id met one of them failed the last check of the first test
        # (2026-11-17 02:50, one run in a few hundred).
        self.prefix = f"org.fabric.tooling.rowdefaults{uuid.uuid4().hex}."
        self.identity = f"{self.prefix}7"
        # Where the identity's defaults are kept: a file of the test's folder, deleted with it.
        self.domain = str(self.base / "defaults" / self.identity)
        (self.base / "defaults").mkdir()
        for name, value in (("PARALLEL_PREFIX", self.prefix), ("SCRATCH", self.base / "fabric-acceptance"),
                            ("run", self.stored_in_folder(kit.run))):
            patch = mock.patch.object(kit, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.instance = types.SimpleNamespace(folder=self.base / "fabric-acceptance" / "7", number=7,
                                              label="org.fabric.tooling.rowdefaults.agent", launchd=None)
        self.source = self.base / "shared" / "Fabric.app"
        (self.source / "Contents").mkdir(parents=True)

    def stored_in_folder(self, run):
        """`run` with every `defaults` command on the test identity pointed at `self.domain`, the file of its folder."""
        def wrapped(command, *args, **options):
            if command[:1] == [DEFAULTS] and len(command) >= 3 and command[2] == self.identity:
                command = command[:2] + [self.domain] + command[3:]
            return run(command, *args, **options)
        return wrapped

    def setting(self) -> str:
        read = subprocess.run([DEFAULTS, "read", self.domain, "FabricSettingsRow"], capture_output=True, text=True)
        return read.stdout.strip() if read.returncode == 0 else ""

    def test_a_value_one_row_wrote_is_gone_at_the_next_rows_start(self) -> None:
        kit.Row(self.instance, "R1", self.identity, {self.identity: self.source})
        subprocess.run([DEFAULTS, "write", self.domain, "FabricSettingsRow", "appearance"], check=True)
        written = self.setting()
        kit.Row(self.instance, "R2", self.identity, {self.identity: self.source})
        self.assertEqual((written, self.setting()), ("appearance", ""))
        self.assertTrue(Path(self.domain + ".plist").exists())
        self.assertFalse((Path.home() / "Library" / "Preferences" / f"{self.identity}.plist").exists())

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
