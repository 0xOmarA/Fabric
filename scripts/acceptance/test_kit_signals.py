"""The runner's guards on signalling processes (kit.stop_processes and what it uses). On 2026-11-13 a launch that macOS
refused reported pid -1 and the clean-up's `os.kill(-1, SIGTERM)` ended every process of the owner's session. These
checks never send a signal to anything but sleepers they start themselves: every call kit makes to `os.kill` goes
through a recorder that passes on only signals to those sleepers and records the rest unsent.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_signals.py
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import plistlib
import shutil
import select
import signal
import subprocess
import sys
import tempfile
import time
import types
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
    pid_t child = 1;
    if (argc > 1 && strcmp(argv[1], "check") == 0) return 0;
    if (argc > 1 && strcmp(argv[1], "fork") == 0 && (child = fork()) < 0) return 1;
    if (argc > 1 && strcmp(argv[1], "stubborn") == 0) signal(SIGTERM, SIG_IGN);
    if (child != 0 && write(1, "ready\n", 6) != 6) return 1;
    sleep(30);
    return 0;
}
"""
# How long `Guarded.start` waits for a sleeper's "ready" line, which it writes once its child is forked and SIGTERM is
# ignored as asked: a bound for a Mac whose processor is fully busy, never a wait that a passing check takes.
READY_LIMIT = 60
# How long `Guarded.setUp` waits for the first launch of its fresh copy of the sleeper (`sleeper check`, which exits at
# once). macOS checks a new executable at its first launch: 120 to 240 ms for this copy at a load of 32, against 3 to 5
# ms for each launch after (measured 2026-11-18), and minutes on a Mac loaded near 40, where a test that launched the
# fresh copy under READY_LIMIT failed with "did not get ready within 60 s" (job 1118-105405-511c) before any kit call.
# So each test pays that check here, outside the bounds of what it measures.
FIRST_LAUNCH_LIMIT = 300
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
        self.first_launch()
        self.started: list = []
        self.allowed: set = set()
        self.sent: list = []
        self.refused: list = []
        patches = [mock.patch.object(kit, "SCRATCH", self.root), mock.patch.object(kit.os, "kill", self.kill),
                   mock.patch.object(kit, "STOP_GRACE", 0.5)]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def first_launch(self) -> None:
        """Launches the fresh copy once, so macOS's check of a new executable is over before the test's own bounds run;
        nothing of the kit has run yet. Fails with what it measured when the Mac takes longer than FIRST_LAUNCH_LIMIT."""
        started = time.monotonic()
        try:
            subprocess.run([str(self.binary), "check"], stdin=subprocess.DEVNULL, check=True, timeout=FIRST_LAUNCH_LIMIT)
        except subprocess.TimeoutExpired:
            self.fail(f"macOS did not finish the first launch of a freshly copied executable within {FIRST_LAUNCH_LIMIT} s "
                      f"(load averages {os.getloadavg()}): the Mac's own check of a new program, before any kit call")
        self.first_launch_seconds = time.monotonic() - started

    def tearDown(self) -> None:
        for process in self.started:
            if process.poll() is None:
                process.kill()
                process.wait(5)
            if process.stdout is not None:
                process.stdout.close()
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

    def start(self, command: list, sleeper: bool = True) -> subprocess.Popen:
        """Starts `command` and returns once it is what the check needs: a copy of the sleeper once it wrote its "ready"
        line (its child forked, SIGTERM ignored as asked); anything else once it runs its own executable, which `Popen`
        returns after."""
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if sleeper else None)
        self.started.append(process)
        self.allowed.add(process.pid)
        if sleeper:
            assert process.stdout is not None
            readable, _, _ = select.select([process.stdout], [], [], READY_LIMIT)
            line = process.stdout.readline() if readable else b""
            self.assertEqual(line, b"ready\n", f"{command[0]} did not get ready within {READY_LIMIT} s (load averages "
                                                f"{os.getloadavg()}; its first launch took {self.first_launch_seconds:.1f} s): "
                                                f"it writes its line before anything else and no kit call has run yet, so "
                                                f"this is the Mac's scheduling, not the kit")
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
        bystander = self.start(["/bin/sh", "-c", f"sleep 30; : {self.folder / 'log'}"], sleeper=False)
        stopped = kit.stop_processes(self.folder, [recorded.pid])
        self.assertEqual(sorted(stopped), sorted([recorded.pid, stray.pid]))
        recorded.wait(5)
        stray.wait(5)
        self.assertIsNone(bystander.poll())
        self.assertNotIn((stray.pid, signal.SIGKILL), self.sent)
        self.assertNotIn(bystander.pid, [pid for pid, _ in self.sent])

    def test_descendants_of_a_recorded_process_stop(self) -> None:
        parent = self.start([str(self.binary), "fork"])
        children = kit.children_of([parent.pid])
        self.assertEqual(len(children), 1)
        self.allowed.update(children)
        stopped = kit.stop_processes(self.folder, [parent.pid])
        self.assertIn(children[0], stopped)
        parent.wait(5)

    def test_a_recorded_process_running_something_outside_signals_nothing(self) -> None:
        outsider = self.start(["/bin/sleep", "30"], sleeper=False)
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

    def test_a_target_ending_without_a_path_is_waited_for_and_never_signalled(self) -> None:
        # A recorded process that has no readable path and still runs for the guard's first three looks, then ends.
        ending = self.start([str(self.binary)])
        executable, running, looks = kit.executable, kit.running, []

        def still_running(pid: int) -> bool:
            if pid != ending.pid:
                return running(pid)
            looks.append(pid)
            return len(looks) <= 3

        with mock.patch.object(kit, "executable", lambda pid: "" if pid == ending.pid else executable(pid)), \
                mock.patch.object(kit, "running", still_running):
            stopped = kit.stop_processes(self.folder, [ending.pid])
        self.assertEqual(stopped, [])
        self.assertGreater(len(looks), 3)
        self.assert_nothing_sent()

    def test_a_target_running_without_a_path_is_refused(self) -> None:
        pathless = self.start([str(self.binary)])
        real = kit.executable
        with mock.patch.object(kit, "executable", lambda pid: "" if pid == pathless.pid else real(pid)):
            with self.assertRaises(kit.SignalRefused):
                kit.stop_processes(self.folder, [pathless.pid])
        self.assert_nothing_sent()
        self.assertIsNone(pathless.poll())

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
            with self.assertRaises(kit.ReadFailed):
                app.tree()
            with self.assertRaises(kit.Fail) as failure:
                app.in_app_menu("label=Probe Space", "Browse Conversations", "Space menu")
            with self.assertRaises(kit.Fail):
                app.press("role=AXButton")
        self.assertTrue(all(command[1] == "--in-app" for command in commands), commands)
        self.assertIn("step done in-app: Space menu", str(failure.exception))
        self.assertEqual(row.in_app_steps, [])
        self.assert_nothing_sent()
        self.assertEqual(self.refused, [])


