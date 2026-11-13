"""The runner's one outside driver process (`kit.DriverServer`, `kit.drive`): calls go to one process for the whole
run, so macOS checks its Accessibility trust once, not once per call. A stand-in plays `axdrive serve` (one JSON
request per line, one answer per line), so no real driver is built or started: it answers with its own pid and the
settings it was given, hangs on "hang" and ends on "end".

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_driver.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

STAND_IN = """#!/usr/bin/python3 -I
import json, os, sys, time
assert sys.argv[1:] == ["serve"], sys.argv
for line in sys.stdin:
    request = json.loads(line)
    command = request["argv"][0]
    if command == "hang":
        time.sleep(600)
    if command == "end":
        sys.exit(0)
    out = json.dumps({"pid": os.getpid(), "argv": request["argv"], "env": request["env"]})
    print(json.dumps({"status": 3 if command == "fail" else 0, "out": out + "\\n", "err": "no match\\n" if command == "fail" else ""}), flush=True)
"""


class Server(unittest.TestCase):
    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-driver-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, self.base, True)
        stand_in = self.base / "axdrive"
        stand_in.write_text(STAND_IN)
        stand_in.chmod(0o755)
        self.server = kit.DriverServer()
        self.addCleanup(self.server.stop)
        for patch in (mock.patch.object(kit, "AXDRIVE", stand_in), mock.patch.object(kit, "DRIVER", self.server),
                      mock.patch.dict(os.environ, {"FABRIC_DRIVER_SPAWN": ""})):
            patch.start()
            self.addCleanup(patch.stop)

    def answer(self, result: subprocess.CompletedProcess) -> dict:
        import json
        return json.loads(result.stdout)

    def test_every_call_goes_to_one_process_with_its_own_settings(self) -> None:
        first = self.answer(kit.drive(["tree", "42", "60"]))
        second = self.answer(kit.drive(["find", "42", "role=AXButton"], {"AXDRIVE_TIMEOUT": "1"}))
        failed = kit.drive(["fail", "42"])
        self.assertEqual(first["pid"], second["pid"])
        self.assertEqual((first["argv"], first["env"]), (["tree", "42", "60"], {}))
        self.assertEqual((second["argv"], second["env"]), (["find", "42", "role=AXButton"], {"AXDRIVE_TIMEOUT": "1"}))
        self.assertEqual((failed.returncode, failed.stderr), (3, "no match\n"))
        with self.assertRaises(kit.SetupError):
            kit.drive(["fail", "42"], check=True)

    def test_a_call_that_hangs_ends_the_process_and_the_next_call_starts_another(self) -> None:
        before = self.answer(kit.drive(["tree", "42"]))["pid"]
        started = time.monotonic()
        with self.assertRaises(subprocess.TimeoutExpired):
            kit.drive(["hang", "42"], timeout=0.5)
        self.assertLess(time.monotonic() - started, 10)
        self.assertNotEqual(self.answer(kit.drive(["tree", "42"]))["pid"], before)

    def test_a_process_that_ends_during_a_call_answers_70_and_the_next_call_starts_another(self) -> None:
        before = self.answer(kit.drive(["tree", "42"]))["pid"]
        ended = kit.drive(["end"])
        self.assertEqual(ended.returncode, 70)
        self.assertIn("ended", ended.stderr)
        self.assertNotEqual(self.answer(kit.drive(["tree", "42"]))["pid"], before)

    def test_a_process_that_ended_between_calls_is_replaced(self) -> None:
        before = self.answer(kit.drive(["tree", "42"]))["pid"]
        process = self.server.process
        assert process is not None
        process.kill()
        process.wait(10)
        self.assertNotEqual(self.answer(kit.drive(["tree", "42"]))["pid"], before)

    def test_stop_ends_the_process(self) -> None:
        kit.drive(["tree", "42"])
        process = self.server.process
        self.server.stop()
        self.assertIsNotNone(process)
        self.assertIsNotNone(process.poll())
        self.assertIsNone(self.server.process)

    def test_with_spawn_set_every_call_is_a_process_of_its_own(self) -> None:
        ran = []
        with mock.patch.dict(os.environ, {"FABRIC_DRIVER_SPAWN": "1"}), \
                mock.patch.object(kit, "run", lambda command, **options: ran.append((command, options.get("env"))) or
                                  subprocess.CompletedProcess(command, 0, "", "")):
            kit.drive(["tree", "42"], {"AXDRIVE_TIMEOUT": "1"})
        self.assertEqual(ran[0][0], [str(kit.AXDRIVE), "tree", "42"])
        self.assertEqual(ran[0][1]["AXDRIVE_TIMEOUT"], "1")
        self.assertIsNone(self.server.process)


if __name__ == "__main__":
    unittest.main()
