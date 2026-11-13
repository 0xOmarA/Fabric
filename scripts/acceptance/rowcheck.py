"""The rule every rows file keeps on signals, checked from its source before the runner loads it: a row ends or stops
an app only through `App.kill`, `App.freeze` and `App.resume` (kit.py), which signal nothing but a process the row
launched that still runs the row's own bundle. A rows file never calls `os.kill` or `os.killpg`, `signal.pthread_kill`,
the `kill`, `pkill` or `killall` programs, and never imports the runner's private `_send`. Stopping a child process
the row started itself with `subprocess.Popen` (`process.kill()`, `process.terminate()`) stays allowed: Popen signals
only its own child.

On 2026-11-13 one signal with a pid of -1 ended the owner's session; the runner's guards are in kit.py, and this check
keeps rows from going around them.
"""

from __future__ import annotations

import ast
import os
from pathlib import Path
from typing import Dict, List

FORBIDDEN_CALLS = {"os": {"kill", "killpg"}, "signal": {"pthread_kill"}}
PROGRAMS = {"kill", "pkill", "killall"}
RUNNERS = {"system", "popen", "run", "Popen", "call", "check_call", "check_output", "getoutput", "getstatusoutput"}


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
    return sorted(set(found), key=lambda line: (line.split(":")[0], int(line.split(":")[1])))


def check_file(path: Path) -> List[str]:
    return violations(path.read_text(), path.name)
