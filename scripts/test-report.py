#!/usr/bin/env python3
"""Per-test outcomes of a scripts/test.sh run, read from Swift Testing's event streams (ES 1.13.6).

scripts/test.sh hands every `swift test` call a stream path (`--event-stream-output-path`) and an xUnit path, and
lists each call in a manifest, one tab-separated line per call:

    <label> <TAB> <exit status> <TAB> <stream path> <TAB> <seconds the call took> <TAB> <xUnit path>
        [<TAB> <hang path> [<TAB> <seconds into the run the call started at>]]

This script reads every stream, pairs each test's and each parameterized case's started and ended events by test ID,
iteration and case ID, and derives one outcome per test: passed, failed, skipped or unfinished. It writes the JSON
report (--json), build/test-report.md (--markdown) and build/test-work-items.json (--work-items), and exits 1 when the
run fails, 0 when it passes and 2 when its own inputs are unusable.

The optional sixth field names the file the runner's no-progress watchdog writes when it stops the call: no test ended for the watchdog's interval, so it saved the
test processes' own streams into the call's stream path, stopped swift test and every process under it, and wrote
the file (JSON: `intervalSeconds`, `stoppedWith`, `processes`, `journal`). The journal is the pending-wait registry
the test processes appended to (FabricTestHarness `PendingWaits`, one JSON line per wait that began, `wait`, and
per wait that ended, `done`, each with its `process`). Every unfinished test of a stopped call is a hang work item
that lists the waits still pending for it; waits of no unfinished test are listed with the call. A stopped call whose
test process starved (the file's `starved`: the stall watch's verdict line and `rerun`, the label of the call that ran
its unfinished tests once more, scripts/lib/starved-rerun.py) is no hang and no failure when it has a rerun: its
unfinished tests are judged by the rerun, and the report's first line says STARVED. One that starved with no rerun
(the rerun starved too) fails the run.

The optional seventh field says when the call started, so a suite's total in the report is the time its calls took
together: calls that ran at once (the unit suite's bundles) count their common time
once, calls that ran one after another add up. A call without it counts as run on its own.

A run fails on:
  - a failed test (an issue that counts as a failure, recorded in any of its iterations or cases);
  - an issue that counts as a failure recorded outside any test (with no test ID, or against a suite);
  - a missing stream, an unreadable line, a stream without a run, or fewer ended than started events (a test, case or
    run that started and never ended: the test process crashed or was killed);
  - a call the no-progress watchdog stopped (a hang), unless it starved and its unfinished tests ran again;
  - a `swift test` call that exited non-zero, or whose xUnit report names more failed tests than its stream;
  - in `cost` mode only: a test or case whose own duration is over its class ceiling (scripts/test-classes.txt), or a
    measured test that no row of that file classifies;
  - with --expected-skips (scripts/test.sh always gives scripts/expected-skips.txt): a test the run skipped that the
    file does not name. Every skipped test is reported as "not run", never as passed: an allowed one with the file's
    reason, any other as a failure, so a test that switches itself off fails the run by its name.

Durations of a `run` (the suites run in parallel) include the time each test waited for the others: they are written
to the report as queue-inclusive and never fail the run. `cost` runs each suite serially (`--no-parallel`), so a test's
own duration is measured: one over its class target becomes a slow work item, one over its ceiling also fails the run.

"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import re
import sys
import tempfile
import xml.etree.ElementTree as ElementTree

# A function test's ID ends with its source location (`File.swift:line:column`); the report's identity drops it, so a
# test that moves inside its file keeps its identity.
LOCATION_SUFFIX = re.compile(r"/[^/]+:\d+:\d+$")


class InputError(Exception):
    """A file this script was given cannot be used; the run cannot be judged."""


def identity_of(test_id: str) -> str:
    """The test's ID without its source location: `Module.Suite/name()`."""
    return LOCATION_SUFFIX.sub("", test_id)


def looks_like_function(test_id: str) -> bool:
    """Whether an ID that no `test` record described names a function rather than a suite."""
    return LOCATION_SUFFIX.search(test_id) is not None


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


