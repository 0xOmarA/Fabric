"""Checks the owner's build of Fabric on disk, without launching it (scripts/preview.sh).

Usage: /usr/bin/python3 scripts/preview/check.py APP SOURCE --channel release|development

APP is the assembled bundle, SOURCE the checkout it was built from, the channel the identity it must carry (release,
`app.fabric.mac` "Fabric", the owner's app; development, `app.fabric.mac.dev` "Fabric Dev"). The channel has no
default: without it the checks refuse to run (exit 64), and the bundle fails when the channel compiled into its
executable, its identifier or its display name is not the named channel's. Every check prints PASS or FAIL with its evidence:
the signature and what `bundle.sh verify` checks, the identifier and version, the entitlements, an Info.plist without a
test-suite mark, that no test setting reaches the app (from the Info.plist and the code that reads the settings), the
background agent's plist, that the test-copy settings that change trust or system events (`SUITE_ONLY`) are read only on
the suite path, that the only listeners are the agent-access service and the suite-gated test driver, row
K1's inspection (no web view, nothing made by Element), and the log subsystem.

Exit status: 0 every check passed, 1 one failed, 64 bad arguments.
"""

from __future__ import annotations

import plistlib
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Dict, List, Optional, Set, Tuple

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "acceptance"))
sys.path.insert(0, str(HERE))
import rows_k1_k2  # noqa: E402  (K1's bundle inspection; importing it starts nothing)
import settings  # noqa: E402  (the settings of the code, scripts/preview/settings.py)

# The identity each channel's bundle carries: identifier and display name (Packaging/Identity.plist).
CHANNELS: Dict[str, Tuple[str, str]] = {"development": ("app.fabric.mac.dev", "Fabric Dev"),
                                        "release": ("app.fabric.mac", "Fabric")}
# Set by `main` from --channel, which it requires.
CHANNEL = "release"
IDENTIFIER, DISPLAY_NAME = CHANNELS[CHANNEL]
AGENT_LABEL = f"{IDENTIFIER}.agent"
SUITE_KEY = "FabricTestSuite"
# Info.plist keys a shipping bundle must not carry: the test-suite mark that turns the test settings on, the audit
# bundle's log persistence, and LSEnvironment, which would hand every LaunchServices launch environment variables.
FORBIDDEN_INFO_KEYS = (SUITE_KEY, "OSLogPreferences", "LSEnvironment")

# Test-copy settings that would change what the owner's app trusts or hears if a release build read them: each must be
# found in the compiled modules' code and read only on the suite path (`settings.Scan`, classification "gated").
SUITE_ONLY: Dict[str, str] = {
    "FABRIC_SUITE_TRUST": "trusts a row's own certificate authority for loopback servers (row B21's identity server)",
    "FABRIC_SUITE_SYSTEM_EVENTS": "takes the runner's stand-in notes for sleep, wake and the network path (rows E14 and G8)",
}

# Every file of the compiled modules that opens a listener (a network or Unix socket, or a Mach service), with what it
# serves. The test driver's socket must refuse a bundle without the suite mark before it binds (DRIVER_GATE).
LISTENER = re.compile(r"\b(NWListener\(|NSXPCListener\(|sockaddr_un|AF_UNIX|PF_UNIX|NWEndpoint\.unix|\.unix\(path:|"
                      r"xpc_connection_create_mach_service)")
LISTENERS: Dict[str, str] = {
    "FabricPlatform/AgentAccess/XPCAccessListener.swift": "the agent-access Mach service the agent plist names",
    "FabricPlatform/SuiteDriver/SuiteDriverListener.swift": "the test driver's Unix socket, suite copies only",
}
DRIVER_GATE = re.compile(r"static func start\([^)]*\)\s*throws\(Refusal\)\s*->\s*SuiteDriverListener\s*\{\s*"
                         r"guard bundle\.object\(forInfoDictionaryKey: suiteKey\) is String else \{\s*throw \.notATestCopy")

