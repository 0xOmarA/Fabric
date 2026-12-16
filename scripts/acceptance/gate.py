"""The gate of a build in one command (`scripts/acceptance/gate.sh`): the rows of `gate-plan.txt` in the plan's
order, each run exactly as the lead runs a row (`scripts/acceptance.sh --only ROW --instance N`, `--no-build` after
the first, the environment untouched), one row per call so the run can stop cleanly between two rows.

- It runs the plan's LAST group after everything (A14, launched as the Finder launches the app, without the suite's
  launch arguments: a stop there costs no other row).
- It runs the plan's FIRST group before everything: K11's password part alone (`FABRIC_PARTS="K11:Create Identity"`),
  whose first assertion is that no AutoFill list is beside the copy. A row of the plan with a PART runs only that part
  and reads in the report as "K11 (Create Identity alone)"; the same row runs whole where it stands again.
- If the first runner call fails to set up, the gate stops before any later row can reuse an older bundle.
- It stops the whole run at the first row whose output shows the system's password AutoFill list (`scan`): the kit's
  guard (`kit.AUTOFILL_STOP`), the kit's refusal (`kit.refuse_autofill`, "the system's AutoFill list is up"), or one of
  the list's own elements quoted as a read shows it ("Auto-Complete 2 Results", "1Password…"); nothing more runs
  beside it. A row's all-clear (`kit.AUTOFILL_CLEAR`) is never a sighting, nor is a sentence that only names the list's
  texts to say they are absent (the gate's first run, 2026-11-17 20:15, stopped on K11's all-clear, which did).
- It never passes `--may-come-forward`: the plan's three "front" rows run without it, and their front parts read NOT
  RUN; the lead runs them again by hand with the flag.
- It skips the plan's notification rows unless `--with-notifications` is given.
- At the end it prints ONE LINE PER ROW (the row, PASS, FAIL or NOT RUN, whether that is what `expected.txt`
  says, and for the owner's reports what he reported), then the owner's reports alone, each "shown" or "not shown",
  ready to paste into his note.
- `--dry` prints what it would run and runs nothing.

    scripts/acceptance/gate.sh [--dry] [--with-notifications] [--instance 9] [--keep]
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import expected  # noqa: E402

PLAN = HERE / "gate-plan.txt"
ACCEPTANCE = HERE.parent / "acceptance.sh"
# What a row's output names when the system's password list is up beside the copy (kit.AUTOFILL_STOP and the list's own
# element names, kit.AUTOFILL_NAMES); kept here as text so the gate reads them even from a runner that has no guard.
AUTOFILL_STOP = "A SYSTEM AUTOFILL LIST IS UP BESIDE THE COPY"
AUTOFILL_UP = "the system's AutoFill list is up"
AUTOFILL_CLEAR = "no element of the system's password AutoFill list is in the copy's window tree"
# One of the list's own elements as a read quotes it: its heading "Auto-Complete <n> Result(s)", or "1Password…" with the
# list's ellipsis. A sentence that names the bare words to say they are absent ("“Auto-Complete”, “1Password” or …")
# matches neither.
AUTOFILL_ELEMENT = re.compile(r"[“'\"](?:Auto-Complete\s+\d+\s+Results?|1Password…)")
RESULT = re.compile(r"^(PASS|FAIL|SKIP) ([A-Z][0-9A-Z]*)\b")
# The owner's reports, each as he reported it (from each row's own record of the report).
OWNER_REPORTS: Dict[str, str] = {
    "K13": "the rail kept a tile lit that was not the one whose content the window showed",
    "H4": "searching \"search\" listed \"research\"",
    "H5": "a search matched a message just because a letter was in it",
    "C2": "pictures must open in Fabric's own viewer, not a system window",
    "C6": "a picture sent in a thread did not fit the thread card or lost its proportions",
    "C7": "pictures loaded slowly, never, or left an empty place",
    "C8": "a picture opened as a blank document with a question mark (its file had no extension)",
    "B28": "the newest message was cut off at the bottom of an encrypted conversation",
    "B29": "a conversation of joins and profile changes swapped between two screens about three times a second",
    "B30": "when I send a message the app flickers for a few frames, as if it deleted all that is rendered and re-rendered it",
    "B31": "a blank band, and the newest message drawn below the end of the conversation until it was opened again",
    "B33": "one folded line at the top of an empty pane, and every row dropping as older rows arrived",
    "C9": "a message whose picture was replaced by an edit kept showing the old picture",
    "D5": "Mentions' D5 step",
}


# The variable that runs only some parts of a row (rows_reach_others.PARTS_SETTING).
PARTS_SETTING = "FABRIC_PARTS"
# The FIRST group's number in the plan's order: before group 1; the LAST group's: after every other.
FIRST = -1
LAST = 1000


class PlanRow:
    """One row of the plan: its group's number (FIRST for the group before everything), whether it needs the front or
    the notification permission, whether it is one of the owner's reports, and the one part it runs alone, if any."""

    def __init__(self, row: str, group: int, front: bool, permission: bool, owner: bool, shows: str,
                 part: Optional[str] = None):
        self.row, self.group, self.front, self.permission, self.owner, self.shows = row, group, front, permission, owner, shows
        self.part = part

    @property
    def key(self) -> str:
        """How the run and the report name it: the row, or the row and its one part."""
        return f"{self.row} ({self.part} alone)" if self.part else self.row

    def environment(self) -> Dict[str, str]:
        """What the row's call adds to the environment: the one part it runs, or nothing."""
        return {PARTS_SETTING: f"{self.row}:{self.part}"} if self.part else {}


