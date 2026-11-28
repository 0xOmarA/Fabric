"""The runner's guard against macOS's background-activity notice ("App Running in Background").

macOS ties a launchd job to the app process that loaded it, and records the app as running in the background, with
the notice the first time for each app path, when that process quits while the job runs on for about 30 s. So: every
row of an instance runs its copy at one path (`kit.app_folder`); the copy asks the runner to run its agent job's
`launchctl` commands (`kit.LaunchdRunner`), which accepts only the instance's own; and the clean-up reads the log after
each quit that left the agent running and fails when a notice was presented for the row's path
(`kit.BackgroundWatch`, `kit.presented_for`).

No check here loads, removes or reads a launchd job: the runner's `launchctl` call goes to a recorder. The asking
process of the runner checks is a small client compiled into the instance folder, as a test copy's processes are.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_background.py
"""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

CLIENT = r"""
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
int main(int argc, char **argv) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un address = {0};
    address.sun_family = AF_UNIX;
    strncpy(address.sun_path, argv[1], sizeof(address.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) return 2;
    write(fd, argv[2], strlen(argv[2]));
    write(fd, "\n", 1);
    char answer[256] = {0};
    ssize_t count = read(fd, answer, sizeof(answer) - 1);
    if (count <= 0) return 3;
    fputs(answer, stdout);
    return 0;
}
"""
COMPILED: list = []


def compiled_client() -> Path:
    if not COMPILED:
        folder = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-client-", dir="/private/tmp")))
        subprocess.run(["/usr/bin/cc", "-x", "c", "-o", str(folder / "client"), "-"], input=CLIENT, text=True, check=True)
        COMPILED.append(folder / "client")
    return COMPILED[0]


