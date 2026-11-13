"""The runner's guards on signalling processes (kit.stop_processes and what it uses). On 2026-11-13 a launch that macOS
refused reported pid -1 and the clean-up's `os.kill(-1, SIGTERM)` ended every process of the owner's session. These
checks never send a signal to anything but sleepers they start themselves: every call kit makes to `os.kill` goes
through a recorder that passes on only signals to those sleepers and records the rest unsent.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_signals.py
"""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

SLEEPER = r"""
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "fork") == 0 && fork() < 0) return 1;
    if (argc > 1 && strcmp(argv[1], "stubborn") == 0) signal(SIGTERM, SIG_IGN);
    sleep(30);
    return 0;
}
"""
REAL_KILL = os.kill
COMPILED: list = []


def compiled_sleeper() -> Path:
    """The sleeper, compiled once per test process."""
    if not COMPILED:
        folder = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-sleeper-", dir="/private/tmp")))
        subprocess.run(["/usr/bin/cc", "-x", "c", "-o", str(folder / "sleeper"), "-"], input=SLEEPER, text=True, check=True)
        COMPILED.append(folder / "sleeper")
    return COMPILED[0]


class Guarded(unittest.TestCase):
    """A fresh runner root in /private/tmp, a compiled sleeper inside an instance folder of it, and the recorder."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-signals-", dir="/private/tmp")))
        self.root = self.base / "fabric-acceptance"
        self.folder = self.root / "7" / "R1"
        self.folder.mkdir(parents=True)
        self.binary = self.folder / "sleeper"
        shutil.copy2(compiled_sleeper(), self.binary)
        self.started: list = []
        self.allowed: set = set()
        self.sent: list = []
        self.refused: list = []
        patches = [mock.patch.object(kit, "SCRATCH", self.root), mock.patch.object(kit.os, "kill", self.kill),
                   mock.patch.object(kit, "STOP_GRACE", 0.5)]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self) -> None:
        for process in self.started:
            if process.poll() is None:
                process.kill()
                process.wait(5)
        shutil.rmtree(self.base, ignore_errors=True)

    def kill(self, pid: int, sig: int) -> None:
        """The recorder: a signal (or a 0 check) to one of this test's sleepers goes out; anything else is recorded and
        never sent."""
        if pid in self.allowed:
            if sig:
                self.sent.append((pid, sig))
            REAL_KILL(pid, sig)
        else:
            self.refused.append((pid, sig))
            if sig == 0:
                raise ProcessLookupError(pid)

    def start(self, command: list) -> subprocess.Popen:
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL)
        self.started.append(process)
        self.allowed.add(process.pid)
        time.sleep(0.2)
        return process

    def assert_nothing_sent(self) -> None:
        self.assertEqual(self.sent, [])
        self.assertEqual([r for r in self.refused if r[1]], [])


class ValidPid(Guarded):
    def test_broadcast_group_and_own_pids_are_never_valid(self) -> None:
        for pid in (-1, 0, 1, -7, os.getpid(), os.getppid(), "12", 12.0, True, None):
            self.assertFalse(kit.valid_pid(pid), pid)
        self.assertTrue(kit.valid_pid(12345))

    def test_alive_never_checks_a_broadcast(self) -> None:
        self.assertFalse(kit.alive(-1))
        self.assertFalse(kit.alive(0))
        self.assertEqual(self.refused, [])

    def test_send_refuses_minus_one_and_sends_nothing(self) -> None:
        with self.assertRaises(kit.SignalRefused):
            kit._send(-1, signal.SIGTERM)
        self.assertEqual(self.refused, [])

    def test_a_launch_reporting_minus_one_names_no_process(self) -> None:
        bundle = self.folder / "Fabric.app"
        for answer in ("-1", "0", "1", "", "abc", str(os.getpid())):
            self.assertEqual(kit.launched_process(answer, bundle), 0, answer)
        process = self.start([str(self.binary)])
        self.assertEqual(kit.launched_process(str(process.pid), bundle), 0)
        self.assertEqual(kit.launched_process(str(process.pid), self.folder), process.pid)


class Folder(Guarded):
    def test_folders_outside_an_instance_are_refused(self) -> None:
        outside = self.base / "outside"
        outside.mkdir()
        link = self.root / "7" / "out"
        link.symlink_to(outside)
        (self.root / "abc").mkdir()
        for folder in ("", "   ", None, "/", str(self.root), str(Path.home()), os.getcwd(), "/private/tmp",
                       str(outside), str(link), str(self.root / "abc"), str(self.root / "7" / "missing"),
                       str(self.root / "7" / ".." / "..")):
            with self.assertRaises(kit.SignalRefused, msg=repr(folder)):
                kit.guarded_folder(folder)

    def test_an_instance_folder_and_a_row_folder_pass(self) -> None:
        self.assertEqual(kit.guarded_folder(self.folder), str(self.folder))
        self.assertEqual(kit.guarded_folder(self.root / "7"), str(self.root / "7"))

    def test_the_working_directory_is_refused_even_inside_an_instance(self) -> None:
        here = os.getcwd()
        os.chdir(self.folder)
        try:
            with self.assertRaises(kit.SignalRefused):
                kit.guarded_folder(self.folder)
        finally:
            os.chdir(here)

    def test_an_empty_or_root_folder_signals_nothing(self) -> None:
        sleeper = self.start([str(self.binary)])
        for folder in ("", "/", str(self.root)):
            with self.assertRaises(kit.SignalRefused):
                kit.stop_processes(folder, [sleeper.pid])
        self.assert_nothing_sent()
        self.assertIsNone(sleeper.poll())


class Stop(Guarded):
    def test_recorded_and_strays_inside_stop_and_a_bystander_naming_the_folder_lives(self) -> None:
        recorded = self.start([str(self.binary)])
        stray = self.start([str(self.binary)])
        bystander = self.start(["/bin/sh", "-c", f"sleep 30; : {self.folder / 'log'}"])
        stopped = kit.stop_processes(self.folder, [recorded.pid])
        self.assertEqual(sorted(stopped), sorted([recorded.pid, stray.pid]))
        recorded.wait(5)
        stray.wait(5)
        self.assertIsNone(bystander.poll())
        self.assertNotIn((stray.pid, signal.SIGKILL), self.sent)
        self.assertNotIn(bystander.pid, [pid for pid, _ in self.sent])

    def test_descendants_of_a_recorded_process_stop(self) -> None:
        parent = self.start([str(self.binary), "fork"])
        time.sleep(0.3)
        children = kit.children_of([parent.pid])
        self.assertEqual(len(children), 1)
        self.allowed.update(children)
        stopped = kit.stop_processes(self.folder, [parent.pid])
        self.assertIn(children[0], stopped)
        parent.wait(5)

    def test_a_recorded_process_running_something_outside_signals_nothing(self) -> None:
        outsider = self.start(["/bin/sleep", "30"])
        inside = self.start([str(self.binary)])
        with self.assertRaises(kit.SignalRefused):
            kit.stop_processes(self.folder, [outsider.pid, inside.pid])
        self.assert_nothing_sent()
        self.assertIsNone(outsider.poll())
        self.assertIsNone(inside.poll())

    def test_more_than_the_ceiling_signals_nothing(self) -> None:
        first, second = self.start([str(self.binary)]), self.start([str(self.binary)])
        with mock.patch.object(kit, "SIGNAL_CEILING", 1):
            with self.assertRaises(kit.SignalRefused):
                kit.stop_processes(self.folder, [first.pid, second.pid])
        self.assert_nothing_sent()
        self.assertIsNone(first.poll())

    def test_sigkill_goes_to_recorded_processes_only(self) -> None:
        recorded = self.start([str(self.binary), "stubborn"])
        stray = self.start([str(self.binary), "stubborn"])
        kit.stop_processes(self.folder, [recorded.pid])
        recorded.wait(5)
        self.assertIn((recorded.pid, signal.SIGKILL), self.sent)
        self.assertIn((stray.pid, signal.SIGTERM), self.sent)
        self.assertNotIn((stray.pid, signal.SIGKILL), self.sent)
        self.assertIsNone(stray.poll())

    def test_a_recorded_minus_one_is_dropped_never_sent(self) -> None:
        stopped = kit.stop_processes(self.folder, [-1, 0, 1])
        self.assertEqual(stopped, [])
        self.assert_nothing_sent()
        self.assertEqual(self.refused, [])


class InAppDriver(Guarded):
    """The in-app driver (`axdrive --in-app <socket>`) names a process only as an argument the app checks against its
    own pid; nothing on its path signals a process or checks one with a broadcast."""

    def test_an_app_record_of_minus_one_driven_in_app_signals_nothing(self) -> None:
        import backends
        notes: list = []
        row = mock.Mock(driver=backends.IN_APP, comparison=None, in_app_steps=[], note=notes.append)
        app = kit.App(row, -1, socket=self.folder / "root" / "driver" / "socket")
        commands: list = []

        def answered(command: list, **_: object) -> subprocess.CompletedProcess:
            commands.append(command)
            return subprocess.CompletedProcess(command, 2, "", "no windows")

        with mock.patch.object(kit, "run", answered):
            self.assertEqual(app.tree(), [])
            with self.assertRaises(kit.Fail) as failure:
                app.in_app_menu("label=Probe Space", "Browse Conversations", "Space menu")
            with self.assertRaises(kit.Fail):
                app.press("role=AXButton")
        self.assertTrue(all(command[1] == "--in-app" for command in commands), commands)
        self.assertIn("step done in-app: Space menu", str(failure.exception))
        self.assertEqual(row.in_app_steps, [])
        self.assert_nothing_sent()
        self.assertEqual(self.refused, [])


def tearDownModule() -> None:
    for binary in COMPILED:
        shutil.rmtree(binary.parent, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()


class RowSignal(Guarded):
    """`Row.signal` (rows that kill or freeze their own app or agent: E8, E10) and `Row.adopt` (the app the agent
    starts for a notification click: E4) reach only the row's own processes inside its own folder."""

    def row(self, apps: tuple = (), agent: object = None) -> "kit.Row":
        row = kit.Row.__new__(kit.Row)
        row.folder = self.folder
        row.bundle = self.folder / "Fabric.app"
        row.apps = [kit.App(row, pid) for pid in apps]
        row.self_tests = []
        row.agent_pid = lambda: agent
        return row

    def test_broadcast_group_and_launchd_pids_are_refused(self) -> None:
        row = self.row(apps=(-1, 0, 1), agent=1)
        for pid in (-1, 0, 1):
            with self.assertRaises(kit.SignalRefused):
                row.signal(pid, signal.SIGKILL)
        self.assert_nothing_sent()
        self.assertEqual([r for r in self.refused if r[0] in (-1, 0, 1)], [])

    def test_a_process_of_another_instance_is_refused_even_when_recorded(self) -> None:
        other = self.root / "8" / "R1"
        other.mkdir(parents=True)
        shutil.copy2(compiled_sleeper(), other / "sleeper")
        stranger = self.start([str(other / "sleeper")])
        for row in (self.row(), self.row(apps=(stranger.pid,)), self.row(agent=stranger.pid)):
            with self.assertRaises(kit.SignalRefused):
                row.signal(stranger.pid, signal.SIGKILL)
        self.assert_nothing_sent()
        self.assertIsNone(stranger.poll())

    def test_a_recorded_process_running_something_outside_the_folder_is_refused(self) -> None:
        outsider = self.start(["/bin/sleep", "30"])
        with self.assertRaises(kit.SignalRefused):
            self.row(apps=(outsider.pid,)).signal(outsider.pid, signal.SIGSTOP)
        self.assert_nothing_sent()
        self.assertIsNone(outsider.poll())

    def test_the_rows_own_app_and_agent_inside_its_folder_are_signalled(self) -> None:
        app, agent = self.start([str(self.binary)]), self.start([str(self.binary)])
        row = self.row(apps=(app.pid,), agent=agent.pid)
        row.signal(app.pid, signal.SIGKILL)
        row.signal(agent.pid, signal.SIGTERM)
        app.wait(5)
        agent.wait(5)
        self.assertEqual(self.sent, [(app.pid, signal.SIGKILL), (agent.pid, signal.SIGTERM)])

    def test_adopt_takes_only_an_app_process_of_the_rows_bundle(self) -> None:
        executable = self.folder / "Fabric.app" / "Contents" / "MacOS" / "Fabric"
        executable.parent.mkdir(parents=True)
        shutil.copy2(compiled_sleeper(), executable)
        app = self.start([str(executable)])
        agent = self.start([str(executable), "--fabric-role=agent"])
        other = self.start([str(self.binary)])
        row = self.row()
        for pid in (-1, 0, 1, agent.pid, other.pid):
            with self.assertRaises(kit.SignalRefused):
                row.adopt(pid)
        self.assertEqual(row.adopt(app.pid).pid, app.pid)
        self.assertEqual([a.pid for a in row.apps], [app.pid])
        self.assert_nothing_sent()