def read_plan(text: str) -> List[PlanRow]:
    """The plan's rows in its order, from its FIRST group and its groups 1 to 5 (group 0 is the one-off commands of the
    unproven repairs, run by hand). A row named in two groups keeps its first place; a row's one part alone ("PART:" in
    the fourth column) is another entry than the whole row."""
    rows: List[PlanRow] = []
    seen = set()
    group = 0
    for line in text.splitlines():
        heading = re.match(r"^## (\d+|FIRST|LAST)\.", line)
        if heading:
            group = {"FIRST": FIRST, "LAST": LAST}.get(heading.group(1)) or int(heading.group(1))
            continue
        if group == 0 or line.startswith("#") or "|" not in line:
            continue
        cells = [c.strip() for c in line.split("|")]
        if len(cells) < 5 or not re.fullmatch(r"[A-Z][0-9A-Z]*", cells[0]):
            continue
        part = cells[3][len("PART:"):].strip() if cells[3].startswith("PART:") else None
        entry = PlanRow(cells[0], group, cells[1].startswith("FRONT"), cells[2] == "PERMISSION",
                        cells[3].startswith("OWNER"), cells[4], part)
        if entry.key in seen:
            continue
        seen.add(entry.key)
        rows.append(entry)
    return rows


def sighting(line: str) -> bool:
    """Whether `line` shows the system's AutoFill list beside the copy (never a row's all-clear)."""
    if AUTOFILL_CLEAR in line:
        return False
    return AUTOFILL_STOP in line or AUTOFILL_UP in line or AUTOFILL_ELEMENT.search(line) is not None


def echo(lines: Iterable[str]) -> Iterable[str]:
    for line in lines:
        print(line, end="", flush=True)
        yield line


def scan(lines: Iterable[str], row: str) -> Tuple[Optional[str], Optional[str]]:
    """What one row's output says: its result (PASS, FAIL or SKIP; None when the runner printed none) and the line that
    names the system's password list (None when no line does)."""
    result, autofill = None, None
    for line in lines:
        found = RESULT.match(line)
        if found and found.group(2) == row:
            result = found.group(1)
        if autofill is None and sighting(line):
            autofill = line.strip()
    return result, autofill


def command(row: str, instance: int, first: bool, keep: bool) -> List[str]:
    """How the lead runs one row: never with --may-come-forward."""
    argv = [str(ACCEPTANCE), "--only", row, "--instance", str(instance)]
    if not first:
        argv.append("--no-build")
    if keep:
        argv.append("--keep")
    return argv


def verdict(result: Optional[str]) -> str:
    return {"PASS": "PASS", "FAIL": "FAIL"}.get(result or "", "NOT RUN")


