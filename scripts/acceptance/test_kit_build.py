"""The driver's build (kit.build_driver) when runs of one checkout start together: one compiles, the others wait for it,
and the binary appears only whole. On 2026-11-13 two runs compiled into the same file at once and one executed a
half-written binary. The compiler is replaced here by one that writes half its output and waits for the check.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_build.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

WHOLE = b"#!/bin/sh\necho driver\n" + b"#" * 4000 + b"\n"


class DriverBuild(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = Path(tempfile.mkdtemp(prefix="kit-build-"))
        self.source = self.folder / "axdrive.swift"
        self.binary = self.folder / "bin" / "axdrive"
        self.compiles = 0
        self.lock = threading.Lock()
        self.half_written, self.go_on = threading.Event(), threading.Event()
        for patch in (mock.patch.object(kit, "AXDRIVE", self.binary), mock.patch.object(kit, "AXDRIVE_SOURCE", self.source),
                      mock.patch.object(kit, "run", self.compile)):
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self) -> None:
        shutil.rmtree(self.folder, ignore_errors=True)

    def compile(self, command, **_: object) -> subprocess.CompletedProcess:
        """Writes the output named after -o in two halves and, after the first, waits until the test lets it go on."""
        with self.lock:
            self.compiles += 1
        output = Path(command[command.index("-o") + 1])
        with open(output, "wb") as handle:
            handle.write(WHOLE[:len(WHOLE) // 2])
            handle.flush()
            self.half_written.set()
            self.go_on.wait(10)
            handle.write(WHOLE[len(WHOLE) // 2:])
        return subprocess.CompletedProcess(command, 0, "", "")

    def test_two_builds_at_once_compile_once_and_never_show_a_partial_binary(self) -> None:
        self.source.write_text("// driver\n")
        builds = [threading.Thread(target=kit.build_driver) for _ in range(3)]
        for build in builds:
            build.start()
        self.assertTrue(self.half_written.wait(10))
        partial_in_place = self.binary.exists()
        with self.lock:
            compiles_meanwhile = self.compiles
        waiting = sum(1 for build in builds if build.is_alive())
        self.go_on.set()
        for build in builds:
            build.join(10)
        self.assertFalse(partial_in_place, "the binary existed while the compiler had written half of it")
        self.assertEqual(compiles_meanwhile, 1)
        self.assertEqual(waiting, 3)
        self.assertEqual(self.compiles, 1)
        self.assertEqual(self.binary.read_bytes(), WHOLE)
        self.assertEqual([p.name for p in self.binary.parent.iterdir() if p.name.endswith(".partial")], [])

    def test_a_fresh_binary_is_not_compiled_again(self) -> None:
        self.go_on.set()
        self.source.write_text("// driver\n")
        kit.build_driver()
        later = time.time() + 5
        os.utime(self.binary, (later, later))
        kit.build_driver()
        self.assertEqual(self.compiles, 1)

    def test_a_newer_source_is_compiled(self) -> None:
        self.go_on.set()
        self.source.write_text("// driver\n")
        kit.build_driver()
        later = time.time() + 5
        os.utime(self.source, (later, later))
        kit.build_driver()
        self.assertEqual(self.compiles, 2)


if __name__ == "__main__":
    unittest.main()
