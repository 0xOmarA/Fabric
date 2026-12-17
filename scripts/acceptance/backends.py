"""The driver's two backends and how they differ.

`axdrive` reaches the app's windows in one of two ways, with the same commands and the same output:

- outside: through the Accessibility API by process id, as VoiceOver does. This is the real thing and the only backend
  whose results are the record in docs/ACCEPTANCE.md. While the login session is locked, macOS gives an outside process
  none of the app's windows, so no row can drive a window then.
- in-app: a test copy of the bundle (started with `FABRIC_SUITE_DRIVER=<socket>`, a path inside its data root) answers
  the driver's requests itself, walking its own accessibility tree through the NSAccessibility methods the system calls
  on its behalf (`axdrive --in-app <socket> ...`). It works with the screen locked; what it sees can differ from what
  VoiceOver gets.

`choose` picks one for a run; `Comparison` walks both while a row runs on the outside backend and lists every
difference in the trees and in what each query finds.
"""

from __future__ import annotations

import difflib
from typing import Any, Callable, Dict, List, Optional, Tuple

AUTO, OUTSIDE, IN_APP = "auto", "outside", "in-app"
CHOICES = (AUTO, OUTSIDE, IN_APP)
# The commands the in-app backend answers; every other command (launch, place, area, windows of every process, trusted,
# locked) always runs outside.
IN_APP_COMMANDS = ("tree", "find", "press", "action", "set", "focus", "select", "menu", "onscreen", "resize")
# The fields of a tree line that the comparison checks.
FIELDS = ("role", "subrole", "title", "description", "value", "placeholder", "identifier", "enabled", "focused",
          "actions", "valueSettable", "children")


def choose(requested: str, locked: bool) -> str:
    """The backend of a run: the one asked for, or with `auto` the outside one on a lit screen and the in-app one while
    the screen is locked."""
    if requested not in CHOICES:
        raise ValueError(f"--driver must be one of {', '.join(CHOICES)}, not {requested!r}")
    if requested == AUTO:
        return IN_APP if locked else OUTSIDE
    return requested


def describe(driver: str, locked: bool, requested: str = AUTO) -> str:
    """The line a run prints about its backend: which one, and why."""
    if requested != AUTO:
        reason = f"--driver {requested}"
    else:
        reason = "--driver auto, the screen is locked" if locked else "--driver auto, the screen is lit"
    if driver == OUTSIDE:
        return f"driver: outside ({reason}; Accessibility by process id, what VoiceOver gets); this run can be the record"
    return f"driver: in-app ({reason}; the app walks its own accessibility tree); its result is printed and is not the record"


# MARK: Comparing the backends


def signature(node: Dict[str, Any]) -> Tuple[str, ...]:
    """What identifies an element across the two backends: role, subrole, title, description and identifier."""
    return tuple(str(node.get(k, "")) for k in ("role", "subrole", "title", "description", "identifier"))


def name(node: Dict[str, Any]) -> str:
    """A short human name of an element."""
    words = node.get("title") or node.get("description") or node.get("identifier") or node.get("value") or ""
    words = str(words).replace("\n", " ")
    return f"{node.get('role') or '?'}" + (f" “{words[:60]}”" if words else "")


class Tree:
    """A tree line list as nested nodes: each line's children are the lines one path segment below it."""

    def __init__(self, lines: List[Dict[str, Any]]):
        self.nodes = {line["path"]: line for line in lines}
        self.kids: Dict[str, List[str]] = {}
        self.roots: List[str] = []
        for line in lines:
            path = line["path"]
            parent, _, _ = path.rpartition("/")
            if parent and parent in self.nodes:
                self.kids.setdefault(parent, []).append(path)
            elif not parent:
                self.roots.append(path)

    def size(self, path: str) -> int:
        return 1 + sum(self.size(kid) for kid in self.kids.get(path, []))


