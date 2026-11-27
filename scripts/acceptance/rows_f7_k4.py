"""F7 and K4: checks of the repository and its tool environments, not of a running app.

F7 (agent access 1.2 and 19): a new tool costs one definition file and one scenario test, with nothing else to edit by
hand. K4 (the owner's rule on tests): the tests check Fabric against tuwunel, Synapse, matrix-nio, vodozemac, aiortc and
the MCP Python SDK, plus their own dependencies, and against nothing made by Element but Synapse.

Both rows read files and run the repository's own generators on scratch copies; they write nothing into the checkout
except the full hit lists under `.build/acceptance/f7/` and `.build/acceptance/k4/`.
"""

from __future__ import annotations

import ast
import email.parser
import json
import re
import shutil
import subprocess
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional, Set, Tuple

import kit
from kit import Fail, Row, row

# MARK: F7, adding a tool

AGENT_ACCESS = Path("Sources/FabricAgentAccess")
TOOLS_DIR = AGENT_ACCESS / "Tools"
# Where a finished tool waits, out of the catalog, until the engine behind it is composed (`search_messages` until the
# search seam's engine is): shipping it is moving its file into Tools/ and adding its scenario file, so the rule "a tool
# is its definition and its test" holds the day it ships. A held file is checked as a tool file is, and the catalog
# index must not list it.
HELD_DIR = AGENT_ACCESS / "Held"
INDEX_FILE = AGENT_ACCESS / "Catalog" / "Generated" / "ProductionCatalogIndex.swift"
SCENARIOS = Path("Tests/FabricSystemTests/AgentAccess")
TOOL_PROTOCOLS = {"QueryTool", "PagedTool", "CommandTool", "OperationTool"}
# Every `enum`, `struct` or `class` declaration with its inheritance clause, read independently of the generator's own
# pattern, so a tool the generator's pattern misses is still found.
DECLARATION = re.compile(r"^[ \t]*(?:@\w+[ \t]+)*(?:(?:package|public|internal|fileprivate|private|final|nonisolated)[ \t]+)*"
                         r"(?:enum|struct|class|actor)[ \t]+([A-Za-z_]\w*)[ \t]*(?:<[^>{]*>)?[ \t]*:([^{]*)\{", re.M)
WIRE_NAME = re.compile(r'static[ \t]+let[ \t]+name[ \t]*:[ \t]*ToolName[ \t]*=[ \t]*"([^"]+)"')
# Where a hand-written place could name a tool: the sources (with the settings interface), the strings and packaging the
# app ships, the tests and the scripts.
SEARCHED = ("Sources", "Tests", "Localization", "Packaging", "scripts")
# Test-support libraries under Sources/: test code, not shipped.
TEST_SUPPORT_MODULE = re.compile(r"^Sources/(FabricTest\w*|FabricHostKit|FabricMCPTesting|FabricAgentAccessFixtures)/")
SWIFT_IMPORT_ACCESS = re.compile(r"^[ \t]*(?:@testable[ \t]+)?(?:(?:package|public|internal|private|fileprivate)[ \t]+)?"
                                 r"import[ \t]+FabricAgentAccess\b", re.M)
# This row's own file, which plants tools' names on copies of the tree, is the checker and not searched.
THIS_FILE = Path(__file__).name
STRING_LITERAL = re.compile(r'#*"(?:[^"\\\n]|\\.)*"#*')


class Tool:
    def __init__(self, type_name: str, wire: str, path: str, kind: str):
        self.type = type_name
        self.wire = wire
        self.path = path
        # The protocol it conforms to: QueryTool, PagedTool, CommandTool or the framework's OperationTool.
        self.kind = kind

    @property
    def scenario(self) -> str:
        return str(SCENARIOS / "Tools" / f"{self.type}ToolTests.swift")


def declared_tools(folder: Path) -> Dict[str, List[Tuple[str, str]]]:
    """The tool types each Swift file of `folder` declares, with the tool protocol each conforms to (its own reading of
    the inheritance clauses)."""
    found: Dict[str, List[Tuple[str, str]]] = {}
    for path in sorted(folder.glob("*.swift")):
        text = path.read_text()
        types = []
        for match in DECLARATION.finditer(text):
            protocols = TOOL_PROTOCOLS & set(re.findall(r"[A-Za-z_]\w*", match.group(2)))
            if protocols:
                types.append((match.group(1), sorted(protocols)[0]))
        found[path.name] = types
    return found


def production_tools(root: Path) -> Tuple[List[Tool], List[str]]:
    """The production tools under `root`, and the problems with the rule "one tool, one file named after it"."""
    problems = []
    tools = []
    for name, types in declared_tools(root / TOOLS_DIR).items():
        text = (root / TOOLS_DIR / name).read_text()
        wires = WIRE_NAME.findall(text)
        if len(types) != 1:
            problems.append(f"{TOOLS_DIR / name} declares {len(types)} tool types ({[t for t, _ in types]}); one file "
                            f"holds one tool")
            continue
        (type_name, kind), = types
        if f"{type_name}.swift" != name:
            problems.append(f"{TOOLS_DIR / name} declares the tool {type_name}; its file must be named {type_name}.swift")
        if len(wires) != 1:
            problems.append(f"{TOOLS_DIR / name} gives {len(wires)} wire names ({wires})")
            continue
        tools.append(Tool(type_name, wires[0], str(TOOLS_DIR / name), kind))
    index_text = (root / INDEX_FILE).read_text() if (root / INDEX_FILE).exists() else ""
    for name, types in declared_tools(root / HELD_DIR).items():
        if len(types) != 1:
            problems.append(f"{HELD_DIR / name} declares {len(types)} tool types ({[t for t, _ in types]}); one file "
                            f"holds one tool")
            continue
        (type_name, _), = types
        if f"{type_name}.swift" != name:
            problems.append(f"{HELD_DIR / name} declares the tool {type_name}; its file must be named {type_name}.swift")
        if len(WIRE_NAME.findall((root / HELD_DIR / name).read_text())) != 1:
            problems.append(f"{HELD_DIR / name} must give exactly one wire name")
        if re.search(rf"\b{re.escape(type_name)}\b", index_text):
            problems.append(f"the held tool {type_name} is listed in the catalog index; a held tool is out of the catalog")
        if (root / TOOLS_DIR / name).exists():
            problems.append(f"{name} is both held and in Tools/")
    elsewhere = []
    for path in sorted((root / "Sources").rglob("*.swift")):
        rel = str(path.relative_to(root))
        if rel.startswith(str(TOOLS_DIR) + "/") or rel.startswith(str(HELD_DIR) + "/") or "/Generated/" in rel:
            continue
        for match in DECLARATION.finditer(path.read_text()):
            if TOOL_PROTOCOLS & set(re.findall(r"[A-Za-z_]\w*", match.group(2))):
                elsewhere.append((rel, match.group(1)))
    shipped_elsewhere = [f"{rel} ({name})" for rel, name in elsewhere
                         if not rel.startswith("Sources/FabricAgentAccessFixtures/")]
    if shipped_elsewhere:
        problems.append("tool types declared outside Tools/ and Held/ in shipped code: " + ", ".join(shipped_elsewhere))
    wires = [t.wire for t in tools]
    doubled = sorted({w for w in wires if wires.count(w) > 1})
    if doubled:
        problems.append(f"wire names given by two tool files: {doubled}")
    return tools, problems


def scratch_tree(t: Row, name: str, root: Path, parts: Iterable[str]) -> Path:
    """A clone of `parts` of `root` in the row's folder: generators run there, never in the checkout."""
    copy = t.folder / name
    copy.mkdir(parents=True)
    for part in parts:
        if (root / part).exists():
            (copy / part).parent.mkdir(parents=True, exist_ok=True)
            kit.run(["/bin/cp", "-cR", str(root / part), str(copy / part)], timeout=300)
    return copy


