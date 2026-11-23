"""The rule every rows file keeps on signals, checked from its source before the runner loads it: a row ends or stops
an app only through `App.kill`, `App.freeze` and `App.resume` (kit.py), which signal nothing but a process the row
launched that still runs the row's own bundle. A rows file never calls `os.kill` or `os.killpg`, `signal.pthread_kill`,
the `kill`, `pkill` or `killall` programs, and never imports the runner's private `_send`. Stopping a child process
the row started itself with `subprocess.Popen` (`process.kill()`, `process.terminate()`) stays allowed: Popen signals
only its own child.

On 2026-11-13 one signal with a pid of -1 ended the owner's session; the runner's guards are in kit.py, and this check
keeps rows from going around them.

A second rule: a row that uses a facility only a debug build has (`DEBUG_ONLY`: fault injection through
`FABRIC_CRASH_POINTS`) declares it, `@row(..., debug_only=...)`, so the runner counts it as not applicable on a
release-configuration copy instead of failing it; and such a facility is named only inside a row that declares it.

A third rule: a row never calls the whole-window search under its old names, `steps.shows` and `steps.wait_shows`
(`RENAMED`). The room list previews a conversation's last message, so that search passed "the message shows in the
conversation" on the sidebar alone; a row says which it means: `steps.transcript_shows` / `wait_transcript_shows`
for the open conversation's messages, `steps.shows_anywhere` / `wait_shows_anywhere` for anything else.

A fourth rule: a rows file starts no matrix-nio peer host of its own (`peer_host.py`); the rows' other client is
`nio_peers`, one class for all, whose reads of what the device received page back through the room's history when no
sync carried an event. Thirteen copies did not, and B10 failed on it twice on 2026-11-15.

A fifth rule: a row finds a control by the name an assistive tool reads, its title OR its description
(`kit.named`, `kit.find_named`), never by one of the two alone. A SwiftUI control with an accessibility label has an
empty title and carries its name as the description, an AppKit one often the other way round; on 2026-11-17 A7, B20 and
K11 each waited for a button that was there under the other field. Found: in one `and` condition that compares a
control role (`CONTROL_ROLES`), an equality or `startswith` on `title` alone or `description` alone. A window, a sheet
or a menu item looked up by its title is not a control and stays allowed. The files still being repaired by their
owners are listed in `SINGLE_FIELD_EXCEPTIONS` with the reason; take a file out when its repair lands.

A sixth rule: a rows file never sets the search switch (`RUNNER_ONLY`): it never names `FABRIC_SUITE_SEARCH_ENGINE` and
never assigns `kit.SEARCH_ENGINE`; reading `kit.SEARCH_ENGINE` (to wait for the move when the file is selected) is allowed.
The run sets it for every launch (`run.py --search-engine`), so each row proves the engine the run names; a row that set
it itself would pass or fail on another engine than the one its run reports.

A sixth rule: a rows file never brings a process to the front itself. The one way is `notify.raise_app`, closed by
default (`notify.forward_refusal`: only a run with --may-come-forward, after ten minutes without input, or at once while
the lead's marker .build/owner-away in the main checkout says the owner is away from this Mac), because a
copy in front takes the menu bar and the keystrokes of the person at the Mac. Found: the driver's `raise` command in a
command list or as the command of a driver call (`app.ax("raise", …)`, `kit.drive(["raise", …])`).

A seventh rule: a row acts on an element of the transcript (a message, or a part of one: its failure line, a button or
a link in it, a reaction pill) only through `kit.act_on_message` (or `kit.act_again`), which finds it at the moment of
the act. The transcript recycles and reorders its row views, so a path read before the act can name no element (A17
failed so on 2026-11-17 21:33) or another message, and the act reaches that one: A17's cleanup could delete the wrong
message and pass. Found: an act (`App.click`, `press`, `right_click`, `select`, `set`, or a driver command that acts:
`app.ax("action" | "press" | "focus" | …, query)`) whose query holds `path=` made from an element the row looked up in the
transcript (a cell asked for by its role `AXCell`, the table `Messages`, a finder of `TRANSCRIPT_FINDERS` or a function
of the file returning what one found), followed through names, indexing, `next`, `t.wait`, comprehensions and the
file's own function parameters. An element that is not a message and does not recycle with the rows (the conversation
list's cell) says so on the act's line: `# not a message: <why>`.
"""

from __future__ import annotations

import ast
import os
import sys
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set