def tree_differences(outside: List[Dict[str, Any]], inside: List[Dict[str, Any]]) -> List[str]:
    """Every difference between the outside and the in-app tree of the same moment: elements one side has and the
    other lacks (aligned by role and names at each level, with how many elements lie below them), and the fields that
    differ on elements both have. Each line names the element by its path on the outside backend where it has one."""
    left, right = Tree(outside), Tree(inside)
    found: List[str] = []

    def compare_lists(a: List[str], b: List[str]) -> None:
        matcher = difflib.SequenceMatcher(a=[signature(left.nodes[p]) for p in a],
                                          b=[signature(right.nodes[p]) for p in b], autojunk=False)
        for tag, a0, a1, b0, b1 in matcher.get_opcodes():
            if tag == "equal":
                for pa, pb in zip(a[a0:a1], b[b0:b1]):
                    compare(pa, pb)
                continue
            pairs = min(a1 - a0, b1 - b0) if tag == "replace" else 0
            for offset in range(pairs):
                pa, pb = a[a0 + offset], b[b0 + offset]
                if left.nodes[pa].get("role") == right.nodes[pb].get("role"):
                    compare(pa, pb)
                else:
                    only("outside", left, pa)
                    only("in-app", right, pb)
            for pa in a[a0 + pairs:a1]:
                only("outside", left, pa)
            for pb in b[b0 + pairs:b1]:
                only("in-app", right, pb)

    def only(side: str, tree: Tree, path: str) -> None:
        below = tree.size(path) - 1
        found.append(f"only {side}: {name(tree.nodes[path])} at {side} path {path}"
                     + (f" with {below} element{'s' if below != 1 else ''} below it" if below else ""))

    def compare(pa: str, pb: str) -> None:
        a, b = left.nodes[pa], right.nodes[pb]
        for field in FIELDS:
            if a.get(field) != b.get(field):
                found.append(f"{name(a)} at {pa}: {field} outside {a.get(field)!r}, in-app {b.get(field)!r}")
        compare_lists(left.kids.get(pa, []), right.kids.get(pb, []))

    compare_lists(left.roots, right.roots)
    return found


class Comparison:
    """The differences between the backends seen while one row runs on the outside backend: before each tree the row
    reads, the same tree from the app itself; before each action, what each backend's query finds. A tree is compared
    only when two outside walks around the in-app one agree, so a window that changes meanwhile gives no false
    difference. Each difference is counted once, with how many walks showed it."""

    def __init__(self) -> None:
        self.seen: Dict[str, int] = {}
        self.order: List[str] = []
        self.walks = 0
        self.unsettled = 0
        self.queries = 0

    def add(self, line: str) -> None:
        if line not in self.seen:
            self.order.append(line)
            self.seen[line] = 0
        self.seen[line] += 1

    def trees(self, outside: Callable[[], List[Dict[str, Any]]], inside: Callable[[], List[Dict[str, Any]]]) -> None:
        for _ in range(3):
            before = outside()
            mine = inside()
            after = outside()
            if before == after:
                self.walks += 1
                for line in tree_differences(before, mine):
                    self.add(line)
                return
        self.unsettled += 1

    def query(self, command: str, query: str, outside: Optional[Dict[str, Any]], inside: Optional[Dict[str, Any]]) -> None:
        self.queries += 1
        if outside is None and inside is None:
            return
        if outside is None or inside is None:
            missing = "outside" if outside is None else "in-app"
            other = inside if outside is None else outside
            self.add(f"{command} {query}: the {missing} backend finds no element; the other finds {name(other or {})}")
            return
        if signature(outside) != signature(inside):
            self.add(f"{command} {query}: outside finds {name(outside)} at {outside.get('path')}, in-app finds "
                     f"{name(inside)} at {inside.get('path')}")

    def report(self) -> List[str]:
        head = (f"{self.walks} tree walks compared ({self.unsettled} skipped while the window changed), "
                f"{self.queries} queries compared, {len(self.order)} differences")
        return [head] + [f"{line} (in {self.seen[line]} walk{'s' if self.seen[line] != 1 else ''})"
                         for line in self.order]
