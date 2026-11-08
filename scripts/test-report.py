#!/usr/bin/env python3
"""Per-test outcomes of a scripts/test.sh run, read from Swift Testing's event streams (ES 1.13.6, docs/TESTING.md).

scripts/test.sh hands every `swift test` call a stream path (`--event-stream-output-path`) and an xUnit path, and
lists each call in a manifest, one tab-separated line per call:

    <label> <TAB> <exit status> <TAB> <stream path> <TAB> <seconds the call took> <TAB> <xUnit path>
        [<TAB> <hang path> [<TAB> <seconds into the run the call started at>]]

This script reads every stream, pairs each test's and each parameterized case's started and ended events by test ID,
iteration and case ID, and derives one outcome per test: passed, failed, skipped or unfinished. It writes the JSON
report (--json), build/test-report.md (--markdown) and build/test-work-items.json (--work-items), and exits 1 when the
run fails, 0 when it passes and 2 when its own inputs are unusable.

The optional sixth field names the file the runner's no-progress watchdog writes when it stops the call (run-17
package E-WATCHDOG, docs/TESTING.md section 2, Waiting): no test ended for the watchdog's interval, so it saved the
test processes' own streams into the call's stream path, stopped swift test and every process under it, and wrote
the file (JSON: `intervalSeconds`, `stoppedWith`, `processes`, `journal`). The journal is the pending-wait registry
the test processes appended to (FabricTestHarness `PendingWaits`, one JSON line per wait that began, `wait`, and
per wait that ended, `done`, each with its `process`). Every unfinished test of a stopped call is a hang work item
that lists the waits still pending for it; waits of no unfinished test are listed with the call. A hang is never an
outcome, so it never reaches a FLAKY verdict, and nothing retries.

The optional seventh field says when the call started, so a suite's total in the report is the time its calls took
together: calls that ran at once (the unit suite's bundles, run-17 package E-RUNNER-FINAL) count their common time
once, calls that ran one after another add up. A call without it counts as run on its own.

A run fails on:
  - a failed test (an issue that counts as a failure, recorded in any of its iterations or cases);
  - an issue that counts as a failure recorded outside any test (with no test ID, or against a suite);
  - a missing stream, an unreadable line, a stream without a run, or fewer ended than started events (a test, case or
    run that started and never ended: the test process crashed or was killed);
  - a call the no-progress watchdog stopped (a hang);
  - a discovered test whose ID is listed in scripts/test-verdicts.txt, whatever the line's state;
  - a `swift test` call that exited non-zero, or whose xUnit report names more failed tests than its stream;
  - in `cost` mode only: a test or case whose own duration is over its class ceiling (scripts/test-classes.txt), or a
    measured test that no row of that file classifies.

Durations of a `run` (the suites run in parallel) include the time each test waited for the others: they are written
to the report as queue-inclusive and never fail the run. `cost` runs each suite serially (`--no-parallel`), so a test's
own duration is measured: one over its class target becomes a slow work item, one over its ceiling also fails the run.

With --history (run-17 package E-HISTORY, docs/TESTING.md section 4), every finished iteration of every test (every
case of a parameterized test whose stream carries case IDs) is recorded as passed or failed in the history database,
keyed by the tree hash of the code under test (--tree, which scripts/test.sh computes). Unfinished tests are recorded
apart as hang items and the slow work items of a `cost` run as slow items: neither is an outcome. A test that this run
recorded and whose history on this tree now holds both a passed and a failed outcome of one case and suite variant
(the label without `cost-`, a unit bundle's `unit-<Bundle>` as `unit`, so each locale is its own) is FLAKY: the run fails, and a verdict row is written with its
attribution, `develop` when the tree is the tree of a first-parent develop commit (--develop-commit names it) or the
history of the merge base's tree (--base-tree) already holds the same flip, `branch` otherwise. Nothing here writes a tracked file:
the flake intake copies develop verdicts into scripts/test-verdicts.txt in the change that deletes the test.

`--mode admit` judges an admission run (`scripts/test.sh admit`, docs/TESTING.md section 5) with the plan of
scripts/affected.py --admit (--admission): its calls are labelled `admit-parallel-` and `admit-serial-` before the
suite. The parallel pass runs every selected suite once at its normal width (`unit` a call per bundle); the serial pass
runs only the plan's new tests once more, one at a time. Nothing repeats a test: no flaky test may exist, and
determinism comes by construction (injected clocks the test moves, no real network, deterministic rigs), from lint
(real-time waits and polling) and from the outcome history above, never from running a test again. Every reason a run
fails refuses admission; on top, the plan's refused suites, a planned suite's pass that made no call of it or that
scripts/test.sh failed (--failed-pass PASS SUITE, once per failed pass), a test of a changed file that the parallel pass did not run
or ran skipped, a new test that the serial pass did not run or ran skipped, a new test whose own duration in the serial
pass (each case's, for a parameterized test whose cases carry IDs) is over its class target, and a test whose outcomes
differ between the passes. The calls of one suite variant are judged together, so a test is found in whichever bundle
holds it. A skip is no refusal for a test whose function or enclosing type scripts/allow/L21.txt lists for its file (an
opt-in test, a child-process entry, a generator the owner runs by hand): skipped in every pass of a suite, it is listed
as not run with the allowlist's reason; skipped in one pass and finished in another, it is refused as differing. The
serial pass measures own durations like `cost` (slow work items, a ceiling breach fails); the parallel pass's durations
are never judged. Both passes are recorded in the history, each under its suite's variant, so a pass and a failure of
one test across them is also FLAKY.

`test-report.py query flaky|slow|hang --history DB [--json]` (`scripts/test.sh report ...`) reads the history without
writing it: the verdicts with their attribution and, for a develop verdict, the line the intake copies; the slow items
of `cost` runs; the hang items.
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import sqlite3
import statistics
import sys
import tempfile
import time
import xml.etree.ElementTree as ElementTree

# A function test's ID ends with its source location (`File.swift:line:column`); the report's identity drops it, so a
# test that moves inside its file keeps its identity.
LOCATION_SUFFIX = re.compile(r"/[^/]+:\d+:\d+$")
# The argument list of a function's name (`name(value:)`), which the verdict file's IDs leave out.
ARGUMENT_LIST = re.compile(r"\([^()]*\)$")


class InputError(Exception):
    """A file this script was given cannot be used; the run cannot be judged."""


def identity_of(test_id: str) -> str:
    """The test's ID without its source location: `Module.Suite/name()`."""
    return LOCATION_SUFFIX.sub("", test_id)


def verdict_key_of(identity: str) -> str:
    """The form scripts/test-verdicts.txt lists a test in: `Module.Suite/name`, without the argument list."""
    return ARGUMENT_LIST.sub("", identity)


def looks_like_function(test_id: str) -> bool:
    """Whether an ID that no `test` record described names a function rather than a suite."""
    return LOCATION_SUFFIX.search(test_id) is not None


def read_verdicts(path: str) -> dict[str, str]:
    """The deleted test IDs of scripts/test-verdicts.txt, each with the rest of its line."""
    verdicts: dict[str, str] = {}
    try:
        with open(path, encoding="utf-8") as listing:
            for number, raw in enumerate(listing, start=1):
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                fields = [field.strip() for field in line.split("|")]
                if not fields[0] or len(fields) < 4:
                    raise InputError(f"{path}:{number}: a verdict line holds an ID and three |-separated fields")
                verdicts[fields[0]] = " | ".join(fields[1:])
    except OSError as error:
        raise InputError(f"cannot read the verdict file {path}: {error.strerror}") from error
    return verdicts


class Classes:
    """scripts/test-classes.txt: each test's class, and each class's target and ceiling in seconds."""

    def __init__(self, path: str) -> None:
        self.limits: dict[str, tuple[float, float]] = {}
        self.prefixes: dict[str, str] = {}
        try:
            with open(path, encoding="utf-8") as listing:
                lines = list(enumerate(listing, start=1))
        except OSError as error:
            raise InputError(f"cannot read the class file {path}: {error.strerror}") from error
        for number, raw in lines:
            words = raw.split("#", 1)[0].split()
            if not words:
                continue
            if words[0] == "class" and len(words) == 4:
                try:
                    target, ceiling = float(words[2]), float(words[3])
                except ValueError as error:
                    raise InputError(f"{path}:{number}: a class's target and ceiling are seconds") from error
                if not 0 < target < ceiling:
                    raise InputError(f"{path}:{number}: a class's target must be positive and below its ceiling")
                self.limits[words[1]] = (target, ceiling)
            elif len(words) == 2 and words[0] != "class":
                self.prefixes[words[0]] = words[1]
            else:
                raise InputError(f"{path}:{number}: expected `class <name> <target> <ceiling>` or `<test prefix> <class>`")
        for prefix, name in self.prefixes.items():
            if name not in self.limits:
                raise InputError(f"{path}: {prefix} names the class {name}, which no `class` line defines")

    def class_of(self, identity: str) -> str | None:
        """The class of the longest prefix (a module, or a module and suites) that covers `identity`."""
        best: str | None = None
        for prefix in self.prefixes:
            covers = identity == prefix or (identity.startswith(prefix) and identity[len(prefix)] in "./")
            if covers and (best is None or len(prefix) > len(best)):
                best = prefix
        return None if best is None else self.prefixes[best]


