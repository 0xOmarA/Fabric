"""Checks of the runner's crash reading (kit.py, "Crashes"): a test copy's crash file and macOS's crash report each
become the row's failure "the app crashed" with the crash's top frames, and a crash leaves no Problem Reporter window
unnoticed. Run with `python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_crash.py`; nothing here
launches, signals or crashes anything.
"""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import time
import types
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

import kit

# A crash file as Sources/FabricCrashFile writes it (the image paths name no file here, so the frames keep the names
# `backtrace_symbols_fd` gave them).
CRASH_FILE = """fabric test crash: SIGTRAP (signal 5) in the app role, pid 4242, fault address 0x0000000104ea9160
crashed at:
0   libswiftCore.dylib                  0x0000000191b8bd0c $ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_SSAHSus6UInt32VtF + 144
stack:
0   Fabric                              0x0000000104ea8a54 handleCrash + 56
1   libsystem_platform.dylib            0x0000000196976144 _sigtramp + 56
2   Fabric                              0x0000000104ea9158 $s10FabricCore11CrashPointsO4trap2atSnSS_tFZ + 32
3   Fabric                              0x0000000104ea91e8 $s10FabricCore10CrashPointV10debugReach33_0123456789abcdef0123456789abcdefLLAA0bC7OutcomeOyF + 60
4   Fabric                              0x0000000104ea9300 $s10FabricSync13SyncCrashPointsO9afterParseAA0bC0VvgZ + 12
5   dyld                                0x00000001918d8d7c start + 6652
image 0x0000000104ea8000 /nowhere/Fabric.app/Contents/MacOS/Fabric
end of stack
"""


def report(path: Path, header: dict, body: dict, age: float = 0.0) -> Path:
    """Writes a macOS crash report (`.ips`: a JSON header line, then the JSON body) `age` seconds old."""
    path.write_text(json.dumps(header) + "\n" + json.dumps(body))
    stamp = time.time() - age
    os.utime(path, (stamp, stamp))
    return path


def report_body(pid: int, signing: str, symbol: str) -> dict:
    return {"pid": pid, "codeSigningID": signing, "faultingThread": 0,
            "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"},
            "usedImages": [{"name": "libsystem_kernel.dylib"}, {"name": "Fabric"}],
            "threads": [{"frames": [{"imageIndex": 0, "symbol": "__pthread_kill"},
                                    {"imageIndex": 1, "symbol": symbol},
                                    {"imageIndex": 1, "symbol": "AppRole.run()"}]}]}


class Scratch(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-crash-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)


class CrashFile(Scratch):
    """A crash file becomes one crash whose top frames are Fabric's code, not the handler or the Swift runtime's trap."""

    def test_the_crash_file_names_the_signal_the_role_the_process_and_the_planted_frame(self) -> None:
        path = self.base / "crash-app-4242.txt"
        path.write_text(CRASH_FILE)
        crash = kit.read_crash_file(path)
        self.assertIsNotNone(crash)
        self.assertEqual((crash.signal_name, crash.role, crash.pid), ("SIGTRAP", "app", 4242))
        top = crash.top_frames()
        self.assertTrue(top[0].startswith("static CrashPoints.trap(at:)"), top)
        self.assertTrue(top[1].startswith("CrashPoint.debugReach()"), top)
        summary = crash.summary()
        self.assertTrue(summary.startswith("the app crashed: SIGTRAP in the app role (pid 4242); top frames: "
                                           "static CrashPoints.trap(at:) (Fabric) ← "), summary)
        self.assertNotIn("handleCrash", summary)
        self.assertNotIn("_assertionFailure", summary)

    def test_the_faulting_frame_the_stack_repeats_counts_once(self) -> None:
        path = self.base / "crash-app-5.txt"
        path.write_text("""fabric test crash: SIGTRAP (signal 5) in the app role, pid 5, fault address 0x0000000100000100
crashed at:
0   Fabric                              0x0000000100000100 fabric_crash_file_trap + 116
stack:
0   Fabric                              0x0000000100000900 handleCrash + 56
1   libsystem_platform.dylib            0x0000000196976144 _sigtramp + 56
2   Fabric                              0x0000000100000100 fabric_crash_file_trap + 116
3   Fabric                              0x0000000100000200 $s10FabricCore11CrashPointsO4trap2ats5NeverOSS_tFZ + 40
end of stack
""")
        crash = kit.read_crash_file(path)
        self.assertEqual([symbol for _, symbol in crash.frames].count("fabric_crash_file_trap"), 1)
        self.assertEqual(crash.top_frames(2), ["fabric_crash_file_trap (Fabric)", "static CrashPoints.trap(at:) (Fabric)"])

    def test_a_file_without_an_account_is_no_crash(self) -> None:
        path = self.base / "crash-app-1.txt"
        path.write_text("half a line")
        self.assertIsNone(kit.read_crash_file(path))