# Debug-only code a release executable must not hold: the crash points' environment reader and process-wide arming,
# which `#if DEBUG` keeps out of release builds (branch crash-points-debug-only; the symbols as `swift-demangle` prints
# them, from .build/acceptance-scout/suite-settings-for-preview.txt). CrashPoint, CrashPointArming,
# CrashPoints.withRules/withScope and LogoutCrashPoint stay in release builds and read no environment. The test copy's
# crash file (Sources/FabricCrashFile, backbone 1.6.1) is debug-only too: its signal handlers, their installer and the
# account they write; a crash of the owner's app stays the system's, with its normal report.
DEBUG_ONLY_STRINGS = ["FABRIC_CRASH_POINTS", "fabric test crash: "]
DEBUG_ONLY_SYMBOLS: List[Tuple[str, "re.Pattern[str]"]] = [
    ("CrashPoints.environmentVariable", re.compile(r"\bFabricCore\.CrashPoints\.environmentVariable\b")),
    ("CrashPoints.arm(", re.compile(r"\bFabricCore\.CrashPoints\.arm\(")),
    ("CrashPoints.disarm(", re.compile(r"\bFabricCore\.CrashPoints\.disarm\(")),
    ("CrashPoints.decision(", re.compile(r"\bFabricCore\.CrashPoints\.decision\(")),
    ("CrashPoints.(environmentArming in _)", re.compile(r"\bCrashPoints\.\(environmentArming in _")),
    ("CrashPoints.(arming in _)", re.compile(r"\bCrashPoints\.\(arming in _")),
    ("CrashPoint.(debugReach in _)", re.compile(r"\bCrashPoint\.\(debugReach in _")),
    ("CrashPoints.trap(at:)", re.compile(r"\bCrashPoints\.trap\(at:")),
    ("fabric_crash_file_install", re.compile(r"(?<![A-Za-z0-9])_?fabric_crash_file_install\b")),
    ("fabric_crash_file_trap", re.compile(r"(?<![A-Za-z0-9])_?fabric_crash_file_trap\b")),
    ("handleCrash (the crash file's signal handler)", re.compile(r"(?<![A-Za-z0-9])_?handleCrash\b")),
]

# The channel the executable was compiled as: `BuildIdentity.channel`'s getter returns the case's index in the
# `Channel` enum as a constant (`mov w0, #<index>; ret`), in release and debug builds alike. A build is the tests channel
# unless bundle.sh compiles a real bundle as its --channel (FABRIC_BUILD_CHANNEL, a compiler setting of Package.swift).
CHANNEL_GETTER = "_$s10FabricCore13BuildIdentityO7channelAA7ChannelOvgZ"
# The Info.plist key bundle.sh writes into a test copy only, naming the channel it was compiled as.
BUILD_CHANNEL_KEY = "FabricBuildChannel"

failures: List[str] = []


def report(ok: bool, what: str, evidence: str) -> None:
    print(f"{'PASS' if ok else 'FAIL'} {what}: {evidence}", flush=True)
    if not ok:
        failures.append(what)


