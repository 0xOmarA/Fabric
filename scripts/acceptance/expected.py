"""The table's expected results (`expected.txt`, one row a line: id, expected result, why) and the surprises of a run:
every row whose result differs from what the file expects, so a whole-table run is read in one glance. A row that
passes where the file says it fails is a surprise too, and so is a row the file does not name.

    surprises({"A1": "pass", "B19": "pass", "E2": "skipped: …"})   # → ["B19: expected FAILS-FOR-THE-APP (…), read pass"]
"""

from __future__ import annotations

from pathlib import Path
from typing import Dict, List, Optional, Tuple

FILE = Path(__file__).resolve().parent / "expected.txt"
KINDS = ("PASS", "FAILS-FOR-THE-APP", "FAILS-FOR-THE-ROW", "FAILS-FOR-US", "NOT-RUN")


def load(path: Path = FILE) -> Dict[str, Tuple[str, str]]:
    """Each row's expected result and why, by id. A line with an unknown result is refused (raises ValueError), so a
    misspelt expectation never reads as a surprise-free run; so is a row named on two lines. The file merges as a union
    (`.gitattributes`: two branches that each add a row keep both lines), and two branches that change one row's line
    two ways then leave it named twice, which this refuses, so the clash fails the runner's Python set instead of one
    line quietly winning."""
    expected: Dict[str, Tuple[str, str]] = {}
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 2 or parts[1] not in KINDS:
            raise ValueError(f"{path.name}:{number}: expected one of {', '.join(KINDS)} after the row's id: {line!r}")
        if parts[0] in expected:
            raise ValueError(f"{path.name}:{number}: {parts[0]} is named on an earlier line too: {line!r}")
        expected[parts[0]] = (parts[1], parts[2] if len(parts) > 2 else "")
    return expected


def kind_of(result: str) -> str:
    """The run's result in the file's terms: "pass", "fail", or not run (skipped, not applicable)."""
    if result == "pass":
        return "PASS"
    if result == "fail":
        return "FAIL"
    return "NOT-RUN"


def surprises(results: Dict[str, str], path: Path = FILE) -> List[str]:
    """Each row of `results` whose result differs from the file's expectation, in the run's order."""
    try:
        expected = load(path)
    except (OSError, ValueError) as error:
        return [f"the expected results could not be read ({error}); every result is unchecked"]
    found: List[str] = []
    for row, result in results.items():
        wanted: Optional[Tuple[str, str]] = expected.get(row)
        got = kind_of(result)
        if wanted is None:
            found.append(f"{row}: not in {path.name}, read {result}")
            continue
        kind, why = wanted
        matches = (got == kind) or (got == "FAIL" and kind.startswith("FAILS-"))
        if not matches:
            found.append(f"{row}: expected {kind} ({why[:120]}), read {result[:120]}")
    return found