def generated_problems(t: Row, root: Path, label: str) -> Tuple[List[str], List[str]]:
    """Runs both generators of this checkout over clones of `root`'s folders and compares what they write with what
    `root` holds: the catalog index, the ToolCase index and every generated generic suite."""
    problems, facts = [], []
    catalog = scratch_tree(t, f"gen-{label}-catalog", root, [str(AGENT_ACCESS)])
    script = kit.REPO / "scripts" / "generate-catalog-index.sh"
    result = kit.run([str(script), "--source", str(catalog / AGENT_ACCESS)], check=False, timeout=60)
    if result.returncode != 0:
        problems.append(f"generate-catalog-index.sh exited {result.returncode}: {result.stderr.strip()[-300:]}")
    else:
        written = (catalog / INDEX_FILE).read_bytes()
        held = (root / INDEX_FILE).read_bytes() if (root / INDEX_FILE).exists() else b""
        if written != held:
            problems.append(f"{INDEX_FILE} differs from what generate-catalog-index.sh writes from Tools/")
        else:
            facts.append(f"{INDEX_FILE} is byte for byte what generate-catalog-index.sh writes into a scratch copy")
    cases = scratch_tree(t, f"gen-{label}-cases", root, [str(SCENARIOS)])
    script = kit.REPO / "scripts" / "generate-tool-case-index.sh"
    result = kit.run([str(script), "--source", str(cases / SCENARIOS)], check=False, timeout=60)
    if result.returncode != 0:
        problems.append(f"generate-tool-case-index.sh exited {result.returncode}: {result.stderr.strip()[-300:]}")
    else:
        diff = kit.run(["/usr/bin/diff", "-rq", str(root / SCENARIOS), str(cases / SCENARIOS)], check=False)
        lines = [line.replace(str(cases) + "/", "scratch:").replace(str(root) + "/", "") for line in diff.stdout.splitlines()]
        if lines:
            problems.append("the generated test files differ from what generate-tool-case-index.sh writes: " + "; ".join(lines[:8]))
        else:
            generated = sorted(p for p in (root / SCENARIOS).rglob("*.swift") if "/Generated/" in str(p))
            facts.append(f"the ToolCase index and {len(generated) - 1} generated generic suites are what "
                         f"generate-tool-case-index.sh writes into a scratch copy")
    shutil.rmtree(catalog, ignore_errors=True)
    shutil.rmtree(cases, ignore_errors=True)
    return problems, facts


def index_problems(root: Path, tools: List[Tool]) -> Tuple[List[str], List[str]]:
    """The checked-in index lists exactly the tool files' types, and the production catalog is built from it alone."""
    problems, facts = [], []
    text = (root / INDEX_FILE).read_text() if (root / INDEX_FILE).exists() else ""
    indexed = re.findall(r"\.tool\(([A-Za-z_]\w*)\.self\)", text)
    mine = sorted(t.type for t in tools)
    if sorted(indexed) != mine:
        problems.append(f"the catalog index lists {sorted(indexed)}, the tool files declare {mine}")
    else:
        facts.append(f"the catalog index lists the {len(mine)} tools the files of Tools/ declare, read without the "
                     f"generator: {', '.join(t.wire for t in sorted(tools, key=lambda t: t.type))}")
    catalog = (root / AGENT_ACCESS / "Catalog" / "ProductionCatalog.swift").read_text()
    summary = (root / AGENT_ACCESS / "Catalog" / "CatalogSummaryOfCatalog.swift").read_text()
    if "ProductionCatalogIndex.entries" not in catalog + summary:
        problems.append("neither ProductionCatalog.swift nor productionEntries builds the catalog from ProductionCatalogIndex")
    return problems, facts


def scenario_problems(root: Path, tools: List[Tool]) -> Tuple[List[str], List[str]]:
    """Each tool has exactly one scenario file, which registers its ToolCase in the generated index and calls the tool
    by its wire name through a client, never its Swift type."""
    problems, facts = [], []
    files = sorted(list((root / SCENARIOS / "Tools").glob("*ToolTests.swift"))
                   + list((root / SCENARIOS / "Framework").glob("*ToolTests.swift")))
    texts = {str(p.relative_to(root)): p.read_text() for p in files}
    index = (root / SCENARIOS / "Support" / "Generated" / "ToolCaseIndex.swift")
    index_text = index.read_text() if index.exists() else ""
    for tool in tools:
        registering = [rel for rel, text in texts.items()
                       if re.search(r'\bToolCase\(\s*"' + re.escape(tool.wire) + '"', text)]
        problem = []
        if registering != [tool.scenario]:
            problem.append(f"ToolCase(\"{tool.wire}\") is registered in {registering or 'no file'}, "
                           f"expected exactly {tool.scenario}")
        text = texts.get(tool.scenario)
        if text is None:
            problem.append(f"{tool.scenario} is missing")
        else:
            provider = f"{tool.type}ToolTests"
            if not re.search(r"^[ \t]*(?:struct|extension)[ \t]+" + provider + r"\b[^{]*\bToolCaseProvider\b", text, re.M):
                problem.append(f"{tool.scenario} declares no {provider}: ToolCaseProvider")
            if f"{provider}.self" not in index_text:
                problem.append(f"ToolCaseIndex.swift does not list {provider}")
            if not re.search(r'"' + re.escape(tool.wire) + r'"', text.split("ToolCaseProvider", 1)[0]):
                problem.append(f"{tool.scenario} never calls \"{tool.wire}\" by name in its tests")
            direct = [n for n, line in enumerate(text.splitlines(), 1)
                      if re.search(r"(?<![A-Za-z0-9_])" + tool.type + r"(?![A-Za-z0-9_])", line)
                      and not line.lstrip().startswith("//")]
            if direct:
                problem.append(f"{tool.scenario} names the tool's type {tool.type} at lines {direct}, so it calls its "
                               f"code, not the catalog")
            if SWIFT_IMPORT_ACCESS.search(text):
                problem.append(f"{tool.scenario} imports FabricAgentAccess, so it can reach the tool's code")
        problems.extend(problem)
    if not problems:
        facts.append(f"each of the {len(tools)} tools has exactly one scenario file, Tools/<Name>ToolTests.swift, which "
                     f"registers its ToolCase (listed in the generated ToolCaseIndex), calls the tool by its wire name "
                     f"through an MCP client, never names the tool's type and does not import FabricAgentAccess")
    return problems, facts


class Hit:
    def __init__(self, path: str, line: int, tool: Tool, form: str, text: str):
        self.path, self.line, self.tool, self.form, self.text = path, line, tool, form, text
        self.kind = ""

    def __str__(self) -> str:
        return f"{self.path}:{self.line} {self.tool.wire} [{self.kind}]"


def searched_files(root: Path, bundle: Optional[Path]) -> List[Tuple[str, Path]]:
    files = []
    for part in SEARCHED:
        base = root / part
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if path.is_file() and not path.is_symlink() and "__pycache__" not in path.parts and path.name != THIS_FILE \
                    and path.stat().st_size < 4_000_000:
                files.append((str(path.relative_to(root)), path))
    if bundle is not None:
        resources = bundle / "Contents" / "Resources"
        for path in sorted(resources.rglob("*")) if resources.exists() else []:
            if path.is_file() and not path.is_symlink() and path.suffix in (".strings", ".plist", ".txt", ".md", ".json", ".html", ".stringsdict"):
                files.append((f"Fabric.app/Contents/Resources/{path.relative_to(resources)}", path))
        files.append(("Fabric.app/Contents/Info.plist", bundle / "Contents" / "Info.plist"))
    return files


def string_mask(rel: str, lines: List[str]) -> List[bool]:
    """Which lines of a Swift or Python file lie inside a multi-line string literal: text, not code."""
    mask, inside = [], False
    quote = '"""' if rel.endswith(".swift") else ('"""' if rel.endswith(".py") else None)
    for line in lines:
        count = line.count(quote) if quote else 0
        mask.append(inside and count == 0)
        if count % 2 == 1:
            inside = not inside
    return mask


def comment_mask(rel: str, lines: List[str]) -> List[bool]:
    """Which lines are comments only (Swift and strings: //, /* */; scripts: #)."""
    mask = []
    in_block = False
    hash_comments = rel.endswith((".py", ".sh", ".rb", ".pl", ".pm", ".toml", ".yaml", ".yml", ".txt"))
    for line in lines:
        stripped = line.strip()
        if in_block:
            mask.append(True)
            in_block = "*/" not in stripped
            continue
        if stripped.startswith("/*"):
            mask.append(True)
            in_block = "*/" not in stripped
            continue
        mask.append(stripped.startswith("//") or (hash_comments and stripped.startswith("#")) or stripped.startswith("* "))
    return mask


def classify(hit: Hit, own: Dict[str, Set[str]], comment: bool, text_line: bool, visible: bool) -> str:
    rel, text = hit.path, hit.text
    if rel in own.get(hit.tool.wire, set()):
        return "own"
    if "/Generated/" in rel:
        return "generated"
    if rel.startswith("Tests/FabricToolingTests/Fixtures/"):
        return "lint fixture"
    if rel.startswith("Tests/Fixtures/") or rel.endswith((".json", ".md")):
        return "data"
    if comment:
        return "comment"
    if text_line:
        return "prose"
    if hit.form == "wire":
        literals = [m.group(0).strip("#").strip('"') for m in STRING_LITERAL.finditer(text)]
        inside = [s for s in literals if re.search(r"(?<![A-Za-z0-9_])" + hit.tool.wire + r"(?![A-Za-z0-9_])", s)]
        if not inside:
            return "identifier" if not rel.endswith(".swift") else "element"
        if any(re.fullmatch(re.escape(hit.tool.wire) + r"(?:[:/.#][\w.:/-]*)?", s) for s in inside):
            return "element"
        return "prose"
    # A type-name hit: the bare type, a name made from it, or another module's type of the same name.
    token = hit.form
    if token == hit.tool.type:
        if rel.endswith(".swift") and not visible:
            return "other type"
        return "element"
    if token.startswith(hit.tool.type) and token[len(hit.tool.type):].startswith("ToolTests"):
        return "test reference"
    prefix = token[:token.index(hit.tool.type)]
    if re.search(r"tool", prefix, re.I):
        return "element"
    return "unrelated name"