def run(command: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(command, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=600)


class BinaryUnreadable(Exception):
    """A tool could not read the executable: every check that needs it fails, none passes on an empty reading."""


_binary: Dict[Tuple[str, str], str] = {}


def binary_strings(app: Path) -> str:
    """`strings -a` of the bundle's executable; BinaryUnreadable when it cannot be read or reads as nothing."""
    executable = app / "Contents" / "MacOS" / "Fabric"
    key = (str(executable), "strings")
    if key not in _binary:
        result = run(["/usr/bin/strings", "-a", str(executable)])
        if result.returncode != 0 or not result.stdout.strip():
            raise BinaryUnreadable(f"strings -a could not read {executable}: {result.stderr.strip()[-300:]}")
        _binary[key] = result.stdout
    return _binary[key]


def binary_symbols(app: Path) -> str:
    """Every symbol of the bundle's executable (`nm`, private ones included), demangled (`swift-demangle`);
    BinaryUnreadable when either tool fails or reads nothing."""
    executable = app / "Contents" / "MacOS" / "Fabric"
    key = (str(executable), "symbols")
    if key not in _binary:
        listed = run(["/usr/bin/nm", str(executable)])
        if listed.returncode != 0 or not listed.stdout.strip():
            raise BinaryUnreadable(f"nm could not read {executable}: {listed.stderr.strip()[-300:]}")
        demangled = subprocess.run(["/usr/bin/xcrun", "swift-demangle"], input=listed.stdout, capture_output=True,
                                   text=True, timeout=600)
        if demangled.returncode != 0 or not demangled.stdout.strip():
            raise BinaryUnreadable(f"swift-demangle could not read the symbols of {executable}: "
                                   f"{demangled.stderr.strip()[-300:]}")
        _binary[key] = demangled.stdout
    return _binary[key]


def debug_only_findings(strings: str, symbols: str) -> List[str]:
    """What of the debug-only code an executable's strings and demangled symbols hold, each with its count."""
    found = [f'the string "{text}" ({strings.count(text)} times)' for text in DEBUG_ONLY_STRINGS if text in strings]
    lines = symbols.splitlines()
    for label, pattern in DEBUG_ONLY_SYMBOLS:
        count = sum(1 for line in lines if pattern.search(line))
        if count:
            found.append(f"{label} ({count} symbol lines)")
    return found


def check_debug_only(app: Path) -> None:
    try:
        found = debug_only_findings(binary_strings(app), binary_symbols(app))
    except BinaryUnreadable as error:
        report(False, "no debug-only code in the executable", f"the executable could not be read, so nothing is shown: {error}")
        return
    report(not found, "no debug-only code in the executable",
           f"the strings {', '.join(repr(text) for text in DEBUG_ONLY_STRINGS)}, the crash points' environment reader "
           f"and arming and the test copy's crash file ({', '.join(label for label, _ in DEBUG_ONLY_SYMBOLS)}) are "
           "absent from strings -a and the demangled "
           "symbols" if not found else "the release executable holds debug-only code: " + "; ".join(found))


def channel_cases(source: Path) -> List[str]:
    """The cases of the `Channel` enum in declaration order (their indices are the getter's constants)."""
    text = (source / "Sources" / "FabricCore" / "Paths" / "BuildIdentity.swift").read_text()
    body = re.search(r"enum Channel\b[^{]*\{(.*?)\n\}", text, re.S)
    return re.findall(r"^\s*case\s+([a-z]\w*)\s*$", body.group(1), re.M) if body else []


def compiled_index(disassembly: str) -> Optional[int]:
    """The constant the channel getter returns, from `otool -tV -p <getter>`: its first two instructions are
    `mov w0, #<n>` and `ret`; None for any other shape."""
    lines = [line.split("\t", 1)[-1].strip() for line in disassembly.splitlines()
             if re.match(r"^[0-9a-f]{8,16}\t", line)]
    if len(lines) < 2 or lines[1] != "ret":
        return None
    found = re.fullmatch(r"mov\s+w0, #(0x[0-9a-f]+|\d+)", lines[0])
    return int(found.group(1), 0) if found else None


def channel_problems(info: dict, index: Optional[int], cases: List[str], expected: str, tests_names: Tuple[str, str],
                     expected_names: Tuple[str, str]) -> List[str]:
    """What shows the bundle is not a `expected` build: a compiled channel other than it (or one that cannot be read),
    the test copies' channel key in Info.plist, the tests channel's identifier or display name, or an identifier or
    display name other than `expected_names`, the asked channel's."""
    problems = []
    if (info.get("CFBundleIdentifier"), info.get("CFBundleDisplayName")) != expected_names:
        problems.append(f"Info.plist names {info.get('CFBundleIdentifier')} ({info.get('CFBundleDisplayName')!r}), not the "
                        f"{expected} channel's {expected_names[0]} ({expected_names[1]!r})")
    if index is None or not 0 <= index < len(cases):
        problems.append(f"the executable's compiled channel cannot be read (getter constant {index}, cases {cases})")
    elif cases[index] != expected:
        problems.append(f"the executable was compiled as the {cases[index]} channel")
    if BUILD_CHANNEL_KEY in info:
        problems.append(f"Info.plist carries {BUILD_CHANNEL_KEY} = {info[BUILD_CHANNEL_KEY]!r}, which only a test copy has")
    identifier, display = tests_names
    if info.get("CFBundleIdentifier") == identifier or info.get("CFBundleDisplayName") == display:
        problems.append(f"Info.plist names the tests channel ({info.get('CFBundleIdentifier')}, "
                        f"{info.get('CFBundleDisplayName')!r})")
    return problems


def check_channel(app: Path, source: Path) -> None:
    executable = app / "Contents" / "MacOS" / "Fabric"
    info = plist(app / "Contents" / "Info.plist")
    disassembly = run(["/usr/bin/otool", "-tV", "-p", CHANNEL_GETTER, str(executable)])
    index = compiled_index(disassembly.stdout) if disassembly.returncode == 0 else None
    cases = channel_cases(source)
    bundles = plist(source / "Packaging" / "Identity.plist").get("Bundles", {})
    identity = bundles.get("tests", {})
    asked = bundles.get(CHANNEL, {})
    problems = channel_problems(info, index, cases, CHANNEL, (identity.get("BundleIdentifier", "app.fabric.mac.tests"),
                                                             identity.get("DisplayName", "Fabric Tests")),
                                (asked.get("BundleIdentifier"), asked.get("DisplayName")))
    report(not problems, f"the {CHANNEL} channel asked for: compiled channel, identifier and name",
           f"BuildIdentity.channel returns {index} ({cases[index] if index is not None and index < len(cases) else '?'} "
           f"of {cases}), Info.plist names {info.get('CFBundleIdentifier')} ({info.get('CFBundleDisplayName')!r}) as "
           f"Identity.plist's {CHANNEL} entry does, carries no {BUILD_CHANNEL_KEY} and names neither the tests channel's "
           f"identifier nor its display name" if not problems else "; ".join(problems))


def plist(path: Path) -> dict:
    with open(path, "rb") as handle:
        return plistlib.load(handle)


def check_signature(app: Path, source: Path) -> None:
    verified = run([str(source / "scripts" / "bundle.sh"), "verify", str(app)])
    report(verified.returncode == 0, "bundle.sh verify",
           "codesign --verify --deep --strict, designated requirement under the Apple Development leaf, hardened "
           "runtime with exactly Packaging/Fabric.entitlements, the fabric-mcp helper signed as "
           f"{IDENTIFIER}.mcp, no nested bundle, the agent plist as the template renders it"
           + ("" if verified.returncode == 0 else f"; refused: {verified.stderr.strip()[-600:]}"))
    details = run(["/usr/bin/codesign", "-dvv", str(app)]).stderr
    fields = dict(line.split("=", 1) for line in details.splitlines() if "=" in line and not line.startswith("flags"))
    flags = next((line for line in details.splitlines() if "flags=" in line), "")
    authority = next((line.split("=", 1)[1] for line in details.splitlines() if line.startswith("Authority=")), "")
    report(fields.get("Identifier") == IDENTIFIER and authority.startswith("Apple Development: ")
           and "runtime" in flags and "adhoc" not in flags,
           "signature", f"Identifier={fields.get('Identifier')}, Authority={authority}, "
                        f"TeamIdentifier={fields.get('TeamIdentifier')}, {flags.strip()}")


def check_entitlements(app: Path, source: Path) -> None:
    shown = run(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)]).stdout
    granted = plistlib.loads(shown.encode()) if shown.strip() else {}
    expected = plist(source / "Packaging" / "Fabric.entitlements")
    report(granted == expected and "com.apple.security.get-task-allow" not in granted,
           "entitlements", f"{sorted(k for k, v in granted.items() if v)}; Packaging/Fabric.entitlements names "
                           f"{sorted(k for k, v in expected.items() if v)}; no get-task-allow")


