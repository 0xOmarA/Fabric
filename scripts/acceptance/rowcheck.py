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
"""

from __future__ import annotations

import ast
import os
from pathlib import Path
from typing import Dict, List

FORBIDDEN_CALLS = {"os": {"kill", "killpg"}, "signal": {"pthread_kill"}}
PROGRAMS = {"kill", "pkill", "killall"}
RUNNERS = {"system", "popen", "run", "Popen", "call", "check_call", "check_output", "getoutput", "getstatusoutput"}
# The names of facilities a release build leaves out (`#if DEBUG`), by what they are.
DEBUG_ONLY = {"FABRIC_CRASH_POINTS": "fault injection"}
# The matrix-nio peer host only nio_peers starts.
PEER_HOST = "peer_host.py"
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
    found += debug_only_violations(tree, name)
    return sorted(set(found), key=lambda line: (line.split(":")[0], int(line.split(":")[1])))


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


def check_file(path: Path) -> List[str]:
    return violations(path.read_text(), path.name)