FORBIDDEN_CALLS = {"os": {"kill", "killpg"}, "signal": {"pthread_kill"}}
PROGRAMS = {"kill", "pkill", "killall"}
RUNNERS = {"system", "popen", "run", "Popen", "call", "check_call", "check_output", "getoutput", "getstatusoutput"}
# The names of facilities a release build leaves out (`#if DEBUG`), by what they are.
DEBUG_ONLY = {"FABRIC_CRASH_POINTS": "fault injection"}
# What only the runner sets for a whole run, never a rows file, by what it is.
RUNNER_ONLY = {"FABRIC_SUITE_SEARCH_ENGINE": "the search switch", "SEARCH_ENGINE": "the search switch"}
# The matrix-nio peer host only nio_peers starts.
PEER_HOST = "peer_host.py"
# The roles of controls, which a row finds by title or description (`kit.named`), never one field alone.
CONTROL_ROLES = {"AXButton", "AXRadioButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTextField",
                 "AXTextArea", "AXSlider", "AXComboBox", "AXDisclosureTriangle", "AXIncrementor", "AXSegmentedControl"}
NAME_FIELDS = {"title", "description"}
# Rows files that still look a control up by one field, each with why it is allowed for now.
SINGLE_FIELD_EXCEPTIONS = {
    "rows_a7.py": "its Continue lookups (lines 224, 233) are repaired on branch row-a7-finds-continue (`names`); "
                  "take this out when that lands",
}
# Names of the shared steps that are gone, with what a row uses instead.
RENAMED = {"steps": {
    "shows": "steps.transcript_shows(app, room, text) for a message of the open conversation, "
             "steps.shows_anywhere(app, text) for anything else",
    "wait_shows": "steps.wait_transcript_shows(t, app, room, text) for a message of the open conversation, "
                  "steps.wait_shows_anywhere(t, app, text) for anything else"}}


def program(text: str) -> str:
    """The program a command string starts with, by its file name."""
    words = text.strip().split()
    return os.path.basename(words[0]) if words else ""


def violations(source: str, name: str = "<rows file>") -> List[str]:
    """Every place in `source` that breaks the rule, as `name:line: what`."""
    tree = ast.parse(source, filename=name)
    modules: Dict[str, str] = {}
    found: List[str] = []

    def report(node: ast.AST, what: str) -> None:
        found.append(f"{name}:{getattr(node, 'lineno', 0)}: {what}")

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                modules[alias.asname or alias.name] = alias.name
        elif isinstance(node, ast.ImportFrom):
            for alias in node.names:
                if node.module == "kit" and alias.name == "_send":
                    report(node, "imports kit's private _send; use App.kill, App.freeze or App.resume")
                if alias.name in FORBIDDEN_CALLS.get(node.module or "", set()):
                    report(node, f"imports {node.module}.{alias.name}; use App.kill, App.freeze or App.resume")
    for node in ast.walk(tree):
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            module = modules.get(node.value.id, node.value.id)
            if module == "kit" and node.attr == "_send":
                report(node, "uses kit._send; use App.kill, App.freeze or App.resume")
            if node.attr in FORBIDDEN_CALLS.get(module, set()):
                report(node, f"uses {module}.{node.attr}; use App.kill, App.freeze or App.resume")
            if node.attr in RENAMED.get(module, {}):
                report(node, f"uses {module}.{node.attr}, a whole-window search the sidebar's preview satisfies; use "
                             f"{RENAMED[module][node.attr]}")
        elif isinstance(node, (ast.List, ast.Tuple)) and node.elts:
            first = node.elts[0]
            if isinstance(first, ast.Constant) and isinstance(first.value, str) and program(first.value) in PROGRAMS:
                report(node, f"runs {program(first.value)}; use App.kill, App.freeze or App.resume")
        elif isinstance(node, ast.Call) and node.args:
            callee = node.func.attr if isinstance(node.func, ast.Attribute) else getattr(node.func, "id", "")
            first = node.args[0]
            if (callee in RUNNERS and isinstance(first, ast.Constant) and isinstance(first.value, str)
                    and program(first.value) in PROGRAMS):
                report(node, f"runs {program(first.value)}; use App.kill, App.freeze or App.resume")
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and node.value == PEER_HOST:
            report(node, f"starts {PEER_HOST} itself; open the rows' other client through nio_peers (NioHost, open_peer)")
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and node.value in RUNNER_ONLY:
            report(node, f"names {node.value}, {RUNNER_ONLY[node.value]}, which only the run sets (run.py --search-engine)")
        if isinstance(node, ast.Attribute) and node.attr in RUNNER_ONLY and isinstance(node.ctx, ast.Store):
            report(node, f"sets kit.{node.attr}, {RUNNER_ONLY[node.attr]}, which only the run sets (run.py --search-engine)")
    found += debug_only_violations(tree, name)
    found += stored_path_violations(tree, name, source)
    found += forward_violations(tree, name)
    if name not in SINGLE_FIELD_EXCEPTIONS:
        found += single_field_violations(tree, name)
    return sorted(set(found), key=lambda line: (line.split(":")[0], int(line.split(":")[1])))