def read_expected_skips(path: str) -> dict[str, str]:
    """scripts/expected-skips.txt: each test a run may skip, by its ID without location (`Module.Suite/name()`), a tab
    and the reason it does not run; `#` starts a comment line. A line without a reason, or a test named twice, makes
    the file unusable."""
    allowed: dict[str, str] = {}
    try:
        with open(path, encoding="utf-8") as listing:
            for number, raw in enumerate(listing, start=1):
                line = raw.rstrip("\n")
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                test_id, _, reason = line.partition("\t")
                test_id, reason = test_id.strip(), reason.strip()
                if not test_id or not reason:
                    raise InputError(f"{path}:{number}: a test ID, a tab and the reason it does not run")
                if test_id in allowed:
                    raise InputError(f"{path}:{number}: {test_id} is named twice")
                allowed[test_id] = reason
    except OSError as error:
        raise InputError(f"cannot read the expected skips {path}: {error}") from error
    return allowed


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
        started_open = sorted(
            record.identity for record in self.tests.values()
            if any(pairing.unfinished() for pairing in list(record.runs.values()) + list(record.cases.values())))
        if (self.runs.unfinished() or started_open) and self.ran_again is None:
            self.problems.append(
                f"the test process ended before the run finished: {len(started_open)} tests started and not ended"
                + (f" ({', '.join(started_open)})" if started_open else "")
                + f"; {self.runs.unfinished()} of {len(self.runs.starts)} test runs started and never ended")
        for suite, pairing in sorted(self.suites.items()):
            if pairing.unfinished() and self.ran_again is None:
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
        starved = stop.get("starved") if isinstance(stop.get("starved"), dict) else None
        self.hang = {
            "intervalSeconds": interval, "stoppedWith": signal, "processes": processes,
            "pendingWaits": pending_waits(stop.get("journal")), "starved": starved,
        }
        if starved is not None and starved.get("rerun"):
            return
        if starved is not None:
            self.problems.append(
                f"STARVED again: no test ended for {interval} s while the Mac had no processor to give "
                f"({starved.get('verdict') or 'no verdict line'}); this was the one rerun, so its unfinished tests "
                "are not judged")
            return
        self.problems.append(
            f"HANG: no test ended for {interval} s, so the watchdog stopped swift test ({processes} processes) with "
            f"{signal}; nothing retries, and every unfinished test is a hang work item with its pending waits")

    @property
    def ran_again(self) -> str | None:
        """The label of the call that ran this starved call's unfinished tests once more, or None."""
        starved = (self.hang or {}).get("starved") or {}
        return starved.get("rerun") or None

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
        self.classes = Classes(arguments.classes)
        self.budgets = read_budgets(arguments.budgets)
        self.run_seconds = arguments.run_seconds
        self.lint_seconds = arguments.lint_seconds
        # None: skips are reported as skipped and judged as before (the report's own tests); otherwise every skipped
        # test is "not run", and one this allow-list does not name fails the run.
        self.expected_skips = None if arguments.expected_skips is None else read_expected_skips(arguments.expected_skips)
        self.failures: list[str] = []
        self.tests: list[dict] = []
        self.work_items: list[dict] = []
        self.slow: list[dict] = []

    def judge(self) -> None:
        """Reads every stream and collects every reason the run fails."""
        if not self.streams:
            self.failures.append("the run made no swift test call with an event stream to judge")
        for stream in self.streams:
            stream.read()
            for problem in stream.problems:
                self.failures.append(f"{stream.label}: {problem}")
            if stream.status != 0 and stream.ran_again is None:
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
        self.judge_reruns()

    def judge_reruns(self) -> None:
        """Every unfinished test of a starved call that ran again has a record in its rerun's stream, so none goes
        unjudged."""
        by_label = {stream.label: stream for stream in self.streams}
        for stream in self.streams:
            rerun = stream.ran_again
            if rerun is None:
                continue
            judged = {record.identity for record in by_label[rerun].tests.values()} if rerun in by_label else set()
            for record in sorted(stream.tests.values(), key=lambda item: item.identity):
                if record.outcome() == "unfinished" and record.identity not in judged:
                    self.failures.append(
                        f"UNJUDGED {record.identity} ({stream.label}): starved, and its rerun {rerun} has no record of it")

    def judge_test(self, stream: Stream, record: TestRecord) -> int:
        """Judges one test of one stream; returns 1 when it failed."""
        outcome = record.outcome()
        if outcome == "unfinished" and stream.ran_again is not None:
            # Starved, not failed: the rerun judges it.
            outcome = f"ran again in {stream.ran_again}"
        test_class = self.classes.class_of(record.identity)
        reason = None
        if outcome == "skipped" and self.expected_skips is not None:
            outcome = "not run"
            reason = self.expected_skips.get(record.identity)
            if reason is None:
                self.failures.append(
                    f"NOT RUN {record.identity} ({stream.label}): skipped, and scripts/expected-skips.txt does not "
                    "name it; make it run, or add it there with the reason it cannot")
        entry = {
            "id": record.identity, "fullID": record.test_id, "suite": stream.label, "file": record.file,
            "outcome": outcome, "class": test_class, "iterations": record.iterations(),
            "failedIterations": record.failed_iterations(), "seconds": record.seconds(),
            "secondsAre": "own" if self.measures_own(stream) else "queue-inclusive", "cases": record.case_summaries(),
            "issues": [issue["text"] for issue in record.issues],
        }
        if outcome == "not run":
            entry["notRunBecause"] = reason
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
        if self.measures_own(stream) and outcome not in ("skipped", "not run"):
            self.judge_cost(stream, record, test_class)
        return 1 if outcome == "failed" else 0

    def measures_own(self, stream: Stream) -> bool:
        """Whether the call ran serially, so its durations are the tests' own: every call of `cost`."""
        return self.mode == "cost"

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
            "tests": self.tests, "slow": self.slow,
            "totals": self.suite_totals() if self.mode == "run" else [],
        }

    def markdown(self) -> str:
        """build/test-report.md."""
        lines = [f"# Test report ({self.mode})", ""]
        for stream in self.streams:
            starved = (stream.hang or {}).get("starved")
            if starved is not None:
                rerun = starved.get("rerun")
                lines.append(
                    f"STARVED, NOT A TEST FAILURE: {stream.label} stopped while the Mac had no processor to give it "
                    f"({starved.get('verdict') or 'no verdict line'}); "
                    + (f"its unfinished tests ran again once, as {rerun}, which judges them." if rerun
                       else "it was the one rerun, so its unfinished tests are not judged and the run fails."))
                lines.append("")
        lines.append("Result: **FAILED**" if self.failures else "Result: passed")
        lines.append("")
        if self.mode == "run":
            lines.append(
                "Durations come from a parallel run and include the time each test waited for the others "
                "(queue-inclusive); they never fail a run. `scripts/test.sh cost` measures each test's own duration.")
        else:
            lines.append(
                "Durations come from serial runs (`--no-parallel`): each is the test's own. Over target is a slow "
                "work item; over ceiling also fails the run.")
        lines.append("")
        counts: dict[str, int] = {}
        for test in self.tests:
            counts[test["outcome"]] = counts.get(test["outcome"], 0) + 1
        lines.append("Tests: " + (", ".join(f"{count} {outcome}" for outcome, count in sorted(counts.items())) or "none"))
        lines.append("")
        if self.failures:
            lines += ["## Why the run failed", ""] + [f"- {failure}" for failure in self.failures] + [""]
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
        not_run = [test for test in self.tests if test["outcome"] == "not run"]
        if not_run:
            lines += ["## Not run (skipped; not passed)", ""]
            for test in sorted(not_run, key=lambda test: test["id"]):
                why = test.get("notRunBecause") or "NOT ALLOWED: scripts/expected-skips.txt does not name it"
                lines.append(f"- `{test['id']}` ({test['suite']}): {why}")
            lines.append("")
        stopped = [stream for stream in self.streams if stream.hang is not None and stream.hang.get("starved") is None]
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
    """Judges a run and writes its reports."""
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n", 1)[0])
    parser.add_argument("--mode", choices=("run", "cost"), required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--classes", required=True)
    parser.add_argument("--budgets", required=True)
    parser.add_argument("--json", required=True)
    parser.add_argument("--markdown", required=True)
    parser.add_argument("--work-items", required=True)
    parser.add_argument("--run-seconds", type=float)
    parser.add_argument("--lint-seconds", type=float)
    parser.add_argument("--expected-skips")
    arguments = parser.parse_args()
    try:
        report = Report(arguments)
        report.judge()
    except InputError as error:
        print(f"test-report: {error}", file=sys.stderr)
        return 2
    write_atomically(arguments.json, json.dumps(report.as_json(), indent=2, sort_keys=True) + "\n")
    write_atomically(arguments.markdown, report.markdown() + "\n")
    write_atomically(arguments.work_items, json.dumps(report.work_items, indent=2, sort_keys=True) + "\n")
    for failure in report.failures:
        print(f"test-report: {failure}", file=sys.stderr)
    passed = sum(1 for test in report.tests if test["outcome"] == "passed")
    not_run = sum(1 for test in report.tests if test["outcome"] == "not run")
    print(
        f"test-report: {len(report.tests)} tests, {passed} passed"
        + (f", {not_run} not run" if not_run else "")
        + f"; {'FAILED' if report.failures else 'passed'} "
        f"({arguments.markdown}, {len(report.work_items)} work items in {arguments.work_items})")
    return 1 if report.failures else 0


if __name__ == "__main__":
    sys.exit(main())