def read_budgets(path: str) -> dict[str, float]:
    """scripts/test-budgets.txt: each suite's, the whole run's and lint's time budget in seconds (reported only)."""
    budgets: dict[str, float] = {}
    try:
        with open(path, encoding="utf-8") as listing:
            for number, raw in enumerate(listing, start=1):
                words = raw.split("#", 1)[0].split()
                if not words:
                    continue
                try:
                    seconds = float(words[1]) if len(words) == 2 else 0.0
                except ValueError:
                    seconds = 0.0
                if seconds <= 0:
                    raise InputError(f"{path}:{number}: expected `<suite, all or lint> <seconds>`")
                budgets[words[0]] = seconds
    except OSError as error:
        raise InputError(f"cannot read the budget file {path}: {error.strerror}") from error
    return budgets


class Pairing:
    """Started and ended events of one test, case or run, and the instants of each pair."""

    def __init__(self) -> None:
        self.starts: list[float] = []
        self.ends: list[float] = []

    def unfinished(self) -> int:
        """How many starts no end answers."""
        return max(0, len(self.starts) - len(self.ends))

    def durations(self) -> list[float]:
        """Each pair's duration, starts and ends taken in order."""
        return [max(0.0, end - start) for start, end in zip(sorted(self.starts), sorted(self.ends))]


class TestRecord:
    """Everything one stream says about one function test."""

    def __init__(self, test_id: str, parameterized: bool, file: str | None) -> None:
        self.test_id = test_id
        self.identity = identity_of(test_id)
        self.parameterized = parameterized
        self.file = file
        # Keyed by iteration (None: the event carried none, as a parameterized test's own events do).
        self.runs: dict[int | None, Pairing] = {}
        # Keyed by (iteration, case ID); the case ID is None when the stream carries none.
        self.cases: dict[tuple[int | None, str | None], Pairing] = {}
        self.case_names: dict[str | None, str] = {}
        self.skipped = False
        self.issues: list[dict] = []

    def outcome(self) -> str:
        """skipped, unfinished, failed or passed. A test the run discovered and never started (the stream of a
        process that died before reaching it) is unfinished, like one that started and never ended."""
        if self.skipped and not self.runs and not self.cases:
            return "skipped"
        if not self.runs and not self.cases:
            return "unfinished"
        if any(pairing.unfinished() for pairing in list(self.runs.values()) + list(self.cases.values())):
            return "unfinished"
        return "failed" if self.issues else "passed"

    def iterations(self) -> int:
        """How many iterations started: the iterations its cases carry (a parameterized test's own events carry
        none) or its own events carry."""
        if self.cases:
            return len({iteration for iteration, _ in self.cases})
        return len(self.runs)

    def failed_iterations(self) -> int:
        """How many iterations recorded a failure."""
        return len({issue["iteration"] for issue in self.issues})

    def seconds(self) -> float | None:
        """The longest duration of the test itself across its iterations."""
        durations = [duration for pairing in self.runs.values() for duration in pairing.durations()]
        return max(durations) if durations else None

    def measured_units(self) -> list[tuple[str, float]]:
        """What `cost` checks against the class limits: each case of a parameterized test whose cases carry IDs,
        otherwise each iteration of the test itself; each with a label naming it."""
        units: list[tuple[str, float]] = []
        if self.parameterized and any(case is not None for _, case in self.cases):
            for (iteration, case), pairing in sorted(self.cases.items(), key=lambda item: str(item[0])):
                for duration in pairing.durations():
                    units.append((f"case {self.case_names.get(case, case)}", duration))
            return units
        for iteration, pairing in sorted(self.runs.items(), key=lambda item: str(item[0])):
            for duration in pairing.durations():
                units.append(("" if iteration in (None, 1) else f"iteration {iteration}", duration))
        return units

    def history_rows(self) -> list[dict]:
        """The outcomes the history records for this test: one per finished iteration, or per finished iteration and
        case when its cases carry IDs, each passed or failed. A skipped or unfinished test records none, so a hang
        never counts as a failure. An issue that names no iteration (or, for a case, no case) fails every row it
        could belong to; a failed test whose issues match no row fails all its rows, so a failure is never lost."""
        if self.outcome() in ("skipped", "unfinished"):
            return []
        rows: list[dict] = []
        if any(case is not None for _, case in self.cases):
            for (iteration, case), pairing in sorted(self.cases.items(), key=lambda item: str(item[0])):
                failed = any(
                    issue["iteration"] in (iteration, None) and issue["case"] in (case, None) for issue in self.issues)
                rows.append(self.history_row(iteration, case, self.case_names.get(case, case or ""), failed, pairing))
        else:
            pairings = self.runs
            if self.cases:
                # A parameterized test's own events carry no iteration; its cases (here without IDs) carry them.
                pairings = {}
                for (iteration, _), pairing in self.cases.items():
                    merged = pairings.setdefault(iteration, Pairing())
                    merged.starts += pairing.starts
                    merged.ends += pairing.ends
            for iteration, pairing in sorted(pairings.items(), key=lambda item: str(item[0])):
                failed = any(issue["iteration"] in (iteration, None) for issue in self.issues)
                rows.append(self.history_row(iteration, None, "", failed, pairing))
        if self.issues and not any(row["outcome"] == "failed" for row in rows):
            for row in rows:
                row["outcome"] = "failed"
        return rows

    def history_row(self, iteration: int | None, case: str | None, name: str, failed: bool, pairing: Pairing) -> dict:
        """One outcome row: its iteration, case (empty without one), outcome and longest duration in milliseconds."""
        durations = pairing.durations()
        return {
            "iteration": iteration, "case": case or "", "caseName": name, "outcome": "failed" if failed else "passed",
            "milliseconds": round(max(durations) * 1000) if durations else None,
        }

    def case_summaries(self) -> list[dict]:
        """One entry per case, with its outcome and longest duration."""
        summaries = []
        for case in sorted({case for _, case in self.cases if case is not None}, key=str):
            pairings = [pairing for (_, other), pairing in self.cases.items() if other == case]
            failed = any(issue["case"] == case for issue in self.issues)
            durations = [duration for pairing in pairings for duration in pairing.durations()]
            if any(pairing.unfinished() for pairing in pairings):
                outcome = "unfinished"
            else:
                outcome = "failed" if failed else "passed"
            summaries.append({
                "case": self.case_names.get(case, case), "outcome": outcome,
                "seconds": max(durations) if durations else None,
            })
        return summaries


