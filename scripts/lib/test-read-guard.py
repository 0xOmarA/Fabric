"""Keep a failing AppKit lookup or a deliberate crash from killing an entire test process."""

import re
import sys
from pathlib import Path

COLLECTIONS = "subviews|arrangedSubviews|items|itemArray|windows|orderedWindows|children|sublayers|tableColumns|rows|cells"
INDEX = r"([0-9]+|[A-Za-z0-9_.()?! ]*\.count - [0-9]+)"
# kind, pattern, what to do instead.
READS = [
    (re.compile(r"\.(first|last)!"), "use try #require(….first) or #require(….last)"),
    (re.compile(r"(\.(" + COLLECTIONS + r")|accessibilityChildren\(\)\??)\[" + INDEX + r"\]"),
     "read it with try checked(n, of: …, \"what it is\")"),
    (re.compile(r"(view\(atColumn: *[^,]+, *row|rowView\(atRow): *[0-9]+ *[,)]"),
     "give the row as try checkedRow(n, of: table.numberOfRows, \"which table\")"),
]
CRASH = re.compile(
    r"kill +-(s +)?(SIG)?(ABRT|SEGV|BUS|ILL|TRAP|6|11|10|4|5)\b|\b(kill|raise|pthread_kill|killpg)\([^)]*\bSIG(ABRT|SEGV|BUS|ILL|TRAP)\b"
    r"|signal\.SIG(ABRT|SEGV|BUS|ILL|TRAP)\b|\bos\.abort\(|(^|[^A-Za-z_.])abort\(\)|__builtin_trap\(|\bfatalError\(")
CRASH_INSTEAD = "end it with SIGTERM or SIGKILL, or show the crash with an exit status"
CRASH_FILE_HANDLER = "fabric_crash_file_install("
# The file holding the most reads by a bare name the tree may hold (115 on 2026-11-16), lowered as they go.

def failures():
    for path in (*Path("Tests").rglob("*"), *Path("scripts").rglob("test_*.py")):
        if "Fixtures" in path.parts or path.suffix not in {".swift", ".c", ".m", ".py", ".sh"} or not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        handler = CRASH_FILE_HANDLER in text
        for number, line in enumerate(text.splitlines(), 1):
            code = line.partition("//")[0]
            if path.suffix == ".swift" and "indices.contains(" not in code:
                for pattern, advice in READS:
                    for match in pattern.finditer(code):
                        if code[match.end():match.end() + 1] != "?":
                            yield f"{path}:{number}: {match.group(0).strip()}: {advice}"
            if not handler:
                match = CRASH.search(code)
                if match and (match.group(0).startswith("kill") or not code[:match.start()].endswith('"')):
                    yield f"{path}:{number}: {match.group(0).strip()}: {CRASH_INSTEAD}"


if __name__ == "__main__":
    errors = list(failures())
    if errors:
        sys.exit("\n".join(errors))