class SystemReports(Scratch):
    """macOS's reports count for the row's identity only, from the row's start, the agent's by its signing identifier."""

    def test_reports_of_the_rows_identity_since_it_began_are_crashes(self) -> None:
        start = datetime.now() - timedelta(seconds=30)
        report(self.base / "Fabric-1.ips", {"bundleID": "app.fabric.mac.acceptance.7"},
               report_body(11, "app.fabric.mac.acceptance.7", "RowView.layout()"))
        report(self.base / "Fabric-2.ips", {"app_name": "Fabric"},
               report_body(12, "app.fabric.mac.acceptance.7", "AgentRole.run()"))
        report(self.base / "Fabric-3.ips", {"bundleID": "app.fabric.mac.acceptance.8"},
               report_body(13, "app.fabric.mac.acceptance.8", "Other.copy()"))
        report(self.base / "Fabric-4.ips", {"bundleID": "app.fabric.mac.acceptance.7"},
               report_body(14, "app.fabric.mac.acceptance.7", "Earlier.row()"), age=600)
        found = kit.system_crash_reports(start, ["app.fabric.mac.acceptance.7"], self.base)
        self.assertEqual([(c.pid, c.role, c.signal_name) for c in found], [(11, "app", "SIGSEGV"), (12, "agent", "SIGSEGV")])
        self.assertEqual(found[0].top_frames(1), ["RowView.layout() (Fabric)"])
        self.assertTrue(found[0].summary().startswith("the app crashed: SIGSEGV in the app role (pid 11); top frames: "
                                                      "RowView.layout() (Fabric) ← AppRole.run() (Fabric) (macOS crash report "))


class RowCrashes(Scratch):
    """A row's crashes: the crash files of every data root of the row, then macOS's reports for a death they leave
    unexplained, waited for only when the row did not pass."""

    def row(self) -> kit.Row:
        row = kit.Row.__new__(kit.Row)
        row.folder = self.base / "R1"
        (row.folder / "root").mkdir(parents=True)
        (row.folder / "root2").mkdir()
        row.identity = "app.fabric.mac.acceptance.7"
        row.wall_start = datetime.now() - timedelta(seconds=5)
        row.apps = []
        return row

    def test_crash_files_in_every_root_are_read(self) -> None:
        row = self.row()
        (row.folder / "root" / "crash-app-4242.txt").write_text(CRASH_FILE)
        (row.folder / "root2" / "crash-agent-77.txt").write_text(CRASH_FILE.replace("app role, pid 4242", "agent role, pid 77"))
        (row.folder / "root" / "notes.txt").write_text("fabric test crash: not a crash file's name")
        with mock.patch.object(kit, "system_crash_reports", return_value=[]):
            found = row.crashes(passed=False)
        self.assertEqual([(c.role, c.pid) for c in found], [("app", 4242), ("agent", 77)])

    def test_a_dead_app_without_a_crash_file_waits_for_macos_s_report_only_when_the_row_did_not_pass(self) -> None:
        row = self.row()
        row.apps = [types.SimpleNamespace(pid=999999)]
        late = kit.Crash("macOS crash report", "app", 999999, "SIGSEGV", [("Fabric", "RowView.layout()")], self.base / "r.ips")
        answers = [[], [], [late]]
        with mock.patch.object(kit, "system_crash_reports", side_effect=lambda *_: answers.pop(0) if answers else []), \
                mock.patch.object(kit, "alive", return_value=False), mock.patch.object(kit.time, "sleep"):
            self.assertEqual(row.crashes(passed=False), [late])
        with mock.patch.object(kit, "system_crash_reports", return_value=[]) as looked, \
                mock.patch.object(kit, "alive", return_value=False):
            self.assertEqual(row.crashes(passed=True), [])
        self.assertEqual(looked.call_count, 1)


class ProblemReporter(unittest.TestCase):
    """Only a Problem Reporter window that was not on screen before the row counts as the row's."""

    def test_only_new_problem_reporter_windows_are_reported(self) -> None:
        old = {"owner": "Problem Reporter", "number": 10, "pid": 5, "titles": ["Problem Report for Fabric Dev"]}
        new = {"owner": "Problem Reporter", "number": 11, "pid": 5, "titles": ["Problem Report for Fabric Tests"]}
        other = {"owner": "Finder", "number": 12, "pid": 6, "titles": []}
        with mock.patch.object(kit, "windows", return_value=[old, other]):
            before = kit.problem_reporter_windows()
            self.assertEqual(before, [old])
            self.assertEqual(kit.new_problem_reporter_windows(before, 0), [])
        with mock.patch.object(kit, "windows", return_value=[old, new, other]):
            self.assertEqual(kit.new_problem_reporter_windows(before, 0), [new])
        with mock.patch.object(kit, "windows", side_effect=kit.SetupError("no driver")):
            self.assertEqual(kit.problem_reporter_windows(), [])


class PlantedCrash(unittest.TestCase):
    """A run with a planted crash gives every launch the trap rule, and only then."""

    def test_the_planted_crash_is_in_every_launch_environment_only_when_asked(self) -> None:
        row = kit.Row.__new__(kit.Row)
        row.root = Path("/private/tmp/fabric-acceptance/7/R1/root")
        row.keychain_run = "acceptance-7"
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent", launchd=None)
        with mock.patch.object(kit, "PLANTED_CRASH", None):
            self.assertNotIn("FABRIC_CRASH_POINTS", row.launch_environment("timer", kit.DEFAULT_ATTENTION, False))
        with mock.patch.object(kit, "PLANTED_CRASH", "sync.afterParse"):
            self.assertEqual(row.launch_environment("timer", kit.DEFAULT_ATTENTION, False)["FABRIC_CRASH_POINTS"], "sync.afterParse=trap")


if __name__ == "__main__":
    unittest.main()