class Stream:
    """One `swift test` call: its manifest line and what its stream holds."""

    def __init__(
        self, label: str, status: int, path: str, seconds: float, xunit: str, hang: str | None = None,
        started: float | None = None,
    ) -> None:
        self.label = label
        self.status = status
        self.path = path
        self.seconds = seconds
        # The seconds into the run the call started at, when the manifest says; calls that overlap share their time.
        self.started = started
        self.xunit = xunit
        # Where the watchdog writes its file when it stops the call, and what the file and its journal held.
        self.hang_path = hang
        self.hang: dict | None = None
        self.problems: list[str] = []
        self.tests: dict[str, TestRecord] = {}
        self.suites: dict[str, Pairing] = {}
        self.runs = Pairing()
        self.loose_issues: list[str] = []

    def record(self, test_id: str) -> TestRecord:
        """The record of a function test, made on first sight."""
        if test_id not in self.tests:
            self.tests[test_id] = TestRecord(test_id, parameterized=False, file=None)
        return self.tests[test_id]

    def read(self) -> None:
        """Reads the stream, noting every reason it cannot vouch for the call."""
        self.read_hang()
        if not os.path.isfile(self.path):
            self.problems.append(
                f"no event stream: swift test exited {self.status} without writing {self.path}; "
                "the test process crashed or was killed")
            return
        kinds: dict[str, bool] = {}
        with open(self.path, encoding="utf-8", errors="replace") as stream:
            for number, line in enumerate(stream, start=1):
                if not line.strip():
                    continue
                try:
                    record = json.loads(line)
                    payload = record["payload"]
                    kind = record["kind"]
                except (ValueError, KeyError, TypeError):
                    self.problems.append(f"line {number} of the event stream is not an event-stream record")
                    continue
                if kind == "test":
                    self.describe(payload, kinds)
                elif kind == "event":
                    self.apply(payload, kinds)
        if not self.runs.starts:
            self.problems.append(
                f"the event stream holds no run although swift test exited {self.status}: nothing vouches for its tests")
        if self.runs.unfinished():
            self.problems.append(
                f"{self.runs.unfinished()} of {len(self.runs.starts)} test runs started and never ended "
                "(fewer ended than started events)")
        for suite, pairing in sorted(self.suites.items()):
            if pairing.unfinished():
                self.problems.append(f"the suite {suite} started and never ended")

    def read_hang(self) -> None:
        """The watchdog's file, when it stopped the call: the stop as a problem of the call, and the waits its journal
        still held, in the order they began."""
        if not self.hang_path or not os.path.isfile(self.hang_path):
            return
        try:
            with open(self.hang_path, encoding="utf-8") as listing:
                stop = json.load(listing)
            interval, signal, processes = stop["intervalSeconds"], stop["stoppedWith"], stop["processes"]
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise InputError(f"cannot read the watchdog's file {self.hang_path}: {error}") from error
        self.hang = {
            "intervalSeconds": interval, "stoppedWith": signal, "processes": processes,
            "pendingWaits": pending_waits(stop.get("journal")),
        }
        self.problems.append(
            f"HANG: no test ended for {interval} s, so the watchdog stopped swift test ({processes} processes) with "
            f"{signal}; nothing retries, and every unfinished test is a hang work item with its pending waits")

    def waits_of(self, record: "TestRecord") -> list[str]:
        """What the journal still held for `record` when the watchdog stopped the call."""
        if self.hang is None:
            return []
        return [wait["awaits"] for wait in self.hang["pendingWaits"]
                if wait["test"] is not None and identity_of(wait["test"]) == record.identity]

    def unattributed_waits(self) -> list[dict]:
        """The pending waits of a stopped call that belong to no unfinished test of its stream (a wait outside any
        scoped test, or a test the stream never described)."""
        if self.hang is None:
            return []
        unfinished = {record.identity for record in self.tests.values() if record.outcome() == "unfinished"}
        return [wait for wait in self.hang["pendingWaits"]
                if wait["test"] is None or identity_of(wait["test"]) not in unfinished]

    def describe(self, payload: dict, kinds: dict[str, bool]) -> None:
        """A `test` record: a suite or function the run discovered."""
        test_id = payload.get("id")
        if not isinstance(test_id, str):
            return
        is_function = payload.get("kind") == "function"
        kinds[test_id] = is_function
        if is_function:
            record = self.record(test_id)
            record.parameterized = bool(payload.get("isParameterized"))
            location = payload.get("sourceLocation") or {}
            record.file = location.get("fileID") or record.file

    def apply(self, payload: dict, kinds: dict[str, bool]) -> None:
        """An `event` record."""
        kind = payload.get("kind")
        instant = (payload.get("instant") or {}).get("absolute")
        moment = float(instant) if isinstance(instant, (int, float)) else 0.0
        test_id = payload.get("testID")
        iteration = payload.get("iteration")
        case = (payload.get("_testCase") or {}).get("id")
        if kind == "runStarted":
            self.runs.starts.append(moment)
            return
        if kind == "runEnded":
            self.runs.ends.append(moment)
            return
        if not isinstance(test_id, str):
            if kind == "issueRecorded" and counts_as_failure(payload.get("issue") or {}):
                self.loose_issues.append(issue_text(payload))
            return
        is_function = kinds.get(test_id, looks_like_function(test_id))
        if kind in ("testStarted", "testEnded"):
            if is_function:
                pairing = self.record(test_id).runs.setdefault(iteration, Pairing())
            else:
                pairing = self.suites.setdefault(test_id, Pairing())
            (pairing.starts if kind == "testStarted" else pairing.ends).append(moment)
        elif kind in ("testCaseStarted", "testCaseEnded"):
            record = self.record(test_id)
            record.parameterized = True
            pairing = record.cases.setdefault((iteration, case), Pairing())
            (pairing.starts if kind == "testCaseStarted" else pairing.ends).append(moment)
            name = (payload.get("_testCase") or {}).get("displayName")
            if isinstance(name, str):
                record.case_names[case] = name
        elif kind == "testSkipped":
            if is_function:
                self.record(test_id).skipped = True
        elif kind == "issueRecorded" and counts_as_failure(payload.get("issue") or {}):
            if is_function:
                self.record(test_id).issues.append({"iteration": iteration, "case": case, "text": issue_text(payload)})
            else:
                self.loose_issues.append(f"{test_id}: {issue_text(payload)}")

    def xunit_failures(self) -> int | None:
        """How many test cases the call's Swift Testing xUnit report marks failed; None without a readable report."""
        candidates = [self.xunit[:-4] + "-swift-testing.xml" if self.xunit.endswith(".xml") else self.xunit, self.xunit]
        for candidate in candidates:
            if not os.path.isfile(candidate):
                continue
            try:
                cases = ElementTree.parse(candidate).iter("testcase")
                return sum(1 for case in cases if case.find("failure") is not None or case.find("error") is not None)
            except ElementTree.ParseError:
                return None
        return None


def pending_waits(journal: str | None) -> list[dict]:
    """The waits a pending-wait journal (FabricTestHarness `PendingWaits`) began and never ended, in the order they
    began: each with its `test` (None outside a scoped test), `awaits` and `process`. A line the kill cut short or
    that is not a journal line is skipped; a missing journal holds no waits."""
    if not journal or not os.path.isfile(journal):
        return []
    begun: dict[tuple[int, int], dict] = {}
    with open(journal, encoding="utf-8", errors="replace") as lines:
        for raw in lines:
            try:
                line = json.loads(raw)
                if "wait" in line:
                    begun[(line["process"], line["wait"])] = {
                        "test": line["test"], "awaits": line["awaits"], "process": line["process"]}
                elif "done" in line:
                    begun.pop((line["process"], line["done"]), None)
            except (ValueError, KeyError, TypeError):
                continue
    return list(begun.values())


def counts_as_failure(issue: dict) -> bool:
    """Whether an issue fails its test: Swift Testing's own verdict when the stream carries it, otherwise an issue
    that is neither known nor a warning."""
    if isinstance(issue.get("isFailure"), bool):
        return issue["isFailure"]
    return not issue.get("isKnown", False) and issue.get("severity", "error") != "warning"


def issue_text(payload: dict) -> str:
    """Where the issue was recorded, for the report."""
    location = (payload.get("issue") or {}).get("sourceLocation") or {}
    place = f"{location.get('fileID', '?')}:{location.get('line', '?')}" if location else "an unknown place"
    return f"issue at {place}"


def read_manifest(path: str) -> list[Stream]:
    """The manifest scripts/test.sh wrote, one stream per `swift test` call."""
    streams: list[Stream] = []
    try:
        with open(path, encoding="utf-8") as manifest:
            for number, raw in enumerate(manifest, start=1):
                if not raw.strip():
                    continue
                fields = raw.rstrip("\n").split("\t")
                try:
                    label, status, stream, seconds, xunit, *rest = fields
                    if len(rest) > 2:
                        raise ValueError("too many fields")
                    started = float(rest[1]) if len(rest) == 2 else None
                    streams.append(Stream(
                        label, int(status), stream, float(seconds), xunit, rest[0] if rest else None, started))
                except ValueError as error:
                    raise InputError(
                        f"{path}:{number}: expected label, exit status, stream, seconds, xUnit path, an optional "
                        "watchdog file and an optional start") from error
    except FileNotFoundError:
        return streams
    except OSError as error:
        raise InputError(f"cannot read the manifest {path}: {error.strerror}") from error
    return streams


def busy_seconds(streams: list[Stream]) -> float:
    """The seconds in which at least one of the calls ran: the length of the union of the calls' intervals for those
    whose start the manifest gives, plus the whole length of each call without one, as if it ran on its own."""
    total = sum(stream.seconds for stream in streams if stream.started is None)
    intervals = sorted(
        (stream.started, stream.started + stream.seconds) for stream in streams if stream.started is not None)
    covered_until = None
    for start, end in intervals:
        if covered_until is None or start > covered_until:
            total += end - start
            covered_until = end
        elif end > covered_until:
            total += end - covered_until
            covered_until = end
    return total


def seconds_text(value: float | None) -> str:
    """A duration for the report."""
    return "-" if value is None else f"{value:.3f} s"