def search_hits(root: Path, tools: List[Tool], bundle: Optional[Path]) -> List[Hit]:
    """Every place under `root` (and the bundle's resources) that names a tool by its wire name or its type name."""
    by_type = {t.type: t for t in tools}
    by_wire = {t.wire: t for t in tools}
    wire = re.compile(r"(?<![A-Za-z0-9_])(" + "|".join(map(re.escape, by_wire)) + r")(?![A-Za-z0-9_])")
    typed = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
    type_in = re.compile(r"(?<![A-Z])(" + "|".join(by_type) + r")(?![a-z0-9])")
    own = {t.wire: {t.path, t.scenario} for t in tools}
    hits: List[Hit] = []
    for rel, path in searched_files(root, bundle):
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        if not (wire.search(text) or type_in.search(text)):
            continue
        lines = text.splitlines()
        mask = comment_mask(rel, lines)
        text_lines = string_mask(rel, lines)
        module = rel.split("/")[1] if rel.startswith(("Sources/", "Tests/")) and rel.count("/") > 1 else ""
        visible = module in ("FabricAgentAccess", "FabricAgentAccessTests") or bool(SWIFT_IMPORT_ACCESS.search(text))
        for number, line in enumerate(lines, 1):
            found: List[Hit] = []
            for match in wire.finditer(line):
                found.append(Hit(rel, number, by_wire[match.group(1)], "wire", line.strip()))
            for token in typed.findall(line):
                for match in type_in.finditer(token):
                    found.append(Hit(rel, number, by_type[match.group(1)], token, line.strip()))
            for hit in found:
                hit.kind = classify(hit, own, mask[number - 1], text_lines[number - 1], visible)
                hits.append(hit)
    return hits


def catalog_kinds(tools: List[Tool]) -> Dict[str, Set[str]]:
    """The sets of tools a catalog enumerates by kind, which a hand-written list in a test copies when it holds one
    whole: every tool, the command tools, the query tools, the reading tools (query and paged). The framework's two
    operation tools are left out: they are the framework's, not added as tools are (agent access 5.8)."""
    kinds = {"every tool": {t.wire for t in tools},
             "the command tools": {t.wire for t in tools if t.kind == "CommandTool"},
             "the query tools": {t.wire for t in tools if t.kind == "QueryTool"},
             "the reading tools": {t.wire for t in tools if t.kind in ("QueryTool", "PagedTool")}}
    return {name: wires for name, wires in kinds.items() if len(wires) >= 2}


def hand_written_lists(hits: List[Hit], tools: List[Tool]) -> Tuple[List[str], List[str]]:
    """Runs of nearby lines in one file whose list elements name two or more different tools. In shipped code and
    strings each is a place a new tool would have to be added to; in a test, one that holds every tool of a kind the
    catalog enumerates is a hand copy of the catalog, which a new tool of that kind leaves behind. Returns (failing
    lists, allowed lists)."""
    kinds = catalog_kinds(tools)
    failing, allowed = [], []
    by_file: Dict[str, List[Hit]] = {}
    for hit in hits:
        if hit.kind == "element":
            by_file.setdefault(hit.path, []).append(hit)
    for rel, file_hits in sorted(by_file.items()):
        file_hits.sort(key=lambda h: h.line)
        runs: List[List[Hit]] = [[file_hits[0]]]
        for hit in file_hits[1:]:
            if hit.line - runs[-1][-1].line <= 4:
                runs[-1].append(hit)
            else:
                runs.append([hit])
        shipped = not (rel.startswith(("Tests/", "scripts/")) or TEST_SUPPORT_MODULE.match(rel))
        for run in runs:
            names = sorted({h.tool.wire for h in run})
            if len(names) < 2:
                continue
            where = f"{rel}:{run[0].line}-{run[-1].line} names {len(names)} tools ({', '.join(names)})"
            whole = [kind for kind, wires in kinds.items() if wires <= set(names)]
            if shipped:
                failing.append(where + " in shipped code or strings")
            elif whole:
                failing.append(where + f", every one of {' and '.join(whole)}: a test's copy of the catalog")
            else:
                allowed.append(where + ": a test's own selection, no whole kind of the catalog")
    return failing, allowed


def hit_listing(hits: List[Hit]) -> List[str]:
    """Every hit outside a tool's own two files, one line per file: its lines, the tools and how each was read."""
    grouped: Dict[str, List[Hit]] = {}
    for hit in hits:
        if hit.kind != "own":
            grouped.setdefault(hit.path, []).append(hit)
    out = []
    for rel, file_hits in sorted(grouped.items()):
        kinds: Dict[str, List[str]] = {}
        for hit in file_hits:
            kinds.setdefault(hit.kind, []).append(f"{hit.line} {hit.tool.wire}")
        out.append(f"{rel}: " + "; ".join(f"{kind}: " + ", ".join(dict.fromkeys(v)) for kind, v in sorted(kinds.items())))
    return out


def inspect_f7(t: Row, root: Path, label: str, bundle: Optional[Path]) -> Tuple[List[str], List[str], List[Hit]]:
    tools, problems = production_tools(root)
    facts = [f"{len(tools)} tool files in {TOOLS_DIR}, each declaring one tool type named as its file"] if not problems else []
    more, seen = index_problems(root, tools)
    problems += more
    facts += seen
    more, seen = generated_problems(t, root, label)
    problems += more
    facts += seen
    more, seen = scenario_problems(root, tools)
    problems += more
    facts += seen
    hits = search_hits(root, tools, bundle)
    lists, samples = hand_written_lists(hits, tools)
    problems += [f"a hand-written list: {where}" for where in lists]
    facts += [f"allowed: {where}" for where in samples]
    return problems, facts, hits


@row("F7", "Adding a tool is one definition and one test")
def f7(t: Row) -> None:
    problems, facts, hits = inspect_f7(t, kit.REPO, "repo", t.bundle)
    out = kit.WORK / "f7"
    out.mkdir(parents=True, exist_ok=True)
    listing = hit_listing(hits)
    (out / "hits.txt").write_text("\n".join(str(h) + "  " + h.text[:200] for h in hits if h.kind != "own") + "\n")
    for fact in facts:
        t.note(fact)
    counts: Dict[str, int] = {}
    for hit in hits:
        counts[hit.kind] = counts.get(hit.kind, 0) + 1
    t.note(f"searched {', '.join(SEARCHED)} and the bundle's resources for every tool's wire and type name: "
           f"{len(hits)} hits, {', '.join(f'{k} {v}' for k, v in sorted(counts.items()))}; every hit outside the tools' "
           f"own files, by file (full lines in {out / 'hits.txt'}):")
    for line in listing:
        t.note("  " + line)
    planted_f7(t)
    if problems:
        raise Fail("adding a tool takes more than its definition and its test: " + "; ".join(problems))


def lists_in(t: Row, root: Path) -> List[str]:
    """The search for hand-written lists alone, over `root`."""
    tools, _ = production_tools(root)
    hits = search_hits(root, tools, None)
    return hand_written_lists(hits, tools)[0]