def name_field(node: ast.AST) -> str:
    """The one name field `node` reads, `title` or `description` (`n.get("title")`, `n["title"]`, `(n.get("title") or
    "")`), or '' (none, or both: `(n.get("title") or n.get("description"))`)."""
    if isinstance(node, ast.BoolOp) and isinstance(node.op, ast.Or) and node.values:
        # `(n.get("title") or n.get("description"))` reads both fields, the title else the description: not one alone.
        if {name_field(value) for value in node.values} >= NAME_FIELDS:
            return ""
        return name_field(node.values[0])
    if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == "get" and node.args
            and isinstance(node.args[0], ast.Constant) and node.args[0].value in NAME_FIELDS):
        return str(node.args[0].value)
    if isinstance(node, ast.Subscript) and isinstance(node.slice, ast.Constant) and node.slice.value in NAME_FIELDS:
        return str(node.slice.value)
    return ""


def single_field_violations(tree: ast.AST, name: str) -> List[str]:
    """Each control found by its title alone or its description alone (the fifth rule): in one `and` condition that
    compares a role of `CONTROL_ROLES`, an equality or a `startswith` on one name field."""
    found: List[str] = []
    for node in ast.walk(tree):
        if not (isinstance(node, ast.BoolOp) and isinstance(node.op, ast.And)):
            continue
        roles = {c.value for part in ast.walk(node) if isinstance(part, ast.Compare)
                 for side in [part.left, *part.comparators] for c in ast.walk(side)
                 if isinstance(c, ast.Constant) and isinstance(c.value, str) and c.value in CONTROL_ROLES}
        if not roles:
            continue
        for value in node.values:
            field = ""
            if isinstance(value, ast.Compare) and len(value.ops) == 1 and isinstance(value.ops[0], ast.Eq):
                field = name_field(value.left) or name_field(value.comparators[0])
            elif isinstance(value, ast.Call) and isinstance(value.func, ast.Attribute) and value.func.attr == "startswith":
                field = name_field(value.func.value)
            if field:
                found.append(f"{name}:{value.lineno}: finds a {'/'.join(sorted(roles))} by its {field} alone; a "
                             f"control may carry its name in either field: use kit.named(node, name) or "
                             f"kit.find_named(tree, role, name)")
    return found


def forward_violations(tree: ast.AST, name: str) -> List[str]:
    """Each use of the driver's `raise` command in a rows file (the sixth rule)."""
    found: List[str] = []
    message = ("brings a process to the front with the driver's raise; only notify.raise_app may, and only in a run "
               "with --may-come-forward, after ten minutes without input or while the lead's marker .build/owner-away "
               "says the owner is away")
    for node in ast.walk(tree):
        if isinstance(node, (ast.List, ast.Tuple)) and any(
                isinstance(e, ast.Constant) and e.value == "raise" for e in node.elts):
            found.append(f"{name}:{node.lineno}: {message}")
        elif isinstance(node, ast.Call) and node.args and isinstance(node.args[0], ast.Constant) \
                and node.args[0].value == "raise" and getattr(node.func, "attr", getattr(node.func, "id", "")) in (
                    "ax", "drive", "run"):
            found.append(f"{name}:{node.lineno}: {message}")
    return found


def is_row_decorator(node: ast.AST) -> bool:
    return isinstance(node, ast.Call) and (getattr(node.func, "id", "") == "row" or getattr(node.func, "attr", "") == "row")


