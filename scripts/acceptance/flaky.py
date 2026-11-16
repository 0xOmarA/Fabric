"""Tests that fail only sometimes, found in the machine limiter's own records: every test that both passed and failed on
the same commit.

Usage: /usr/bin/python3 scripts/acceptance/flaky.py [--since 1115] [--state DIR] [--all-folders] [--json]

The limiter (`.tools/testq/q`) keeps one record per job (`state/jobs/done/<id>.json`: label, folder, command, start and
end) and its whole output (`state/logs/<id>.log`). A test's outcome is read from the output as Swift Testing prints it
("Test name() passed after …" / "failed after …"; XCTest's "Test Case '-[Suite test]' passed (…)" too). A job's commit
is the one its label names (the lead's checks are labelled "merge check <commit>: <suite>"), else the commit the job's
folder had checked out when the job started, read from that folder's own HEAD log.

A folder's checked-out commit says nothing about edits not yet committed: a helper who takes a change out on purpose to
see a test fail runs on the same commit with other code. So only the folders that run nothing but committed trees (the
lead's check folders, `LEAD_FOLDERS`) are counted unless `--all-folders` is given; with it, a pair from a helper's folder
is listed as "possibly an edit". The exit status is 1 when a test both passed and failed, 0 otherwise.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

STATE = (Path(__file__).resolve().parents[2] / '.tools/testq/state')
# Folders that only ever run committed trees: the lead's full checks, its table runs and its merge scratch.
LEAD_FOLDERS = ("lead-check", "lead-table", "lead-merge-scratch")
SWIFT_TESTING = re.compile(r"\bTest (?:\"(?P<display>[^\"]+)\"|(?P<function>[A-Za-z_][\w]*\([^)]*\))) "
                           r"(?P<result>passed|failed) after\b")
XCTEST = re.compile(r"Test Case '-\[(?:\S+\.)?(?P<suite>\S+) (?P<test>\S+)\]' (?P<result>passed|failed) \(")
ISSUE = re.compile(r"\bTest (?:\"(?P<display>[^\"]+)\"|(?P<function>[A-Za-z_][\w]*\([^)]*\))) recorded an issue at "
                   r"(?P<file>[\w+-]+)\.swift:\d+")
COMMIT_IN_LABEL = re.compile(r"(?<![0-9a-zA-Z])([0-9a-f]{9,40})(?![0-9a-zA-Z])")


@dataclass
class Outcome:
    """One test's result in one job."""
    test: str
    file: str
    passed: bool
    job: str


@dataclass
class Job:
    """One finished limiter job."""
    id: str
    label: str
    cwd: str
    started: float
    log: Path
    commit: Optional[str] = None
    outcomes: List[Outcome] = field(default_factory=list)

    @property
    def lead(self) -> bool:
        return Path(self.cwd).name in LEAD_FOLDERS


def outcomes(text: str, job: str) -> List[Outcome]:
    """Every test outcome the output `text` prints; a failing test is placed in the file its issue names."""
    files: Dict[str, str] = {}
    for match in ISSUE.finditer(text):
        files.setdefault(match.group("display") or match.group("function"), match.group("file"))
    found: List[Outcome] = []
    for match in SWIFT_TESTING.finditer(text):
        name = match.group("display") or match.group("function")
        found.append(Outcome(name, files.get(name, ""), match.group("result") == "passed", job))
    for match in XCTEST.finditer(text):
        found.append(Outcome(match.group("test"), match.group("suite"), match.group("result") == "passed", job))
    return found


def head_at(folder: str, when: float, cache: Dict[str, List[Tuple[float, str]]]) -> Optional[str]:
    """The commit `folder` had checked out at `when` (seconds since the epoch), from its own HEAD log; None when the
    folder or its log is gone."""
    if folder not in cache:
        entries: List[Tuple[float, str]] = []
        try:
            path = subprocess.run(["git", "-C", folder, "rev-parse", "--git-path", "logs/HEAD"], capture_output=True,
                                  text=True, timeout=20).stdout.strip()
            log = Path(path) if Path(path).is_absolute() else Path(folder) / path
            for line in log.read_text(errors="replace").splitlines():
                head, _, _ = line.partition("\t")
                words = head.split()
                if len(words) >= 5 and words[-2].isdigit():
                    entries.append((float(words[-2]), words[1]))
        except (OSError, subprocess.SubprocessError):
            entries = []
        cache[folder] = entries
    before = [commit for stamp, commit in cache[folder] if stamp <= when]
    return before[-1][:12] if before else None