def check_info(app: Path) -> dict:
    info = plist(app / "Contents" / "Info.plist")
    schemes = sorted(s for entry in info.get("CFBundleURLTypes", []) for s in entry.get("CFBundleURLSchemes", []))
    report(info.get("CFBundleIdentifier") == IDENTIFIER and info.get("CFBundleDisplayName") == DISPLAY_NAME,
           "bundle identifier", f"{info.get('CFBundleIdentifier')}, display name {info.get('CFBundleDisplayName')!r} "
                                f"({CHANNEL} channel: {IDENTIFIER}, {DISPLAY_NAME!r})")
    report(bool(info.get("CFBundleShortVersionString")) and bool(info.get("CFBundleVersion")), "version",
           f"{info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')}), display name "
           f"{info.get('CFBundleDisplayName')!r}, build ID {info.get('FabricBuildID')}")
    present = [key for key in FORBIDDEN_INFO_KEYS if key in info]
    report(not present, "no test-suite mark", f"Info.plist has none of {', '.join(FORBIDDEN_INFO_KEYS)}"
           if not present else f"Info.plist carries {present}")
    report(schemes == sorted([IDENTIFIER, "matrix"]), "link schemes", f"{schemes} (the sign-in callback and matrix: links)")
    return info


def check_agent(app: Path) -> None:
    folder = app / "Contents" / "Library" / "LaunchAgents"
    files = sorted(p.name for p in folder.iterdir()) if folder.is_dir() else []
    if files != [f"{AGENT_LABEL}.plist"]:
        report(False, "agent plist", f"Contents/Library/LaunchAgents holds {files}, not {AGENT_LABEL}.plist alone")
        return
    job = plist(folder / files[0])
    program = app / job.get("BundleProgram", "-")
    with open(program, "rb") as handle:
        macho = handle.read(4) in rows_k1_k2.MACHO_MAGIC
    environment = job.get("EnvironmentVariables", {})
    problems = [what for what, ok in (
        (f"Label {job.get('Label')}", job.get("Label") == AGENT_LABEL),
        (f"BundleProgram {job.get('BundleProgram')}", job.get("BundleProgram") == "Contents/MacOS/Fabric"
         and program.is_file() and macho and program.stat().st_mode & 0o111),
        (f"ProgramArguments {job.get('ProgramArguments')}",
         job.get("ProgramArguments") == ["Contents/MacOS/Fabric", "--fabric-role=agent"]),
        (f"AssociatedBundleIdentifiers {job.get('AssociatedBundleIdentifiers')}",
         job.get("AssociatedBundleIdentifiers") == [IDENTIFIER]),
        (f"MachServices {job.get('MachServices')}", job.get("MachServices") == {f"{IDENTIFIER}.mcp": True}),
        (f"EnvironmentVariables {environment}", set(environment) <= {"MallocSpaceEfficient"}),
        ("RunAtLoad and KeepAlive", job.get("RunAtLoad") is True and job.get("KeepAlive") is True),
    ) if not ok]
    report(not problems, "agent plist", f"{files[0]}: label {job.get('Label')}, runs {job.get('BundleProgram')} "
           f"--fabric-role=agent (an executable Mach-O in the bundle), Mach service {IDENTIFIER}.mcp, environment "
           f"{sorted(environment)}" + (f"; wrong: {problems}" if problems else ""))


