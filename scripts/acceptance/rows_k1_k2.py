"""K. Native feel and tests."""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path
from typing import Dict, List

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


def allowed_dependencies() -> List[str]:
    """The names in the "In use" table of docs/DEPENDENCIES.md, first word of each row: what may ship."""
    text = (kit.REPO / "docs" / "DEPENDENCIES.md").read_text()
    table = text.split("## In use", 1)[1].split("\n## ", 1)[0]
    names = []
    for line in table.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) > 1 and cells[0] and cells[0] != "Dependency" and not set(cells[0]) <= set("-: "):
            names.append(cells[0].split()[0])
    return names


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
    allowed_rpath = tuple(f"@rpath/{name}.framework/" for name in allowed)
    for binary in binaries:
        rel = str(binary.relative_to(bundle))
        inside_framework = any(rel.startswith(f"Contents/Frameworks/{name}.framework/") for name in allowed)
        libraries = [line.strip().split(" (compatibility")[0] for line in
                     kit.run(["/usr/bin/otool", "-L", str(binary)]).stdout.splitlines()[1:] if line.strip()]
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
           "linked library is the system's or a listed dependency")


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

    # The rule must see a planted use: a copy of Sources and Tests, one `unsafe` put into a file that is not approved
    # and one into an approved file. Only the first may be found.
    copy = t.folder / "lint-root"
    copy.mkdir()
    for part in ("Sources", "Tests"):
        kit.run(["/bin/cp", "-cR", str(kit.REPO / part), str(copy / part)], timeout=300)
    target = copy / "Sources" / "FabricCore" / "AcceptancePlantedUnsafe.swift"
    target.write_text("func plantedByTheAcceptanceRow(_ pointer: UnsafeRawPointer) -> UInt8 {\n"
                      "    unsafe pointer.load(as: UInt8.self)\n}\n")
    island = copy / islands[0]
    island.write_text(island.read_text() + "\nfunc plantedInAnIsland(_ p: UnsafeRawPointer) -> UInt8 { unsafe p.load(as: UInt8.self) }\n")
    planted = lint_l2(copy)
    hits = findings(planted)
    expected = ("L2", "Sources/FabricCore/AcceptancePlantedUnsafe.swift", "2")
    t.check(planted.returncode == 1 and [h[:3] for h in hits] == [expected],
            f"with one `unsafe` planted outside the approved files and one inside {islands[0]}, rule L2 exits "
            f"{planted.returncode} with exactly the planted finding: "
            + "; ".join(f"{h[1]}:{h[2]} {h[3]}" for h in hits))
    shutil.rmtree(copy, ignore_errors=True)
