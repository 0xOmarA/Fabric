"""Whether a Swift Testing run's own record says it ended, for runners that judge a test process by its exit status.

Usage: run-ended.py STREAM [CONSOLE]
       run-ended.py --none-started STREAM

STREAM is the run's event stream (`--event-stream-output-path`), CONSOLE what the test process printed. A test process
that ends early with status 0 (a test that calls `exit(0)`, or that runs AppKit's event loop until something tells the
application to terminate, which exits the process) leaves a run that never ended: a test, case or suite that started
and never ended, no `runEnded` event, and no final "Test run with N tests" line. The run ended when every `testStarted`
and `testCaseStarted` event has its ended event, the stream holds `runEnded`, and, with CONSOLE, its last
"Test run with N tests" line names as many tests as the stream says started or skipped. Exits 0 when it ended; otherwise prints
"the test process ended before the run finished: ..." naming every test and suite that started and did not end, and
exits 1.

With --none-started it says instead whether the run selected no test at all, which is what a process that exits 69
(Swift Testing's status when the arguments select no test) must show: no test or test case started, and every run that
started ended. Exits 0 when so; otherwise prints what started and exits 1. A filter that matches nothing in one of
several bundles is not a failure (scripts/test-target.sh), but a process that exits 69 after starting tests is.

scripts/test-target.sh and scripts/test.sh's `report` suite judge their test processes with it; scripts/test.sh's
other suites judge theirs with scripts/test-report.py, which pairs the same events.
"""
import collections
import json
import re
import sys

# A function test's ID ends with its source location (`File.swift:line:column`).
LOCATION_SUFFIX = re.compile(r"/[^/]+:\d+:\d+$")


def unended(stream_path):
    """The run's facts: runs started and ended, the function tests that started, and the tests and suites (by name)
    that started and did not end, from the event stream at `stream_path`."""
    kinds, starts, ends = {}, collections.Counter(), collections.Counter()
    runs, skipped = collections.Counter(), set()
    with open(stream_path, encoding="utf-8", errors="replace") as stream:
        for line in stream:
            try:
                record = json.loads(line)
                payload = record["payload"]
            except (ValueError, KeyError, TypeError):
                continue  # The last line of a process that was cut off may be partial.
            if record.get("kind") == "test" and isinstance(payload.get("id"), str):
                kinds[payload["id"]] = payload.get("kind")
                continue
            kind, test = payload.get("kind"), payload.get("testID")
            if kind in ("runStarted", "runEnded"):
                runs[kind] += 1
            elif kind == "testSkipped" and isinstance(test, str):
                skipped.add(test)
            elif kind in ("testStarted", "testEnded", "testCaseStarted", "testCaseEnded") and isinstance(test, str):
                case = (payload.get("_testCase") or {}).get("id") if "Case" in kind else "-"
                key = (test, payload.get("iteration"), "case" in kind.lower(), case)
                (starts if kind.endswith("Started") else ends)[key] += 1
    # The final line counts every function test the run planned, the skipped ones too (2026-11-13: 181 bundles of the
    # limiter's logs named started plus skipped).
    started_functions = {key[0] for key in starts if not key[2]} | skipped
    started_functions = {test for test in started_functions if kinds.get(test, "function") == "function"}
    open_tests, open_suites = set(), set()
    for key, count in starts.items():
        if count > ends[key]:
            name = LOCATION_SUFFIX.sub("", key[0])
            (open_suites if kinds.get(key[0]) == "suite" else open_tests).add(name)
    return runs, started_functions, sorted(open_tests), sorted(open_suites)


def none_started(stream_path):
    """--none-started: 0 when the stream shows a run that selected no test, else 1 with the reason printed."""
    try:
        runs, started, open_tests, open_suites = unended(stream_path)
    except OSError:
        # A process that selected nothing may end before it writes a stream; nothing in it says a test started.
        return 0
    began = {LOCATION_SUFFIX.sub("", test) for test in started}
    with open(stream_path, encoding="utf-8", errors="replace") as stream:
        for line in stream:
            try:
                payload = json.loads(line)["payload"]
            except (ValueError, KeyError, TypeError):
                continue
            if payload.get("kind") in ("testStarted", "testCaseStarted") and isinstance(payload.get("testID"), str):
                began.add(LOCATION_SUFFIX.sub("", payload["testID"]))
    reasons = []
    if began:
        reasons.append(f"{len(began)} tests started: {', '.join(sorted(began))}")
    if runs["runEnded"] < runs["runStarted"]:
        reasons.append("the run started and never ended (no runEnded event)")
    if reasons:
        print("; ".join(reasons))
        return 1
    return 0


def main():
    if sys.argv[1] == "--none-started":
        return none_started(sys.argv[2])
    stream_path = sys.argv[1]
    console_path = sys.argv[2] if len(sys.argv) > 2 else None
    lead = "the test process ended before the run finished"
    try:
        runs, started, open_tests, open_suites = unended(stream_path)
    except OSError:
        print(f"{lead}: it wrote no event stream at {stream_path}")
        return 1
    reasons = []
    if open_tests:
        reasons.append(f"{len(open_tests)} tests started and not ended: {', '.join(open_tests)}")
    if open_suites:
        reasons.append(f"{len(open_suites)} suites started and not ended: {', '.join(open_suites)}")
    if runs["runStarted"] == 0:
        reasons.append("the event stream holds no run")
    elif runs["runEnded"] < runs["runStarted"]:
        reasons.append("the run started and never ended (no runEnded event)")
    if console_path is not None:
        try:
            console = open(console_path, encoding="utf-8", errors="replace").read()
        except OSError:
            console = ""
        summaries = re.findall(r"Test run with (\d+) tests?\b", console)
        if not summaries:
            reasons.append('it printed no final "Test run with N tests" line')
        elif int(summaries[-1]) != len(started):
            reasons.append(f"its final line names {summaries[-1]} tests but {len(started)} started or were skipped")
    if reasons:
        print(f"{lead}: " + "; ".join(reasons))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