def debug_only_violations(tree: ast.AST, name: str) -> List[str]:
    """Each use of a debug-only facility (`DEBUG_ONLY`) that is not inside a row declaring `debug_only`."""
    found: List[str] = []
    covered = set()
    for node in ast.walk(tree):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        rows = [d for d in node.decorator_list if is_row_decorator(d)]
        if not rows:
            continue
        declared = any(k.arg == "debug_only" and not (isinstance(k.value, ast.Constant) and not k.value.value)
                       for d in rows for k in d.keywords)
        for inner in ast.walk(node):
            if isinstance(inner, ast.Constant) and isinstance(inner.value, str) and inner.value in DEBUG_ONLY:
                covered.add(id(inner))
                if not declared:
                    found.append(f"{name}:{inner.lineno}: row {node.name} uses {DEBUG_ONLY[inner.value]} "
                                 f"({inner.value}) without @row(..., debug_only=...); a release-configuration copy has none")
    for node in ast.walk(tree):
        if (isinstance(node, ast.Constant) and isinstance(node.value, str) and node.value in DEBUG_ONLY
                and id(node) not in covered):
            found.append(f"{name}:{node.lineno}: {DEBUG_ONLY[node.value]} ({node.value}) named outside a row; name it "
                         f"inside the row that needs it and declare @row(..., debug_only=...)")
    return found


# Where an element of the transcript comes from: a cell (`"AXCell"`), the open conversation's table compared by its
# name `"Messages"`, or a finder of the rows files that returns a message or a part of one. A function of the same file
# that returns what such a lookup found is a finder too, and so is a parameter that is handed one.
TRANSCRIPT_ROLE = "AXCell"
TRANSCRIPT_TABLE = "Messages"
TRANSCRIPT_FINDERS = {"message_cell", "message_cells", "message_row", "message_rows", "message_node", "timeline_rows",
                      "media_rows", "picture_row", "failure_line", "failed_cells", "cells_from", "reaction_pill"}
# The acts of `kit.App` that take a query first, and the driver's commands that act (`app.ax(command, query, …)`);
# reads (`tree`, `frames`, `rows`, `focused`, `audit`) are not acts.
APP_ACTS = {"click", "press", "right_click", "select", "set", "press_to_quit"}
AX_ACTS = {"action", "press", "first-click", "focus", "insert", "popup-menu", "select", "set", "set-date"}
# Written on an act's line (or the line above it) with the reason, it says the element is not a message and does not
# recycle with the rows (the transcript's scroll bar, a sheet over it).
NOT_A_MESSAGE = "# not a message:"
FUNCTIONS = (ast.FunctionDef, ast.AsyncFunctionDef)


def called_name(call: ast.Call) -> str:
    return call.func.attr if isinstance(call.func, ast.Attribute) else getattr(call.func, "id", "")


def free_names(node: ast.AST) -> Set[str]:
    """The names `node` reads from its scope: without those its comprehensions and lambdas bind themselves."""
    bound: Set[str] = set()
    for part in ast.walk(node):
        if isinstance(part, ast.comprehension):
            bound |= {n.id for n in ast.walk(part.target) if isinstance(n, ast.Name)}
        elif isinstance(part, ast.Lambda):
            bound |= {a.arg for a in part.args.args}
    return {n.id for n in ast.walk(node) if isinstance(n, ast.Name)} - bound


def looks_up_transcript(node: ast.AST, finders: Set[str]) -> bool:
    for part in ast.walk(node):
        # A cell asked for by its role alone: `n["role"] == "AXCell"`, `role="AXCell"`, a query "role=AXCell;…". A role
        # among others (`n["role"] in ("AXCell", "AXButton")`) is a list's or a sheet's row, looked for by its words.
        if isinstance(part, ast.Compare) and any(isinstance(op, ast.Eq) for op in part.ops) and any(
                isinstance(side, ast.Constant) and side.value == TRANSCRIPT_ROLE for side in [part.left, *part.comparators]):
            return True
        if isinstance(part, ast.keyword) and part.arg == "role" and isinstance(part.value, ast.Constant) \
                and part.value.value == TRANSCRIPT_ROLE:
            return True
        if isinstance(part, ast.Constant) and isinstance(part.value, str) and f"role={TRANSCRIPT_ROLE}" in part.value:
            return True
        if isinstance(part, ast.Compare) and any(isinstance(c, ast.Constant) and c.value == TRANSCRIPT_TABLE
                                                 for side in [part.left, *part.comparators] for c in ast.walk(side)):
            return True
        if isinstance(part, ast.Call) and called_name(part) in finders:
            return True
        if isinstance(part, ast.Name) and part.id in finders:  # a finder handed on, as to t.wait
            return True
    return False


# Calls whose result is one of the elements they are handed (`next(…)`, `t.wait(…, lambda: …)`), not data read from it.
HANDS_ON = {"next", "wait", "sorted", "list", "reversed", "min", "max", "iter", "filter"}


