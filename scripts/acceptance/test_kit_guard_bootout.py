"""Exercise the guard's unload check with a launchctl stub and a private instance lock."""

from __future__ import annotations

import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import instance_guard  # noqa: E402

# The job stays loaded after bootout and for two probes. The third probe removes it unless it is stuck.
LAUNCHCTL_STUB = """#!/usr/bin/python3
import sys
from pathlib import Path

root = Path(__file__).parent
command, target = sys.argv[1:]
with (root / 'calls').open('a') as log:
    log.write(f'{command} {target}\\n')
if command == 'bootout':
    sys.exit(0)
if command != 'print':
    sys.exit(64)
job = root / 'loaded'
if job.read_text() == 'stuck':
    sys.exit(0)
left = int(job.read_text())
if left > 0:
    job.write_text(str(left - 1))
    sys.exit(0)
job.unlink()
sys.exit(113)
"""


class GuardBootout(unittest.TestCase):
    """Check the guard's exit only after it confirms removal or reports a cleanup failure."""

    def setUp(self) -> None:
        """Give the guard a dead runner's token and lock, and replace launchctl within this test."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.token_file = self.root / "999999999.guard"
        self.token_file.write_text("dead runner")
        self.token_file.with_suffix(".lock").touch()
        self.label = "app.fabric.acceptance.999999999.agent"
        self.target = f"gui/{os.getuid()}/{self.label}"
        self.job = self.root / "loaded"
        self.calls = self.root / "calls"
        stub = self.root / "launchctl"
        stub.write_text(LAUNCHCTL_STUB)
        stub.chmod(0o700)
        patch = mock.patch.object(instance_guard, "LAUNCHCTL", str(stub))
        patch.start()
        self.addCleanup(patch.stop)

    def test_the_guard_waits_for_delayed_unload(self) -> None:
        """A successful bootout leaves the label visible until the later confirmation probe."""
        # Arrange
        self.job.write_text("2")

        # Act
        status = instance_guard.main(self.label, str(self.token_file), "dead runner", "")

        # Assert
        self.assertEqual(status, 0)
        self.assertFalse(self.job.exists())
        self.assertEqual(self.calls.read_text().splitlines(), [f"bootout {self.target}"] + [f"print {self.target}"] * 3)

    def test_the_guard_reports_when_the_job_does_not_unload(self) -> None:
        """A label that stays loaded produces a failing status and a diagnostic naming the job."""
        # Arrange
        self.job.write_text("stuck")
        messages = io.StringIO()

        # Act
        with mock.patch.object(instance_guard, "UNLOAD_TIMEOUT", 1.0), contextlib.redirect_stderr(messages):
            status = instance_guard.main(self.label, str(self.token_file), "dead runner", "")

        # Assert
        self.assertEqual(status, 1)
        self.assertTrue(self.job.exists())
        self.assertIn(f"could not confirm unload of {self.target} within 1 s", messages.getvalue())