class Scratch(unittest.TestCase):
    """A runner root of the test's own in /private/tmp."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-bg-", dir="/private/tmp")))
        patch = mock.patch.object(kit, "SCRATCH", self.base / "fa")
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(shutil.rmtree, self.base, True)


class AppFolder(Scratch):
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


class Runner(Scratch):
    """The launchd runner of instance 3000, its client inside the instance folder, and a recorder for `kit.run`."""

    def setUp(self) -> None:
        super().setUp()
        self.instance = kit.Instance(3000)
        self.instance.folder.mkdir(parents=True)
        self.client = self.instance.folder / "apps" / "client"
        self.client.parent.mkdir()
        shutil.copy2(compiled_client(), self.client)
        self.commands: list = []
        patch = mock.patch.object(kit, "run", self.record)
        patch.start()
        self.addCleanup(patch.stop)
        self.runner = kit.LaunchdRunner(self.instance).start()
        self.addCleanup(self.runner.stop)
        self.label = self.instance.label
        self.plist = self.instance.folder / "R1" / "root" / f"{self.label}.plist"
        self.plist.parent.mkdir(parents=True)
        self.write_job()

    def record(self, command: list, **_: object) -> subprocess.CompletedProcess:
        self.commands.append(command)
        return subprocess.CompletedProcess(command, 7, "", "")

    def write_job(self, **changes: object) -> None:
        job = {"Label": self.label, "ProgramArguments": [str(self.client), "--fabric-role=agent"],
               "MachServices": {"app.fabric.mac.acceptance.3000.mcp": True}}
        job.update(changes)
        with open(self.plist, "wb") as handle:
            plistlib.dump(job, handle)

    def ask(self, request: object, client: Path = None) -> int:
        line = request if isinstance(request, str) else json.dumps(request)
        # 60 s, not 10: a client copied into a new bundle path is checked by macOS at its first launch, which on a loaded
        # Mac took longer than 10 s (unit run 1128-175328-2e86 at a load of 121); the answer, not its speed, is checked.
        result = subprocess.run([str(client or self.client), str(self.runner.socket), line], capture_output=True,
                                text=True, timeout=60, stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)["status"]

    def assert_refused(self, request: object, client: Path = None) -> None:
        self.assertEqual(self.ask(request, client), kit.LAUNCHD_REFUSED)
        self.assertEqual(self.commands, [])
        self.assertEqual(len(self.runner.refused), 1, self.runner.refused)

    def test_the_socket_and_its_folder_are_the_owners_alone(self) -> None:
        self.assertEqual(os.stat(self.runner.folder).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(self.runner.socket).st_mode & 0o777, 0o600)
        self.assertEqual(self.runner.socket, self.instance.folder / "launchd" / "socket")

    def test_the_instance_copy_s_three_commands_run_with_fixed_arguments(self) -> None:
        domain = f"gui/{os.getuid()}"
        self.assertEqual(self.ask({"command": "print", "label": self.label}), 7)
        self.assertEqual(self.ask({"command": "bootout", "label": self.label}), 7)
        self.assertEqual(self.ask({"command": "bootstrap", "label": self.label, "plist": str(self.plist)}), 7)
        self.assertEqual(self.commands, [["/bin/launchctl", "print", f"{domain}/{self.label}"],
                                         ["/bin/launchctl", "bootout", f"{domain}/{self.label}"],
                                         ["/bin/launchctl", "bootstrap", domain, os.path.realpath(self.plist)]])
        self.assertEqual([entry[1:] for entry in self.runner.history], [("print", 7), ("bootout", 7), ("bootstrap", 7)])
        self.assertEqual(self.runner.refused, [])

    def test_a_process_outside_the_instance_folder_is_refused(self) -> None:
        outside = self.base / "client"
        shutil.copy2(compiled_client(), outside)
        self.assert_refused({"command": "print", "label": self.label}, client=outside)

    def test_another_label_is_refused(self) -> None:
        self.assert_refused({"command": "bootout", "label": "app.fabric.mac.agent"})

    def test_another_command_is_refused(self) -> None:
        self.assert_refused({"command": "remove", "label": self.label})

    def test_a_line_that_is_not_a_request_is_refused(self) -> None:
        self.assert_refused("print gui/501/app.fabric.mac.agent")

    def test_a_job_file_outside_the_instance_folder_is_refused(self) -> None:
        outside = self.base / f"{self.label}.plist"
        shutil.copy2(self.plist, outside)
        self.assert_refused({"command": "bootstrap", "label": self.label, "plist": str(outside)})

    def test_a_job_file_reached_through_a_link_out_of_the_folder_is_refused(self) -> None:
        outside = self.base / "elsewhere"
        outside.mkdir()
        shutil.copy2(self.plist, outside / f"{self.label}.plist")
        link = self.instance.folder / "R2"
        link.symlink_to(outside)
        self.assert_refused({"command": "bootstrap", "label": self.label, "plist": str(link / f"{self.label}.plist")})

    def test_a_job_file_of_another_label_is_refused(self) -> None:
        self.write_job(Label="app.fabric.mac.dev.agent")
        self.assert_refused({"command": "bootstrap", "label": self.label, "plist": str(self.plist)})

    def test_a_job_whose_program_is_outside_the_instance_folder_is_refused(self) -> None:
        self.write_job(ProgramArguments=["/bin/sh", "-c", "true"])
        self.assert_refused({"command": "bootstrap", "label": self.label, "plist": str(self.plist)})

    def test_the_notification_identity_s_fixed_bundle_may_ask_and_be_the_program(self) -> None:
        notify = self.base / "notify-identity" / "Fabric Notify Test.app"
        (notify / "Contents" / "MacOS").mkdir(parents=True)
        client = notify / "Contents" / "MacOS" / "client"
        shutil.copy2(compiled_client(), client)
        with mock.patch.object(kit, "NOTIFY_BUNDLE", notify):
            self.write_job(ProgramArguments=[str(client), "--fabric-role=agent"], MachServices={f"{kit.NOTIFYING}.mcp": True})
            self.assertEqual(self.ask({"command": "print", "label": self.label}, client=client), 7)
            self.assertEqual(self.ask({"command": "bootstrap", "label": self.label, "plist": str(self.plist)}, client=client), 7)
        self.assertEqual(self.runner.refused, [])
        self.assertEqual([command[1] for command in self.commands], ["print", "bootstrap"])

    def test_a_job_taking_the_owner_s_mach_service_is_refused(self) -> None:
        self.write_job(MachServices={"app.fabric.mac.mcp": True})
        self.assert_refused({"command": "bootstrap", "label": self.label, "plist": str(self.plist)})

    def test_the_runner_admits_exactly_the_mach_services_the_app_gives_a_test_copy(self) -> None:
        # LaunchdJobRegistration.machService(of:) gives a copy `<its identifier>.mcp` unless the identifier is a real
        # channel's; the runner launches copies under the instance's identity and the notification identity only, so it
        # admits those two services and refuses the development channel's and the tests channel's (no row's copy runs
        # under the tests channel's own identifier).
        request = {"command": "bootstrap", "label": self.label, "plist": str(self.plist)}
        for identity in (kit.parallel_identity(self.instance), kit.NOTIFYING):
            self.assertNotIn(identity, kit.OWNER_IDENTITIES)
            self.write_job(MachServices={f"{identity}.mcp": True})
            self.assertEqual(self.ask(request), 7)
        for service in ("app.fabric.mac.dev.mcp", f"{kit.SUBSYSTEM}.mcp"):
            self.write_job(MachServices={service: True})
            self.assertEqual(self.ask(request), kit.LAUNCHD_REFUSED)
        self.assertEqual(len(self.runner.refused), 2, self.runner.refused)
        self.assertEqual([command[1] for command in self.commands], ["bootstrap", "bootstrap"])


class Clean(Scratch):
    """A row's clean-up (`Row._clean`) on a stand-in row: what it removes, with the runner's process and launchd calls
    replaced by recorders (a notification row's clean-up is checked in test_kit_signals.py, NotifyIdentity)."""

    def row(self, identity: str) -> types.SimpleNamespace:
        instance = kit.Instance(90)
        folder = instance.folder / "E2"
        (folder / "root").mkdir(parents=True)
        apps = kit.app_folder(instance, identity)
        row = types.SimpleNamespace(
            watches=[], background=None, instance=types.SimpleNamespace(label=instance.label, launchd=None), identity=identity,
            apps=[], self_tests=[], servers=[], folder=folder, app_folder=apps, cleanups=[], id="E2",
            bundle=(kit.NOTIFY_BUNDLE if identity == kit.NOTIFYING else apps / "Fabric.app"), launchd_refused=0,
            launchd_answered=0, cleared=[], checked=[])
        row.clear_notifications = lambda: row.cleared.append(True)
        row.check_background = lambda: row.checked.append(True)
        return row

    def clean(self, row: types.SimpleNamespace) -> None:
        with mock.patch.object(kit, "bootout", lambda label: None), \
                mock.patch.object(kit, "stop_processes", lambda *_, **__: []), \
                mock.patch.object(kit, "run", lambda *_, **__: subprocess.CompletedProcess([], 0, "", "")):
            kit.Row._clean(row, keep=False)

    def test_a_row_s_copy_folder_is_removed_with_its_folder(self) -> None:
        row = self.row(kit.parallel_identity(kit.Instance(90)))
        row.app_folder.mkdir(parents=True)
        self.clean(row)
        self.assertFalse(row.folder.exists())
        self.assertFalse(row.app_folder.exists())
        self.assertEqual(row.checked, [True])


class Watch(unittest.TestCase):
    """An app process that ends when the test says, an agent pid, both clocks, and a log the test writes."""

    def setUp(self) -> None:
        self.clock = 1000.0
        self.wall = datetime(2026, 11, 13, 5, 20, 0)
        self.agent = 4242
        self.reads: list = []
        self.log: list = []
        self.slept: list = []
        self.path = "/private/tmp/fabric-acceptance/90/apps/app.fabric.mac.acceptance.90/Fabric.app"
        self.app = subprocess.Popen(["/bin/sleep", "60"], stdin=subprocess.DEVNULL)
        self.addCleanup(self.end_app)

    def end_app(self) -> None:
        if self.app.poll() is None:
            self.app.terminate()
            self.app.wait(5)

    def watch(self) -> kit.BackgroundWatch:
        return kit.BackgroundWatch(apps=lambda: [self.app.pid], agent=lambda: self.agent, now=lambda: self.clock,
                                   wall=lambda: self.wall, path=Path(self.path), read_log=self.read,
                                   sleep=self.slept.append, poll=None)

    def read(self, start: datetime, end: datetime) -> list:
        self.reads.append((start, end))
        return self.log

    def advance(self, seconds: float) -> None:
        self.clock += seconds
        self.wall += timedelta(seconds=seconds)

    def quit_then_wait(self, watch: kit.BackgroundWatch, seconds: float) -> None:
        watch.look()
        self.end_app()
        watch.look()
        self.advance(seconds)
        watch.look()

    def notice(self, path: str, request: str = "84E3D3B2", thread: int = 1) -> list:
        return [{"threadID": thread, "eventMessage": f"itemWithAppURL: appURL=file://{path}/, type=background tasks, url=(null)"},
                {"threadID": thread, "eventMessage": f"itemWithAppURL: appURL=file://{path}/, type=app, url=(null)"},
                {"threadID": thread, "eventMessage": f"should post background tasks=true for uid=501, id={request}, item=<private>"},
                {"threadID": 9, "eventMessage": f'Presenting <NotificationRecord app:"com.apple.BTMNotificationAgent" '
                                                f'ident:"3A4B" req:"{request}" uuid:"9F98"> as alert (["badge", "sound", "alert"])'}]

    def test_a_notice_presented_for_the_row_s_path_is_found(self) -> None:
        watch = self.watch()
        self.quit_then_wait(watch, 60)
        self.log = self.notice(self.path)
        self.assertTrue(watch.met)
        self.assertEqual(watch.presented(), ["84E3D3B2"])
        quit_at = self.wall - timedelta(seconds=60)
        self.assertEqual(self.reads, [(quit_at + timedelta(seconds=20), quit_at + timedelta(seconds=50))])

    def test_a_notice_for_another_path_or_not_presented_is_not_the_row_s(self) -> None:
        watch = self.watch()
        self.quit_then_wait(watch, 60)
        self.log = self.notice("/private/tmp/fabric-acceptance/47/A12/Fabric.app")
        self.assertEqual(watch.presented(), [])
        self.log = self.notice(self.path)[:3]
        self.assertEqual(watch.presented(), [])

    def test_a_decision_is_tied_to_the_path_its_own_thread_recorded(self) -> None:
        other = "/private/tmp/fabric-acceptance/47/A12/Fabric.app"
        mine = self.notice(self.path, "MINE", thread=1)
        theirs = self.notice(other, "THEIRS", thread=2)
        entries = [mine[0], theirs[0], theirs[2], mine[2], theirs[3]]
        self.assertEqual(kit.presented_for(entries, self.path), [])
        self.assertEqual(kit.presented_for(entries + [mine[3]], self.path), ["MINE"])

    def test_no_quit_that_left_the_agent_running_reads_no_log(self) -> None:
        self.agent = None
        watch = self.watch()
        self.quit_then_wait(watch, 60)
        self.log = self.notice(self.path)
        self.assertEqual(watch.presented(), [])
        self.assertEqual(self.reads, [])
        still = self.watch()
        still.look()
        self.advance(600)
        still.look()
        self.assertEqual(still.presented(), [])
        self.assertEqual(self.reads, [])

    def test_an_agent_started_after_the_quit_or_outliving_it_by_29_s_does_not_meet_it(self) -> None:
        watch = self.watch()
        self.quit_then_wait(watch, 27)
        self.assertFalse(watch.met)
        self.agent = 4343
        self.advance(60)
        watch.look()
        self.assertFalse(watch.met)

    def test_a_quit_macOS_may_still_record_is_waited_for(self) -> None:
        watch = self.watch()
        self.quit_then_wait(watch, 31)
        watch.presented()
        self.assertEqual(self.slept, [19.0])
        self.app = subprocess.Popen(["/bin/sleep", "60"], stdin=subprocess.DEVNULL)
        recent = self.watch()
        self.quit_then_wait(recent, 5)
        recent.presented()
        self.assertEqual(self.slept, [19.0])



class OwnAgentJob(Scratch):
    """`Row.launch(own_agent_job=True)`, E4's Dock step: such a launch gets no runner socket, so the copy loads its own
    agent job as the shipping app's registration does, and only while the instance's job is unloaded; every other
    launch asks the runner."""

    def row(self) -> "kit.Row":
        row = kit.Row.__new__(kit.Row)
        row.root = self.base / "fa" / "7" / "R1" / "root"
        row.keychain_run = "acceptance-7-check"
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent",
                                             launchd=types.SimpleNamespace(socket=self.base / "fa" / "7" / "launchd" / "socket"))
        return row

    def test_a_launch_asks_the_runner_unless_it_loads_its_own_agent_job(self) -> None:
        row = self.row()
        with mock.patch.object(kit, "job", return_value=None):
            asked = row.launch_environment("timer", kit.DEFAULT_ATTENTION, False)
            own = row.launch_environment("timer", kit.DEFAULT_ATTENTION, True)
        self.assertEqual(asked.get(kit.LAUNCHD_VARIABLE), str(row.instance.launchd.socket))
        self.assertNotIn(kit.LAUNCHD_VARIABLE, own)
        self.assertEqual({key: value for key, value in asked.items() if key != kit.LAUNCHD_VARIABLE}, own)

    def test_an_own_agent_job_launch_needs_the_instance_s_job_unloaded(self) -> None:
        row = self.row()
        with mock.patch.object(kit, "job", return_value={"pid": "123"}):
            with self.assertRaises(kit.SetupError):
                row.launch_environment("timer", kit.DEFAULT_ATTENTION, True)
            self.assertIn(kit.LAUNCHD_VARIABLE, row.launch_environment("timer", kit.DEFAULT_ATTENTION, False))