class SynapseGuard(Guarded):
    """Synapse runs on the tools' uv Python, which the nio peers run on too: the clean-up takes that interpreter only as a
    Synapse homeserver whose configuration lies inside the folder (kit.instance_synapse). A copy of the sleeper stands
    in for the interpreter, outside every instance folder, as the real one is."""

    def setUp(self) -> None:
        super().setUp()
        self.interpreter = self.base / "uv-python" / "python3.13"
        self.interpreter.parent.mkdir()
        shutil.copy2(compiled_sleeper(), self.interpreter)
        patch = mock.patch.object(kit, "SYNAPSE_PYTHON", self.interpreter)
        patch.start()
        self.addCleanup(patch.stop)

    def synapse(self, folder: Path) -> subprocess.Popen:
        return self.start([str(self.interpreter), "-I", "-m", kit.SYNAPSE_MODULE, "-c", str(folder / "server0" / "homeserver.json")])

    def test_a_recorded_synapse_of_the_folder_stops(self) -> None:
        server = self.synapse(self.folder)
        stopped = kit.stop_processes(self.folder, [server.pid])
        self.assertEqual(stopped, [server.pid])
        server.wait(5)
        self.assertIn((server.pid, signal.SIGTERM), self.sent)

    def test_a_synapse_of_the_folder_left_running_is_a_stray(self) -> None:
        server = self.synapse(self.folder)
        self.assertEqual(kit.stop_processes(self.folder), [server.pid])
        server.wait(5)
        self.assertNotIn((server.pid, signal.SIGKILL), self.sent)

    def test_the_interpreter_running_a_peer_signals_nothing(self) -> None:
        peer = self.start([str(self.interpreter), "-I", str(self.folder / "peer.py")])
        with self.assertRaises(kit.SignalRefused):
            kit.stop_processes(self.folder, [peer.pid])
        self.assert_nothing_sent()
        self.assertIsNone(peer.poll())
        self.assertEqual(kit.stop_processes(self.folder), [])
        self.assertIsNone(peer.poll())

    def test_another_instances_synapse_signals_nothing(self) -> None:
        other = self.root / "8" / "R1"
        other.mkdir(parents=True)
        server = self.synapse(other)
        with self.assertRaises(kit.SignalRefused):
            kit.stop_processes(self.folder, [server.pid])
        self.assertEqual(kit.stop_processes(self.folder), [])
        self.assert_nothing_sent()
        self.assertIsNone(server.poll())


