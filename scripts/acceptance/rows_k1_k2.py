"""K. Native feel and tests."""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path
from typing import Callable, Dict, List, Optional

import kit
from kit import Fail, Row, row

LINT = kit.REPO / "scripts" / "lint.sh"
FINDING = re.compile(r"^(L\d+) (\S+):(\d+): (.*)$")


def lint_l2(root: Path) -> subprocess.CompletedProcess:
    """Runs the unsafe-code rule L2 alone over `root` (the repository itself, or a copy of its sources)."""
    return kit.run([str(LINT), "--rules", "L2", "--root", str(root)], check=False, timeout=120)


def findings(result: subprocess.CompletedProcess) -> List[tuple]:
    return [m.groups() for m in (FINDING.match(line) for line in result.stdout.splitlines()) if m]


def island_files() -> List[str]:
    """The files rule L2 allows to hold `unsafe`, read from the rule itself."""
    source = (kit.REPO / "scripts" / "lint" / "rules" / "L2.pm").read_text()
    block = source.split("our @ISLAND_FILES = (", 1)[1].split(");", 1)[0]
    return re.findall(r"'([^']+)'", block)


MACHO_MAGIC = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}
WEB_LIBRARIES = ("WebKit.framework", "WebKitLegacy.framework", "JavaScriptCore.framework", "WebCore.framework",
                 "SafariServices.framework")
WEB_SYMBOLS = re.compile(r"(WKWebView|WKNavigation|WKUserContent|_OBJC_CLASS_\$_WebView|JSContext|JSValue|"
                         r"JSGlobalContext|JSEvaluateScript)")
# What Element ships as libraries, by the names their binaries carry: matrix-rust-sdk (and its uniffi bindings),
# vodozemac, libolm, and the Element apps themselves.
ELEMENT_MARKS = re.compile(rb"(vodozemac|matrix_sdk|matrix-rust-sdk|matrix_sdk_crypto|uniffi_matrix|MatrixRustSDK|"
                           rb"libolm|_olm_account|olm_create_account|element-hq|im\.vector\.app|io\.element\.)")
RUST_SYMBOL = re.compile(r"^(_?_ZN.*17h[0-9a-f]{16}E|_?_R[NCMsv][0-9])")
SWIFT_MODULE = re.compile(r"^_?\$s(\d+)")


def swift_module(symbol: str) -> str:
    """The module a mangled Swift symbol starts with (`$s10Foundation10CocoaError...` is Foundation's), or "" when it
    starts with something else: a generic parameter's associated type (`$s7ElementQz...`) names no module."""
    match = SWIFT_MODULE.match(symbol)
    if not match:
        return ""
    start, size = match.end(), int(match.group(1))
    name, rest = symbol[start:start + size], symbol[start + size:start + size + 1]
    return name if len(name) == size and rest.isdigit() else ""


def machos(bundle: Path) -> List[Path]:
    found = []
    for path in sorted(bundle.rglob("*")):
        if path.is_file() and not path.is_symlink():
            with open(path, "rb") as handle:
                if handle.read(4) in MACHO_MAGIC:
                    found.append(path)
    return found


# The header of the table of what the app ships, under "In use" in docs/DEPENDENCIES.md.
DEPENDENCY_HEADER = ["Dependency", "Version", "From", "Licence", "Replaces or provides", "Wrapped by", "Added"]


def in_use_tables(text: Optional[str] = None) -> List[tuple]:
    """The tables of the "In use" section of docs/DEPENDENCIES.md (or of `text`) as (header cells, rows of cells): a
    table is a run of `|` lines whose second line is the `|---|` separator."""
    text = text if text is not None else (kit.REPO / "docs" / "DEPENDENCIES.md").read_text()
    section = text.split("\n## In use", 1)[1].split("\n## ", 1)[0] if "\n## In use" in text else ""
    tables, block = [], []
    for line in section.splitlines() + [""]:
        if line.strip().startswith("|"):
            block.append([c.strip() for c in line.strip().strip("|").split("|")])
            continue
        if len(block) >= 2 and all(set(c) <= set("-: ") and c for c in block[1]):
            tables.append((block[0], block[2:]))
        block = []
    return tables