def jobs(state: Path, since: str) -> Iterable[Job]:
    """Every finished job whose id starts at or after `since` (ids are MMDD-HHMMSS-xxxx) and that ran tests."""
    for record in sorted((state / "jobs" / "done").glob("*.json")):
        if record.stem[:len(since)] < since:
            continue
        try:
            data = json.loads(record.read_text())
        except (OSError, ValueError):
            continue
        if data.get("class") not in ("test", "system", "ui", "unit") or not data.get("started"):
            continue
        log = Path(data.get("log") or state / "logs" / f"{record.stem}.log")
        if not log.is_file():
            continue
        yield Job(record.stem, data.get("label", ""), data.get("cwd", ""), float(data["started"]), log)


def survey(state: Path, since: str) -> List[Job]:
    """The jobs since `since` with their commits and test outcomes."""
    heads: Dict[str, List[Tuple[float, str]]] = {}
    found = []
    for job in jobs(state, since):
        named = COMMIT_IN_LABEL.search(job.label)
        job.commit = named.group(1)[:12] if named else head_at(job.cwd, job.started, heads)
        job.outcomes = outcomes(job.log.read_text(errors="replace"), job.id)
        if job.outcomes:
            found.append(job)
    return found


@dataclass
class Flake:
    """A test that both passed and failed on one commit."""
    test: str
    file: str
    commit: str
    passed: List[str]
    failed: List[str]
    lead: bool


def flakes(found: List[Job], all_folders: bool = False) -> List[Flake]:
    """Each test with a pass and a fail on the same commit, from the lead's folders only unless `all_folders`; a test
    is known by its name and, where a failure named it, its file."""
    by_job = {job.id: job for job in found}
    files: Dict[str, str] = {}
    for job in found:
        for outcome in job.outcomes:
            if outcome.file:
                files.setdefault(outcome.test, outcome.file)
    results: Dict[Tuple[str, str], Dict[bool, List[str]]] = defaultdict(lambda: {True: [], False: []})
    for job in found:
        if not job.commit or not (all_folders or job.lead):
            continue
        for outcome in job.outcomes:
            results[(outcome.test, job.commit)][outcome.passed].append(job.id)
    listed = []
    for (test, commit), seen in sorted(results.items()):
        if seen[True] and seen[False]:
            jobs_of = set(seen[True] + seen[False])
            listed.append(Flake(test, files.get(test, ""), commit, sorted(set(seen[True])), sorted(set(seen[False])),
                                all(by_job[j].lead for j in jobs_of)))
    return sorted(listed, key=lambda f: (not f.lead, f.file, f.test, f.commit))


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--since", default="", help="the first job id prefix to read, such as 1115 (default: all)")
    parser.add_argument("--state", type=Path, default=STATE)
    parser.add_argument("--all-folders", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    found = survey(args.state, args.since)
    listed = flakes(found, args.all_folders)
    runs = sum(len(j.outcomes) for j in found)
    if args.json:
        print(json.dumps([f.__dict__ for f in listed], indent=1))
    else:
        print(f"{len(found)} test jobs since {args.since or 'the first'} with {runs} test outcomes; "
              f"{sum(1 for j in found if j.lead)} of them in the lead's folders; "
              f"{len(listed)} test(s) both passed and failed on one commit"
              + ("" if args.all_folders else " (lead's folders only; --all-folders adds helpers' folders)"))
        for flake in listed:
            where = "" if flake.lead else " (a helper's folder: possibly an edit not committed)"
            print(f"- {flake.file + '/' if flake.file else ''}{flake.test} at {flake.commit}: passed in "
                  f"{len(flake.passed)} job(s) {', '.join(flake.passed[:4])}; failed in {len(flake.failed)} job(s) "
                  f"{', '.join(flake.failed[:4])}{where}")
    return 1 if listed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