def planted_f7(t: Row) -> None:
    """The same checks must fail on copies of the tree with each fault planted. Each copy holds the tool files and the
    folder the fault is planted in, and each runs the check that guards against that fault: every check of the search
    reads one file at a time, so the planted file's verdict is the one a copy of the whole tree would give."""
    tool_files = str(TOOLS_DIR)

    def tree(name: str, parts: List[str], change: Callable[[Path], None]) -> Path:
        covered = any(tool_files == p or tool_files.startswith(p + "/") for p in parts)
        copy = scratch_tree(t, f"planted-{name}", kit.REPO, ([] if covered else [tool_files]) + parts)
        change(copy)
        return copy

    def list_in_framework(root: Path) -> None:
        path = root / AGENT_ACCESS / "Server" / "CallPipeline.swift"
        path.write_text(path.read_text() + '\n/// Planted.\nlet plantedLoggedTools: Set<String> = [\n    "read_messages",\n'
                        '    "send_message",\n]\n')

    def name_added_to_settings(root: Path) -> None:
        # The settings interface gains a list of the sending tools, as a pane that shows them would.
        path = root / "Sources" / "FabricUI" / "Forms" / "Settings" / "AgentsPane.swift"
        path.write_text(path.read_text() + '\nlet plantedSendingTools: Set<String> = ["send_message",\n    "message_person"]\n')

    def copy_of_commands(root: Path) -> None:
        # A test that spells out every command tool, as a check of the catalog would.
        tools, _ = production_tools(root)
        names = ", ".join(f'"{t.wire}"' for t in tools if t.kind == "CommandTool")
        path = root / "Tests" / "FabricAgentAccessTests" / "IdentifierPatternTests.swift"
        path.write_text(path.read_text() + f"\nlet plantedCommandTools = [{names}]\n")

    def index_by_hand(root: Path) -> None:
        path = root / INDEX_FILE
        path.write_text(path.read_text().replace(".tool(CancelOperation.self),", ".tool(CancelOperation.self),\n        .tool(CancelOperation.self),"))

    def second_scenario(root: Path) -> None:
        (root / SCENARIOS / "Framework" / "PlantedSecondToolTests.swift").write_text(
            'struct PlantedSecondToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase("list_accounts")\n}\n')

    def direct_call(root: Path) -> None:
        path = root / SCENARIOS / "Tools" / "ListAccountsToolTests.swift"
        path.write_text(path.read_text() + "\nlet plantedDirect = ListAccounts.self\n")

    def second_type(root: Path) -> None:
        path = root / TOOLS_DIR / "GetMyProfile.swift"
        path.write_text(path.read_text() + "\nenum PlantedTool: QueryTool {}\n")

    def second_held_type(root: Path) -> None:
        path = root / HELD_DIR / "SearchMessages.swift"
        path.write_text(path.read_text() + "\nenum PlantedHeldTool: QueryTool {}\n")

    def tool_outside(root: Path) -> None:
        path = root / AGENT_ACCESS / "Search" / "MessageSearchSource.swift"
        path.write_text(path.read_text() + "\nenum PlantedStrayTool: QueryTool {}\n")

    def scenarios(root: Path) -> List[str]:
        return scenario_problems(root, production_tools(root)[0])[0]

    def generated(root: Path) -> List[str]:
        return generated_problems(t, root, "planted")[0]

    def one_file_one_tool(root: Path) -> List[str]:
        return production_tools(root)[1]

    server = str(AGENT_ACCESS / "Server")
    cases = [
        ("a new list of two tools' names in CallPipeline.swift", [server], list_in_framework, lists_in,
         "Server/CallPipeline.swift"),
        ("two tools' names in a list of the settings interface, AgentsPane.swift", ["Sources/FabricUI/Forms/Settings"],
         name_added_to_settings, lists_in, "Settings/AgentsPane.swift:"),
        ("a test listing every command tool, in IdentifierPatternTests.swift", ["Tests/FabricAgentAccessTests"],
         copy_of_commands, lists_in, "IdentifierPatternTests.swift:"),
        ("a line added by hand to the generated catalog index", [str(AGENT_ACCESS), str(SCENARIOS)], index_by_hand,
         generated, "differs from what generate-catalog-index.sh"),
        ("a second scenario file registering list_accounts' ToolCase", [str(SCENARIOS)], second_scenario, scenarios,
         'ToolCase("list_accounts") is registered in'),
        ("ListAccountsToolTests naming the tool's type", [str(SCENARIOS)], direct_call, scenarios,
         "names the tool's type ListAccounts"),
        ("a second tool type in GetMyProfile.swift", ["Sources/FabricAgentAccessFixtures"], second_type,
         one_file_one_tool, "declares 2 tool types"),
        ("a second tool type in the held SearchMessages.swift", [str(HELD_DIR)], second_held_type, one_file_one_tool,
         "Held/SearchMessages.swift declares 2 tool types"),
        ("a tool type beside the search seam, outside Tools/ and Held/", [str(AGENT_ACCESS / "Search")], tool_outside,
         one_file_one_tool, "tool types declared outside Tools/ and Held/"),
    ]
    for what, parts, change, inspect, expected in cases:
        root = tree(re.sub(r"\W+", "-", what)[:40], parts, change)
        problems = (lambda r: inspect(t, r) if inspect is lists_in else inspect(r))(root)
        caught = [p for p in problems if expected in p]
        t.check(bool(caught), f"planted {what}: the same inspection fails with: " + "; ".join(caught) if caught
                else f"planted {what}: the inspection did not find it; it found: " + ("; ".join(problems) or "nothing"))
        shutil.rmtree(root, ignore_errors=True)


# MARK: K4, what the tests pull in

TOOLS_HOME = kit.REPO / ".tools"
# The owner's counterparts, as their distributions are named, with what each is.
ALLOWED_PYTHON = {"matrix-synapse": "Synapse (second test server, allowed by the owner 2026-11-13)",
                  "matrix-nio": "matrix-nio", "vodozemac": "vodozemac", "aiortc": "aiortc", "mcp": "the MCP Python SDK"}
ALLOWED_BINARIES = {"tuwunel": "tuwunel"}
# The parts of the Synapse test server that Synapse itself does not require: PostgreSQL, not made by Element, allowed as
# part of the Synapse test server by the lead on 2026-11-13, and its driver (Synapse's postgres extra names it psycopg2;
# this is the same driver built as a wheel). Allowed only in the environment that holds Synapse.
SYNAPSE_PARTS = {"pixeltable-pgserver": "PostgreSQL for the Synapse test server",
                 "psycopg2-binary": "Synapse's PostgreSQL driver"}
# The lock in the repository that pins each Python environment of the tools folder, by its folder under `.tools`.
ENVIRONMENT_LOCKS = {"venv": "Tests/Peers/requirements.lock", "synapse/venv": "scripts/synapse/requirements.lock"}
# A publisher mark of Element (New Vector Ltd, Element Creations Ltd): in a distribution's author, maintainer, e-mail and
# project addresses.
ELEMENT_MARK = re.compile(r"element[-.](?:hq|io)|new[ -]?vector|vector[-.]im|\bElement (?:Creations|HQ)\b|riot[-.]im", re.I)
# The Matrix.org Foundation's own libraries (github.com/matrix-org, packages@matrix.org): listed by name, never as Element.
MATRIX_ORG_MARK = re.compile(r"github\.com/matrix-org/|packages@matrix\.org|Matrix\.org (?:Foundation|Team)", re.I)
# Names Element publishes under, for files that carry no publisher (lock files, crates): its SDKs, crypto and apps.
ELEMENT_NAMES = re.compile(r"^(matrix-sdk(?:-.+)?|matrix-rust-sdk.*|matrix-crypto.*|matrix-react-sdk|matrix-js-sdk|"
                           r"matrix-ios-sdk|matrix-android-sdk.*|python-olm|olm|olm-rs|olm-sys|libolm|element(?:-.+)?|"
                           r"matrix-sydent|sydent|matrix-sygnal|sygnal|matrix-authentication-service|mas-.+|"
                           r"matrix-synapse-.+)$", re.I)
NORMAL = re.compile(r"[-_.]+")
LOOPBACK_OR_RESERVED = re.compile(r"^(127\.\d+\.\d+\.\d+|localhost|\[?::1\]?|0\.0\.0\.0|"
                                  r"(?:[A-Za-z0-9-]+\.)*(?:test|invalid|example|localhost)|"
                                  r"(?:[A-Za-z0-9-]+\.)*example\.(?:org|com|net))$", re.I)
# The identifier that opens a JPEG's XMP segment (XMP specification part 3, 1.1.3), a namespace name, never fetched.
XMP_IDENTIFIER = "http://ns.adobe.com/xap/1.0/"
# Hosts the harness writes as link text into messages, never as an address it opens: the spec's permalink host.
LINK_TEXT_HOSTS = {"matrix.to": "the spec's permalink host, written into message text"}
HARNESS = re.compile(r"^(Sources/(FabricTest\w*|FabricHostKit|FabricMCPTesting)/|Tests/Peers/|scripts/acceptance/|"
                     r"scripts/test[\w-]*\.(sh|py)$|scripts/install-synapse\.sh$)")
LAUNCH = re.compile(r"executableURL\s*=|launchPath\s*=|posix_spawnp?\(|subprocess\.(run|Popen|check_output|call)\(|"
                    r"\bPopen\(|\bkit\.run\(|\brun\(\[|\bexec\s+\"|ProcessSpec\(|ManagedProcess\(|CommandRunner|"
                    r"BlockingCommand|executable:\s*")
# An absolute path to a program: no interpolation, not a folder, not a temporary location.
ABSOLUTE_PROGRAM = re.compile(r'"(/(?:usr|bin|sbin|opt|System|Applications|Library)/[^"\s:\\{}()]*[^"\s:\\{}()/])"')


def normal(name: str) -> str:
    return NORMAL.sub("-", name).lower()