def carries(value: ast.AST, names: Set[str], finders: Set[str]) -> bool:
    """Whether `value` is an element of the transcript (or a list of them, or its path) the row looked up: from a lookup
    (`looks_up_transcript`) or from a name that holds one, through indexing, `["path"]`, `or`, a comprehension over or
    inside one, a lambda, or a call that hands an element on (`HANDS_ON`). Text read from an element (its words, its
    actions) is not one."""
    if isinstance(value, ast.Name):
        return value.id in names or value.id in finders
    if isinstance(value, ast.Subscript):
        key = value.slice
        if isinstance(key, ast.Constant) and isinstance(key.value, str) and key.value != "path":
            return False
        return carries(value.value, names, finders)
    if isinstance(value, ast.Call):
        if called_name(value) in finders or (isinstance(value.func, ast.Name) and value.func.id in names):
            return True
        if called_name(value) in HANDS_ON:
            return any(carries(a, names, finders) for a in [*value.args, *(k.value for k in value.keywords)])
        return False
    if isinstance(value, ast.BoolOp):
        return any(carries(v, names, finders) for v in value.values)
    if isinstance(value, ast.IfExp):
        return carries(value.body, names, finders) or carries(value.orelse, names, finders)
    if isinstance(value, (ast.Tuple, ast.List)):
        return any(carries(e, names, finders) for e in value.elts)
    if isinstance(value, ast.Lambda):
        return carries(value.body, names - {a.arg for a in value.args.args}, finders)
    if isinstance(value, (ast.ListComp, ast.GeneratorExp, ast.SetComp)):
        # The comprehension's elements are the transcript's when it walks a list of them or keeps those inside one
        # (`n["path"].startswith(cell["path"] + "/")`); what it yields carries them only when `elt` does.
        own = {n.id for g in value.generators for n in ast.walk(g.target) if isinstance(n, ast.Name)}
        # (A filter that only calls a finder, `if message_cell(app, n)`, keeps words the transcript shows, not elements.)
        walks = any(carries(g.iter, names, finders) or any(looks_up_transcript(c, set()) for c in g.ifs)
                    or bool(set().union(*(free_names(c) for c in g.ifs)) & (names - own)) for g in value.generators)
        return carries(value.elt, (names | own) if walks else (names - own), finders)
    return False


def query_of(call: ast.Call) -> Optional[ast.AST]:
    """The query an act is given, or None when `call` is no act."""
    name = called_name(call) if isinstance(call.func, ast.Attribute) else ""
    if name in APP_ACTS and call.args:
        return call.args[0]
    if name == "ax" and len(call.args) >= 2 and isinstance(call.args[0], ast.Constant) and call.args[0].value in AX_ACTS:
        return call.args[1]
    return None


def stored_path_names(query: ast.AST) -> Set[str]:
    """The names a `path=…` part of `query` is made of (`f"path={cell['path']}"` gives {"cell"})."""
    used: Set[str] = set()
    for text in ast.walk(query):
        if isinstance(text, ast.JoinedStr):
            for before, value in zip(text.values, text.values[1:]):
                if (isinstance(before, ast.Constant) and isinstance(before.value, str) and before.value.endswith("path=")
                        and isinstance(value, ast.FormattedValue)):
                    used |= free_names(value.value)
    return used