class Report:
    """The judgement of one run over all its streams."""

    def __init__(self, arguments: argparse.Namespace) -> None:
        self.mode = arguments.mode
        self.streams = read_manifest(arguments.manifest)
        self.verdicts = read_verdicts(arguments.verdicts)
        self.classes = Classes(arguments.classes)
        self.budgets = read_budgets(arguments.budgets)
        self.run_seconds = arguments.run_seconds
        self.lint_seconds = arguments.lint_seconds
        self.failures: list[str] = []
        self.tests: list[dict] = []
        self.work_items: list[dict] = []
        self.slow: list[dict] = []
        self.listed: list[dict] = []
        # Every judged test with the call it ran in, for the history.
        self.judged: list[tuple[Stream, TestRecord]] = []
        # The verdicts the history reached for this run (FLAKY tests), and what the history knows of the run.
        self.flaky: list[dict] = []
        self.history: dict | None = None
        # An `admit` run's plan (scripts/affected.py --admit) and its outcome.
        self.plan: dict | None = read_plan(arguments.admission) if self.mode == "admit" else None
        # The admission passes scripts/test.sh failed, as (pass, suite) pairs.
        self.failed_passes: set[tuple[str, str]] = set()
        for name, suite in arguments.failed_pass or []:
            if name not in ADMISSION_PASSES:
                raise InputError(f"--failed-pass {name} {suite}: no admission pass is called {name}")
            self.failed_passes.add((name, suite))
        self.admission: dict | None = None

    def judge(self) -> None:
        """Reads every stream and collects every reason the run fails."""
        if not self.streams:
            self.failures.append("the run made no swift test call with an event stream to judge")
        for stream in self.streams:
            stream.read()
            for problem in stream.problems:
                self.failures.append(f"{stream.label}: {problem}")
            if stream.status != 0:
                self.failures.append(f"{stream.label}: swift test exited {stream.status}")
            for issue in stream.loose_issues:
                self.failures.append(f"{stream.label}: an issue outside any test: {issue}")
            failed_in_stream = 0
            for record in sorted(stream.tests.values(), key=lambda item: item.test_id):
                failed_in_stream += self.judge_test(stream, record)
            reported = stream.xunit_failures()
            if reported is not None and reported > failed_in_stream:
                self.failures.append(
                    f"{stream.label}: the xUnit report names {reported} failed tests, the event stream {failed_in_stream}")

    def judge_test(self, stream: Stream, record: TestRecord) -> int:
        """Judges one test of one stream; returns 1 when it failed."""
        outcome = record.outcome()
        self.judged.append((stream, record))
        test_class = self.classes.class_of(record.identity)
        entry = {
            "id": record.identity, "fullID": record.test_id, "suite": stream.label, "file": record.file,
            "outcome": outcome, "class": test_class, "iterations": record.iterations(),
            "failedIterations": record.failed_iterations(), "seconds": record.seconds(),
            "secondsAre": "own" if self.measures_own(stream) else "queue-inclusive", "cases": record.case_summaries(),
            "issues": [issue["text"] for issue in record.issues],
        }
        self.tests.append(entry)
        if outcome == "failed":
            self.failures.append(f"FAILED {record.identity} ({stream.label}): {len(record.issues)} issue(s)")
        if outcome == "unfinished":
            item = {
                "kind": "unfinished", "testID": record.identity, "suite": stream.label, "file": record.file,
                "class": test_class,
            }
            if stream.hang is None:
                self.failures.append(
                    f"UNFINISHED {record.identity} ({stream.label}): started and never ended; the process crashed, "
                    "hung or was killed")
            else:
                waits = stream.waits_of(record)
                entry["pendingWaits"] = waits
                item.update(stoppedBy="watchdog", pendingWaits=waits)
                self.failures.append(
                    f"UNFINISHED {record.identity} ({stream.label}): the watchdog stopped it; pending waits: "
                    f"{'; '.join(waits) if waits else 'none registered'}")
            self.work_items.append(item)
        key = verdict_key_of(record.identity)
        if key in self.verdicts:
            self.failures.append(
                f"DELETED {record.identity} ({stream.label}) is listed in scripts/test-verdicts.txt "
                f"({self.verdicts[key]}) and still exists; delete it")
            self.listed.append({"testID": record.identity, "suite": stream.label, "verdict": self.verdicts[key]})
        if self.measures_own(stream) and outcome != "skipped":
            self.judge_cost(stream, record, test_class)
        return 1 if outcome == "failed" else 0

    def measures_own(self, stream: Stream) -> bool:
        """Whether the call ran serially, so its durations are the tests' own: every call of `cost`, and the serial
        pass of `admit`."""
        return self.mode == "cost" or (self.mode == "admit" and pass_of(stream.label)[0] == "serial")

    def judge_cost(self, stream: Stream, record: TestRecord, test_class: str | None) -> None:
        """A serial run's own durations against the test's class target and ceiling."""
        units = record.measured_units()
        if not units:
            return
        if test_class is None:
            self.failures.append(
                f"UNCLASSIFIED {record.identity} ({stream.label}): no row of scripts/test-classes.txt covers it")
            return
        target, ceiling = self.classes.limits[test_class]
        for what, seconds in units:
            if seconds <= target:
                continue
            breach = "ceiling" if seconds > ceiling else "target"
            item = {
                "kind": "slow", "breach": breach, "testID": record.identity, "unit": what, "suite": stream.label,
                "file": record.file, "class": test_class, "observedSeconds": round(seconds, 3),
                "targetSeconds": target, "ceilingSeconds": ceiling,
            }
            self.slow.append(item)
            self.work_items.append(item)
            if breach == "ceiling":
                where = f" {what}" if what else ""
                self.failures.append(
                    f"CEILING {record.identity}{where} ({stream.label}): {seconds:.1f} s > {ceiling:g} s, the "
                    f"{test_class} ceiling; a real-time wait or a hang, make it deterministic")

    def suite_totals(self) -> list[dict]:
        """Each suite's seconds against its budget, and the whole run's and lint's (reported, never gating). A suite's
        seconds are the time its calls took together (`busy_seconds`), so bundles that ran at once count once."""
        calls: dict[str, list[Stream]] = {}
        for stream in self.streams:
            calls.setdefault(stream.label.split("-", 1)[0], []).append(stream)
        totals = {name: busy_seconds(streams) for name, streams in calls.items()}
        if self.run_seconds is not None:
            totals["all"] = self.run_seconds
        if self.lint_seconds is not None:
            totals["lint"] = self.lint_seconds
        return [
            {"name": name, "seconds": seconds, "budget": self.budgets.get(name)}
            for name, seconds in sorted(totals.items())
        ]

    def as_json(self) -> dict:
        """The JSON report."""
        return {
            "mode": self.mode, "passed": not self.failures, "failures": self.failures,
            "streams": [
                {
                    "label": stream.label, "exitStatus": stream.status, "stream": stream.path, "xunit": stream.xunit,
                    "seconds": stream.seconds, "problems": stream.problems,
                    "hang": None if stream.hang is None else dict(stream.hang, unattributedWaits=stream.unattributed_waits()),
                }
                for stream in self.streams
            ],
            "tests": self.tests, "slow": self.slow, "listedInVerdicts": self.listed,
            "totals": self.suite_totals() if self.mode == "run" else [],
            "flaky": self.flaky, "history": self.history, "admission": self.admission,
        }

    def markdown(self) -> str:
        """build/test-report.md."""
        lines = [f"# Test report ({self.mode})", ""]
        lines.append("Result: **FAILED**" if self.failures else "Result: passed")
        lines.append("")
        if self.mode == "run":
            lines.append(
                "Durations come from a parallel run and include the time each test waited for the others "
                "(queue-inclusive); they never fail a run. `scripts/test.sh cost` measures each test's own duration.")
        elif self.mode == "admit":
            lines.append(
                "Admission (docs/TESTING.md section 5): the parallel pass runs each selected test once and judges "
                "outcomes only; the serial pass runs each new test once more, alone, and judges its own duration "
                "against its class target and ceiling.")
            lines += [""] + admission_markdown(self.admission)
        else:
            lines.append(
                "Durations come from serial runs (`--no-parallel`): each is the test's own. Over target is a slow "
                "work item; over ceiling also fails the run. Nothing here marks a test flaky.")
        lines.append("")
        counts: dict[str, int] = {}
        for test in self.tests:
            counts[test["outcome"]] = counts.get(test["outcome"], 0) + 1
        lines.append("Tests: " + (", ".join(f"{count} {outcome}" for outcome, count in sorted(counts.items())) or "none"))
        lines.append("")
        if self.failures:
            lines += ["## Why the run failed", ""] + [f"- {failure}" for failure in self.failures] + [""]
        if self.flaky:
            lines += ["## Flaky: passed and failed on this tree", ""]
            for verdict in self.flaky:
                lines.append(
                    f"- `{verdict['testID']}`, attributed to {verdict['attribution']}: "
                    f"{ATTRIBUTION_MEANING[verdict['attribution']]}")
                for flip in verdict["evidence"]:
                    lines.append(f"  - {flip_text(flip)}")
            lines.append("")
        failed = [test for test in self.tests if test["outcome"] in ("failed", "unfinished")]
        if failed:
            lines += ["## Failed and unfinished tests", ""]
            for test in failed:
                lines.append(f"- {test['outcome']}: `{test['id']}` ({test['suite']}, {test['file']})")
                for case in test["cases"]:
                    if case["outcome"] != "passed":
                        lines.append(f"  - case {case['case']}: {case['outcome']}")
                for issue in test["issues"]:
                    lines.append(f"  - {issue}")
                for wait in test.get("pendingWaits", []):
                    lines.append(f"  - awaits {wait}")
            lines.append("")
        stopped = [stream for stream in self.streams if stream.hang is not None]
        if stopped:
            lines += ["## Hangs: calls the no-progress watchdog stopped", ""]
            for stream in stopped:
                hang = stream.hang
                lines.append(
                    f"- {stream.label}: no test ended for {hang['intervalSeconds']} s; stopped with {hang['stoppedWith']}. "
                    "The unfinished tests above list their pending waits.")
                for wait in stream.unattributed_waits():
                    owner = f"`{wait['test']}`" if wait["test"] else "outside any scoped test"
                    lines.append(f"  - {owner} (process {wait['process']}) awaits {wait['awaits']}")
            lines.append("")
        if self.slow:
            lines += ["## Over target or ceiling (own durations)", "", "| Test | Case | Observed | Target | Ceiling |",
                      "|---|---|---|---|---|"]
            for item in sorted(self.slow, key=lambda item: -item["observedSeconds"] / item["targetSeconds"]):
                lines.append(
                    f"| `{item['testID']}` | {item['unit'] or '-'} | {item['observedSeconds']:.3f} s | "
                    f"{item['targetSeconds']:g} s | {item['ceilingSeconds']:g} s |")
            lines.append("")
        timed = sorted((test for test in self.tests if test["seconds"] is not None), key=lambda test: -test["seconds"])
        if timed:
            lines += [f"## Longest tests ({'own' if self.mode == 'cost' else 'queue-inclusive'} durations)", "",
                      "| Test | Suite | Class | Seconds |", "|---|---|---|---|"]
            for test in timed[:25]:
                lines.append(f"| `{test['id']}` | {test['suite']} | {test['class'] or '-'} | {test['seconds']:.3f} |")
            lines.append("")
        if self.mode == "run":
            lines += ["## Suite totals against scripts/test-budgets.txt (reported, never gating)", "",
                      "| Suite | Seconds | Budget |", "|---|---|---|"]
            for total in self.suite_totals():
                budget = "-" if total["budget"] is None else f"{total['budget']:g} s"
                marker = " (over)" if total["budget"] is not None and total["seconds"] > total["budget"] else ""
                lines.append(f"| {total['name']} | {total['seconds']:.0f} s{marker} | {budget} |")
            lines.append("")
        return "\n".join(lines)