def tearDownModule() -> None:
    for binary in COMPILED:
        shutil.rmtree(binary.parent, ignore_errors=True)


class AppSignals(Guarded):
    """App.signal and what uses it (kill, freeze, resume): only an app the row launched, still running the row's bundle."""

    def row_with(self, *pids: int) -> types.SimpleNamespace:
        row = types.SimpleNamespace(apps=[], bundle=self.folder)

        def wait(what, predicate, timeout, interval=0.05):
            deadline = time.monotonic() + timeout
            while not predicate():
                if time.monotonic() > deadline:
                    raise kit.Fail(f"{what} did not happen within {timeout:g} s")
                time.sleep(interval)
        row.wait = wait
        row.apps = [kit.App(row, pid) for pid in pids]
        return row

    def test_kill_ends_an_app_the_row_launched(self) -> None:
        sleeper = self.start([str(self.binary)])
        row = self.row_with(sleeper.pid)
        row.apps[0].kill(timeout=5)
        sleeper.wait(5)
        self.assertEqual(self.sent, [(sleeper.pid, signal.SIGKILL)])

    def test_freeze_and_resume_stop_and_continue_the_app(self) -> None:
        sleeper = self.start([str(self.binary)])
        app = self.row_with(sleeper.pid).apps[0]
        app.freeze()
        # The kernel stops the process when it next handles the signal: look until it shows stopped, within the bound.
        deadline = time.monotonic() + READY_LIMIT
        while True:
            stopped = subprocess.run(["/bin/ps", "-o", "stat=", "-p", str(sleeper.pid)], capture_output=True, text=True).stdout
            if stopped.strip().startswith("T") or time.monotonic() > deadline:
                break
            time.sleep(0.05)
        app.resume()
        self.assertTrue(stopped.strip().startswith("T"), stopped)
        self.assertEqual(self.sent, [(sleeper.pid, signal.SIGSTOP), (sleeper.pid, signal.SIGCONT)])

    def test_an_app_the_row_did_not_launch_is_refused(self) -> None:
        sleeper = self.start([str(self.binary)])
        row = self.row_with()
        stranger = kit.App(row, sleeper.pid)
        with self.assertRaises(kit.SignalRefused):
            stranger.kill(timeout=1)
        self.assert_nothing_sent()
        self.assertIsNone(sleeper.poll())

    def test_an_app_running_something_outside_the_bundle_is_refused(self) -> None:
        outsider = self.start(["/bin/sleep", "30"], sleeper=False)
        app = self.row_with(outsider.pid).apps[0]
        for action in (app.kill, app.freeze, app.resume):
            with self.assertRaises(kit.SignalRefused):
                action()
        self.assert_nothing_sent()
        self.assertIsNone(outsider.poll())

    def test_an_app_recorded_as_minus_one_is_refused(self) -> None:
        app = self.row_with(-1).apps[0]
        with self.assertRaises(kit.SignalRefused):
            app.kill(timeout=1)
        self.assert_nothing_sent()
        self.assertEqual(self.refused, [])