def allowed_dependencies(text: Optional[str] = None) -> List[str]:
    """What ships: the name at the start of each row of the dependency table under "In use" in docs/DEPENDENCIES.md
    (or `text`), letters, digits, `.`, `_`, `+` and `-` only (`WebRTC (binary framework)` is `WebRTC`). Any other
    table in the section is not read; `in_use_problems` reports it."""
    names = []
    for header, rows in in_use_tables(text):
        if header == DEPENDENCY_HEADER:
            names += [m.group(0) for m in (re.match(r"[A-Za-z0-9][A-Za-z0-9._+-]*", row[0]) for row in rows) if m]
    return names


def in_use_problems(text: Optional[str] = None) -> List[str]:
    """What is wrong with the "In use" section: no dependency table, a table of another shape there (test tools and
    test data belong under "Used only by tests and scripts"), or a row whose first cell names nothing."""
    tables = in_use_tables(text)
    problems = [f"the In use section of docs/DEPENDENCIES.md holds a table that is not the dependency table: {header}"
                for header, _ in tables if header != DEPENDENCY_HEADER]
    if not any(header == DEPENDENCY_HEADER for header, _ in tables):
        problems.append(f"the In use section of docs/DEPENDENCIES.md has no table headed {DEPENDENCY_HEADER}")
    problems += [f"a row of the dependency table names nothing: {row}" for header, rows in tables
                 if header == DEPENDENCY_HEADER for row in rows if not re.match(r"[A-Za-z0-9]", row[0])]
    return problems


def inspect_bundle(bundle: Path, allowed: List[str]) -> tuple:
    """What the built bundle holds: (problems, facts). Reads files, `otool -L` and `nm` only."""
    problems: List[str] = []
    facts: List[str] = []
    binaries = machos(bundle)
    facts.append(f"{len(binaries)} Mach-O files: " + ", ".join(str(b.relative_to(bundle)) for b in binaries))
    frameworks = sorted(p.name for p in (bundle / "Contents" / "Frameworks").glob("*")) \
        if (bundle / "Contents" / "Frameworks").exists() else []
    third_party = [f for f in frameworks if f.rsplit(".", 1)[0] not in allowed]
    facts.append(f"Contents/Frameworks holds {frameworks or 'nothing'}; docs/DEPENDENCIES.md allows {allowed}")
    if third_party:
        problems.append(f"Contents/Frameworks holds code docs/DEPENDENCIES.md does not list: {third_party}")
    linked = " ".join(kit.run(["/usr/bin/otool", "-L", str(b)]).stdout for b in binaries
                      if not str(b.relative_to(bundle)).startswith("Contents/Frameworks/"))
    stale = [name for name in allowed if f"{name}.framework" not in frameworks
             or f"@rpath/{name}.framework/" not in linked]
    if stale:
        problems.append(f"docs/DEPENDENCIES.md lists as in use what the bundle does not ship and link: {stale}")
    allowed_rpath = tuple(f"@rpath/{name}.framework/" for name in allowed)
    for binary in binaries:
        rel = str(binary.relative_to(bundle))
        inside_framework = any(rel.startswith(f"Contents/Frameworks/{name}.framework/") for name in allowed)
        libraries = [line.strip().split(" (compatibility")[0] for line in
                     kit.run(["/usr/bin/otool", "-L", str(binary)]).stdout.splitlines()[1:]
                     if line.strip() and not line.rstrip().endswith(":")]
        for library in libraries:
            if any(web in library for web in WEB_LIBRARIES):
                problems.append(f"{rel} links {library}")
            elif not (library.startswith(("/System/Library/", "/usr/lib/")) or library.startswith(allowed_rpath)
                      or inside_framework):
                problems.append(f"{rel} links {library}, which is neither the system's nor a listed dependency")
        undefined = kit.run(["/usr/bin/nm", "-u", "-j", str(binary)], check=False).stdout.splitlines()
        web = sorted({s for s in undefined if WEB_SYMBOLS.search(s)})
        if web:
            problems.append(f"{rel} uses web symbols: {web[:8]}")
        if inside_framework:
            continue
        defined = kit.run(["/usr/bin/nm", "-U", "-j", str(binary)], check=False).stdout.splitlines()
        rust = [s for s in defined if RUST_SYMBOL.search(s)]
        if rust:
            problems.append(f"{rel} defines {len(rust)} Rust symbols (no Rust code is Fabric's): {rust[:3]}")
        modules: Dict[str, int] = {}
        # A nominal type descriptor (`...Mn`) is defined for every type compiled into the binary, under the module that
        # declares it; other symbols name generic parameters and associated types in the same position.
        for symbol in (s for s in defined if s.endswith("Mn")):
            name = swift_module(symbol)
            if name:
                modules[name] = modules.get(name, 0) + 1
        foreign = {m: n for m, n in modules.items() if not m.startswith("Fabric") and m not in allowed}
        facts.append(f"{rel}: {len(libraries)} linked libraries, {len(defined)} defined symbols, Swift types "
                     f"defined in modules: {', '.join(sorted(m for m in modules if m.startswith('Fabric'))[:6])}… "
                     f"({sum(1 for m in modules if m.startswith('Fabric'))} Fabric modules)"
                     + (f"; types defined under other modules: {foreign}" if foreign else ""))
        # Specialisations of Apple and standard-library generics are defined in Fabric's binary under their own module
        # names; a module that is neither Apple's nor Fabric's would be third-party code compiled in.
        unknown = {m: n for m, n in foreign.items() if not apple_module(m)}
        if unknown:
            problems.append(f"{rel} defines symbols of modules that are neither Fabric's nor Apple's: {unknown}")
    for binary in binaries:
        data = binary.read_bytes()
        marks = sorted({m.decode() for m in ELEMENT_MARKS.findall(data)})
        if marks:
            problems.append(f"{binary.relative_to(bundle)} carries Element-made code's names: {marks}")
    return problems, facts