def compiled_modules(app: Path) -> Set[str]:
    """The Swift modules compiled into the executable, from the type descriptors it defines (row K1's reading)."""
    defined = run(["/usr/bin/nm", "-U", "-j", str(app / "Contents" / "MacOS" / "Fabric")]).stdout.splitlines()
    return {m for m in (rows_k1_k2.swift_module(s) for s in defined if s.endswith("Mn")) if m.startswith("Fabric")}


def check_settings(app: Path, source: Path) -> None:
    modules = compiled_modules(app)
    test_modules = sorted(m for m in modules if "Test" in m or "Probe" in m)
    report(bool(modules) and not test_modules, "no test code compiled in",
           f"{len(modules)} Fabric modules in the executable" + (f"; test modules: {test_modules}" if test_modules else ""))
    # The executable's type descriptors miss a module that defines no type; the package graph names every module.
    scan = settings.Scan(source / "Sources", modules | settings.app_modules((source / "Package.swift").read_text()))
    report(not scan.gate_problems, "the gates return the production options first",
           "; ".join(scan.gate_problems) if scan.gate_problems else
           "AppLaunchOptions.read and AgentLaunchOptions.read return the production options for a bundle without the "
           f"suite mark before reading anything, ProcessIsolation.of hands only a marked bundle to SuiteIsolation.check, "
           f"and this Info.plist names no {SUITE_KEY}")
    by_class: Dict[str, List[str]] = {}
    for setting in scan.settings.values():
        by_class.setdefault(setting.classification, []).append(setting.name)
    unclassified = scan.unclassified()
    report(not unclassified, "every setting the app can be given is classified",
           f"{len(scan.settings)} found in the compiled modules' code; read only on the suite path: "
           f"{sorted(by_class.get('gated', []))}; only passed on to a child: {sorted(by_class.get('forwarded', []))}; "
           "read in every build: " + "; ".join(f"{n} ({settings.ALWAYS[n]})" for n in sorted(by_class.get("always", [])))
           + (f"; named but not read: {sorted(by_class['unused'])}" if by_class.get("unused") else "")
           + (f"; UNCLASSIFIED, so not proven ignored: {unclassified}" if unclassified else ""))
    off_path = {name: (scan.settings[name].classification if name in scan.settings else "not found")
                for name in SUITE_ONLY}
    off_path = {name: found for name, found in off_path.items() if found != "gated"}
    report(not off_path, "the test-copy trust and system-event settings are read only on the suite path",
           "; ".join(f"{name}: {why}" for name, why in SUITE_ONLY.items())
           + (f"; NOT ONLY ON THE SUITE PATH: {off_path}" if off_path else ""))
    listeners = sorted(path for path, text in scan.files.raw.items() if LISTENER.search(settings.strip_comments(text)))
    unexpected = sorted(set(listeners) - set(LISTENERS))
    report(not unexpected, "the only listeners are known",
           "; ".join(f"Sources/{f}: {LISTENERS[f]}" for f in sorted(set(listeners) & set(LISTENERS)))
           + (f"; UNKNOWN LISTENERS: {unexpected}" if unexpected else ""))
    driver_file = "FabricPlatform/SuiteDriver/SuiteDriverListener.swift"
    if driver_file in listeners:
        driver = scan.files[driver_file]
        gate = DRIVER_GATE.search(driver.text)
        starts = [f for f in driver.functions if f.name == "start" and f.owner == "SuiteDriverListener"]
        inits = [f for f in driver.functions if f.name == "init" and f.owner == "SuiteDriverListener"]
        outside = [f"Sources/{path}:{scan.files[path].line_of(at)}" for init in inits for path, at in scan.callers(init)
                   if not any(path == driver_file and s.start <= at <= s.end for s in starts)]
        report(bool(gate) and bool(inits) and not outside, "the test driver's socket is behind the suite gate",
               "SuiteDriverListener.start refuses a bundle without the suite mark before anything binds, and the "
               "listener is made only inside start; its socket path comes only from FABRIC_SUITE_DRIVER, read on the "
               "suite path" if gate and inits and not outside else
               ("SuiteDriverListener.start has no suite-mark refusal first" if not gate else
                f"the listener is made outside start: {outside or 'no initialiser found'}"))
    else:
        report(True, "the test driver's socket is behind the suite gate", "this commit has no test driver listener")
    try:
        strings = binary_strings(app)
    except BinaryUnreadable as error:
        report(False, "the executable names no other setting", f"the executable could not be read: {error}")
        return
    # A socket path, not a name: the driver's own usage text ("usage: axdrive --in-app <socket> ...") ships with its
    # gated command handler.
    paths = sorted(set(re.findall(r"\S*(?:fabric-acceptance\S*|\S\.sock\b|/axdrive\b)", strings)))
    report(not paths, "no test driver socket path in the executable",
           "the executable's strings name no fabric-acceptance folder, .sock file or axdrive path (the in-app driver's "
           "command handler ships, reachable only through the gated listener)" + (f"; found: {paths[:5]}" if paths else ""))
    names = set(re.findall(r"FABRIC_[A-Z][A-Z0-9_]*", strings))
    loose = sorted(names - set(scan.settings))
    report(not loose, "the executable names no other setting",
           f"setting names in the executable's strings: {sorted(names)}"
           + (f"; not found in the compiled modules' code: {loose}" if loose else ""))