# The history's layout (docs/TESTING.md section 4). An outcome is passed or failed and nothing else: hangs and slow
# items live in `items`, so they can never count toward a flip. `user_version` names the layout.
HISTORY_VERSION = 1
HISTORY_SCHEMA = """
CREATE TABLE IF NOT EXISTS runs (
    run INTEGER PRIMARY KEY,
    label TEXT NOT NULL,
    tree TEXT NOT NULL,
    head TEXT NOT NULL,
    dirty INTEGER NOT NULL CHECK (dirty IN (0, 1)),
    base_commit TEXT,
    base_tree TEXT,
    develop_commit TEXT,
    worktree TEXT NOT NULL,
    mode TEXT NOT NULL CHECK (mode IN ('run', 'cost')),
    recorded_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS outcomes (
    run INTEGER NOT NULL REFERENCES runs (run),
    tree TEXT NOT NULL,
    variant TEXT NOT NULL,
    suite TEXT NOT NULL,
    test_id TEXT NOT NULL,
    file TEXT,
    case_id TEXT NOT NULL,
    case_name TEXT NOT NULL,
    iteration INTEGER,
    outcome TEXT NOT NULL CHECK (outcome IN ('passed', 'failed')),
    duration_ms INTEGER
);
CREATE INDEX IF NOT EXISTS outcomes_by_tree ON outcomes (tree, test_id);
CREATE TABLE IF NOT EXISTS items (
    run INTEGER NOT NULL REFERENCES runs (run),
    tree TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('hang', 'slow')),
    test_id TEXT NOT NULL,
    suite TEXT NOT NULL,
    file TEXT,
    unit TEXT NOT NULL,
    breach TEXT CHECK (breach IN ('target', 'ceiling')),
    test_class TEXT,
    observed_ms INTEGER,
    target_seconds REAL,
    ceiling_seconds REAL
);
CREATE TABLE IF NOT EXISTS verdicts (
    test_id TEXT NOT NULL,
    tree TEXT NOT NULL,
    attribution TEXT NOT NULL CHECK (attribution IN ('develop', 'branch')),
    file TEXT,
    commit_id TEXT NOT NULL,
    worktree TEXT NOT NULL,
    evidence TEXT NOT NULL,
    first_run INTEGER NOT NULL REFERENCES runs (run),
    last_run INTEGER NOT NULL REFERENCES runs (run),
    PRIMARY KEY (test_id, tree)
);
"""

# A tree hash as git writes it: SHA-1, or SHA-256 in a repository that uses it.
TREE_HASH = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64})$")

# What each attribution asks for, for the run's output.
ATTRIBUTION_MEANING = {
    "develop": "the tree is develop's or its merge base shows the same flip; the flake intake deletes the test and "
               "copies its verdict line into scripts/test-verdicts.txt (scripts/test.sh report flaky)",
    "branch": "the flip appears only on this branch's tree, so the branch is blocked until its code or its test is "
              "deterministic; nothing is deleted",
}


# The label prefix of one unit bundle's call when scripts/test.sh runs the unit suite as a test process per bundle
# (`unit-FabricSyncTests`): the same suite as one `unit` call that runs the bundles one after another.
UNIT_BUNDLE_PREFIX = "unit-"


def variant_of(label: str) -> str:
    """The conditions a call ran its tests under: its label without `cost-` or an admission pass's prefix, and a unit
    bundle's call as `unit`, so a serial, a parallel and a per-bundle run of one suite compare, while each
    locale of the locale suite stays its own."""
    suite = label[len("cost-"):] if label.startswith("cost-") else pass_of(label)[1]
    return "unit" if suite.startswith(UNIT_BUNDLE_PREFIX) else suite


def flip_text(flip: dict) -> str:
    """One flipping case of a verdict, for the run's output."""
    case = f" case {flip['case']}" if flip["case"] else ""
    return f"{flip['variant']}{case}: passed {flip['passed']} and failed {flip['failed']} times"


# The label prefix of each pass of an `admit` run (scripts/test.sh): `admit-parallel-unit`,
# `admit-parallel-unit-FabricCoreTests` (a unit bundle's call), `admit-serial-locale-tr_TR`.
ADMISSION_PASSES = ("parallel", "serial")


def pass_of(label: str) -> tuple[str | None, str]:
    """The admission pass a call belongs to (None outside `admit`) and the suite label it ran."""
    for name in ADMISSION_PASSES:
        prefix = f"admit-{name}-"
        if label.startswith(prefix):
            return name, label[len(prefix):]
    return None, label


def read_plan(path: str) -> dict:
    """The admission plan of scripts/affected.py --admit."""
    try:
        with open(path, encoding="utf-8") as listing:
            plan = json.load(listing)
    except (OSError, ValueError) as error:
        raise InputError(f"cannot read the admission plan {path}: {error}") from error
    if not isinstance(plan, dict) or not all(isinstance(plan.get(key), list) for key in ("runs", "tests", "refused")):
        raise InputError(f"{path} is no admission plan (runs, tests and refused lists)")
    return plan


def function_name(identity: str) -> str:
    """The function a test identity names, without its arguments: `Module.Suite/Inner/name(a:)` and, for a file-scope
    test, `Module.name(a:)` give `name`."""
    name = identity.rsplit("/", 1)[-1].split("(", 1)[0]
    return name if "/" in identity else name.split(".", 1)[-1]


def runs_suite(label: str, suites: list[str]) -> bool:
    """Whether a call's suite label (`unit`, `locale-tr_TR`) is one of `suites` (`unit`, `locale`)."""
    return any(label == suite or label.startswith(suite + "-") for suite in suites)


def gate_of(identity: str, gated: dict[str, str]) -> str | None:
    """The reason of the scripts/allow/L21.txt entry of a changed test's file (its plan entry's `gated`, symbol to
    reason) that names the test's function or one of its enclosing types, or None: `Module.Outer/Inner/name(a:)` is
    named by `name`, `Outer` and `Inner`."""
    parts = identity.split("/")
    types = [parts[0].split(".", 1)[-1]] + parts[1:-1] if len(parts) > 1 else []
    for symbol in [function_name(identity)] + types:
        if symbol in gated:
            return gated[symbol]
    return None