def apple_module(name: str) -> bool:
    """Whether `name` is a module of the SDK this Mac builds with (its .swiftmodule or framework exists)."""
    sdk = kit.run(["/usr/bin/xcrun", "--show-sdk-path"]).stdout.strip()
    roots = [Path(sdk) / "System" / "Library" / "Frameworks" / f"{name}.framework",
             Path(sdk) / "usr" / "lib" / "swift" / f"{name}.swiftmodule",
             Path(sdk) / "System" / "Library" / "SubFrameworks" / f"{name}.framework"]
    return name in ("Swift", "_Concurrency", "_StringProcessing", "Darwin", "ObjectiveC", "Dispatch") or \
        any(r.exists() for r in roots)


def package_dependencies() -> List[str]:
    """The third-party code Package.swift brings in: `.package(` lines and binary targets."""
    text = (kit.REPO / "Package.swift").read_text()
    packages = re.findall(r'\.package\(\s*(?:name:\s*"[^"]+",\s*)?url:\s*"([^"]+)"', text)
    binaries = re.findall(r'Node\(name:\s*"([^"]+)"[^)]*kind:\s*\.binary', text)
    return packages + binaries


@row("K1", "No web view; nothing made by Element in the app; every third-party dependency is a large, trusted project")
def k1(t: Row) -> None:
    allowed = allowed_dependencies()
    shape = in_use_problems()
    t.check(not shape, "the In use section of docs/DEPENDENCIES.md is the one dependency table"
                       + (f": {'; '.join(shape)}" if shape else ""))
    t.check(bool(allowed), f"docs/DEPENDENCIES.md lists {allowed} as in use")
    declared = package_dependencies()
    unlisted = [d for d in declared if not any(name.lower() in d.lower() for name in allowed)]
    t.check(not unlisted, f"Package.swift brings in {declared}; each is listed in docs/DEPENDENCIES.md"
                          + (f" (not listed: {unlisted})" if unlisted else ""))
    problems, facts = inspect_bundle(t.bundle, allowed)
    for fact in facts:
        t.note(fact)
    if problems:
        raise Fail(f"the built bundle {t.bundle.name}: " + "; ".join(problems))
    t.note("no binary of the bundle links WebKit, WebKitLegacy, JavaScriptCore or SafariServices or uses a web "
           "view symbol; none carries vodozemac, matrix-rust-sdk, libolm or Element app names; no Rust code; every "
           "linked library is the system's or a listed dependency; every listed dependency ships and is linked")
    planted_cases(t, allowed)


def planted_copy(t: Row, name: str, change: Callable[[Path], None]) -> Path:
    """A clone of the row's bundle in the row's folder with `change` applied to it."""
    copy = t.folder / f"planted-{name}" / "Fabric.app"
    copy.parent.mkdir(parents=True)
    kit.run(["/bin/cp", "-cR", str(t.bundle), str(copy)], timeout=300)
    change(copy)
    return copy