def check_k1(app: Path, source: Path) -> None:
    text = (source / "docs" / "DEPENDENCIES.md").read_text()
    allowed = rows_k1_k2.allowed_dependencies(text)
    problems, facts = rows_k1_k2.inspect_bundle(app, allowed)
    problems = rows_k1_k2.in_use_problems(text) + problems
    report(not problems, "row K1 inspection (no web view, nothing made by Element)",
           (f"{facts[1]}; no WebKit, JavaScriptCore or SafariServices linked, no web view symbol, no Rust, no "
            f"vodozemac, matrix-rust-sdk, libolm or Element names" if not problems else "; ".join(problems)))


def check_subsystem(source: Path) -> None:
    log = (source / "Sources" / "FabricCore" / "Observability" / "Log.swift").read_text()
    identity = (source / "Sources" / "FabricCore" / "Paths" / "BuildIdentity.swift").read_text()
    bundle = (source / "scripts" / "bundle.sh").read_text()
    manifest = (source / "Package.swift").read_text()
    named = f'case .{CHANNEL}: "{IDENTIFIER}"' in identity
    # No script rewrites BuildIdentity.swift (2026-11-16): the file picks its channel under a compiler flag, the manifest
    # defines that flag for FabricCore from FABRIC_BUILD_CHANNEL, and bundle.sh gives that variable to the swift build of
    # a real bundle. Without it the channel is the tests one, which every test executable and suite bundle logs under.
    flag = {"release": "FABRIC_CHANNEL_RELEASE", "development": "FABRIC_CHANNEL_DEVELOPMENT"}[CHANNEL]
    selected = re.search(rf"#(?:else)?if {flag}\n(?:[ \t]*///[^\n]*\n)*[ \t]*package static let channel: Channel = \.{CHANNEL}\n",
                         identity) is not None
    defined = (f'case "{CHANNEL}": [.define("{flag}")]' in manifest
               and 'Context.environment["FABRIC_BUILD_CHANNEL"]' in manifest)
    given = 'echo "FABRIC_BUILD_CHANNEL=$channel"' in bundle
    compiled = selected and defined and given
    how = (f"which the build compiles in for a {CHANNEL} bundle: bundle.sh gives its swift build FABRIC_BUILD_CHANNEL, "
           f"Package.swift defines {flag} from it, and BuildIdentity.swift picks .{CHANNEL} under that flag (no script "
           "rewrites the file; without the flag the channel is app.fabric.mac.tests)")
    ok = "OSLog(subsystem: BuildIdentity.bundleIdentifier" in log and named and compiled
    report(ok, "log subsystem", f'"{IDENTIFIER}": every log channel is OSLog(subsystem: BuildIdentity.bundleIdentifier), '
           f"{how}; filter with /usr/bin/log show --predicate 'subsystem == \"{IDENTIFIER}\"'")


