"""Finds, in the source, every setting a launch of the app can be given, and where each one is read
(scripts/preview/check.py).

A setting is an environment variable (a `"FABRIC_..."` string) or a command-line argument (a `"--..."` string) named
anywhere in the Swift modules compiled into the app. Nothing here lists the settings: they are read from the code, so a
new one is found the day it is added. Each is classified by where the code uses it:

- gated: every use lies on the suite path, code a bundle reaches only after its Info.plist named a test suite. That
  path starts at the gates (`GATES`): the readers whose first statement returns the production options for a bundle
  without the suite mark, and the one place that hands a marked bundle to `SuiteIsolation.check`. Every function whose
  every caller lies on the suite path is on it too, found by following the callers;
- forwarded: used only to copy the setting to a child process of the same bundle (`FORWARDERS`), which reads it behind
  its own gate;
- always honoured: read in every build, for a stated reason (`ALWAYS`); a launch from the Finder, the Dock or launchd
  passes no such variable;
- unclassified: anything else. check.py fails by name, with the uses that are off the suite path.

The scan reads Swift as text: comments are dropped, string contents are blanked for brace matching, and a function's
callers are found by its name and first argument label. That is enough for this code base, whose readers are small
functions; a reader it cannot follow is reported unclassified, never passed.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Set, Tuple

# The gates: (file, what it is, pattern that must match, how the gated part is found). "body" puts the body of the named
# function on the suite path; "line" puts the matched line itself there (a call made only in the suite case).
GATES: List[Tuple[str, str, str, str, str]] = [
    ("FabricAppRole/Launch/AppLaunchOptions.swift", "AppLaunchOptions.read",
     r"static func read\([^{]*?\)\s*(?:throws(?:\([^)]*\))?\s*)?->\s*AppLaunchOptions\s*\{\s*guard bundle\.object\("
     r"forInfoDictionaryKey: suiteKey\) is String else \{\s*return \.production\s*\}",
     "body", "read"),
    ("FabricAgentRole/AgentLaunchOptions.swift", "AgentLaunchOptions.read",
     r"static func read\([^{]*?\)\s*(?:throws(?:\([^)]*\))?\s*)?->\s*AgentLaunchOptions\s*\{\s*guard bundle\.object\("
     r"forInfoDictionaryKey: suiteKey\) is String else \{\s*return \.production\(time: time\)\s*\}",
     "body", "read"),
    ("FabricCore/Launch/SuiteIsolation.swift", "ProcessIsolation.of",
     r"case \.production: \.production\s*\n\s*case \.suite: \.suite\(try SuiteIsolation\.check\(",
     "line", r"case \.suite: \.suite\(try SuiteIsolation\.check\("),
]
# Functions that only copy settings into a child process's environment or arguments: (file, function name, why).
FORWARDERS: List[Tuple[str, str, str]] = [
    ("FabricPlatform/Registration/LaunchdJobRegistration.swift", "forwarded",
     "copied into the launchd job of a suite copy's agent, which reads it behind its own gate"),
    ("FabricCore/Launch/LaunchForwarding.swift", "openArguments",
     "the `open` argument that passes a forwarded setting on"),
]
# Settings every build reads, with the reason it is harmless in the owner's app.
ALWAYS: Dict[str, str] = {
    "FABRIC_WINDOW_SCREEN": "puts windows on the built-in display, and keeps a test copy from activating; a Finder, Dock "
                            "or launchd start never sets it",
    "FABRIC_SIGNPOSTS": "turns performance signposts on or off",
    "FABRIC_CRASH_POINTS": "read by debug builds only; a release build's crash points always proceed",
    "--activation": "the activation hand-over between the app's own processes (ActivationArgument)",
}

SETTING = re.compile(r'"(FABRIC_[A-Z][A-Z0-9_]*|--[a-z][a-z0-9-]*)=?"')
TYPE_DECL = re.compile(r"\b(?:enum|struct|class|actor|extension|protocol)\s+([A-Za-z_][\w.]*)")
FUNC_DECL = re.compile(r"\b(?:func\s+([A-Za-z_]\w*)\s*(?:<[^>()]*>)?\s*\(|(init)\??\s*(?:<[^>()]*>)?\s*\()")
CONSTANT = re.compile(r"\bstatic\s+let\s+([A-Za-z_]\w*)\s*(?::[^=]+)?=\s*(.*)$")


# A string literal on one line, or a `//` comment (documentation included): what the two passes below tell apart.
TOKEN = re.compile(r'"(?:\\.|[^"\\\n])*"|//[^\n]*')


def strip_comments(text: str) -> str:
    """`text` with every `//` comment removed (line comments and documentation), string contents kept."""
    return TOKEN.sub(lambda m: m.group(0) if m.group(0).startswith('"') else "", text)


def blank_strings(text: str) -> str:
    """`text` with the contents of every string literal replaced by spaces (same length), so braces inside strings do
    not count and a name inside a string is known to be a mention."""
    return TOKEN.sub(lambda m: '"' + " " * (len(m.group(0)) - 2) + '"' if m.group(0).startswith('"') else m.group(0), text)


def matching_brace(blank: str, opening: int) -> int:
    """The offset of the brace that closes the one at `opening`, or the end of the text."""
    depth = 0
    for index in range(opening, len(blank)):
        if blank[index] == "{":
            depth += 1
        elif blank[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return len(blank)


@dataclass
class Function:
    file: str
    name: str
    label: Optional[str]  # the first argument's label; None when it has none or no arguments
    arity: int
    owner: str  # the innermost type the function is declared in
    declared: int  # offset of the declaration's name (`func name(` or `init(`)
    start: int  # offset of the body's opening brace
    end: int  # offset of its closing brace


@dataclass
class SourceFile:
    path: str
    text: str
    blank: str
    lines: List[int] = field(default_factory=list)  # offset where each line starts
    types: List[Tuple[str, int, int]] = field(default_factory=list)
    functions: List[Function] = field(default_factory=list)

    def line_of(self, offset: int) -> int:
        low, high = 0, len(self.lines) - 1
        while low < high:
            middle = (low + high + 1) // 2
            if self.lines[middle] <= offset:
                low = middle
            else:
                high = middle - 1
        return low + 1

    def owner_at(self, offset: int) -> str:
        found = ""
        size = None
        for name, start, end in self.types:
            if start <= offset <= end and (size is None or end - start < size):
                found, size = name, end - start
        return found

    def function_at(self, offset: int) -> Optional[Function]:
        found = None
        for function in self.functions:
            if function.start <= offset <= function.end and (found is None or function.start > found.start):
                found = function
        return found


def first_label(parameters: str) -> Tuple[Optional[str], int]:
    """The first argument label of a parameter list's text, and how many parameters it has."""
    inner = parameters.strip()
    if not inner:
        return None, 0
    depth = 0
    parts, current = [], ""
    for char in inner:
        if char in "([<":
            depth += 1
        elif char in ")]>":
            depth -= 1
        if char == "," and depth == 0:
            parts.append(current)
            current = ""
        else:
            current += char
    parts.append(current)
    head = parts[0].split(":", 1)[0].split()
    if not head:
        return None, len(parts)
    label = head[0]
    return (None if label == "_" else label), len(parts)