def planted_cases(t: Row, allowed: List[str]) -> None:
    """The same inspection must fail on a bundle that holds what it must not, and on a table that lists what the
    bundle does not hold."""
    def extra_framework(app: Path) -> None:
        extra = app / "Contents" / "Frameworks" / "Sparkle.framework" / "Versions" / "A"
        extra.mkdir(parents=True)
        shutil.copy(app / "Contents" / "Frameworks" / "WebRTC.framework" / "Versions" / "A" / "WebRTC", extra / "Sparkle")

    def element_names(app: Path) -> None:
        with open(app / "Contents" / "Helpers" / "fabric-mcp", "ab") as helper:
            helper.write(b"\0vodozemac_account_new\0")

    text = (kit.REPO / "docs" / "DEPENDENCIES.md").read_text()
    stale_text = text.replace("| WebRTC (binary framework) |",
                              "| Sparkle | 2.6.4 | Sparkle Project | MIT | Updates | `FabricUpdates` | 2026-11 |\n"
                              "| WebRTC (binary framework) |", 1)
    stale_allowed = allowed_dependencies(stale_text)
    misplaced_text = text.replace("## In use\n", "## In use\n\n| Corpus | Pinned at |\n|---|---|\n| html5lib-tests, tokenizer | `c5495c5` |\n", 1)
    misplaced = in_use_problems(misplaced_text)
    t.check(any("not the dependency table" in p for p in misplaced) and allowed_dependencies(misplaced_text) == allowed,
            "planted a test-data table under In use: it is reported, and not read as something the app ships: "
            + ("; ".join(misplaced) or "nothing reported") + f"; read as in use {allowed_dependencies(misplaced_text)}")
    cases = [
        ("an extra framework, Contents/Frameworks/Sparkle.framework", planted_copy(t, "framework", extra_framework),
         allowed, "Sparkle.framework"),
        ("vodozemac's name in the helper fabric-mcp", planted_copy(t, "element", element_names), allowed, "vodozemac"),
        ("a copy of docs/DEPENDENCIES.md whose table also lists Sparkle", t.bundle, stale_allowed, "['Sparkle']"),
    ]
    for what, bundle, table, expected in cases:
        problems, _ = inspect_bundle(bundle, table)
        t.check(any(expected in p for p in problems),
                f"planted {what}: the same inspection fails with: " + ("; ".join(problems) or "nothing"))
    for copy in t.folder.glob("planted-*"):
        shutil.rmtree(copy, ignore_errors=True)


@row("K2", "Unsafe code only in the approved files")
def k2(t: Row) -> None:
    islands = island_files()
    t.check(len(islands) > 0, f"rule L2 lists {len(islands)} approved files")
    clean = lint_l2(kit.REPO)
    found = findings(clean)
    if clean.returncode != 0 or found:
        raise Fail(f"rule L2 over this checkout exited {clean.returncode} with {len(found)} findings: "
                   + "; ".join(f"{f[1]}:{f[2]}" for f in found[:10]) + (clean.stderr.strip()[-300:] if not found else ""))
    t.note(f"rule L2 over this checkout's Sources and Tests: exit 0, no finding ({clean.stderr.strip().splitlines()[0]})")
    missing = [path for path in islands if not (kit.REPO / path).exists()]
    t.check(not missing, f"every approved file exists ({len(islands)}; missing: {missing or 'none'})")

    planted_spellings(t, islands)


# Spellings of unsafe code, each planted at the end of its own source file outside the approved list. `claimed`: the
# rule says it finds it (the `unsafe` keyword in code, in every place Swift lets it stand); the others are unsafe
# constructs written without the keyword, which the build's strict memory safety (warnings are errors,
# Package.swift) refuses unless they carry it; the comment and string are no code at all and must not be found.
SPELLINGS = [
    ("an unsafe expression", True, "func plantedA(_ p: UnsafeRawPointer) -> UInt8 {\n    unsafe p.load(as: UInt8.self)\n}"),
    ("unsafe after return", True, "func plantedB(_ p: UnsafeRawPointer) -> UInt8 {\n    return unsafe p.load(as: UInt8.self)\n}"),
    ("unsafe after try", True, "func plantedC(_ f: () throws -> Int) rethrows -> Int {\n    try unsafe f()\n}"),
    ("the @unsafe attribute", True, "@unsafe func plantedD() {}"),
    ("nonisolated(unsafe)", True, "nonisolated(unsafe) var plantedE = 0"),
    ("unowned(unsafe)", True, "final class PlantedF {\n    unowned(unsafe) let owner: AnyObject\n    init(_ o: AnyObject) { owner = o }\n}"),
    ("an @unsafe conformance", True, "struct PlantedG: @unsafe CustomStringConvertible {\n    var description: String { \"\" }\n}"),
    ("for unsafe … in", True, "func plantedH(_ b: UnsafeBufferPointer<UInt8>) {\n    for unsafe x in b { _ = x }\n}"),
    ("unsafe inside parentheses", True, "func plantedI(_ p: UnsafeRawPointer) -> UInt8 {\n    (unsafe p.load(as: UInt8.self))\n}"),
    ("withUnsafeBytes without the keyword", False, "func plantedJ(_ v: Int) -> Int {\n    withUnsafeBytes(of: v) { $0.count }\n}"),
    ("unsafeBitCast without the keyword", False, "func plantedK(_ v: Int) -> UInt {\n    unsafeBitCast(v, to: UInt.self)\n}"),
    ("an Unsafe pointer type without the keyword", False, "func plantedL() {\n    let p = UnsafeMutablePointer<Int>.allocate(capacity: 1)\n    p.deallocate()\n}"),
    ("Unmanaged without the keyword", False, "func plantedM(_ o: AnyObject) -> UnsafeMutableRawPointer {\n    Unmanaged.passRetained(o).toOpaque()\n}"),
    ("@unchecked Sendable", False, "final class PlantedN: @unchecked Sendable {}"),
    ("the word in a comment (no code)", None, "// planted: unsafe in a comment"),
    ("the word in a string (no code)", None, "let plantedP = \"unsafe in a string\""),
]


