"""Finds the reads in test code that trap instead of failing, and the children a test crashes into a crash report.

Usage:
  /usr/bin/python3 -I scripts/lib/test-read-guard.py tree [--root DIR] [--bare-ceiling N]
  /usr/bin/python3 -I scripts/lib/test-read-guard.py changed --base REV [--head REV] [--root DIR]

The patterns live here and nowhere else: FabricToolingTests' `TestReadGuardTests` runs this script and asserts what it
prints, so the two cannot drift.

What it finds, in the Swift files under `Tests` (the lint fixtures and `TestReadGuardTests.swift`, which plants them,
excepted), outside a comment:
- unchecked reads (`read`): `.first!` or `.last!`; a subscript by a number, or by `….count - n`, of a collection a view,
  menu or window hands out (`subviews`, `arrangedSubviews`, `items`, `itemArray`, `windows`, `orderedWindows`,
  `children`, `sublayers`, `tableColumns`, `rows`, `cells`, `accessibilityChildren()`); `NSTableView.view(atColumn:
  row:makeIfNecessary:)` or `rowView(atRow:makeIfNecessary:)` at a row given as a number. Each traps or raises when the
  collection is shorter than the test assumed, ending the whole test process; FabricTestScratchTesting's
  `checked(_:of:_:)` and `checkedRow(_:of:_:)` fail the test with a sentence instead (six crashes on 2026-11-15);
- reads of the same collections by a bare name (`bare`, `rows[3]` of a local copy): 115 on 2026-11-16 in tests other
  work was changing, so the tree may hold at most `BARE_CEILING`, a number that only goes down;
- crashing children (`crash`), also in the runners' Python tests (`scripts/**/test_*.py`): SIGABRT, SIGSEGV, SIGBUS,
  SIGILL or SIGTRAP sent by name or number, `abort()`, `os.abort()`, `__builtin_trap()` and `fatalError(`, which make
  macOS write a crash report on the owner's Mac (18 `bash-…ips` on 2026-11-16), outside a file that installs the
  crash-file handler (`fabric_crash_file_install(`).
Left alone: a line that checks `indices.contains(` itself; a subscript read as an optional (`rows[7]?`, a dictionary's,
which never traps); a call named inside a string (another guard's list), though never a `kill` command, which is a
string by nature.

`tree` checks the whole tree: it prints every unchecked read and crashing child and the bare count, and exits 1 if
there is any of the first two or the count is above the ceiling. `changed` checks only the lines added between the
merge base of REV and HEAD (the working tree when --head is not given): it names each NEW read of any kind (bare ones
included) or crashing child as `path:line`, and exits 1 if there is one; a line it did not add is never blamed on it.
Each finding is one line, `path:line: kind: text: what to do instead`. It reads files only and builds nothing.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

COLLECTIONS = "subviews|arrangedSubviews|items|itemArray|windows|orderedWindows|children|sublayers|tableColumns|rows|cells"
INDEX = r"([0-9]+|[A-Za-z0-9_.()?! ]*\.count - [0-9]+)"
# kind, pattern, what to do instead.
READS: List[Tuple[str, "re.Pattern[str]", str]] = [
    ("read", re.compile(r"\.(first|last)!"), "use try #require(….first) or #require(….last)"),
    ("read", re.compile(r"(\.(" + COLLECTIONS + r")|accessibilityChildren\(\)\??)\[" + INDEX + r"\]"),
     "read it with try checked(n, of: …, \"what it is\")"),
    ("read", re.compile(r"(view\(atColumn: *[^,]+, *row|rowView\(atRow): *[0-9]+ *[,)]"),
     "give the row as try checkedRow(n, of: table.numberOfRows, \"which table\")"),
    ("bare", re.compile(r"(^|[^.A-Za-z0-9_])(" + COLLECTIONS + r")\[" + INDEX + r"\]"),
     "read it with try checked(n, of: …, \"what it is\")"),
]
CRASH = re.compile(
    r"kill +-(s +)?(SIG)?(ABRT|SEGV|BUS|ILL|TRAP|6|11|10|4|5)\b|\b(kill|raise|pthread_kill|killpg)\([^)]*\bSIG(ABRT|SEGV|BUS|ILL|TRAP)\b"
    r"|signal\.SIG(ABRT|SEGV|BUS|ILL|TRAP)\b|\bos\.abort\(|(^|[^A-Za-z_.])abort\(\)|__builtin_trap\(|\bfatalError\(")
CRASH_INSTEAD = "end it with SIGTERM or SIGKILL, or show the crash with an exit status"
CRASH_FILE_HANDLER = "fabric_crash_file_install("
# The most reads by a bare name the tree may hold: the count of 2026-11-16, to be lowered as they go.
BARE_CEILING = 115
# The file that plants every pattern on purpose, and the lint's planted sources.
OWN_TEST = "Tests/FabricToolingTests/TestReadGuardTests.swift"
FIXTURES = "Tests/FabricToolingTests/Fixtures/"


def is_read_file(path: str) -> bool:
    return path.startswith("Tests/") and path.endswith(".swift") and path != OWN_TEST and not path.startswith(FIXTURES)


def is_crash_file(path: str) -> bool:
    name = path.rsplit("/", 1)[-1]
    in_tests = path.startswith("Tests/") and path.endswith((".swift", ".py", ".sh", ".m", ".c"))
    in_runner_tests = path.startswith("scripts/") and name.startswith("test_") and name.endswith(".py")
    return (in_tests or in_runner_tests) and path != OWN_TEST and not path.startswith(FIXTURES)


def code_of(line: str, path: str) -> str:
    """The line up to its first `//` (a Swift or C comment, and in a script the rest after a URL's scheme)."""
    return line.split("//")[0]


def findings(path: str, number: int, line: str, handler_file: bool) -> List[Tuple[str, str]]:
    """(kind, `path:line: kind: text: what to do instead`) for each finding of `line`."""
    found = []
    code = code_of(line, path)
    if is_read_file(path) and "indices.contains(" not in code:
        for kind, pattern, instead in READS:
            for match in pattern.finditer(code):
                if code[match.end():match.end() + 1] == "?":
                    continue
                found.append((kind, f"{path}:{number}: {kind}: {match.group(0).strip()}: {instead}"))
    if is_crash_file(path) and not handler_file:
        match = CRASH.search(code)
        if match and (match.group(0).startswith("kill") or code[:match.start()][-1:] != '"'):
            found.append(("crash", f"{path}:{number}: crash: {match.group(0).strip()}: {CRASH_INSTEAD}"))
    return found


def tree(root: Path, ceiling: int) -> int:
    reads: List[str] = []
    bare: List[str] = []
    crashes: List[str] = []
    for file in sorted(list((root / "Tests").rglob("*")) + list((root / "scripts").rglob("test_*.py"))):
        if not file.is_file():
            continue
        path = file.relative_to(root).as_posix()
        if not (is_read_file(path) or is_crash_file(path)):
            continue
        text = file.read_text(encoding="utf-8", errors="replace")
        handler = CRASH_FILE_HANDLER in text
        for number, line in enumerate(text.split("\n"), start=1):
            for kind, finding in findings(path, number, line, handler):
                {"read": reads, "bare": bare, "crash": crashes}[kind].append(finding)
    for finding in reads + crashes:
        print(finding)
    if len(bare) > ceiling:
        for finding in bare:
            print(finding)
    print(f"test-read-guard: {len(reads)} unchecked reads, {len(bare)} reads by a bare name (ceiling {ceiling}), "
          f"{len(crashes)} crashing children")
    return 1 if reads or crashes or len(bare) > ceiling else 0


def git(root: Path, *arguments: str) -> str:
    return subprocess.run(["/usr/bin/git", "-C", str(root), *arguments], check=True, capture_output=True, text=True).stdout


def added_lines(root: Path, base: str, head: Optional[str]) -> Dict[str, List[Tuple[int, str]]]:
    """The lines added since the merge base of `base` and `head` (or HEAD for the working tree), by file."""
    merge_base = git(root, "merge-base", base, head or "HEAD").strip()
    diff = git(root, "diff", "--unified=0", "--no-color", "--no-ext-diff", merge_base, *([head] if head else []), "--",
               "Tests", "scripts")
    added: Dict[str, List[Tuple[int, str]]] = {}
    path: Optional[str] = None
    number = 0
    for line in diff.split("\n"):
        if line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@"):
            match = re.search(r"\+(\d+)", line)
            number = int(match.group(1)) if match else 0
        elif line.startswith("+") and path is not None:
            added.setdefault(path, []).append((number, line[1:]))
            number += 1
    return added


def changed(root: Path, base: str, head: Optional[str]) -> int:
    found: List[str] = []
    for path, lines in sorted(added_lines(root, base, head).items()):
        if not (is_read_file(path) or is_crash_file(path)):
            continue
        text = git(root, "show", f"{head}:{path}") if head else (root / path).read_text(encoding="utf-8", errors="replace")
        handler = CRASH_FILE_HANDLER in text
        for number, line in lines:
            found += [finding for _, finding in findings(path, number, line, handler)]
    for finding in found:
        print(finding)
    print(f"test-read-guard: {len(found)} new unchecked reads or crashing children in the changed lines")
    return 1 if found else 0


def main(arguments: List[str]) -> int:
    def option(name: str) -> Optional[str]:
        return arguments[arguments.index(name) + 1] if name in arguments and arguments.index(name) + 1 < len(arguments) else None

    root = Path(option("--root") or Path(__file__).resolve().parent.parent.parent)
    if arguments[:1] == ["tree"]:
        return tree(root, int(option("--bare-ceiling") or BARE_CEILING))
    if arguments[:1] == ["changed"] and option("--base"):
        return changed(root, option("--base") or "", option("--head"))
    print(__doc__, file=sys.stderr)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
