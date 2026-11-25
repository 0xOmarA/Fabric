"""Test that the first-assertion watcher never holds a suite's run directory open in its own process."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import admission_assertions
from admission_assertions import FirstAssertion


CANDIDATE = "c" * 40
# What this process opened or listed while a test listens: scripts/test.sh ends every process that holds its run
# directory open when the suite ends, so anything recorded under a run directory here is the stage being ended.
TOUCHED = []
LISTENING = []
# The audit events that open a file or list a folder; each carries the path as its first argument.
WATCHED_EVENTS = frozenset(("os.scandir", "os.listdir", "open"))


def audit(event, arguments):
    if LISTENING and event in WATCHED_EVENTS and arguments and isinstance(arguments[0], (str, bytes)):
        TOUCHED.append(os.fsdecode(arguments[0]))


sys.addaudithook(audit)


class WatcherTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name).resolve()
        self.repo, self.checkout, self.out = root / "repo", root / "checkout", root / "out"
        self.jobs = self.repo / ".tools/testq/state/jobs"
        self.run = self.checkout / ".tools/run/20261124-120000-4242"
        for folder in (self.jobs, self.run / "shard-1", self.out):
            folder.mkdir(parents=True)
        self.started = time.time() - 60
        self.jobs.joinpath("1124-120000-abcd.json").write_text(json.dumps({
            "child_pid": 4242, "cwd": str(self.checkout), "started": self.started + 30,
            "label": f"admission {CANDIDATE}: integration"}))
        self.stream = self.run / "shard-1/events-integration.jsonl"
        self.stream.write_text(self.failure("Suite/first()", "first failed", self.started + 40)
                               + self.failure("Suite/second()", "second failed", self.started + 41))

    @staticmethod
    def failure(test, message, at):
        return json.dumps({"kind": "event", "payload": {
            "kind": "issueRecorded", "testID": f"Module.{test}/File.swift:3:5", "instant": {"since1970": at},
            "issue": {"isFailure": True, "sourceLocation": {"fileID": "Module/File.swift", "line": 3}},
            "messages": [{"symbol": "fail", "text": message}]}}) + "\n"

    def watcher(self):
        watcher = FirstAssertion(self.repo, self.checkout, CANDIDATE, self.out)
        watcher.started = self.started
        return watcher

    def finding(self):
        return json.loads((self.out / "first-assertion.json").read_text())

    def test_the_watching_process_opens_nothing_inside_a_run_directory(self):
        watcher = self.watcher()
        LISTENING.append(True)
        try:
            found = watcher.scan()
        finally:
            LISTENING.clear()
        inside = [path for path in TOUCHED if Path(path).resolve().is_relative_to(self.run)]
        TOUCHED.clear()

        self.assertTrue(found)
        self.assertEqual(self.finding()["test"], "Module.Suite/first()")
        self.assertEqual(self.finding()["job"], "1124-120000-abcd")
        self.assertEqual(inside, [])

    def test_a_reader_that_was_ended_costs_one_look_and_nothing_else(self):
        watcher = self.watcher()
        ended = subprocess.CompletedProcess((), -15, "", "")

        with patch.object(admission_assertions.subprocess, "run", return_value=ended):
            first_look = watcher.scan()
        nothing_written = not (self.out / "first-assertion.json").exists()
        second_look = watcher.scan()

        self.assertFalse(first_look)
        self.assertTrue(nothing_written)
        self.assertTrue(second_look)
        self.assertEqual(self.finding()["message"], "first failed")

    def test_the_next_reader_starts_behind_the_lines_already_read(self):
        watcher = self.watcher()
        watcher.each_job = True
        watcher.scan()
        behind_first = watcher.offsets[str(self.stream)]
        watcher.reported_jobs.clear()
        (self.out / "first-assertion-1124-120000-abcd.json").unlink()

        watcher.scan()

        self.assertEqual(behind_first, len(self.failure("Suite/first()", "first failed", self.started + 40)))
        later = json.loads((self.out / "first-assertion-1124-120000-abcd.json").read_text())
        self.assertEqual(later["test"], "Module.Suite/second()")
        self.assertEqual(watcher.offsets[str(self.stream)], self.stream.stat().st_size)


if __name__ == "__main__":
    unittest.main()