def planted_spellings(t: Row, islands: List[str]) -> None:
    copy = t.folder / "lint-root"
    copy.mkdir()
    for part in ("Sources", "Tests"):
        kit.run(["/bin/cp", "-cR", str(kit.REPO / part), str(copy / part)], timeout=300)
    targets = sorted({str(p.relative_to(copy)) for p in (copy / "Sources").rglob("*.swift")} - set(islands))
    # One file per spelling, from as many modules as there are spellings.
    chosen, modules = [], set()
    for rel in targets:
        module = rel.split("/")[1]
        if module not in modules:
            modules.add(module)
            chosen.append(rel)
        if len(chosen) == len(SPELLINGS):
            break
    planted = {}
    for (what, claimed, code), rel in zip(SPELLINGS, chosen):
        path = copy / rel
        before = path.read_text()
        start = before.count("\n") + (0 if before.endswith("\n") else 1) + 2
        path.write_text(before + ("" if before.endswith("\n") else "\n") + "\n" + code + "\n")
        lines = [start + i for i, line in enumerate(code.splitlines()) if "unsafe" in line]
        planted[rel] = (what, claimed, set(lines))
    island = copy / islands[0]
    island.write_text(island.read_text() + "\nfunc plantedInAnIsland(_ p: UnsafeRawPointer) -> UInt8 { unsafe p.load(as: UInt8.self) }\n")
    result = lint_l2(copy)
    found: Dict[str, set] = {}
    for _, rel, line, _ in findings(result):
        found.setdefault(rel, set()).add(int(line))
    stray = {rel: lines for rel, lines in found.items() if rel not in planted}
    missed, wrong, uncaught, caught_extra = [], [], [], []
    for rel, (what, claimed, lines) in planted.items():
        hit = found.get(rel, set())
        if claimed is True and not (lines and hit == lines):
            missed.append(f"{what} ({rel}, lines {sorted(lines)}, found {sorted(hit)})")
        elif claimed is None and hit:
            wrong.append(f"{what} ({rel}:{sorted(hit)})")
        elif claimed is False:
            (caught_extra if hit else uncaught).append(what)
    t.note(f"planted {len(planted)} spellings in {len(planted)} files of a copy of the tree, and one `unsafe` in the "
           f"approved {islands[0]}; rule L2 exited {result.returncode} with {sum(len(v) for v in found.values())} "
           f"findings")
    t.note("written without the keyword, which rule L2 does not look for (the build refuses them, since strict "
           "memory safety warnings are errors): " + (", ".join(uncaught) or "none")
           + (f"; caught anyway: {', '.join(caught_extra)}" if caught_extra else ""))
    if missed or wrong or stray:
        raise Fail("rule L2 " + "; ".join(filter(None, [
            f"missed {', '.join(missed)}" if missed else "",
            f"found what is no code: {', '.join(wrong)}" if wrong else "",
            f"found unplanted or approved files: {stray}" if stray else ""])))
    t.note("rule L2 found every planted spelling of the keyword at its line ("
           + ", ".join(w for w, c, _ in planted.values() if c) + "), nothing in the comment, the string or the "
           "approved file, and nothing else")
