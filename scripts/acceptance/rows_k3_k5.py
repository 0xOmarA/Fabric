"""K3 and K5: the test run's time and flaky tests, read from the machine limiter's own records; no app is launched.

K3. The lead's full check of a commit runs every suite, one after another, as limiter jobs labelled
"merge check <commit>: <suite>", and the full lint as "merge check <commit>: lint". The row takes the newest commit whose
check holds every suite and the lint, each ended with exit 0, and compares the run's time (the suites' own wall times added, which is what one run of them in a row takes; the
build before them is left out) with `scripts/test-budgets.txt`'s `all`, and the lint's with its `lint`. A job's time is
from its start to its end, not its wait for a place. The Mac's load at each start and end is reported beside it: a run
on a loaded Mac is slower than its budget says, and the row says so without excusing it.

K5. `flaky.py` reads every test job of the last `K5_DAYS` days (2 by default) and lists each test that both passed and
failed on one commit in the lead's folders, which run only committed trees. The row fails when the list is not empty.
"""

from __future__ import annotations

import json
import os
import re
import time
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Dict, List, Optional

import flaky
import kit
from kit import Row, row

SUITES = ("unit", "ui", "system", "integration", "interop", "calls", "design", "gui")
CHECK = re.compile(r"^merge check (?P<commit>[0-9a-f]{7,40}): (?P<part>\w+)$")


@dataclass
class Timed:
    """One finished job of a check."""
    part: str
    seconds: float
    exit: Optional[int]
    load: str
    id: str


def budgets(repo: Path = kit.REPO) -> Dict[str, float]:
    """The budgets of scripts/test-budgets.txt by name ("all", "lint", each suite)."""
    found: Dict[str, float] = {}
    for line in (repo / "scripts" / "test-budgets.txt").read_text().splitlines():
        words = line.split("#", 1)[0].split()
        if len(words) == 2 and re.fullmatch(r"\d+(\.\d+)?", words[1]):
            found[words[0]] = float(words[1])
    return found


def checks(records: List[dict]) -> Dict[str, Dict[str, Timed]]:
    """The finished jobs of each commit's check, by commit and part (the last job of a part counts)."""
    found: Dict[str, Dict[str, Timed]] = {}
    for data in sorted(records, key=lambda d: d.get("started") or 0):
        match = CHECK.match(data.get("label", ""))
        if match and data.get("started") and data.get("ended"):
            found.setdefault(match.group("commit"), {})[match.group("part")] = Timed(
                match.group("part"), data["ended"] - data["started"], data.get("exit"),
                (f"load {data['load_start']} → {data.get('load_end', '?')}" if "load_start" in data else "load not recorded"),
                data["id"])
    return found


def complete(parts: Dict[str, Timed]) -> bool:
    return all(p in parts and parts[p].exit == 0 for p in SUITES + ("lint",))


def newest_complete(records: List[dict]) -> Optional[tuple]:
    """(commit, parts) of the newest check that holds every suite and the lint, each passed."""
    ordered = checks(records)
    whole = [(c, p) for c, p in ordered.items() if complete(p)]
    return max(whole, key=lambda cp: max(int(t.id[:4] + t.id[5:11]) for t in cp[1].values())) if whole else None


def done_records(since: str) -> List[dict]:
    folder = flaky.STATE / "jobs" / "done"
    found = []
    for path in sorted(folder.glob("*.json")):
        if path.stem[:len(since)] >= since:
            try:
                found.append(json.loads(path.read_text()))
            except (OSError, ValueError):
                continue
    return found


def days_back(days: int) -> str:
    """The job id prefix (MMDD) of `days` days ago."""
    return (datetime.now() - timedelta(days=days)).strftime("%m%d")


@row("K3", "The full test run is green in under ten minutes and lint under thirty seconds")
def k3(t: Row) -> None:
    limits = budgets()
    records = done_records(days_back(int(os.environ.get("K3_DAYS", "3"))))
    found = newest_complete(records)
    if found is None:
        raise kit.Fail(f"no check in the limiter's records of the last {os.environ.get('K3_DAYS', '3')} days holds "
                       f"every suite ({', '.join(SUITES)}) and the lint, each passed")
    commit, parts = found
    for part in SUITES + ("lint",):
        timed = parts[part]
        t.note(f"{part}: {timed.seconds:.0f} s (job {timed.id}, {timed.load})")
    total = sum(parts[s].seconds for s in SUITES)
    lint = parts["lint"].seconds
    over = [f"{s} {parts[s].seconds:.0f} s against {limits[s]:.0f} s" for s in SUITES
            if s in limits and parts[s].seconds > limits[s]]
    if over:
        t.note(f"suites over their own budgets: {'; '.join(over)}")
    problems = []
    if total > limits.get("all", 600):
        problems.append(f"the full run of {commit} took {total:.0f} s, the suites one after another, against "
                        f"{limits.get('all', 600):.0f} s")
    if lint > limits.get("lint", 30):
        problems.append(f"the full lint of {commit} took {lint:.0f} s against {limits.get('lint', 30):.0f} s")
    if problems:
        raise kit.Fail("; ".join(problems))
    t.note(f"the full run of {commit}, every suite passed, took {total:.0f} s and its lint {lint:.0f} s")


@row("K5", "No flaky test")
def k5(t: Row) -> None:
    since = days_back(int(os.environ.get("K5_DAYS", "2")))
    started = time.monotonic()
    found = flaky.survey(flaky.STATE, since)
    listed = flaky.flakes(found)
    t.note(f"{len(found)} test jobs since {since} with {sum(len(j.outcomes) for j in found)} outcomes, "
           f"{sum(1 for j in found if j.lead)} of them in the lead's folders, read in {time.monotonic() - started:.0f} s")
    for flake in listed:
        t.note(f"{flake.file + '/' if flake.file else ''}{flake.test} at {flake.commit}: passed in "
               f"{', '.join(flake.passed[:3])}, failed in {', '.join(flake.failed[:3])}")
    if listed:
        raise kit.Fail(f"{len(listed)} test(s) both passed and failed on one commit in the lead's folders")