def parse(path: str, raw: str) -> SourceFile:
    text = strip_comments(raw)
    blank = blank_strings(text)
    source = SourceFile(path=path, text=text, blank=blank)
    offset = 0
    for line in text.split("\n"):
        source.lines.append(offset)
        offset += len(line) + 1
    for match in TYPE_DECL.finditer(blank):
        opening = blank.find("{", match.end())
        if opening < 0:
            continue
        between = blank[match.end():opening]
        if "\n\n" in between or ";" in between:
            continue
        source.types.append((match.group(1).split(".")[-1], opening, matching_brace(blank, opening)))
    for match in FUNC_DECL.finditer(blank):
        name = match.group(1) or "init"
        open_paren = match.end() - 1
        depth, index = 0, open_paren
        while index < len(blank):
            if blank[index] == "(":
                depth += 1
            elif blank[index] == ")":
                depth -= 1
                if depth == 0:
                    break
            index += 1
        parameters = text[open_paren + 1:index]
        rest = blank[index + 1:]
        brace = rest.find("{")
        stop = re.search(r"\n\s*(?:func |init|var |let |case |\}|@|static |package |private |public |internal |"
                         r"fileprivate |nonisolated |mutating |override |enum |struct |class )", rest)
        if brace < 0 or (stop and stop.start() < brace):
            continue
        opening = index + 1 + brace
        label, arity = first_label(parameters)
        source.functions.append(Function(path, name, label, arity, source.owner_at(match.start()), match.start(), opening,
                                         matching_brace(blank, opening)))
    return source


