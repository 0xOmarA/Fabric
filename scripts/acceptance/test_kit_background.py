"""The runner's guard against macOS's background-activity notice ("App Running in Background"): every row of an
instance runs its copy at one path (`kit.app_folder`), and `kit.BackgroundWatch` names a run whose app quit while the
agent that was running then ran on for 30 s or more, on a path no earlier run met that on. The watch reads app pids,
the agent's pid and a clock it is handed; the app processes here are `/bin/sleep`s this test starts and ends itself.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_background.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402


class AppFolder(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-background-", dir="/private/tmp")))
        patch = mock.patch.object(kit, "SCRATCH", self.base / "fabric-acceptance")
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(shutil.rmtree, self.base, True)

    def test_every_row_of_an_instance_runs_its_copy_at_one_path(self) -> None:
        instance = kit.Instance(90)
        identity = kit.parallel_identity(instance)
        self.assertEqual(kit.app_folder(instance, identity), kit.SCRATCH / "90" / "apps" / "app.fabric.mac.acceptance.90")
        self.assertEqual(kit.app_folder(kit.Instance(90), identity), kit.app_folder(instance, identity))
        self.assertNotEqual(kit.app_folder(kit.Instance(91), identity), kit.app_folder(instance, identity))
        self.assertNotEqual(kit.app_folder(instance, kit.NOTIFYING), kit.app_folder(instance, identity))

    def test_the_copy_folder_is_one_the_clean_up_may_stop_processes_in(self) -> None:
        folder = kit.app_folder(kit.Instance(90), "app.fabric.mac.acceptance.90")
        folder.mkdir(parents=True)
        self.assertEqual(kit.guarded_folder(folder), str(folder))


class Watch(unittest.TestCase):
    """One copy's path, a record file of its own, an app process that ends when the test says, and a clock."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-background-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.path = self.base / "90" / "apps" / "app.fabric.mac.acceptance.90" / "Fabric.app"
        self.path.mkdir(parents=True)
        self.record = self.base / "background-paths"
        self.clock = 1000.0
        self.agent = 4242
        self.app = subprocess.Popen(["/bin/sleep", "60"], stdin=subprocess.DEVNULL)
        self.addCleanup(self.end_app)

    def end_app(self) -> None:
        if self.app.poll() is None:
            self.app.terminate()
            self.app.wait(5)

    def watch(self) -> kit.BackgroundWatch:
        return kit.BackgroundWatch(apps=lambda: [self.app.pid], agent=lambda: self.agent, now=lambda: self.clock,
                                   path=self.path, record=self.record, poll=None)

    def quit_then_wait(self, watch: kit.BackgroundWatch, seconds: float) -> None:
        watch.look()
        self.end_app()
        watch.look()
        self.clock += seconds
        watch.look()

    def test_an_agent_outliving_the_app_by_30_s_warns_once_per_path(self) -> None:
        first = self.watch()
        self.quit_then_wait(first, 30)
        warning = first.warning()
        self.assertIn(str(self.path), warning)
        self.assertIn("may have shown a background-activity notice", warning)
        self.assertEqual(self.record.read_text().splitlines(), [str(self.path)])
        self.app = subprocess.Popen(["/bin/sleep", "60"], stdin=subprocess.DEVNULL)
        again = self.watch()
        self.quit_then_wait(again, 45)
        self.assertTrue(again.met)
        self.assertEqual(again.warning(), "")

    def test_an_agent_outliving_the_app_by_29_s_does_not_warn(self) -> None:
        watch = self.watch()
        self.quit_then_wait(watch, 29)
        self.assertEqual(watch.warning(), "")
        self.assertFalse(self.record.exists())

    def test_no_agent_at_the_quit_does_not_warn(self) -> None:
        self.agent = None
        watch = self.watch()
        watch.look()
        self.end_app()
        watch.look()
        self.agent = 4242
        self.clock += 60
        watch.look()
        self.assertEqual(watch.warning(), "")

    def test_an_agent_started_after_the_quit_does_not_warn(self) -> None:
        watch = self.watch()
        watch.look()
        self.end_app()
        watch.look()
        self.agent = 4343
        self.clock += 60
        watch.look()
        self.assertEqual(watch.warning(), "")

    def test_an_app_still_running_does_not_warn(self) -> None:
        watch = self.watch()
        watch.look()
        self.clock += 600
        watch.look()
        self.assertEqual(watch.warning(), "")


if __name__ == "__main__":
    unittest.main()