def pass_refusals(run: dict, by_pass: dict[str, dict[str, list["Stream"]]], failed: set[tuple[str, str]]) -> list[str]:
    """The refusals of one planned suite's passes, which its tests' records cannot show: each pass the plan asks of the
    suite (the parallel pass, and the serial pass when the suite holds a new test) that scripts/test.sh failed
    (`--failed-pass`), as when `unit`'s bundles could not start (a target without a bundle, no testing helper) or a
    server did not start, and each that made no call of the suite at all. The runner skips the serial pass of a suite
    whose parallel pass failed, which that refusal says."""
    suite, found = run["suite"], []
    for name in ADMISSION_PASSES:
        if name == "serial" and (not run.get("serial") or ("parallel", suite) in failed):
            continue
        called = any(runs_suite(variant, [suite]) for variant in by_pass[name])
        if (name, suite) in failed:
            found.append(f"{suite}: the {name} pass failed" + ("" if called else " before it made a call")
                         + (", so the serial pass did not run its new tests"
                            if name == "parallel" and run.get("serial") else ""))
        elif not called:
            found.append(f"{suite}: the {name} pass made no call of it")
    return found


def judge_admission(report: "Report") -> None:
    """The admission's own refusals (docs/TESTING.md section 5), added to the run's failures: the plan's refused
    suites; each planned suite's pass that made no call or that scripts/test.sh failed (`pass_refusals`), since its
    tests' records cannot show a test that never started; each test of a changed file that the parallel pass ran for
    its suite did not run, or ran skipped (unless
    its file's scripts/allow/L21.txt entries name it, `gate_of`); each new test that the serial pass ran for its suite
    did not run, ran skipped, or took longer than its class target; every test whose outcomes differ between the two
    passes; and a listed test skipped in one pass and finished in another. A listed test skipped in every pass of a
    suite is listed as not run, with the allowlist's reason. Each pass runs a test once, and the calls of one suite
    variant are judged together (`variant_of`): the parallel pass runs `unit` as a call per bundle, and a test lives
    in one bundle only. Failed and unfinished tests, a breach of a ceiling and an unclassified test in the serial pass
    are failures of the run already (`judge`)."""
    plan = report.plan or {}
    refusals: list[str] = [f"{item['what']}: {item['reason']}" for item in plan["refused"]]
    by_pass: dict[str, dict[str, list[Stream]]] = {name: {} for name in ADMISSION_PASSES}
    for stream in report.streams:
        name, _ = pass_of(stream.label)
        if name is None:
            refusals.append(f"{stream.label}: a call outside the admission's passes")
        else:
            by_pass[name].setdefault(variant_of(stream.label), []).append(stream)
    for run in plan["runs"]:
        refusals += pass_refusals(run, by_pass, report.failed_passes)
    summaries = []
    gated_skips: dict[tuple[str, str], tuple[list[str], str]] = {}
    for test in plan["tests"]:
        summary = {"fileID": test["fileID"], "name": test["name"], "new": bool(test["new"]), "durations": []}
        summaries.append(summary)
        what = f"{test['fileID']} {test['name']}{' (new)' if test['new'] else ''}"
        # The serial pass runs the new tests alone: a changed test is judged by the parallel pass only.
        passes = ADMISSION_PASSES if test["new"] else ("parallel",)
        for name in passes:
            for variant, streams in sorted(by_pass[name].items()):
                if not runs_suite(variant, test["suites"]):
                    continue
                hits = [record for stream in streams for record in stream.tests.values()
                        if record.file == test["fileID"] and function_name(record.identity) == test["name"]]
                if not hits:
                    refusals.append(f"{what}: did not run in the {name} pass of {variant} (disabled, or outside the "
                                    "suite's selection)")
                    continue
                for record in hits:
                    outcome = record.outcome()
                    reason = gate_of(record.identity, test.get("gated") or {}) if outcome == "skipped" else None
                    if outcome == "skipped" and reason is not None:
                        gated_skips.setdefault((variant, record.identity), ([], reason))[0].append(name)
                    elif outcome == "skipped":
                        refusals.append(f"{record.identity}: skipped in the {name} pass of {variant}; a new or changed "
                                        "test must run")
                    elif name == "serial" and outcome == "passed":
                        judge_target(report, record, variant, summary, refusals)
    refusals += differing_outcomes(report)
    finished = finished_outcomes(report)
    not_run = list(plan.get("notRun", []))
    for (variant, identity), (skipped, reason) in sorted(gated_skips.items()):
        outcomes = finished.get((variant, identity))
        if outcomes:
            ran = " and ".join(f"{outcome} in the {', '.join(sorted(passes))} pass"
                               for outcome, passes in sorted(outcomes.items()))
            refusals.append(f"{identity}: skipped in the {', '.join(dict.fromkeys(skipped))} pass and {ran} of "
                            f"{variant}")
        elif not any(item["what"] == identity for item in not_run):
            not_run.append({"what": identity, "reason": f"skipped, as scripts/allow/L21.txt allows: {reason}"})
    for refusal in refusals:
        report.failures.append(f"REFUSED {refusal}")
    report.admission = {
        "verdict": "refused" if report.failures else "admitted", "refusals": refusals, "tests": summaries,
        "runs": [{"suite": run["suite"], "parallel": run["parallel"], "serial": run.get("serial")}
                 for run in plan["runs"]],
        "notRun": not_run, "notes": plan.get("notes", []),
    }


def judge_target(report: "Report", record: TestRecord, variant: str, summary: dict, refusals: list[str]) -> None:
    """A new test's own duration in the serial pass, its one run, against its class target: each case of a
    parameterized test whose cases carry IDs, otherwise the test itself (`measured_units`)."""
    test_class = report.classes.class_of(record.identity)
    if test_class is None:
        return
    target, _ = report.classes.limits[test_class]
    for unit, seconds in record.measured_units():
        summary["durations"].append({"suite": variant, "unit": unit, "seconds": round(seconds, 3), "target": target})
        if seconds > target:
            where = f" {unit}" if unit else ""
            refusals.append(f"{record.identity}{where}: new test took {seconds:.3f} s, over the {test_class} target "
                            f"{target:g} s (serial pass of {variant})")


def finished_outcomes(report: "Report") -> dict[tuple[str, str], dict[str, set[str]]]:
    """Per suite variant and test, the passes each finished outcome (passed, failed) came from."""
    seen: dict[tuple[str, str], dict[str, set[str]]] = {}
    for stream in report.streams:
        name, _ = pass_of(stream.label)
        if name is None:
            continue
        for record in stream.tests.values():
            outcome = record.outcome()
            if outcome in ("passed", "failed"):
                seen.setdefault((variant_of(stream.label), record.identity), {}).setdefault(outcome, set()).add(name)
    return seen


def differing_outcomes(report: "Report") -> list[str]:
    """Every test whose finished outcomes differ between the passes of one suite variant: a pass in the parallel pass
    and a failure in the serial one (or the other way round) means the outcome depends on width or order."""
    found = []
    for (variant, identity), outcomes in sorted(finished_outcomes(report).items()):
        if len(outcomes) > 1:
            passed = ", ".join(sorted(outcomes["passed"]))
            failed = ", ".join(sorted(outcomes["failed"]))
            found.append(f"{identity}: passed in the {passed} pass and failed in the {failed} pass of {variant}")
    return found


def admission_markdown(admission: dict | None) -> list[str]:
    """The admission section of build/admission-report.md."""
    if admission is None:
        return []
    lines = [f"Verdict: **{admission['verdict'].upper()}**", ""]
    if admission["refusals"]:
        lines += ["## Refused", ""] + [f"- {refusal}" for refusal in admission["refusals"]] + [""]
    lines += ["## Tests of the changed files", ""]
    for test in admission["tests"]:
        durations = "; ".join(
            f"serial pass of {d['suite']}{', ' + d['unit'] if d['unit'] else ''}: {d['seconds']:.3f} s "
            f"(target {d['target']:g} s)"
            for d in test["durations"])
        lines.append(f"- {'new' if test['new'] else 'changed'} `{test['fileID']}` {test['name']}"
                     + (f": {durations}" if durations else ""))
    if not admission["tests"]:
        lines.append("- none (self-tests of changed support modules only, or nothing to admit)")
    lines.append("")
    for item in admission["notRun"]:
        lines.append(f"- not run: {item['what']}: {item['reason']}")
    for note in admission["notes"]:
        lines.append(f"- note: {note}")
    return lines