@dataclass
class Use:
    file: str
    line: int
    place: str  # "gated", "forwarded" or "open"


@dataclass
class Setting:
    name: str
    uses: List[Use] = field(default_factory=list)
    defined: List[str] = field(default_factory=list)

    @property
    def open_uses(self) -> List[Use]:
        return [u for u in self.uses if u.place == "open"]

    @property
    def classification(self) -> str:
        if self.open_uses:
            return "always" if self.name in ALWAYS else "unclassified"
        if any(u.place == "gated" for u in self.uses):
            return "gated"
        if self.uses:
            return "forwarded"
        return "unused"


class Files(dict):
    """The Swift files of a scan, parsed the first time one is looked at: most files never are, since a search looks at
    the raw text first (`raw`)."""

    def __init__(self, raw: Dict[str, str]):
        super().__init__()
        self.raw = raw

    def __missing__(self, path: str) -> SourceFile:
        parsed = parse(path, self.raw[path])
        self[path] = parsed
        return parsed

    def get(self, path: str, default=None):  # type: ignore[override]
        return self[path] if path in self.raw else default

    def items(self):  # type: ignore[override]
        return ((path, self[path]) for path in self.raw)

    def matching(self, pattern: "re.Pattern[str]"):
        """The parsed files whose raw text `pattern` finds something in (comments included, so a file may match only in
        a comment; the caller searches the parsed text again)."""
        return ((path, self[path]) for path, text in self.raw.items() if pattern.search(text))