class Distribution:
    def __init__(self, folder: Path):
        meta = email.parser.Parser().parsestr((folder / "METADATA").read_text(errors="replace"))
        self.name = meta.get("Name", folder.name)
        self.key = normal(self.name)
        self.version = meta.get("Version", "")
        fields = [meta.get(f, "") or "" for f in ("Author", "Author-email", "Maintainer", "Maintainer-email", "Home-page",
                                                  "Download-URL")]
        fields += [u for u in (meta.get_all("Project-URL") or []) if "matrix.to/" not in u]
        self.publisher_text = " | ".join(f for f in fields if f)
        # A package that names no author may still say where it lives in its description (signedjson does).
        body = meta.get_payload() if isinstance(meta.get_payload(), str) else ""
        # only a link to the package's own repository counts (`matrix-org/python-signedjson`), not one to the spec.
        self.home_links = " ".join("github.com/" + m for m in re.findall(r"(?<![\w.-])(matrix-org/[\w.-]+)", body)
                                   if re.sub(r"^python-", "", normal(m.split("/", 1)[1])) == self.key)
        self.requires: List[Tuple[str, str]] = []
        for requirement in meta.get_all("Requires-Dist") or []:
            match = re.match(r"\s*([A-Za-z0-9][A-Za-z0-9._-]*)", requirement)
            if match:
                extra = re.search(r"extra\s*==\s*['\"]([^'\"]+)", requirement)
                self.requires.append((normal(match.group(1)), extra.group(1) if extra else ""))
        top = folder / "top_level.txt"
        modules = set(top.read_text().split()) if top.exists() else set()
        record = folder / "RECORD"
        if record.exists():
            for line in record.read_text(errors="replace").splitlines():
                first = line.split(",", 1)[0]
                head = first.split("/", 1)[0]
                if head.endswith(".py"):
                    modules.add(head[:-3])
                elif "/" in first and not head.endswith((".dist-info", ".data")) and head not in ("..", "bin"):
                    modules.add(head)
                elif head.endswith(".so") or ".cpython-" in head:
                    modules.add(head.split(".", 1)[0])
        self.modules = {m for m in modules if m and not m.startswith("_") or m in ("_cffi_backend",)}

    @property
    def element(self) -> bool:
        return bool(ELEMENT_MARK.search(self.publisher_text))

    @property
    def matrix_org(self) -> bool:
        return bool(MATRIX_ORG_MARK.search(self.publisher_text + " " + self.home_links))


def environments(home: Path) -> List[Path]:
    """Every Python environment under the tools folder (a folder with pyvenv.cfg), never following a link."""
    found = []
    for config in sorted(home.glob("*/pyvenv.cfg")) + sorted(home.glob("*/*/pyvenv.cfg")):
        if not any(p.is_symlink() for p in [config.parent, *config.parents] if str(p).startswith(str(home) + "/")):
            found.append(config.parent)
    return found


def distributions(env: Path) -> Dict[str, Distribution]:
    found = {}
    for folder in sorted(env.glob("lib/python*/site-packages/*.dist-info")):
        if (folder / "METADATA").exists():
            dist = Distribution(folder)
            found[dist.key] = dist
    return found


def closure(dists: Dict[str, Distribution], roots: Iterable[str]) -> Dict[str, str]:
    """What the roots require, transitively, among the installed distributions: name -> the chain that brings it."""
    reached: Dict[str, str] = {}
    queue = [(r, r) for r in roots if r in dists]
    while queue:
        name, chain = queue.pop(0)
        if name in reached:
            continue
        reached[name] = chain
        for required, extra in dists[name].requires:
            if required in dists and required not in reached:
                queue.append((required, f"{chain} > {required}" + (f" [{extra}]" if extra else "")))
    return reached


def allowed_roots(dists: Dict[str, Distribution]) -> List[str]:
    """The allowed counterparts installed in an environment, and in Synapse's the parts of its test server."""
    roots = [r for r in ALLOWED_PYTHON if r in dists]
    if "matrix-synapse" in dists:
        roots += [p for p in SYNAPSE_PARTS if p in dists]
    return roots


def environment_name(env: Path) -> str:
    return str(env).replace(str(TOOLS_HOME.resolve()), ".tools").replace(str(TOOLS_HOME), ".tools")


def inspect_environment(env: Path, lock: Optional[Path]) -> Tuple[List[str], List[str]]:
    """Every installed distribution of `env` must be an allowed counterpart or what one requires, Element's only as
    Synapse or a part of it; and the environment must be exactly what its lock in the repository pins, name and
    version, so the row reads a pinned list."""
    problems, facts = [], []
    dists = distributions(env)
    roots = allowed_roots(dists)
    reached = closure(dists, roots)
    synapse = closure(dists, ["matrix-synapse"] + [p for p in SYNAPSE_PARTS if p in dists]) if "matrix-synapse" in dists else {}
    rel = environment_name(env)
    stray = sorted(d.name + " " + d.version for k, d in dists.items() if k not in reached)
    if stray:
        problems.append(f"{rel} holds what no allowed counterpart requires: {', '.join(stray)}")
    element = sorted(d.name for k, d in dists.items() if d.element and k != "matrix-synapse" and k not in synapse)
    if element:
        problems.append(f"{rel} holds Element's packages outside Synapse: {element}")
    if lock is None or not lock.exists():
        problems.append(f"{rel} has no lock file in the repository: nothing pins its {len(dists)} distributions")
    else:
        pins = lock_pins(lock)
        installed = {k: d.version for k, d in dists.items()}
        unpinned = sorted(f"{dists[k].name} {v}" for k, v in installed.items() if k not in pins)
        drifted = sorted(f"{dists[k].name} {v} (pinned {pins[k]})" for k, v in installed.items() if k in pins and pins[k] != v)
        absent = sorted(f"{k} {v}" for k, v in pins.items() if k not in installed)
        lock_rel = next((v for v in ENVIRONMENT_LOCKS.values() if str(lock).endswith(v)), str(lock))
        if unpinned:
            problems.append(f"{rel} holds what {lock_rel} does not pin: {', '.join(unpinned)}")
        if drifted:
            problems.append(f"{rel} holds other versions than {lock_rel} pins: {', '.join(drifted)}")
        if absent:
            problems.append(f"{rel} lacks what {lock_rel} pins: {', '.join(absent)}")
        if not (unpinned or drifted or absent):
            facts.append(f"{rel} is exactly what {lock_rel} pins: {len(pins)} distributions, name and version")
    by_extra = sorted(f"{k} ({reached[k]})" for k in reached if "[" in reached[k])
    facts.append(f"{rel}: {len(dists)} distributions; allowed roots {roots}; every other one is required by them"
                 + ("" if not stray else f" except {len(stray)}")
                 + (f"; reached only through an extra: {', '.join(by_extra)}" if by_extra else ""))
    parts = sorted(f"{dists[k].name} {dists[k].version} ({SYNAPSE_PARTS[k]})" for k in SYNAPSE_PARTS if k in dists and synapse)
    if parts:
        facts.append(f"{rel}: part of the Synapse test server by the lead's ruling of 2026-11-13: {', '.join(parts)}")
    part_of_synapse = sorted(f"{d.name} {d.version} ({'Element' if d.element else 'matrix.org'})"
                             for k, d in dists.items() if k in synapse and (d.element or d.matrix_org))
    if part_of_synapse:
        facts.append(f"{rel}: published by Element or matrix.org, as Synapse or what it requires: {', '.join(part_of_synapse)}")
    other_org = sorted(f"{d.name} {d.version} (required by {reached.get(k, 'nothing')})"
                       for k, d in dists.items() if d.matrix_org and k not in synapse)
    if other_org:
        facts.append(f"{rel}: from the Matrix.org Foundation's own libraries, outside Synapse: {', '.join(other_org)}")
    facts.append(f"{rel}: " + ", ".join(f"{d.name} {d.version}" for _, d in sorted(dists.items())))
    return problems, facts


def lock_pins(path: Path) -> Dict[str, str]:
    """The pinned name and version of each entry of a lock file."""
    pins = {}
    for line in path.read_text().splitlines():
        match = re.match(r"^([A-Za-z0-9][A-Za-z0-9._-]*)\s*(?:\[[^\]]*\])?\s*==\s*([^\s;\\]+)", line)
        if match:
            pins[normal(match.group(1))] = match.group(2)
    return pins


def lock_names(path: Path) -> List[str]:
    """The pinned names of a requirements or lock file."""
    names = []
    for line in path.read_text().splitlines():
        match = re.match(r"^([A-Za-z0-9][A-Za-z0-9._-]*)\s*(?:\[[^\]]*\])?\s*(?:==|>=|<=|~=|@|$)", line)
        if match and not line.startswith((" ", "\t", "#", "-")):
            names.append(normal(match.group(1)))
    return names


def requirement_files(root: Path) -> List[Path]:
    pattern = re.compile(r"^(requirements.*\.(txt|in|lock)|.*\.lock|pyproject\.toml|Pipfile(\.lock)?|uv\.lock|"
                         r"constraints.*\.txt)$")
    found = []
    for part in ("Tests", "scripts"):
        for path in sorted((root / part).rglob("*")):
            if path.is_file() and pattern.match(path.name) and "/Fixtures/" not in str(path):
                found.append(path)
    return found