class RowSignal(Guarded):
    """`Row.signal` (E8 and E10 crash or freeze the agent; the clean-up ends a hung self-test) and `Row.adopt` (the app
    the agent starts for a notification click, E4) reach only the row's own processes running the row's bundle."""

    def row(self, self_tests: tuple = (), agent: object = None) -> "kit.Row":
        row = kit.Row.__new__(kit.Row)
        row.folder = self.folder
        row.bundle = self.folder / "Fabric.app"
        row.apps = []
        row.self_tests = list(self_tests)
        row.agent_pid = lambda: agent
        return row

    def bundle_executable(self) -> Path:
        executable = self.folder / "Fabric.app" / "Contents" / "MacOS" / "Fabric"
        executable.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(compiled_sleeper(), executable)
        return executable

    def test_row_signal_refuses_broadcast_group_and_launchd_pids(self) -> None:
        row = self.row(self_tests=(-1, 0, 1), agent=1)
        for pid in (-1, 0, 1):
            with self.assertRaises(kit.SignalRefused):
                row.signal(pid, signal.SIGKILL)
        self.assert_nothing_sent()
        self.assertEqual([r for r in self.refused if r[0] in (-1, 0, 1)], [])

    def test_row_signal_refuses_another_instances_process_even_when_recorded(self) -> None:
        other = self.root / "8" / "R1"
        other.mkdir(parents=True)
        shutil.copy2(compiled_sleeper(), other / "sleeper")
        stranger = self.start([str(other / "sleeper")])
        for row in (self.row(), self.row(self_tests=(stranger.pid,)), self.row(agent=stranger.pid)):
            with self.assertRaises(kit.SignalRefused):
                row.signal(stranger.pid, signal.SIGKILL)
        self.assert_nothing_sent()
        self.assertIsNone(stranger.poll())

    def test_row_signal_refuses_a_recorded_process_outside_the_bundle(self) -> None:
        outsider = self.start(["/bin/sleep", "30"], sleeper=False)
        with self.assertRaises(kit.SignalRefused):
            self.row(agent=outsider.pid).signal(outsider.pid, signal.SIGSTOP)
        self.assert_nothing_sent()
        self.assertIsNone(outsider.poll())

    def test_row_signal_reaches_the_rows_agent_and_self_test(self) -> None:
        executable = self.bundle_executable()
        agent = self.start([str(executable), "--fabric-role=agent"])
        test = self.start([str(executable), "--self-test"])
        row = self.row(self_tests=(test.pid,), agent=agent.pid)
        row.signal(agent.pid, signal.SIGKILL)
        row.signal(test.pid, signal.SIGTERM)
        agent.wait(5)
        test.wait(5)
        self.assertEqual(self.sent, [(agent.pid, signal.SIGKILL), (test.pid, signal.SIGTERM)])

    def test_adopt_takes_only_an_app_process_of_the_rows_bundle(self) -> None:
        executable = self.bundle_executable()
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