class CodeIdentity:
    """The code a run tested, as scripts/test.sh determined it from git."""

    def __init__(self, arguments: argparse.Namespace) -> None:
        missing = [name for name in ("tree", "head", "dirty", "worktree", "run_label")
                   if getattr(arguments, name) is None]
        if missing:
            raise InputError("--history needs " + ", ".join("--" + name.replace("_", "-") for name in missing))
        for name in ("tree", "base_tree"):
            value = getattr(arguments, name)
            if value is not None and not TREE_HASH.match(value):
                raise InputError(f"--{name.replace('_', '-')} {value} is not a git tree hash")
        if (arguments.base_tree is None) != (arguments.base_commit is None):
            raise InputError("--base-commit and --base-tree go together")
        self.tree: str = arguments.tree
        self.head: str = arguments.head
        self.dirty = arguments.dirty == "yes"
        self.base_commit: str | None = arguments.base_commit
        self.base_tree: str | None = arguments.base_tree
        # The first-parent develop commit whose tree the run tested, if any.
        self.develop_commit: str | None = arguments.develop_commit
        self.worktree: str = arguments.worktree
        self.label: str = arguments.run_label


def open_history(path: str) -> sqlite3.Connection:
    """The history database for writing, made with its layout on first use (WAL, so the runs of other worktrees
    read while one writes); a database that already has the layout is not written here, so one that cannot be written
    fails at the run's own transaction. A database of another layout is refused, never rewritten. Raises OSError when
    the folder cannot be made and sqlite3.Error when the database cannot be opened or made."""
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    connection = sqlite3.connect(path, timeout=120, isolation_level=None)
    try:
        # The layout is read before WAL is asked for, since turning WAL on rewrites the header of a database that
        # does not use it yet.
        version = connection.execute("PRAGMA user_version").fetchone()[0]
        if version not in (0, HISTORY_VERSION):
            raise InputError(f"the history {path} has layout {version}, this script knows {HISTORY_VERSION}")
        connection.execute("PRAGMA journal_mode = WAL")
        if version == 0:
            # One transaction, so a concurrent first run waits and then finds the layout made.
            connection.executescript(
                f"BEGIN IMMEDIATE; {HISTORY_SCHEMA} PRAGMA user_version = {HISTORY_VERSION}; COMMIT;")
    except BaseException:
        connection.close()
        raise
    return connection


def flips_on(connection: sqlite3.Connection, tree: str, keys: set[tuple[str, str, str]]) -> dict[tuple[str, str, str], tuple[int, int]]:
    """Of `keys` (variant, test ID, case ID), those whose outcomes on `tree` hold both a pass and a failure, each with
    how many passed and how many failed outcomes the tree holds."""
    rows = connection.execute(
        "SELECT variant, test_id, case_id, SUM(outcome = 'passed'), SUM(outcome = 'failed') FROM outcomes "
        "WHERE tree = ? GROUP BY variant, test_id, case_id "
        "HAVING SUM(outcome = 'passed') > 0 AND SUM(outcome = 'failed') > 0", (tree,))
    return {(variant, test, case): (passed, failed) for variant, test, case, passed, failed in rows
            if (variant, test, case) in keys}


def record_history(report: "Report", path: str, identity: CodeIdentity) -> None:
    """Records the run's outcomes, hangs and slow items in one transaction, then reaches a verdict for every test this
    run recorded whose history on the tree now holds both outcomes: it fails the run with a FLAKY line, becomes a
    `flaky` work item and is written to `verdicts` with its attribution. A database that cannot be written makes the
    run unjudgeable (InputError), never a pass."""
    try:
        connection = open_history(path)
    except (sqlite3.Error, OSError) as error:
        raise InputError(f"cannot open the history {path}: {error}") from error
    try:
        connection.execute("BEGIN IMMEDIATE")
        run = connection.execute(
            "INSERT INTO runs (label, tree, head, dirty, base_commit, base_tree, develop_commit, worktree, mode, "
            "recorded_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (identity.label, identity.tree, identity.head, int(identity.dirty), identity.base_commit,
             identity.base_tree, identity.develop_commit, identity.worktree, "cost" if report.mode == "cost" else "run",
             time.time())).lastrowid
        keys: set[tuple[str, str, str]] = set()
        names: dict[tuple[str, str, str], str] = {}
        files: dict[str, str | None] = {}
        outcomes = 0
        for stream, record in report.judged:
            variant = variant_of(stream.label)
            for row in record.history_rows():
                connection.execute(
                    "INSERT INTO outcomes (run, tree, variant, suite, test_id, file, case_id, case_name, iteration, "
                    "outcome, duration_ms) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (run, identity.tree, variant, stream.label, record.identity, record.file, row["case"],
                     row["caseName"], row["iteration"], row["outcome"], row["milliseconds"]))
                key = (variant, record.identity, row["case"])
                keys.add(key)
                names[key] = row["caseName"]
                files[record.identity] = record.file
                outcomes += 1
        items = {"hang": 0, "slow": 0}
        for item in report.work_items:
            kind = {"unfinished": "hang", "slow": "slow"}[item["kind"]]
            observed = item.get("observedSeconds")
            connection.execute(
                "INSERT INTO items (run, tree, kind, test_id, suite, file, unit, breach, test_class, observed_ms, "
                "target_seconds, ceiling_seconds) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (run, identity.tree, kind, item["testID"], item["suite"], item.get("file"), item.get("unit") or "",
                 item.get("breach"), item.get("class"), None if observed is None else round(observed * 1000),
                 item.get("targetSeconds"), item.get("ceilingSeconds")))
            items[kind] += 1
        flips = flips_on(connection, identity.tree, keys)
        on_base = flips_on(connection, identity.base_tree, keys) if identity.base_tree else {}
        by_test: dict[str, list[tuple[str, str, str]]] = {}
        for key in sorted(flips):
            by_test.setdefault(key[1], []).append(key)
        for test_id, flipping in by_test.items():
            shown_on_base = any(key in on_base for key in flipping)
            attribution = "develop" if identity.develop_commit is not None or shown_on_base else "branch"
            # The develop commit the verdict was reached on (the one with this tree, else the merge base whose
            # history shows the flip); a branch verdict names the branch's commit.
            commit = identity.develop_commit or (identity.base_commit if shown_on_base else None) or identity.head
            evidence = [
                {"variant": key[0], "case": names[key], "passed": flips[key][0], "failed": flips[key][1]}
                for key in flipping
            ]
            connection.execute(
                "INSERT INTO verdicts (test_id, tree, attribution, file, commit_id, worktree, evidence, first_run, "
                "last_run) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (test_id, tree) DO UPDATE SET "
                "attribution = CASE WHEN verdicts.attribution = 'develop' THEN 'develop' "
                "ELSE excluded.attribution END, evidence = excluded.evidence, last_run = excluded.last_run",
                (test_id, identity.tree, attribution, files.get(test_id), commit, identity.worktree,
                 json.dumps(evidence, sort_keys=True), run, run))
            verdict = {
                "testID": test_id, "attribution": attribution, "tree": identity.tree, "file": files.get(test_id),
                "evidence": evidence,
            }
            report.flaky.append(verdict)
            report.work_items.append(dict(verdict, kind="flaky"))
            report.failures.append(
                f"FLAKY {test_id} ({'; '.join(flip_text(flip) for flip in evidence)}) on tree {identity.tree[:12]}, "
                f"attributed to {attribution}: {ATTRIBUTION_MEANING[attribution]}")
        connection.execute("COMMIT")
        # Move the run into the database file, so a reader needs no log of this writer's.
        connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    except sqlite3.Error as error:
        if connection.in_transaction:
            connection.execute("ROLLBACK")
        raise InputError(f"cannot record the history in {path}: {error}") from error
    finally:
        connection.close()
    report.history = {
        "database": path, "run": run, "tree": identity.tree, "head": identity.head, "dirty": identity.dirty,
        "baseTree": identity.base_tree, "developCommit": identity.develop_commit, "outcomes": outcomes,
        "hangs": items["hang"], "slow": items["slow"],
    }


def query_history(arguments: argparse.Namespace) -> int:
    """`query flaky|slow|hang`: reads the history (read-only; a missing database is an empty history) and prints
    one entry per verdict, slow test or hanging test, as text or as JSON."""
    entries: list[dict] = []
    if os.path.isfile(arguments.history):
        try:
            connection = open_for_reading(arguments.history)
            try:
                entries = QUERIES[arguments.query](connection)
            finally:
                connection.close()
        except sqlite3.Error as error:
            print(f"test-report: cannot read the history {arguments.history}: {error}", file=sys.stderr)
            return 2
    if arguments.json:
        print(json.dumps(entries, indent=2, sort_keys=True))
        return 0
    if not entries:
        print(f"no {arguments.query} entries in {arguments.history}")
    for entry in entries:
        print(TEXTS[arguments.query](entry))
    return 0