def stored_path_violations(tree: ast.AST, name: str, source: str = "") -> List[str]:
    """Each act on an element of the transcript addressed by a path the row read before the act (the seventh rule)."""
    parent: Dict[int, ast.AST] = {}
    for node in ast.walk(tree):
        for child in ast.iter_child_nodes(node):
            parent[id(child)] = node
    scopes: List[ast.AST] = [tree] + [n for n in ast.walk(tree) if isinstance(n, FUNCTIONS)]
    functions = {n.name: n for n in scopes[1:]}

    def enclosing(node: ast.AST) -> List[ast.AST]:
        """The scopes around `node`, nearest first, and the lambdas between it and the nearest."""
        chain, at = [], parent.get(id(node))
        while at is not None:
            if isinstance(at, FUNCTIONS) or at is tree or isinstance(at, ast.Lambda):
                chain.append(at)
            at = parent.get(id(at))
        return chain

    own: Dict[int, List[ast.AST]] = {}
    for scope in scopes:
        nodes, stack = [], list(ast.iter_child_nodes(scope))
        while stack:
            node = stack.pop()
            nodes.append(node)
            if not isinstance(node, FUNCTIONS):
                stack.extend(ast.iter_child_nodes(node))
        own[id(scope)] = nodes
    outer = {id(s): [c for c in enclosing(s) if not isinstance(c, ast.Lambda)] for s in scopes}
    tainted: Dict[int, Set[str]] = {id(s): set() for s in scopes}
    finders = set(TRANSCRIPT_FINDERS)

    def known(scope: ast.AST) -> Set[str]:
        return tainted[id(scope)].union(*(tainted[id(s)] for s in outer[id(scope)]))

    def hot(value: ast.AST, names: Set[str]) -> bool:
        return carries(value, names, finders)

    changed = True
    while changed:
        changed = False
        for scope in scopes:
            names = known(scope)
            for node in own[id(scope)]:
                pairs = []
                if isinstance(node, ast.Assign):
                    pairs = [(t, node.value) for t in node.targets]
                elif isinstance(node, (ast.AnnAssign, ast.AugAssign, ast.NamedExpr)) and node.value is not None:
                    pairs = [(node.target, node.value)]
                elif isinstance(node, ast.For):
                    pairs = [(node.target, node.iter)]
                elif isinstance(node, ast.Return) and node.value is not None and isinstance(scope, FUNCTIONS):
                    if scope.name not in finders and hot(node.value, names):
                        finders.add(scope.name)
                        changed = True
                for target, value in pairs:
                    if hot(value, names):
                        new = {n.id for n in ast.walk(target) if isinstance(n, ast.Name)} - tainted[id(scope)]
                        if new:
                            tainted[id(scope)] |= new
                            names |= new
                            changed = True
                if isinstance(node, ast.Call) and getattr(node.func, "id", None) in functions:
                    fn = functions[node.func.id]
                    params = [a.arg for a in fn.args.args]
                    given = {params[i] for i, a in enumerate(node.args) if i < len(params) and hot(a, names)}
                    given |= {k.arg for k in node.keywords if k.arg in params and hot(k.value, names)}
                    if given - tainted[id(fn)]:
                        tainted[id(fn)] |= given
                        changed = True
    lines = source.splitlines()
    found: List[str] = []
    for scope in scopes:
        names = known(scope)
        for node in own[id(scope)]:
            if not isinstance(node, ast.Call):
                continue
            query = query_of(node)
            if query is None:
                continue
            chain = enclosing(node)
            shadowed = {a.arg for lam in chain[:chain.index(scope)] if isinstance(lam, ast.Lambda) for a in lam.args.args}
            stale = (stored_path_names(query) & names) - shadowed
            near = " ".join(lines[max(0, node.lineno - 2):node.lineno])
            if stale and NOT_A_MESSAGE not in near:
                found.append(f"{name}:{node.lineno}: acts on an element of the transcript by a path read before the act "
                             f"({', '.join(sorted(stale))}); the transcript recycles and reorders its rows, so the path can "
                             f"name another message: act through kit.act_on_message, which finds the message at the "
                             f"act (an element that is no message: say why with “{NOT_A_MESSAGE} …” on the line)")
    return found


def check_file(path: Path) -> List[str]:
    return violations(path.read_text(), path.name)


def rows_files(places: Sequence[str]) -> List[Path]:
    """The rows files `places` names: each folder's `rows_*.py`, each file as given; rowcheck's own folder when `places`
    is empty."""
    found: List[Path] = []
    for place in places or [str(Path(__file__).resolve().parent)]:
        path = Path(place)
        found.extend(sorted(path.glob("rows_*.py")) if path.is_dir() else [path])
    return found


def main(argv: Sequence[str]) -> int:
    """The command line (`python3 scripts/acceptance/rowcheck.py [folder or file …]`): every rows file through
    `check_file`, as the runner checks them before it loads any row; each finding printed, and exit status 1 when there is
    one, 2 when a named file cannot be read. Until 2026-11-18 the file had no command line at all: run as a program it
    checked nothing and exited 0, so a hand-in round and the lead's pre-flight passed rows files the runner then refused
    to load."""
    files = rows_files(argv)
    found: List[str] = []
    for path in files:
        try:
            found.extend(check_file(path))
        except (OSError, SyntaxError) as error:
            print(f"rowcheck: {path}: {error}", file=sys.stderr)
            return 2
    for line in found:
        print(line)
    if found:
        print(f"rowcheck: {len(found)} finding(s) in {len(files)} rows file(s)", file=sys.stderr)
        return 1
    print(f"rowcheck: {len(files)} rows file(s), no finding")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