def main(argv: List[str]) -> int:
    global CHANNEL, IDENTIFIER, DISPLAY_NAME, AGENT_LABEL
    if len(argv) != 4 or argv[2] != "--channel" or argv[3] not in CHANNELS:
        print("check.py: name the channel the bundle must be, --channel release (the owner's app) or --channel "
              "development; nothing was checked", file=sys.stderr)
        print(__doc__, file=sys.stderr)
        return 64
    CHANNEL = argv[3]
    argv = argv[:2]
    IDENTIFIER, DISPLAY_NAME = CHANNELS[CHANNEL]
    AGENT_LABEL = f"{IDENTIFIER}.agent"
    app, source = Path(argv[0]).resolve(), Path(argv[1]).resolve()
    if not (app / "Contents" / "Info.plist").is_file() or not (source / "Sources").is_dir():
        print(f"check.py: {app} is no bundle or {source} no checkout", file=sys.stderr)
        return 64
    steps: List[Callable[[], object]] = [
        lambda: check_signature(app, source), lambda: check_entitlements(app, source), lambda: check_info(app),
        lambda: check_channel(app, source),
        lambda: check_agent(app), lambda: check_settings(app, source), lambda: check_debug_only(app),
        lambda: check_k1(app, source),
        lambda: check_subsystem(source),
    ]
    for step in steps:
        try:
            step()
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            report(False, "check could not run", f"{type(error).__name__}: {error}")
    print(f"{'all checks passed' if not failures else 'FAILED: ' + ', '.join(failures)}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