def open_for_reading(path: str) -> sqlite3.Connection:
    """A connection that cannot change the history: read-only; or, where SQLite cannot open a WAL database read-only
    before its shared-memory file exists (Apple's build, once the last writer removed it), an ordinary connection
    with `query_only` set, which may create the empty log files but never changes the database."""
    uri = pathlib.Path(os.path.abspath(path)).as_uri() + "?mode=ro"
    connection: sqlite3.Connection | None = None
    try:
        connection = sqlite3.connect(uri, uri=True, timeout=120)
        connection.execute("SELECT count(*) FROM sqlite_master").fetchone()
        return connection
    except sqlite3.OperationalError:
        if connection is not None:
            connection.close()
        connection = sqlite3.connect(path, timeout=120)
        connection.execute("PRAGMA query_only = 1")
        return connection


def flaky_entries(connection: sqlite3.Connection) -> list[dict]:
    """Every verdict, newest first; a develop verdict carries the line the flake intake copies into
    scripts/test-verdicts.txt."""
    rows = connection.execute(
        "SELECT v.test_id, v.tree, v.attribution, v.file, v.commit_id, v.worktree, v.evidence, r.recorded_at, "
        "v.first_run, v.last_run FROM verdicts v JOIN runs r ON r.run = v.first_run "
        "ORDER BY r.recorded_at DESC, v.test_id")
    entries = []
    for test_id, tree, attribution, file, commit, worktree, evidence, decided, first, last in rows:
        line = f"{verdict_key_of(test_id)} | flaky | {commit[:8]} | pending flake-intake"
        entries.append({
            "testID": test_id, "tree": tree, "attribution": attribution, "file": file, "commit": commit,
            "worktree": worktree, "evidence": json.loads(evidence), "decidedAt": decided, "firstRun": first,
            "lastRun": last, "verdictLine": line if attribution == "develop" else None,
        })
    return entries


def slow_entries(connection: sqlite3.Connection) -> list[dict]:
    """Each test (each case or iteration measured) that a `cost` run found over its class target: how often, its
    largest and its median own duration over its last 20 slow items, and its latest breach; worst first."""
    rows = connection.execute(
        "SELECT i.test_id, i.unit, i.suite, i.file, i.test_class, i.breach, i.observed_ms, i.target_seconds, "
        "i.ceiling_seconds, i.tree FROM items i JOIN runs r ON r.run = i.run WHERE i.kind = 'slow' "
        "ORDER BY r.recorded_at, i.rowid")
    grouped: dict[tuple[str, str], dict] = {}
    for test_id, unit, suite, file, test_class, breach, observed, target, ceiling, tree in rows:
        entry = grouped.setdefault((test_id, unit), {"testID": test_id, "unit": unit, "observedMs": []})
        entry.update({
            "suite": suite, "file": file, "class": test_class, "latestBreach": breach, "targetSeconds": target,
            "ceilingSeconds": ceiling, "latestTree": tree,
        })
        entry["observedMs"].append(observed or 0)
    entries = []
    for entry in grouped.values():
        observed = entry.pop("observedMs")
        entry.update({
            "times": len(observed), "maxSeconds": max(observed) / 1000,
            "medianSeconds": statistics.median(observed[-20:]) / 1000,
        })
        entries.append(entry)
    return sorted(entries, key=lambda entry: (-entry["maxSeconds"] / (entry["targetSeconds"] or 1), entry["testID"]))


def hang_entries(connection: sqlite3.Connection) -> list[dict]:
    """Each test that started and never ended (the process crashed, hung or was killed): how often, in which
    suites, and on which tree last; most frequent first."""
    rows = connection.execute(
        "SELECT i.test_id, i.suite, i.file, i.tree, r.recorded_at FROM items i JOIN runs r ON r.run = i.run "
        "WHERE i.kind = 'hang' ORDER BY r.recorded_at, i.rowid")
    grouped: dict[str, dict] = {}
    for test_id, suite, file, tree, recorded in rows:
        entry = grouped.setdefault(test_id, {"testID": test_id, "times": 0, "suites": []})
        entry["times"] += 1
        if suite not in entry["suites"]:
            entry["suites"].append(suite)
        entry.update({"file": file, "latestTree": tree, "latestAt": recorded})
    return sorted(grouped.values(), key=lambda entry: (-entry["times"], entry["testID"]))


def flaky_text(entry: dict) -> str:
    """A verdict as text."""
    flips = "; ".join(flip_text(flip) for flip in entry["evidence"])
    text = f"{entry['attribution']:<7} {entry['testID']} on tree {entry['tree'][:12]} ({entry['worktree']}): {flips}"
    if entry["verdictLine"]:
        text += f"\n        verdict line: {entry['verdictLine']}"
    return text


def slow_text(entry: dict) -> str:
    """A slow test as text."""
    unit = f" {entry['unit']}" if entry["unit"] else ""
    return (f"{entry['testID']}{unit} ({entry['class']}): {entry['times']} slow cost runs, max {entry['maxSeconds']:.3f} s, "
            f"median {entry['medianSeconds']:.3f} s, target {entry['targetSeconds']:g} s, ceiling "
            f"{entry['ceilingSeconds']:g} s, latest breach {entry['latestBreach']}")


def hang_text(entry: dict) -> str:
    """A hanging test as text."""
    return (f"{entry['testID']}: unfinished {entry['times']} times in {', '.join(entry['suites'])}, latest on tree "
            f"{entry['latestTree'][:12]}")


QUERIES = {"flaky": flaky_entries, "slow": slow_entries, "hang": hang_entries}
TEXTS = {"flaky": flaky_text, "slow": slow_text, "hang": hang_text}


def write_atomically(path: str, text: str) -> None:
    """Writes `text` to `path` through a temporary file beside it, so a reader never sees half a report."""
    folder = os.path.dirname(os.path.abspath(path))
    os.makedirs(folder, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".test-report-", dir=folder)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as output:
            output.write(text)
        os.replace(temporary, path)
    except BaseException:
        if os.path.exists(temporary):
            os.unlink(temporary)
        raise


def main() -> int:
    """Judges a run and writes its reports, or answers a history query (`query ...`)."""
    if sys.argv[1:2] == ["query"]:
        query = argparse.ArgumentParser(prog="test-report.py query", description="Reads the test history.")
        query.add_argument("query", choices=sorted(QUERIES))
        query.add_argument("--history", required=True)
        query.add_argument("--json", action="store_true")
        return query_history(query.parse_args(sys.argv[2:]))
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n", 1)[0])
    parser.add_argument("--mode", choices=("run", "cost", "admit"), required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--verdicts", required=True)
    parser.add_argument("--classes", required=True)
    parser.add_argument("--budgets", required=True)
    parser.add_argument("--json", required=True)
    parser.add_argument("--markdown", required=True)
    parser.add_argument("--work-items", required=True)
    parser.add_argument("--run-seconds", type=float)
    parser.add_argument("--lint-seconds", type=float)
    parser.add_argument("--history", help="the history database to record the run in")
    parser.add_argument("--tree", help="the tree hash of the code under test")
    parser.add_argument("--head", help="the commit checked out")
    parser.add_argument("--dirty", choices=("yes", "no"), help="whether the work tree differed from it")
    parser.add_argument("--base-commit", help="the merge base with develop")
    parser.add_argument("--base-tree", help="its tree hash")
    parser.add_argument("--develop-commit", help="the first-parent develop commit with the tree, if one has it")
    parser.add_argument("--worktree", help="the work tree the run tested")
    parser.add_argument("--run-label", help="the run's folder name")
    parser.add_argument("--admission", help="admit: the plan scripts/affected.py --admit wrote")
    parser.add_argument("--failed-pass", nargs=2, action="append", metavar=("PASS", "SUITE"),
                        help="admit: an admission pass of a suite that scripts/test.sh failed (repeatable)")
    arguments = parser.parse_args()
    if (arguments.mode == "admit") != (arguments.admission is not None):
        parser.error("--admission goes with --mode admit, and only with it")
    if arguments.failed_pass and arguments.mode != "admit":
        parser.error("--failed-pass goes with --mode admit only")
    try:
        report = Report(arguments)
        identity = CodeIdentity(arguments) if arguments.history is not None else None
        report.judge()
        if report.plan is not None:
            judge_admission(report)
        if identity is not None:
            record_history(report, arguments.history, identity)
    except InputError as error:
        print(f"test-report: {error}", file=sys.stderr)
        return 2
    write_atomically(arguments.json, json.dumps(report.as_json(), indent=2, sort_keys=True) + "\n")
    write_atomically(arguments.markdown, report.markdown() + "\n")
    write_atomically(arguments.work_items, json.dumps(report.work_items, indent=2, sort_keys=True) + "\n")
    for failure in report.failures:
        print(f"test-report: {failure}", file=sys.stderr)
    passed = sum(1 for test in report.tests if test["outcome"] == "passed")
    print(
        f"test-report: {len(report.tests)} tests, {passed} passed; {'FAILED' if report.failures else 'passed'} "
        f"({arguments.markdown}, {len(report.work_items)} work items in {arguments.work_items})")
    return 1 if report.failures else 0


if __name__ == "__main__":
    sys.exit(main())
