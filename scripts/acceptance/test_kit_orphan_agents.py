"""A run never leaves an agent job behind: `Instance.release` boots its job out also with `--keep`, and a runner's start
boots out the agent job of every other instance whose lock no live runner holds (`kit.sweep_orphan_agents`), by its
launchd label only, and only a label that is exactly an instance's agent label: never the owner's `app.fabric.mac`
jobs, never a label that only looks like one.

Stand-ins only: `kit.run` answers `launchctl list` from a list the test writes and records every command instead of
running it; the instance locks live in a folder of the test's own, and the test holds one of them itself as a live
runner would. Nothing is loaded, booted out or signalled.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_orphan_agents.py
"""

from __future__ import annotations

import fcntl
import os
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from typing import Any, List
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

LISTED = [
    "app.fabric.acceptance.7.agent",          # no live runner: booted out
    "app.fabric.acceptance.8.agent",          # its lock is held: left alone
    "app.fabric.acceptance.3.agent",          # this runner's own instance: left to its own sweep
    "app.fabric.mac.agent",                   # the owner's
    "app.fabric.mac.dev.agent",               # the owner's development copy
    "app.fabric.acceptance.9.agent.extra",    # only looks like one
    "xapp.fabric.acceptance.10.agent",        # only looks like one
    "app.fabric.acceptance.agent",            # no number
    "app.fabric.acceptance.11.agentx",        # only looks like one
    "com.apple.Finder",
]


class OrphanAgents(unittest.TestCase):
    def setUp(self) -> None:
        self.scratch = Path(tempfile.mkdtemp(prefix="kit-orphans-"))
        self.ran: List[List[str]] = []
        held = os.open(self.scratch / "8.lock", os.O_RDWR | os.O_CREAT, 0o644)
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.addCleanup(os.close, held)

    def run_stub(self, argv: List[str], check: bool = True, **_: Any) -> subprocess.CompletedProcess:
        self.ran.append([str(a) for a in argv])
        if argv[1:] == ["list"]:
            listing = "PID\tStatus\tLabel\n" + "".join(f"123\t0\t{label}\n" for label in LISTED)
            return subprocess.CompletedProcess(argv, 0, listing, "")
        return subprocess.CompletedProcess(argv, 0, "", "")

    def booted(self) -> List[str]:
        return [argv[2].rsplit("/", 1)[-1] for argv in self.ran if argv[1:2] == ["bootout"]]

    def test_only_the_agent_job_of_an_instance_no_runner_holds_is_booted_out(self) -> None:
        with mock.patch.object(kit, "run", self.run_stub), mock.patch.object(kit, "SCRATCH", self.scratch), \
                mock.patch.object(kit, "RUNNERS_SCRATCH", self.scratch):
            swept = kit.sweep_orphan_agents(3)
        self.assertEqual(swept, ["app.fabric.acceptance.7.agent"])
        self.assertEqual(self.booted(), ["app.fabric.acceptance.7.agent"])

    def test_a_runner_on_a_folder_of_its_own_sweeps_nothing(self) -> None:
        # A test's runner (test_kit_guard) moves SCRATCH to a folder of its own, where every instance's lock is free,
        # while the labels it would read are this Mac's: on 2026-11-17 it booted out a lead's run's agent of instance 9.
        with mock.patch.object(kit, "run", self.run_stub), mock.patch.object(kit, "SCRATCH", self.scratch):
            swept = kit.sweep_orphan_agents(3)
        self.assertEqual(swept, [])
        self.assertEqual(self.ran, [])

    def test_the_label_pattern_is_exactly_an_instance_agent(self) -> None:
        for label in LISTED[3:]:
            self.assertIsNone(kit.INSTANCE_LABEL.fullmatch(label), label)
        self.assertIsNotNone(kit.INSTANCE_LABEL.fullmatch("app.fabric.acceptance.7.agent"))

    def test_a_kept_run_still_boots_its_agent_job_out(self) -> None:
        instance = kit.Instance(5)
        instance._lock = os.open(self.scratch / "5.lock", os.O_RDWR | os.O_CREAT, 0o644)  # taken, as a run's is
        swept: List[bool] = []
        with mock.patch.object(kit, "run", self.run_stub), mock.patch.object(kit, "DRIVER", types.SimpleNamespace(stop=lambda: None)), \
                mock.patch.object(kit.Instance, "sweep", lambda self: swept.append(True)):
            instance.release(keep=True)
        self.assertEqual(self.booted(), ["app.fabric.acceptance.5.agent"])
        self.assertEqual(swept, [])


if __name__ == "__main__":
    unittest.main()