def as_expected(row: str, result: Optional[str], wanted: Dict[str, Tuple[str, str]]) -> str:
    """Whether `result` is what the expected file says of `row`."""
    if row not in wanted:
        return "SURPRISE (not in the expected file)"
    kind = wanted[row][0]
    got = verdict(result)
    matches = ((got == "PASS" and kind == "PASS") or (got == "FAIL" and kind.startswith("FAILS-"))
               or (got == "NOT RUN" and kind == "NOT-RUN"))
    return "as expected" if matches else f"SURPRISE (expected {kind})"


def report(rows: List[PlanRow], results: Dict[str, Optional[str]], wanted: Dict[str, Tuple[str, str]],
           absent: Iterable[str] = ()) -> List[str]:
    """One line per row that was due, then the owner's reports alone, "shown" or "not shown". A row of the plan this
    branch's runner does not have reads NOT ON THIS BRANCH and counts as not shown."""
    lines = ["== the gate, one line per row"]
    missing = set(absent)
    for plan_row in rows:
        if plan_row.key not in results:
            continue
        result = results[plan_row.key]
        owner = f"  owner: {OWNER_REPORTS.get(plan_row.row, plan_row.shows)}" if plan_row.owner else ""
        if plan_row.row in missing:
            lines.append(f"{plan_row.key:<5} {'NOT ON THIS BRANCH':<8}{owner}")
            continue
        lines.append(f"{plan_row.key:<5} {verdict(result):<8} {as_expected(plan_row.row, result, wanted)}{owner}")
    lines.append("")
    lines.append("== the owner's reports")
    for plan_row in rows:
        if plan_row.owner and plan_row.key in results:
            shown = "shown" if results[plan_row.key] == "PASS" else "not shown"
            lines.append(f"{shown}: {OWNER_REPORTS.get(plan_row.row, plan_row.shows)}")
    return lines


def runner_rows() -> set:
    """The rows this branch's runner has (its rows files loaded as the runner loads them)."""
    import kit
    import run
    run.load_rows()
    return set(kit.ROWS)


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(prog="gate.sh")
    parser.add_argument("--dry", action="store_true")
    parser.add_argument("--with-notifications", action="store_true")
    parser.add_argument("--instance", type=int, default=9)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args(argv)
    rows = read_plan(PLAN.read_text())
    try:
        wanted = expected.load()
    except (OSError, ValueError) as error:
        print(f"the expected results could not be read: {error}", file=sys.stderr)
        wanted = {}
    known = runner_rows()
    absent = [r.row for r in rows if r.row not in known]
    due = [r for r in rows if args.with_notifications or not r.permission]
    skipped = [r.row for r in rows if r not in due]
    results: Dict[str, Optional[str]] = {}
    first = True
    stopped: Optional[str] = None
    setup_failed = False
    for plan_row in due:
        if plan_row.row in absent:
            results[plan_row.key] = None
            print(f"not on this branch: {plan_row.row} (the runner has no such row)")
            continue
        argv_row = command(plan_row.row, args.instance, first, args.keep)
        added = plan_row.environment()
        shown_call = " ".join([f"{k}={v!r}" for k, v in added.items()] + argv_row)
        if args.dry:
            print("would run: " + shown_call + ("   # front part reads NOT RUN" if plan_row.front else ""))
            first = False
            continue
        group = {FIRST: "FIRST", LAST: "LAST"}.get(plan_row.group, f"group {plan_row.group}")
        print(f"== {plan_row.key} ({group}): {shown_call}", flush=True)
        with subprocess.Popen(argv_row, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1,
                              env={**os.environ, **added}) as process:
            assert process.stdout is not None
            result, autofill = scan(echo(process.stdout), plan_row.row)
        results[plan_row.key] = result
        if autofill is not None:
            stopped = f"{plan_row.key}: {autofill}"
            break
        if first and process.returncode not in (0, 1):
            setup_failed = True
            print(f"!! THE GATE STOPPED: {plan_row.key} did not set up the bundle (exit {process.returncode}); nothing more ran")
            break
        first = False
    if skipped:
        print(f"skipped, needing the notification permission (pass --with-notifications): {' '.join(skipped)}")
    if args.dry:
        return 0
    if stopped:
        print(f"!! THE GATE STOPPED: the system's password list is up beside the copy ({stopped}); nothing more ran")
    for line in report(rows, results, wanted, absent):
        print(line)
    return 1 if stopped or setup_failed or any(results.get(r.key) != "PASS" for r in due if r.key in results) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