def inspect_locks(root: Path) -> Tuple[List[str], List[str]]:
    """Every Python requirement or lock file under Tests/ and scripts/: none pins Element's packages but Synapse, and
    each is the lock of a tool environment or its input (each environment is compared with its lock in
    `inspect_environment`)."""
    problems, facts = [], []
    known = set(ENVIRONMENT_LOCKS.values()) | {v.replace(".lock", ".in") for v in ENVIRONMENT_LOCKS.values()}
    files = requirement_files(root)
    for path in files:
        rel = str(path.relative_to(root))
        names = lock_names(path)
        element = [n for n in names if ELEMENT_NAMES.match(n) and n != "matrix-synapse"]
        if element:
            problems.append(f"{rel} pins Element's packages {element}")
        if rel not in known:
            problems.append(f"{rel} pins packages for no tool environment of the tools folder")
        facts.append(f"{rel}: {len(names)} pins" + (", none Element's but Synapse" if not element else ""))
    if not files:
        facts.append("no Python requirement or lock file under Tests/ or scripts/")
    return problems, facts


def cargo_locks(home: Path) -> List[Path]:
    """The Rust lock files the test servers were built from: tuwunel's source tree and Synapse's sdist."""
    locks = sorted(home.glob("src/*/Cargo.lock"))
    synapse = distributions(home / "synapse" / "venv").get("matrix-synapse") if (home / "synapse" / "venv").exists() else None
    if synapse:
        locks += sorted(home.glob(f"uv-cache/sdists-*/pypi/matrix-synapse/{synapse.version}/*/src/Cargo.lock"))
    return locks


def inspect_cargo(lock: Path, synapse_lock: bool) -> Tuple[List[str], List[str]]:
    text = lock.read_text()
    packages = re.findall(r'\[\[package\]\]\nname = "([^"]+)"\nversion = "([^"]+)"(?:\nsource = "([^"]+)")?', text)
    rel = str(lock).replace(str(TOOLS_HOME.resolve()), ".tools").replace(str(TOOLS_HOME), ".tools")
    element = [f"{n} {v}" for n, v, _ in packages if ELEMENT_NAMES.match(n) and n != "vodozemac"]
    marked = [f"{n} {v} ({s.split('?')[0]})" for n, v, s in packages
              if s.startswith("git+") and re.search(r"github\.com/(element-hq|vector-im)/|matrix-rust-sdk", s)]
    sources = sorted({s.split("?")[0].split("#")[0] for _, _, s in packages if s.startswith("git+")})
    problems = []
    if (element or marked) and not synapse_lock:
        problems.append(f"{rel} builds Element's crates: {element + marked}")
    facts = [f"{rel}: {len(packages)} crates; git sources {sources or 'none'}; Element-named crates "
             f"{element + marked or 'none'}" + (" (part of Synapse)" if synapse_lock and (element or marked) else "")]
    return problems, facts


PATH_FUNCTIONS = {"dirname": __import__("os").path.dirname, "abspath": __import__("os").path.abspath,
                  "realpath": __import__("os").path.realpath, "normpath": __import__("os").path.normpath}


def path_value(node: ast.AST, names: Dict[str, str], program: Path) -> Optional[str]:
    """The folder an expression of a program's own source names, read without running it: string constants,
    `__file__`, names assigned earlier, `os.path.join/dirname/abspath/realpath/normpath`, `str(...)`, `Path(...)`,
    `.parent`, `.resolve()` and `/`. `None` for anything else."""
    import os.path as osp
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    if isinstance(node, ast.Name):
        return str(program) if node.id == "__file__" else names.get(node.id)
    if isinstance(node, ast.Attribute) and node.attr == "parent":
        inner = path_value(node.value, names, program)
        return osp.dirname(inner) if inner is not None else None
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div):
        left, right = path_value(node.left, names, program), path_value(node.right, names, program)
        return osp.join(left, right) if left is not None and right is not None else None
    if isinstance(node, ast.Call):
        function = node.func
        name = function.attr if isinstance(function, ast.Attribute) else function.id if isinstance(function, ast.Name) else ""
        if name in ("resolve", "absolute") and isinstance(function, ast.Attribute):
            inner = path_value(function.value, names, program)
            return osp.abspath(inner) if inner is not None else None
        parts = [path_value(a, names, program) for a in node.args]
        if any(p is None for p in parts):
            return None
        if name == "join" or (name in ("Path", "PurePath") and parts):
            return osp.join(*parts)
        if name in PATH_FUNCTIONS and len(parts) == 1:
            return PATH_FUNCTIONS[name](parts[0])
        if name == "str" and len(parts) == 1:
            return parts[0]
    return None


def search_folders(tree: ast.Module, program: Path) -> Tuple[List[Path], List[str]]:
    """The folders a program puts on its import path (`sys.path.insert(_, X)`, `sys.path.append(X)`), with its own
    folder first, as Python searches them; and the entries it adds that cannot be read without running it."""
    names: Dict[str, str] = {}
    for statement in tree.body:
        if isinstance(statement, ast.Assign) and len(statement.targets) == 1 and isinstance(statement.targets[0], ast.Name):
            value = path_value(statement.value, names, program)
            if value is not None:
                names[statement.targets[0].id] = value
    folders, unread = [program.parent], []
    for node in ast.walk(tree):
        if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr in ("insert", "append")
                and isinstance(node.func.value, ast.Attribute) and node.func.value.attr == "path"
                and isinstance(node.func.value.value, ast.Name) and node.func.value.value.id == "sys"):
            continue
        argument = node.args[-1] if node.args else None
        value = path_value(argument, names, program) if argument is not None else None
        if value is None:
            unread.append(ast.unparse(argument) if argument is not None else "?")
        else:
            folders.append(Path(__import__("os").path.normpath(value)))
    return folders, unread


def local_module(name: str, folders: List[Path], root: Path) -> Optional[Path]:
    """The repository file a top-level import resolves to in `folders` (a module or a package), or `None`."""
    for folder in folders:
        for candidate in (folder / f"{name}.py", folder / name / "__init__.py"):
            if candidate.is_file() and str(candidate.resolve()).startswith(str(root.resolve()) + "/"):
                return candidate
    return None


def python_imports(root: Path, venv: Optional[Path]) -> Tuple[List[str], List[str]]:
    """The modules the tests' Python programs import, each from the standard library, the repository or an allowed
    distribution of the peers' environment. An import is the repository's own when it resolves to a file in the
    program's folder or in a folder the program puts on its path, as Python resolves it; such a module is no
    dependency, and its own imports are checked the same way, so a repository module that pulls in a missing package
    still fails. Only what resolves nowhere in the repository is asked of the pinned environment."""
    if venv is None:
        return ["no peers' environment .tools/venv"], []
    dists = distributions(venv)
    reached = closure(dists, [r for r in ALLOWED_PYTHON if r in dists])
    owner = {m: k for k, d in dists.items() for m in d.modules}
    stdlib = set(kit.run([str(venv / "bin" / "python"), "-I", "-c",
                          "import sys; print('\\n'.join(sorted(sys.stdlib_module_names)))"]).stdout.split())
    problems: List[str] = []
    used: Dict[str, Set[str]] = {}
    repository: Dict[str, Set[str]] = {}
    programs = [p for p in sorted((root / "Tests").rglob("*.py")) if "/Fixtures/" not in str(p)]
    # A peer extension is loaded into the peer that imports it and imports that peer back from another folder.
    peer_modules = {p.stem for p in programs if "/Tests/Peers/" in str(p)}
    seen: Set[Tuple[str, Tuple[str, ...]]] = set()
    queue: List[Tuple[Path, List[Path], str]] = []
    for program in programs:
        queue.append((program, [], str(program.relative_to(root))))
    while queue:
        path, inherited, by = queue.pop(0)
        key = (str(path.resolve()), tuple(str(f) for f in inherited))
        if key in seen:
            continue
        seen.add(key)
        rel = str(path.relative_to(root)) if str(path.resolve()).startswith(str(root.resolve())) else str(path)
        try:
            tree = ast.parse(path.read_text())
        except SyntaxError as error:
            problems.append(f"{rel} does not parse: {error}")
            continue
        own, unread = search_folders(tree, path)
        # The program's own folder heads the path only for the program Python started; a module it imports searches
        # the path the program set up.
        folders = own if not inherited else inherited + own[1:]
        if unread:
            problems.append(f"{rel} puts on its import path what cannot be read without running it: {unread}")
        for node in ast.walk(tree):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
                [node.module] if isinstance(node, ast.ImportFrom) and node.module and node.level == 0 else []
            for name in names:
                top = name.split(".")[0]
                if top in stdlib or top == "__future__":
                    continue
                found = local_module(top, folders, root)
                if found is not None:
                    repository.setdefault(f"{top} ({found.relative_to(root)})", set()).add(by)
                    queue.append((found, folders, by))
                    continue
                if top in peer_modules and "/Tests/Peers/" in str(path):
                    continue
                dist = owner.get(top)
                via = "" if rel == by else f" (imported by {by})"
                if dist is None:
                    problems.append(f"{rel}{via} imports {top}, which is neither a file of the repository on its path nor "
                                    f"provided by the peers' environment")
                elif dist not in reached:
                    problems.append(f"{rel}{via} imports {top} from {dist}, which no allowed counterpart requires")
                else:
                    used.setdefault(dists[dist].name, set()).add(top)
    outside = {m: b for m, b in repository.items() if "(Tests/" not in m}
    facts = [f"{len(programs)} Python programs under Tests/ import, beyond the standard library and the repository's "
             f"own files: " + ", ".join(f"{d} ({', '.join(sorted(m))})" for d, m in sorted(used.items())),
             "repository modules outside Tests/ that test programs import, each checked like a program: "
             + ("; ".join(f"{m} by {', '.join(sorted(b))}" for m, b in sorted(outside.items())) or "none")]
    return problems, facts