class DefaultStandIn(Scratch):
    """No copy reads the owner's own input idle time, lock or sleep: a launch that names no stand-in person gets
    `kit.DEFAULT_ATTENTION`, nobody at the Mac (a copy's window was never looked at, and the rows keep that meaning), a
    row that needs someone there names "attended", and no launch can go without one."""

    def row(self) -> "kit.Row":
        row = kit.Row.__new__(kit.Row)
        row.root = self.base / "fa" / "7" / "R1" / "root"
        row.keychain_run = "acceptance-7-check"
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent", launchd=None)
        row.driver = None
        row.place = object()
        row.background = object()
        row.frames = "timer"
        row.hidden = True
        row.bundle = self.base / "Fabric.app"
        return row

    def launched_environment(self, **launch: object) -> dict:
        """The `--env` pairs of the driver command `launch(**launch)` would run (the command is caught, never run)."""
        caught: list = []

        def catch(command: list, **_: object) -> None:
            caught.append(command)
            raise RuntimeError("caught")

        with mock.patch.object(kit, "run", side_effect=catch), mock.patch.object(kit.Row, "refuse_unless_contained", return_value=None):
            with self.assertRaises(RuntimeError):
                self.row().launch(**launch)
        command = caught[0]
        pairs = [command[i + 1] for i, part in enumerate(command) if part == "--env"]
        return dict(pair.split("=", 1) for pair in pairs)

    def test_a_row_that_says_nothing_gets_the_absent_stand_in(self) -> None:
        self.assertEqual(kit.DEFAULT_ATTENTION, "idle")
        self.assertEqual(self.launched_environment()["FABRIC_SUITE_ATTENTION"], "idle")

    def test_a_row_that_needs_someone_there_says_so(self) -> None:
        self.assertEqual(self.launched_environment(attention="attended")["FABRIC_SUITE_ATTENTION"], "attended")

    def test_no_launch_goes_without_a_stand_in(self) -> None:
        with self.assertRaises(kit.SetupError):
            self.row().launch_environment("timer", None, False)

if __name__ == "__main__":
    unittest.main()