class NotifyIdentity(Guarded):
    """The notification test identity: its one fixed bundle counts as the row's own in the clean-up of a notification
    row, and only that exact path does; no bundle or row under the owner's identities is ever made."""

    def setUp(self) -> None:
        super().setUp()
        self.fixed = self.base / "notify-identity" / "Fabric Notify Test.app"
        executable = self.fixed / "Contents" / "MacOS" / "Fabric"
        executable.parent.mkdir(parents=True)
        shutil.copy2(compiled_sleeper(), executable)
        self.executable = executable
        patch = mock.patch.object(kit, "NOTIFY_BUNDLE", self.fixed)
        patch.start()
        self.addCleanup(patch.stop)

    def test_the_fixed_bundles_app_stops_with_a_notification_rows_clean_up(self) -> None:
        app = self.start([str(self.executable)])
        stopped = kit.stop_processes(self.folder, [app.pid], bundle=self.fixed)
        app.wait(5)
        self.assertEqual(stopped, [app.pid])

    def test_without_the_fixed_bundle_its_app_signals_nothing(self) -> None:
        app = self.start([str(self.executable)])
        for bundle in (None, self.base / "notify-identity" / "Other.app"):
            with self.assertRaises(kit.SignalRefused):
                kit.stop_processes(self.folder, [app.pid], bundle=bundle)
        self.assert_nothing_sent()
        self.assertIsNone(app.poll())

    def test_no_bundle_is_made_under_the_owners_identities(self) -> None:
        for identity in ("app.fabric.mac", "app.fabric.mac.dev"):
            with self.assertRaises(kit.SetupError):
                kit.derive_identity(self.folder, self.base / "copy" / "Fabric.app", identity)
        self.assertFalse((self.base / "copy").exists())

    def test_a_notification_rows_clean_up_ends_without_a_copy_folder_and_keeps_the_fixed_bundle(self) -> None:
        row = kit.Row.__new__(kit.Row)
        row.identity, row.bundle, row.folder = kit.NOTIFYING, self.fixed, self.folder
        row.app_folder = self.root / "7" / "apps" / kit.NOTIFYING
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent", launchd=None)
        row.watches, row.background, row.apps, row.servers, row.self_tests, row.cleanups = [], None, [], [], [], []
        cleared = []
        row.clear_notifications = lambda: cleared.append(True)
        with mock.patch.object(kit, "bootout"), mock.patch.object(kit, "run") as ran:
            row._clean(keep=False)
        self.assertEqual(cleared, [True])
        self.assertFalse(self.folder.exists())
        self.assertTrue(self.executable.exists())
        self.assertFalse(any(kit.LSREGISTER in str(call) for call in ran.call_args_list))

    def fake_app(self, path: Path, values: dict, executable: bytes = b"request-notification-permission\0") -> Path:
        (path / "Contents" / "MacOS").mkdir(parents=True)
        (path / "Contents" / "MacOS" / "Fabric").write_bytes(executable)
        with open(path / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump(values, handle)
        return path

    def test_the_shared_app_is_admitted_only_compiled_as_the_tests_channel(self) -> None:
        work = self.base / "work"
        shared = work / "bundle" / "Fabric.app"
        values = {"FabricTestSuite": kit.SUITE, "CFBundleIdentifier": kit.SHARED, "CFBundleDisplayName": "Fabric Dev"}
        self.fake_app(shared, values)
        with mock.patch.object(kit, "WORK", work), mock.patch.object(kit, "queue", side_effect=AssertionError("built")):
            with self.assertRaises(kit.SetupError) as refused:
                kit.build_shared(skip_build=True)
            self.assertIn("not compiled as the tests channel", str(refused.exception))
            self.assertIn("without --no-build", str(refused.exception))
            with open(shared / "Contents" / "Info.plist", "wb") as handle:
                plistlib.dump(dict(values, FabricBuildChannel="tests", CFBundleDisplayName="Fabric Tests"), handle)
            self.assertEqual(kit.build_shared(skip_build=True), shared)

    def test_a_test_identity_not_compiled_as_the_tests_channel_is_replaced_in_place(self) -> None:
        source = self.fake_app(self.base / "new" / "Fabric.app", {
            "FabricBuildID": "same", "CFBundleIdentifier": kit.SHARED, "FabricBuildChannel": "tests"})
        target = self.fake_app(self.base / "fixed" / "Fabric Notify Test.app", {
            "FabricBuildID": "same", "CFBundleIdentifier": kit.NOTIFYING, "CFBundleDisplayName": kit.NOTIFY_NAME})
        derived = []

        def derive(src, staging, identifier, display_name=None):
            derived.append((identifier, display_name))
            self.fake_app(staging, {"FabricBuildID": "same", "CFBundleIdentifier": identifier,
                                    "CFBundleDisplayName": display_name, "FabricBuildChannel": "tests"})

        with mock.patch.object(kit, "NOTIFY_BUNDLE", target), mock.patch.object(kit, "derive_identity", side_effect=derive), \
                mock.patch.object(kit, "run"):
            self.assertEqual(kit.install_notify_identity(source), target)
            self.assertEqual(kit.install_notify_identity(source), target)
            unmarked = self.fake_app(self.base / "old" / "Fabric.app", {"FabricBuildID": "older", "CFBundleIdentifier": kit.SHARED})
            with self.assertRaises(kit.SetupError):
                kit.install_notify_identity(unmarked)
        self.assertEqual(derived, [(kit.NOTIFYING, kit.NOTIFY_NAME)])
        self.assertEqual(kit.plist_value(target, "FabricBuildChannel"), "tests")
        self.assertEqual(kit.plist_value(target, "CFBundleDisplayName"), kit.NOTIFY_NAME)

    def test_no_row_runs_under_the_owners_identities(self) -> None:
        instance = types.SimpleNamespace(folder=self.root / "7", number=7, label="app.fabric.acceptance.7.agent")
        for identity in kit.OWNER_IDENTITIES:
            with self.assertRaises(kit.SetupError):
                kit.Row(instance, "R2", identity, {identity: self.folder})
        self.assertFalse((self.root / "7" / "R2" / "Fabric.app").exists())

    def test_a_notification_row_runs_only_while_the_identity_may_post(self) -> None:
        row = kit.Row.__new__(kit.Row)
        row.evidence = []
        readings = [{"status": "notDetermined", "alerts": "disabled"}, {"status": "denied", "alerts": "enabled"},
                    {"status": "provisional", "alerts": "enabled"}, {"status": "authorized", "alerts": "disabled"}, {}]
        for reading in readings:
            row.notification_permission = lambda reading=reading: reading
            with self.assertRaises(kit.Skip) as skipped:
                row.require_notification_permission()
            self.assertIn("scripts/acceptance.sh --request-notification-permission", str(skipped.exception))
        row.notification_permission = lambda: {"status": "authorized", "alerts": "enabled", "alertStyle": "banner"}
        row.require_notification_permission()
        self.assertEqual(row.evidence, [f"{kit.NOTIFYING} may post: status authorized, alert style banner"])

    def test_only_the_test_identity_asks_for_the_permission(self) -> None:
        row = kit.Row.__new__(kit.Row)
        asked = []
        row.self_test = lambda name, timeout=40, waiting=None: asked.append(name) or []
        for identity in ("app.fabric.mac.acceptance.7",) + kit.OWNER_IDENTITIES:
            row.identity = identity
            with self.assertRaises(kit.SetupError):
                row.request_notification_permission()
        self.assertEqual(asked, [])
        row.identity = kit.NOTIFYING
        row.self_test = lambda name, timeout=40, waiting=None: asked.append((name, timeout)) or [
            {"event": "notificationPermission", "status": "authorized", "alerts": "enabled"},
            {"event": "selfTest", "outcome": "passed"}]
        self.assertTrue(kit.permission_given(row.request_notification_permission()))
        self.assertEqual(asked, [("request-notification-permission", kit.PERMISSION_ANSWER_SECONDS + 20)])


class OwnersPermissionStep(unittest.TestCase):
    """The owner's one step, `run.py --request-notification-permission`, and its read-only twin: they build nothing,
    refuse a copy without the permission self-tests, ask only while macOS has had no answer, and while waiting only read
    Notification Center's banners."""

    def setUp(self) -> None:
        import run  # noqa: E402 - the runner's entry module, imported only by these checks
        self.run = run
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-permission-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.bundle = self.base / "Fabric Notify Test.app"
        (self.bundle / "Contents" / "MacOS").mkdir(parents=True)
        self.calls: list = []
        for name in ("build_bundles", "build_shared", "queue", "prepare_notify_identity"):
            patch = mock.patch.object(kit, name, side_effect=AssertionError(f"the owner's step called {name}"))
            patch.start()
            self.addCleanup(patch.stop)

    def step(self, readings: list, ask: bool, prepared: bool = True) -> tuple:
        calls = self.calls

        class FakeRow:
            def __init__(self, *arguments, **options):
                calls.append(("row", options.get("place")))

            def notification_permission(self):
                calls.append("read")
                return readings.pop(0)

            def request_notification_permission(self, waiting=None):
                calls.append("ask")
                return readings.pop(0)

            def clean(self, keep):
                calls.append("clean")

        instance = mock.MagicMock()
        patches = [mock.patch.object(kit, "NOTIFY_BUNDLE", self.bundle),
                   mock.patch.object(kit, "supports_permission_self_tests", return_value=prepared),
                   mock.patch.object(kit, "Instance", return_value=instance),
                   mock.patch.object(kit, "Row", FakeRow),
                   mock.patch.object(kit, "NotificationLock", contextlib.nullcontext),
                   mock.patch.object(kit, "build_driver"), mock.patch.object(kit, "driver_fresh", return_value=True),
                   mock.patch.object(self.run, "accessibility", return_value=False)]
        for patch in patches:
            patch.start()
        try:
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                status = self.run.permission_command(types.SimpleNamespace(instance=None), ask=ask)
        finally:
            for patch in reversed(patches):
                patch.stop()
        return status, out.getvalue()

    def test_the_owners_step_asks_only_while_macos_has_had_no_answer(self) -> None:
        undecided = {"status": "notDetermined", "alerts": "notSupported", "alertStyle": "none"}
        allowed = {"status": "authorized", "alerts": "enabled", "alertStyle": "banner"}
        status, out = self.step([dict(undecided), dict(allowed)], ask=True)
        self.assertEqual((status, self.calls), (0, [("row", False), "read", "ask", "clean"]))
        self.assertIn(self.run.ASKING, out)
        self.assertIn(self.run.ALLOWED, out)
        for reading in ({"status": "denied", "alerts": "disabled"}, {"status": "authorized", "alerts": "disabled"}):
            self.calls.clear()
            status, out = self.step([dict(reading)], ask=True)
            self.assertEqual((status, self.calls), (1, [("row", False), "read", "clean"]))
            self.assertIn(self.run.TO_SETTINGS, out)
        self.calls.clear()
        status, out = self.step([dict(allowed)], ask=True)
        self.assertEqual((status, self.calls), (0, [("row", False), "read", "clean"]))

    def test_the_check_reads_and_never_asks(self) -> None:
        status, out = self.step([{"status": "notDetermined", "alerts": "notSupported"}], ask=False)
        self.assertEqual((status, self.calls), (1, [("row", False), "read", "clean"]))
        self.assertNotIn(self.run.ASKING, out)

    def test_an_unprepared_test_identity_is_refused_before_anything_starts(self) -> None:
        status, out = self.step([], ask=True, prepared=False)
        self.assertEqual((status, self.calls), (2, []))
        self.assertIn(self.run.NOT_PREPARED, out)

    def test_a_copy_without_the_permission_self_tests_is_not_prepared(self) -> None:
        executable = self.bundle / "Contents" / "MacOS" / "Fabric"
        self.assertFalse(kit.supports_permission_self_tests(self.bundle))
        executable.write_bytes(b"\0" * 4096 + b"delivered-notifications\0remove-notifications\0")
        self.assertFalse(kit.supports_permission_self_tests(self.bundle))
        executable.write_bytes(b"\0" * 4096 + b"notification-permission\0request-notification-permission\0")
        self.assertTrue(kit.supports_permission_self_tests(self.bundle))

    def test_the_prompt_watch_only_reads_banners(self) -> None:
        shown: list = []
        commands: list = []
        banners = [[], [{"texts": ["“Fabric Notify Test” Notifications"], "actions": ["Options"]}]]

        def fake_run(command, check=True, **options):
            commands.append(command[1:])
            return types.SimpleNamespace(stdout="\n".join(json.dumps(b) for b in banners.pop(0)) if banners else "")

        with mock.patch.object(kit, "run", side_effect=fake_run):
            watch = self.run.PromptWatch(readable=True, show=shown.append)
            for waited in (0.5, 2.0, 4.0, 6.0, 299.0, 300.0, 601.0):
                watch(waited)
            hidden = self.run.PromptWatch(readable=True, show=shown.append)
            for waited in (2.0, 16.0, 20.0):
                hidden(waited)
        self.assertEqual(commands, [["banners"]] * 4)
        self.assertEqual(shown, ["The request is on screen at the top right.", "Still waiting for your answer (5 minutes so far).",
                                 "Still waiting for your answer (10 minutes so far).", self.run.HIDDEN])

    def test_an_app_without_the_permission_self_tests_never_replaces_the_test_identity(self) -> None:
        source = self.base / "old" / "Fabric.app"
        (source / "Contents" / "MacOS").mkdir(parents=True)
        (source / "Contents" / "MacOS" / "Fabric").write_bytes(b"delivered-notifications\0")
        with open(source / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump({"FabricBuildID": "old", "CFBundleIdentifier": kit.SHARED}, handle)
        target = self.base / "notify-identity" / "Fabric Notify Test.app"
        with mock.patch.object(kit, "NOTIFY_BUNDLE", target), \
                mock.patch.object(kit, "derive_identity", side_effect=AssertionError("derived an old app")):
            with self.assertRaises(kit.SetupError):
                kit.install_notify_identity(source)
        self.assertFalse(target.exists())

    def test_the_owners_step_states_every_permission_reading(self) -> None:
        steps = [kit.permission_step(reading) for reading in (
            {"status": "authorized", "alerts": "enabled"}, {"status": "notDetermined", "alerts": "notSupported"},
            {"status": "provisional", "alerts": "enabled"}, {"status": "denied", "alerts": "disabled"},
            {"status": "authorized", "alerts": "disabled"}, {})]
        self.assertEqual(steps, ["given", "ask", "ask", "settings", "settings", "unknown"])


if __name__ == "__main__":
    unittest.main()
