"""A run that ends without finishing leaves no agent job loaded: SIGTERM, SIGHUP and SIGINT run the clean-up
(`kit.install_stop_signals`), and for SIGKILL or a crash the instance's guard boots the job out (`kit.InstanceGuard`).

A child process plays the runner: it takes an instance under a root of the test's own, with a number above every real
instance (so its label is no real run's), loads a `/bin/sleep` job under that instance's label as a row's agent would
be, and waits. The test ends it as the machine limiter or a crash would, and asks launchd whether the label is still
loaded. Every job a check loads is booted out at the end whatever happens. Nothing here signals a process the test did
not start.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_guard.py
"""

from __future__ import annotations

import os
import plistlib
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

HERE = Path(__file__).resolve().parent
# The runner the child plays: an instance taken, a job loaded under its label, then a wait it leaves only on a signal.
RUNNER = r"""
import plistlib, subprocess, sys, time
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import kit
kit.SCRATCH = Path(sys.argv[2])
kit.MAX_INSTANCE = 99999
kit.install_stop_signals()
instance = kit.Instance(int(sys.argv[3]))
try:
    instance.acquire()
    job = instance.folder / "job.plist"
    with open(job, "wb") as handle:
        plistlib.dump({"Label": instance.label, "ProgramArguments": ["/bin/sleep", "600"], "RunAtLoad": True}, handle)
    subprocess.run(["/bin/launchctl", "bootstrap", kit.domain(), str(job)], check=True)
    guard = instance.guard.process.pid if instance.guard and instance.guard.process else 0
    print(f"ready {guard}", flush=True)
    while True:
        time.sleep(0.1)
except KeyboardInterrupt:
    pass
finally:
    instance.release(keep=False)
"""
# How long a check waits for the job to be gone after the runner ends: what the lead asked of a killed run.
GONE_WITHIN = 2.0


def loaded(label: str) -> bool:
    return subprocess.run(["/bin/launchctl", "print", f"{kit.domain()}/{label}"], capture_output=True).returncode == 0


def process_exists(pid: int) -> bool:
    """Whether `pid` runs: an ended child its parent has not collected yet (a zombie) does not."""
    state = subprocess.run(["/bin/ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


class Guard(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-guard-", dir="/private/tmp")))
        self.root = self.base / "fa"
        self.number = 90000 + os.getpid() % 9000
        self.label = f"app.fabric.acceptance.{self.number}.agent"
        self.script = self.base / "runner.py"
        self.script.write_text(RUNNER)
        self.addCleanup(shutil.rmtree, self.base, True)
        self.addCleanup(lambda: subprocess.run(["/bin/launchctl", "bootout", f"{kit.domain()}/{self.label}"],
                                               capture_output=True))

    def runner(self) -> tuple:
        """A child runner with its job loaded, and its guard's pid."""
        process = subprocess.Popen(["/usr/bin/python3", "-I", "-B", str(self.script), str(HERE), str(self.root),
                                    str(self.number)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        self.addCleanup(lambda: (process.poll() is None and process.kill(), process.wait(10)))
        assert process.stdout is not None
        readable, _, _ = select.select([process.stdout], [], [], 60)
        line = process.stdout.readline().decode() if readable else ""
        self.assertTrue(line.startswith("ready "), f"the runner did not get ready: {line!r}")
        self.assertTrue(loaded(self.label))
        return process, int(line.split()[1])

    def gone_within(self, seconds: float) -> bool:
        deadline = time.monotonic() + seconds
        while loaded(self.label):
            if time.monotonic() > deadline:
                return False
            time.sleep(0.1)
        return True

    def test_a_runner_ended_by_sigterm_cleans_up_and_leaves_no_loaded_job(self) -> None:
        process, _ = self.runner()
        process.terminate()
        self.assertTrue(self.gone_within(GONE_WITHIN), "the job was still loaded 2 s after SIGTERM")
        self.assertEqual(process.wait(10), 0)

    def test_a_runner_ended_by_sighup_cleans_up_and_leaves_no_loaded_job(self) -> None:
        process, _ = self.runner()
        process.send_signal(signal.SIGHUP)
        self.assertTrue(self.gone_within(GONE_WITHIN), "the job was still loaded 2 s after SIGHUP")
        self.assertEqual(process.wait(10), 0)

    def test_a_killed_runner_s_guard_boots_out_its_job_and_ends(self) -> None:
        process, guard = self.runner()
        process.kill()
        process.wait(10)
        self.assertTrue(self.gone_within(GONE_WITHIN), "the job was still loaded 2 s after SIGKILL")
        deadline = time.monotonic() + GONE_WITHIN
        while process_exists(guard) and time.monotonic() < deadline:
            time.sleep(0.1)
        self.assertFalse(process_exists(guard), "the guard still ran after booting the job out")

    def test_a_guard_whose_instance_is_taken_again_exits_and_leaves_the_job(self) -> None:
        process, guard = self.runner()
        (self.root / f"{self.number}.guard").write_text("the next run's token")
        deadline = time.monotonic() + GONE_WITHIN
        while process_exists(guard) and time.monotonic() < deadline:
            time.sleep(0.1)
        self.assertFalse(process_exists(guard), "the guard did not exit when its token changed")
        process.kill()
        process.wait(10)
        time.sleep(1.0)
        self.assertTrue(loaded(self.label), "a guard whose token changed acted anyway")

    def test_a_label_that_is_not_an_instance_s_is_never_guarded(self) -> None:
        instance = kit.Instance(7)
        for label in ("app.fabric.mac.agent", "app.fabric.acceptance.7.agent; true", "app.fabric.acceptance..agent", ""):
            instance.label = label
            with self.assertRaises(kit.SetupError):
                kit.InstanceGuard(instance).start()


class StopSignals(unittest.TestCase):
    def test_the_first_stop_signal_interrupts_and_later_ones_are_ignored(self) -> None:
        # In a child, so that a missing handler ends the child, not this test process.
        probe = (
            "import signal, sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import kit\n"
            "kit.install_stop_signals()\n"
            "try:\n"
            "    signal.raise_signal(signal.SIGTERM)\n"
            "    print('not interrupted')\n"
            "except KeyboardInterrupt:\n"
            "    print('interrupted', *[signal.getsignal(s) == signal.SIG_IGN for s in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)])\n"
        )
        result = subprocess.run(["/usr/bin/python3", "-I", "-B", "-c", probe, str(HERE)], capture_output=True, text=True,
                                timeout=60, stdin=subprocess.DEVNULL)
        self.assertEqual((result.returncode, result.stdout.strip()), (0, "interrupted True True True"), result.stderr)


if __name__ == "__main__":
    unittest.main()
