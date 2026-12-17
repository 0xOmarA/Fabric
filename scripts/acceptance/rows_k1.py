"""K. Native feel and tests."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List

import kit
import swift_package
from kit import Fail, Row, row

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


def inspect_bundle(bundle: Path, allowed: List[str]) -> tuple:
    """What the built bundle holds: (problems, facts). Reads files, `otool -L` and `nm` only."""
    problems: List[str] = []
    facts: List[str] = []
    binaries = machos(bundle)
    facts.append(f"{len(binaries)} Mach-O files: " + ", ".join(str(b.relative_to(bundle)) for b in binaries))
    frameworks = sorted(p.name for p in (bundle / "Contents" / "Frameworks").glob("*")) \
        if (bundle / "Contents" / "Frameworks").exists() else []
    third_party = [f for f in frameworks if f.rsplit(".", 1)[0] not in allowed]
    facts.append(f"Contents/Frameworks holds {frameworks or 'nothing'}; Package.swift declares {allowed}")
    if third_party:
        problems.append(f"Contents/Frameworks holds an undeclared framework: {third_party}")
    linked = " ".join(kit.run(["/usr/bin/otool", "-L", str(b)]).stdout for b in binaries
                      if not str(b.relative_to(bundle)).startswith("Contents/Frameworks/"))
    stale = [name for name in allowed if f"{name}.framework" not in frameworks
             or f"@rpath/{name}.framework/" not in linked]
    if stale:
        problems.append(f"declared frameworks missing from the bundle or its linked libraries: {stale}")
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
                problems.append(f"{rel} links {library}, which is neither the system's nor a declared dependency")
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


def binary_targets(source: Path) -> List[str]:
    """The binary frameworks declared in this checkout's Swift package."""
    return [t["name"] for t in swift_package.read(source)["targets"] if t["type"] == "binary"]



@row("K1", "No web view; nothing made by Element in the app; every third-party dependency is a large, trusted project")
def k1(t: Row) -> None:
    allowed = binary_targets(kit.REPO)
    problems, facts = inspect_bundle(t.bundle, allowed)
    for fact in facts:
        t.note(fact)
    if problems:
        raise Fail(f"the built bundle {t.bundle.name}: " + "; ".join(problems))
    t.note("no binary of the bundle links WebKit, WebKitLegacy, JavaScriptCore or SafariServices or uses a web "
           "view symbol; none carries vodozemac, matrix-rust-sdk, libolm or Element app names; no Rust code; every "
           "linked library is the system's or a declared dependency; every declared binary framework ships and is linked")