class Scan:
    """The settings of the Swift files under `sources` in `modules` (folder names), with their uses classified."""

    def __init__(self, sources: Path, modules: Iterable[str]):
        raw: Dict[str, str] = {}
        for module in sorted(modules):
            for path in sorted((sources / module).rglob("*.swift")):
                raw[str(path.relative_to(sources))] = path.read_text()
        self.files = Files(raw)
        self.gate_problems: List[str] = []
        self.gated_spans: Dict[str, List[Tuple[int, int]]] = {}
        self._gated_functions: Dict[Tuple[str, int], bool] = {}
        self._callers: Dict[Tuple[str, int], List[Tuple[str, int]]] = {}
        self._find_gates()
        self.settings: Dict[str, Setting] = {}
        self._find_settings()

    # Gates and the suite path

    def _find_gates(self) -> None:
        for file, what, pattern, kind, target in GATES:
            source = self.files.get(file)
            if source is None:
                self.gate_problems.append(f"{what}: Sources/{file} is not among the compiled modules' files")
                continue
            if not re.search(pattern, source.text):
                self.gate_problems.append(f"{what}: Sources/{file} no longer returns the production options first for a "
                                          f"bundle without the suite mark (the gate's pattern does not match)")
                continue
            if kind == "body":
                bodies = [f for f in source.functions if f.name == target and re.search(
                    pattern, source.text[max(0, f.start - 600):f.end])]
                if not bodies:
                    self.gate_problems.append(f"{what}: the gated function {target} was not found in Sources/{file}")
                for body in bodies:
                    self.gated_spans.setdefault(file, []).append((body.start, body.end))
            else:
                for match in re.finditer(target, source.text):
                    start = source.lines[source.line_of(match.start()) - 1]
                    self.gated_spans.setdefault(file, []).append((start, source.text.find("\n", match.start())))

    def _in_gated_span(self, file: str, offset: int) -> bool:
        return any(start <= offset <= end for start, end in self.gated_spans.get(file, []))

    def callers(self, function: Function) -> List[Tuple[str, int]]:
        """The (file, offset) of every call of `function`, found by its name and first label."""
        key = (function.file, function.start)
        if key in self._callers:
            return self._callers[key]
        # Each pattern starts with the name, a literal, so the search skips to it; files without the name are skipped first.
        if function.name == "init":
            names = [function.owner, "init"] if function.owner else ["init"]
        else:
            names = [function.name]
        if function.label:
            arguments = rf"\(\s*{re.escape(function.label)}\s*:"
        elif function.arity == 0:
            arguments = r"\(\s*\)"
        else:
            arguments = r"\((?!\s*[A-Za-z_]\w*\s*:)(?!\s*\))"
        patterns = [re.compile(r"\b" + re.escape(name) + arguments) for name in names]
        found = []
        for path, text in self.files.raw.items():
            if not any(name in text and pattern.search(text) for name, pattern in zip(names, patterns)):
                continue
            source = self.files[path]
            for match in (m for pattern in patterns for m in pattern.finditer(source.text)):
                if function.name == "init" and match.group(0).startswith("init") and source.text[match.start() - 1] != ".":
                    continue  # `init(` without a dot is a declaration, not a call
                if path == function.file and function.declared <= match.start() < function.start:
                    continue  # the declaration itself
                if path == function.file and function.start <= match.start() <= function.end:
                    continue  # a call to itself
                found.append((path, match.start()))
        self._callers[key] = found
        return found

    def on_suite_path(self, file: str, offset: int, seen: Optional[Set[Tuple[str, int]]] = None) -> bool:
        """Whether code at `offset` of `file` runs only on the suite path."""
        if self._in_gated_span(file, offset):
            return True
        function = self.files[file].function_at(offset)
        if function is None:
            return False
        key = (function.file, function.start)
        if key in self._gated_functions:
            return self._gated_functions[key]
        seen = seen or set()
        if key in seen:
            return False
        seen.add(key)
        calls = self.callers(function)
        gated = bool(calls) and all(self.on_suite_path(path, at, seen) for path, at in calls)
        self._gated_functions[key] = gated
        return gated

    def _forwarding(self, file: str, offset: int) -> bool:
        function = self.files[file].function_at(offset)
        return function is not None and any(file == f and function.name == name for f, name, _ in FORWARDERS)

    # Settings

    def _find_settings(self) -> None:
        # A setting named in a constant (`static let x = "FABRIC_..."`, or a list of them) is used where the constant is.
        constants: Dict[str, Tuple[str, str, int]] = {}  # setting -> (owner type, constant, file offset) per definition
        accessors: List[Tuple[str, str, str, str]] = []  # (setting, owner, constant name, defining file)
        direct: List[Tuple[str, str, int]] = []
        candidates = [path for path, text in self.files.raw.items() if SETTING.search(text)]
        for path, source in ((path, self.files[path]) for path in candidates):
            for match in SETTING.finditer(source.text):
                name = match.group(1)
                line_start = source.lines[source.line_of(match.start()) - 1]
                line = source.text[line_start:source.text.find("\n", match.start())]
                constant = CONSTANT.search(line)
                self.settings.setdefault(name, Setting(name))
                if constant:
                    owner = source.owner_at(match.start())
                    accessors.append((name, owner, constant.group(1), path))
                    self.settings[name].defined.append(f"Sources/{path}:{source.line_of(match.start())}")
                else:
                    direct.append((name, path, match.start()))
        for name, path, offset in direct:
            self._add_use(name, path, offset)
        # A constant may be defined from another (`static let forwardedVariables = [..., AgentJobChoice.variable]`): such
        # a line is a definition of the outer constant, whose uses are followed in turn.
        seen: Set[Tuple[str, str, str]] = set()
        while accessors:
            name, owner, constant, defining = accessors.pop()
            if (name, owner, constant) in seen:
                continue
            seen.add((name, owner, constant))
            qualified = re.compile(rf"\b{re.escape(owner)}\.{re.escape(constant)}\b") if owner else None
            bare = re.compile(rf"(?<![\w.])(?:Self\.)?{re.escape(constant)}\b(?!\s*[:=][^=])")
            paths = {defining} | {path for path, text in self.files.raw.items() if owner and f"{owner}.{constant}" in text}
            for path, source in ((path, self.files[path]) for path in sorted(paths)):
                found = []
                if qualified and f"{owner}.{constant}" in source.text:
                    found += [m.start() for m in qualified.finditer(source.text)]
                if path == defining:
                    found += [m.start() for m in bare.finditer(source.text)
                              if source.owner_at(m.start()) == owner and not self._defines(source, m.start(), constant)]
                for offset in found:
                    outer = self._constant_at(source, offset)
                    if outer is not None:
                        accessors.append((name, source.owner_at(offset), outer, path))
                    else:
                        self._add_use(name, path, offset)

    @staticmethod
    def _constant_at(source: SourceFile, offset: int) -> Optional[str]:
        """The constant whose definition holds `offset`, if its line is one (`static let x = ...`)."""
        line_start = source.lines[source.line_of(offset) - 1]
        found = CONSTANT.search(source.text[line_start:source.text.find("\n", offset)])
        return found.group(1) if found and line_start + found.start(2) <= offset else None

    @staticmethod
    def _defines(source: SourceFile, offset: int, constant: str) -> bool:
        line_start = source.lines[source.line_of(offset) - 1]
        line = source.text[line_start:source.text.find("\n", offset)]
        found = CONSTANT.search(line)
        return bool(found and found.group(1) == constant)

    def _add_use(self, name: str, path: str, offset: int) -> None:
        source = self.files[path]
        if source.blank[offset] != source.text[offset]:
            return  # named inside a string (a message that mentions the setting), not read
        line = source.line_of(offset)
        if any(u.file == path and u.line == line for u in self.settings[name].uses):
            return
        if self._forwarding(path, offset):
            place = "forwarded"
        elif self.on_suite_path(path, offset):
            place = "gated"
        else:
            place = "open"
        self.settings[name].uses.append(Use(path, line, place))

    def unclassified(self) -> List[str]:
        """Each unclassified setting with the uses that are off the suite path."""
        return [f"{s.name} (read off the suite path at "
                + ", ".join(f"Sources/{u.file}:{u.line}" for u in s.open_uses) + ")"
                for s in sorted(self.settings.values(), key=lambda s: s.name) if s.classification == "unclassified"]


NODE = re.compile(r'Node\(name:\s*"([^"]+)"[^\n]*?deps:\s*\[([^\]]*)\]')
IMPLICIT = re.compile(r"let implicitDeps\s*=\s*\[([^\]]*)\]")


def app_modules(package: str, product: str = "Fabric") -> Set[str]:
    """The modules the `product` executable is built from, as Package.swift's target graph (`Node(name:, deps:)` and the
    implicit dependencies of every target) gives them: the same modules check.py reads from the bundle's executable."""
    graph = {name: re.findall(r'"([^"]+)"', deps) for name, deps in NODE.findall(package)}
    implicit = re.findall(r'"([^"]+)"', IMPLICIT.search(package).group(1)) if IMPLICIT.search(package) else []
    found: Set[str] = set()
    pending = [product]
    while pending:
        name = pending.pop()
        if name in found or name not in graph:
            continue
        found.add(name)
        pending += graph[name] + implicit
    found.discard(product)
    return found