def apple_program(path: str) -> bool:
    return path.startswith(("/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/System/"))


def inspect_launches(root: Path) -> Tuple[List[str], List[str]]:
    """Every program the tests and the harness start: a literal at a launch site or one passed to a launcher a few lines
    on; the system's, Fabric's own, an allowed counterpart's from the tools folder, or a failure."""
    problems, facts = [], []
    started: Dict[str, Set[str]] = {}
    named: Dict[str, Set[str]] = {}
    sites = 0
    files = [p for part in ("Tests", "Sources", "scripts") for p in sorted((root / part).rglob("*"))
             if p.is_file() and p.suffix in (".swift", ".py", ".sh") and "/Fixtures/" not in str(p)]
    for path in files:
        rel = str(path.relative_to(root))
        if rel.startswith("Sources/") and not HARNESS.match(rel) or path.name == THIS_FILE:
            continue
        lines = path.read_text(errors="replace").splitlines()
        launch_lines = [n for n, line in enumerate(lines) if LAUNCH.search(line) and not line.strip().startswith(("//", "#"))]
        sites += len(launch_lines)
        near = {n + d for n in launch_lines for d in range(-3, 4)}
        for n, line in enumerate(lines):
            if line.strip().startswith(("//", "#", "///")):
                continue
            for program in ABSOLUTE_PROGRAM.findall(line):
                (started if n in near else named).setdefault(program, set()).add(f"{rel}:{n + 1}")
            for tool in re.findall(r"\.tools/([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)", line):
                (started if n in near else named).setdefault(".tools/" + tool, set()).add(f"{rel}:{n + 1}")
    # testq/state is the limiter's own records (its pause files and job logs), data the limiter writes, never a program.
    allowed_tools = re.compile(r"^\.tools/(bin/tuwunel|venv(/bin/python3?)?|synapse(/venv(/bin/python3?)?)?|vendor/.*|"
                               r"testq/q|testq/state(/.*)?|uv-python.*|swiftpm-cache.*|cache.*|run.*|templates.*|matrix-spec.*|mcp-spec.*|"
                               r"xcui.*|traces.*|research.*|uv-cache.*|test-history.*)$")
    for program, where in sorted(started.items()):
        if apple_program(program) or program.startswith(".tools/") and allowed_tools.match(program) or \
                "Fabric" in program and ("Contents/MacOS" in program or "Contents/Helpers" in program or program.endswith("FabricHost")):
            continue
        problems.append(f"a test or the harness starts {program}, which is neither the system's, Fabric's nor an "
                        f"allowed counterpart's ({', '.join(sorted(where)[:4])})")
    system = sorted(p for p in started if apple_program(p))
    facts.append(f"{sites} launch sites in the tests, the harness and the scripts; programs started at them: the "
                 f"system's {', '.join(system)}; from the tools folder "
                 f"{', '.join(sorted(p for p in started if p.startswith('.tools/'))) or 'none'}; Fabric's own "
                 f"{', '.join(sorted(p for p in started if not apple_program(p) and not p.startswith('.tools/'))) or 'none'}; "
                 f"other programs started through a computed path go through the harness's launchers, whose literals are these")
    others = sorted(p for p in named if not apple_program(p) and not p.startswith(".tools/") and p not in started)
    if others:
        facts.append("absolute program paths named only as data, never at a launch site: "
                     + "; ".join(f"{p} ({', '.join(sorted(named[p])[:2])})" for p in others))
    return problems, facts


def inspect_network(root: Path) -> Tuple[List[str], List[str]]:
    """The addresses the harness opens are loopback or reserved names, the servers it starts reach nobody, and every
    other host the tests name is listed (they are data given to fakes and parsers)."""
    problems, facts = [], []
    url = re.compile(r"\b(https?|wss?)://([A-Za-z0-9.\-]+|\[[0-9A-Fa-f:]+\])(?::\d+)?")
    harness_hosts: Dict[str, Set[str]] = {}
    test_hosts: Dict[str, Set[str]] = {}
    for part in ("Sources", "Tests", "scripts"):
        for path in sorted((root / part).rglob("*")):
            if not path.is_file() or path.suffix not in (".swift", ".py", ".sh") or "/Fixtures/" in str(path):
                continue
            rel = str(path.relative_to(root))
            harness = bool(HARNESS.match(rel))
            if rel.startswith("Sources/") and not harness or path.name == THIS_FILE:
                continue
            for n, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
                if line.strip().startswith(("//", "#")):
                    continue
                for found in url.finditer(line):
                    host = found.group(2)
                    # A single label is a placeholder no resolver answers (`http://upstream` builds a URL from a path).
                    if LOOPBACK_OR_RESERVED.match(host) or "." not in host and ":" not in host:
                        continue
                    # An XML namespace name, and the identifier that opens a JPEG's XMP segment, name a vocabulary;
                    # nothing fetches them.
                    if re.search(r"xmlns(?::[\w-]+)?=[\"']$", line[:found.start()]) or \
                            line[found.start():].startswith(XMP_IDENTIFIER):
                        continue
                    (harness_hosts if harness else test_hosts).setdefault(host.lower(), set()).add(f"{rel}:{n}")
    for host, where in sorted(harness_hosts.items()):
        if host in LINK_TEXT_HOSTS:
            facts.append(f"the harness names {host}, {LINK_TEXT_HOSTS[host]} ({', '.join(sorted(where))})")
        else:
            problems.append(f"the harness names the outside address {host} ({', '.join(sorted(where)[:4])})")
    facts.append("hosts the tests name beyond loopback and reserved names, as data for fakes and parsers: "
                 + "; ".join(f"{h} ({len(w)}: {sorted(w)[0]})" for h, w in sorted(test_hosts.items())))
    element_hosts = sorted(h for h in test_hosts if re.search(r"(^|\.)(element\.io|vector\.im|riot\.im|matrix\.org)$", h))
    facts.append(f"of these, hosts run by Element or the Matrix.org Foundation: {element_hosts or 'none'}; none is in "
                 f"the harness, which is what opens connections")
    tuwunel = (root / "Sources/FabricTestHarness/Instance/TuwunelConfiguration.swift").read_text()
    synapse = (root / "Sources/FabricTestHarness/Instance/Synapse/SynapseConfiguration.swift").read_text()
    needs = [("tuwunel", tuwunel, ['"address = [\\"127.0.0.1\\"]"', '"allow_federation = false"', '"trusted_servers = []"']),
             ("Synapse", synapse, ['"bind_addresses": ["127.0.0.1"]', '("trusted_key_servers", [])',
                                  '("federation_domain_whitelist", [])', '("report_stats", false)',
                                  '("url_preview_enabled", false)'])]
    for server, text, lines in needs:
        missing = [line for line in lines if line not in text]
        if missing:
            problems.append(f"the harness's {server} configuration lacks {missing}, so it may reach other servers")
        else:
            facts.append(f"the harness's {server} configuration listens on loopback only and reaches no other server "
                         f"({'; '.join(lines)})")
    return problems, facts


def inspect_swift(root: Path) -> Tuple[List[str], List[str]]:
    text = (root / "Package.swift").read_text()
    packages = re.findall(r'\.package\(\s*(?:name:\s*"[^"]+",\s*)?(?:url|path):\s*"([^"]+)"', text)
    binaries = re.findall(r'Node\(name:\s*"([^"]+)"[^)]*kind:\s*\.binary\(path:\s*"([^"]+)"', text)
    resolved = root / "Package.resolved"
    pins = [p.get("identity") or p.get("package") for p in json.loads(resolved.read_text()).get("pins", [])] \
        if resolved.exists() else []
    problems = []
    if packages or pins:
        problems.append(f"Package.swift brings in Swift packages {packages}, Package.resolved pins {pins}; none is an "
                        f"allowed test counterpart")
    dependencies = (root / "docs" / "DEPENDENCIES.md").read_text()
    stray = [n for n, _ in binaries if f"| {n}" not in dependencies]
    if stray:
        problems.append(f"Package.swift links binary targets docs/DEPENDENCIES.md does not list: {stray}")
    return problems, [f"Package.swift: no package dependency, {'a' if resolved.exists() else 'no'} Package.resolved; "
                      f"binary targets {[f'{n} ({p})' for n, p in binaries]}, the app's own listed dependencies (row K1), "
                      f"which the tests link only as the app does"]


def tool_binaries(home: Path) -> Tuple[List[str], List[str]]:
    """The programs of the tools folder's bin: only allowed counterparts."""
    problems, facts = [], []
    programs = sorted(p.name for p in (home / "bin").iterdir()) if (home / "bin").exists() else []
    stray = [p for p in programs if p not in ALLOWED_BINARIES]
    if stray:
        problems.append(f".tools/bin holds programs that are no allowed counterpart: {stray}")
    facts.append(f".tools/bin holds {programs}; tuwunel built from .tools/src/tuwunel")
    return problems, facts


def inspect_k4(t: Row, root: Path, home: Path) -> Tuple[List[str], List[str]]:
    problems: List[str] = []
    facts: List[str] = []
    envs = environments(home)
    venv = home / "venv" if (home / "venv" / "pyvenv.cfg").exists() else None
    steps = [lambda: inspect_swift(root), lambda: inspect_locks(root), lambda: tool_binaries(home)]
    for env in envs:
        folder = str(env).replace(str(home.resolve()) + "/", "").replace(str(home) + "/", "")
        lock = root / ENVIRONMENT_LOCKS[folder] if folder in ENVIRONMENT_LOCKS else None
        steps.append(lambda e=env, lock=lock: inspect_environment(e, lock))
    steps += [lambda lock=lock: inspect_cargo(lock, "matrix-synapse" in str(lock)) for lock in cargo_locks(home)]
    steps += [lambda: python_imports(root, venv), lambda: inspect_launches(root), lambda: inspect_network(root)]
    for step in steps:
        more, seen = step()
        problems += more
        facts += seen
    return problems, facts


@row("K4", "Tests use only tuwunel, Synapse, matrix-nio, vodozemac, aiortc and the MCP SDK, nothing else made by Element")
def k4(t: Row) -> None:
    problems, facts = inspect_k4(t, kit.REPO, TOOLS_HOME)
    out = kit.WORK / "k4"
    out.mkdir(parents=True, exist_ok=True)
    (out / "result.txt").write_text("\n".join(facts + [f"PROBLEM: {p}" for p in problems]) + "\n")
    for fact in facts:
        t.note(fact)
    planted_k4(t)
    if problems:
        raise Fail("the tests pull in software outside the owner's list: " + "; ".join(problems))


SEED = "Tests/Peers/seed/seed_rows_i_account.py"
# A seed script that reaches into the acceptance runner and a rows file, as the seed of I1 to I3 once did: both are
# files of the repository on the path it sets up, so neither is a dependency.
SEED_REACHING_IN = (
    "import os\nimport sys\n\nACCEPTANCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), \"..\", \"..\", \"..\", "
    "\"scripts\", \"acceptance\")\nsys.path.insert(0, os.path.abspath(ACCEPTANCE))\n\nimport kit  # noqa: E402\n"
    "import rows_i1_i3  # noqa: E402\n")


def planted_imports(t: Row) -> None:
    """Imports of the repository's own modules pass and a missing package fails: on copies of the seed folder and of
    scripts/acceptance, the seed rewritten to import the runner and a rows file must give no finding, the seed
    importing a package nothing provides must fail, and so must a repository module it imports that does."""
    parts = ["Tests/Peers/seed", "scripts/acceptance"]

    def findings(name: str, change: Callable[[Path], None]) -> List[str]:
        root = scratch_tree(t, f"planted-imports-{name}", kit.REPO, parts)
        change(root)
        venv = TOOLS_HOME / "venv" if (TOOLS_HOME / "venv" / "pyvenv.cfg").exists() else None
        problems, _ = python_imports(root, venv)
        shutil.rmtree(root, ignore_errors=True)
        return problems

    def reaching_in(root: Path) -> None:
        (root / SEED).write_text(SEED_REACHING_IN)

    def missing_package(root: Path) -> None:
        path = root / SEED
        path.write_text(path.read_text().replace("import large_account", "import large_account\nimport requests_toolbelt", 1))

    def missing_below(root: Path) -> None:
        path = root / "scripts" / "acceptance" / "large_account.py"
        path.write_text(path.read_text().replace("import matrix\n", "import matrix\nimport treq_ws_planted\n", 1))

    problems = findings("local", reaching_in)
    t.check(not [p for p in problems if "seed_rows_i_account" in p or "scripts/acceptance" in p],
            "a copy of the seed importing kit and rows_i1_i3 from scripts/acceptance, the folder it puts on its path: no "
            "finding, both are the repository's own modules" + (f" (found: {'; '.join(problems)})" if problems else ""))
    problems = findings("missing", missing_package)
    t.check(any("imports requests_toolbelt, which is neither" in p for p in problems),
            "planted `import requests_toolbelt` in a copy of the seed: the same inspection fails with: "
            + "; ".join(p for p in problems if "requests_toolbelt" in p))
    problems = findings("below", missing_below)
    t.check(any("large_account.py (imported by Tests/Peers/seed/seed_rows_i_account.py) imports treq_ws_planted" in p
                for p in problems),
            "planted `import treq_ws_planted` in a copy of scripts/acceptance/large_account.py, which the seed imports: "
            "the same inspection fails with: " + "; ".join(p for p in problems if "treq_ws_planted" in p))


def planted_k4(t: Row) -> None:
    """The same inspection must fail on a copy of the Synapse lock with Element's crypto SDK pinned in it, on a copy of
    the peers' lock that no longer pins a package the environment holds, on a copy of the peers' environment holding a
    package of Element's, and on a harness that starts another program."""
    def lock(root: Path) -> None:
        path = root / "scripts" / "synapse" / "requirements.lock"
        path.write_text(path.read_text() + "matrix-sdk-crypto==0.10.0 \\\n    --hash=sha256:" + "0" * 64 + "\n")

    root = scratch_tree(t, "planted-lock", kit.REPO, ["scripts/synapse"])
    lock(root)
    problems, _ = inspect_locks(root)
    t.check(any("matrix-sdk-crypto" in p for p in problems),
            "planted matrix-sdk-crypto in a copy of scripts/synapse/requirements.lock: the same inspection fails with: "
            + "; ".join(problems))

    peers = scratch_tree(t, "planted-peers-lock", kit.REPO, ["Tests/Peers/requirements.lock"])
    copy = peers / ENVIRONMENT_LOCKS["venv"]
    copy.write_text(re.sub(r"(?ms)^peewee==.*?(?=^[a-z])", "", copy.read_text()))
    problems, _ = inspect_environment(TOOLS_HOME / "venv", copy)
    t.check(any("does not pin: peewee" in p for p in problems),
            "removed peewee from a copy of Tests/Peers/requirements.lock: the same inspection fails with: "
            + "; ".join(p for p in problems if "pin" in p))

    env = t.folder / "planted-env" / "venv"
    env.parent.mkdir(parents=True)
    kit.run(["/bin/cp", "-cR", str((TOOLS_HOME / "venv").resolve()), str(env)], timeout=300)
    site = next(env.glob("lib/python*/site-packages"))
    planted = site / "element_call_sdk-1.0.dist-info"
    planted.mkdir()
    (planted / "METADATA").write_text("Metadata-Version: 2.1\nName: element-call-sdk\nVersion: 1.0\n"
                                      "Author-email: New Vector Ltd <support@element.io>\n")
    problems, _ = inspect_environment(env, kit.REPO / ENVIRONMENT_LOCKS["venv"])
    t.check(any("element-call-sdk" in p for p in problems),
            "planted a distribution published by New Vector in a copy of .tools/venv: the same inspection fails with: "
            + "; ".join(problems))
    shutil.rmtree(env.parent, ignore_errors=True)

    planted_imports(t)

    harness = scratch_tree(t, "planted-launch", kit.REPO, ["Sources/FabricTestHarness"])
    (harness / "Tests").mkdir()
    (harness / "scripts").mkdir()
    path = harness / "Sources" / "FabricTestHarness" / "Support" / "CommandRunner.swift"
    path.write_text(path.read_text() + '\nfunc plantedElement() { let p = Process(); p.executableURL = '
                    'URL(filePath: "/Applications/Element.app/Contents/MacOS/Element") }\n')
    problems, _ = inspect_launches(harness)
    t.check(any("Element.app" in p for p in problems),
            "planted a launch of /Applications/Element.app in a copy of the harness: the same inspection fails with: "
            + "; ".join(problems))
    shutil.rmtree(harness, ignore_errors=True)
