"""Checks the owner's build of Fabric on disk, without launching it (scripts/preview.sh).

Usage: /usr/bin/python3 scripts/preview/check.py APP SOURCE [--channel development|release]

APP is the assembled bundle, SOURCE the checkout it was built from, the channel the identity it must carry (default
development, `app.fabric.mac.dev`; release is `app.fabric.mac`). Every check prints PASS or FAIL with its evidence:
the signature and what `bundle.sh verify` checks, the identifier and version, the entitlements, an Info.plist without a
test-suite mark, that no test setting reaches the app (from the Info.plist and the code that reads the settings), the
background agent's plist, that the only listeners are the agent-access service and the suite-gated test driver, row
K1's inspection (no web view, nothing made by Element), and the log subsystem.

Exit status: 0 every check passed, 1 one failed, 64 bad arguments.
"""

from __future__ import annotations

import plistlib
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Dict, List, Set, Tuple

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "acceptance"))
import rows_k1_k2  # noqa: E402  (K1's bundle inspection; importing it starts nothing)

# The identity each channel's bundle carries: identifier and display name (Packaging/Identity.plist).
CHANNELS: Dict[str, Tuple[str, str]] = {"development": ("app.fabric.mac.dev", "Fabric Dev"),
                                        "release": ("app.fabric.mac", "Fabric")}
# Set by `main` from --channel.
CHANNEL = "development"
IDENTIFIER, DISPLAY_NAME = CHANNELS[CHANNEL]
AGENT_LABEL = f"{IDENTIFIER}.agent"
SUITE_KEY = "FabricTestSuite"
# Info.plist keys a shipping bundle must not carry: the test-suite mark that turns the test settings on, the audit
# bundle's log persistence, and LSEnvironment, which would hand every LaunchServices launch environment variables.
FORBIDDEN_INFO_KEYS = (SUITE_KEY, "OSLogPreferences", "LSEnvironment")

# Every FABRIC_* setting the app's code reads, by the file that reads it. GATED files read them only after the
# bundle's Info.plist names a test suite (`read` returns the production options first otherwise), or only on a path
# that a gated reader alone selects. ENVIRONMENT settings are honoured from the process environment in every build;
# a launch from the Finder or the Dock passes no environment, and launchd starts the agent with the plist's
# EnvironmentVariables alone, which this check reads.
GATED: Dict[str, Set[str]] = {
    "FabricAppRole/Launch/AppLaunchOptions.swift": {
        "FABRIC_DATA_ROOT", "FABRIC_KEYCHAIN_RUN", "FABRIC_APP_REPORT", "FABRIC_SIGN_IN_SERVER", "FABRIC_SUITE_CALL",
        "FABRIC_SUITE_FRAMES", "FABRIC_SUITE_BROWSER", "FABRIC_SUITE_BROWSER_ACCOUNT", "FABRIC_SUITE_DRIVER"},
    "FabricAgentRole/AgentLaunchOptions.swift": {"FABRIC_DATA_ROOT", "FABRIC_KEYCHAIN_RUN", "FABRIC_DATA_JOB"},
    "FabricPlatform/Registration/LaunchdJobRegistration.swift": {"FABRIC_AGENT_LABEL", "FABRIC_DATA_ROOT",
                                                                 "FABRIC_KEYCHAIN_RUN"},
    # Read only by LaunchdJobRegistration, which only AgentJobChoice.launchdJob builds.
    "FabricPlatform/Registration/LaunchctlRunner.swift": {"FABRIC_SUITE_LAUNCHD"},
}
ENVIRONMENT: Dict[str, Tuple[str, str]] = {
    "FABRIC_WINDOW_SCREEN": ("FabricCore/Launch/WindowScreenRequest.swift",
                             "moves windows to the built-in display when another display is attached"),
    "FABRIC_SIGNPOSTS": ("FabricCore/Observability/SignpostSwitch.swift", "turns performance signposts on or off"),
    "FABRIC_CRASH_POINTS": ("FabricCore/Debug/CrashPoint.swift", "read by debug builds only: a release build's "
                            "crash points always proceed"),
}
# The readers whose first statement must refuse the test settings when the bundle carries no suite mark.
GATES = {
    "FabricAppRole/Launch/AppLaunchOptions.swift": "AppLaunchOptions",
    "FabricAgentRole/AgentLaunchOptions.swift": "AgentLaunchOptions",
}
GATE = re.compile(r"static func read\([^)]*\)\s*->\s*\w+\s*\{\s*guard bundle\.object\(forInfoDictionaryKey: suiteKey\) "
                  r"is String else \{\s*return \.production")
SETTING = re.compile(r'"(FABRIC_[A-Z_]+)"')
# The calls that lead to the test settings, and the only files that may make them: the suite options are built only by
# the gated `read`s, and the agent's launchd job of FABRIC_AGENT_LABEL only by AgentJobChoice.suite, which only the
# suite options call. A definition (`func suite(`) is not a call.
SUITE_PATHS: Dict[str, Tuple[str, Set[str]]] = {
    r"(?<!func )\bsuite\(arguments:": ("AppLaunchOptions.suite", {"FabricAppRole/Launch/AppLaunchOptions.swift"}),
    r"(?<!func )\bsuite\(environment:": ("AgentJobChoice.suite", set(GATES)),
    r"\.launchdJob\(label:": ("AgentJobChoice.launchdJob", {"FabricPlatform/Registration/LaunchdJobRegistration.swift"}),
    r"\bSuiteDriverChoice\(": ("SuiteDriverChoice (the test driver's socket)", {"FabricAppRole/Launch/AppLaunchOptions.swift"}),
    r"SuiteDriverListener\.start\(": ("SuiteDriverListener.start", {"FabricAppRole/AppRole.swift"}),
    r"SuiteDriverListener\(socket:": ("SuiteDriverListener's initialiser",
                                       {"FabricPlatform/SuiteDriver/SuiteDriverListener.swift"}),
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

failures: List[str] = []


def report(ok: bool, what: str, evidence: str) -> None:
    print(f"{'PASS' if ok else 'FAIL'} {what}: {evidence}", flush=True)
    if not ok:
        failures.append(what)


def run(command: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(command, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=600)


def plist(path: Path) -> dict:
    with open(path, "rb") as handle:
        return plistlib.load(handle)


def code_lines(text: str) -> str:
    """`text` without its comment lines, so a setting named in documentation is not taken for a read."""
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("//"))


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
    reads: Dict[str, Set[str]] = {}
    callers: Dict[str, List[str]] = {pattern: [] for pattern in SUITE_PATHS}
    listeners: List[str] = []
    for module in sorted(modules):
        for file in sorted((source / "Sources" / module).rglob("*.swift")):
            text = code_lines(file.read_text())
            relative = str(file.relative_to(source / "Sources"))
            for name in SETTING.findall(text):
                reads.setdefault(name, set()).add(relative)
            for pattern in callers:
                if re.search(pattern, text):
                    callers[pattern].append(relative)
            if LISTENER.search(text):
                listeners.append(relative)
    unknown = []
    for name, files in sorted(reads.items()):
        for file in sorted(files):
            if name in GATED.get(file, set()):
                continue
            if name in ENVIRONMENT and ENVIRONMENT[name][0] == file:
                continue
            unknown.append(f"{name} in {file}")
    gated = sorted({n for files in GATED.values() for n in files} & set(reads))
    report(not unknown, "every test setting is classified",
           f"read only behind the suite mark: {gated}; from the process environment in every build: "
           + "; ".join(f"{n} ({why})" for n, (_, why) in sorted(ENVIRONMENT.items()) if n in reads)
           + (f"; NOT CLASSIFIED, so not proven ignored: {unknown}" if unknown else ""))
    for file, owner in GATES.items():
        text = (source / "Sources" / file).read_text()
        report(bool(GATE.search(text)), f"{owner}.read refuses the test settings",
               f"Sources/{file}: the first statement returns the production options unless Info.plist names "
               f"{SUITE_KEY}, and this Info.plist names none" if GATE.search(text) else f"Sources/{file} has no such gate")
    stray = {SUITE_PATHS[p][0]: sorted(set(files) - SUITE_PATHS[p][1]) for p, files in callers.items()
             if set(files) - SUITE_PATHS[p][1]}
    report(not stray, "the suite paths are reached only through the gates",
           "; ".join(f"{what} only from {sorted(where)}" for what, where in SUITE_PATHS.values())
           + (f"; ALSO FROM {stray}" if stray else ""))
    unexpected = sorted(set(listeners) - set(LISTENERS))
    report(not unexpected, "the only listeners are known",
           "; ".join(f"Sources/{f}: {LISTENERS[f]}" for f in sorted(set(listeners) & set(LISTENERS)))
           + (f"; UNKNOWN LISTENERS: {unexpected}" if unexpected else ""))
    driver = source / "Sources" / "FabricPlatform" / "SuiteDriver" / "SuiteDriverListener.swift"
    gated_driver = driver.is_file() and bool(DRIVER_GATE.search(driver.read_text()))
    report(gated_driver or "FabricPlatform/SuiteDriver/SuiteDriverListener.swift" not in listeners,
           "the test driver's socket is behind the suite gate",
           "SuiteDriverListener.start refuses a bundle without the suite mark before it binds; its socket path comes "
           "only from FABRIC_SUITE_DRIVER, which only the gated AppLaunchOptions read turns into SuiteDriverChoice"
           if gated_driver else ("this commit has no test driver" if not driver.is_file()
                                 else f"{driver} has no such refusal"))
    strings = run(["/usr/bin/strings", "-a", str(app / "Contents" / "MacOS" / "Fabric")]).stdout
    # A socket path, not a name: the driver's own usage text ("usage: axdrive --in-app <socket> ...") ships with its
    # gated command handler.
    paths = sorted(set(re.findall(r"\S*(?:fabric-acceptance\S*|\S\.sock\b|/axdrive\b)", strings)))
    report(not paths, "no test driver socket path in the executable",
           "the executable's strings name no fabric-acceptance folder, .sock file or axdrive path (the in-app driver's "
           "command handler ships, reachable only through the gated listener)"
           + (f"; found: {paths[:5]}" if paths else ""))
    names = set(re.findall(r"FABRIC_[A-Z_]+", strings))
    loose = sorted(names - set(reads))
    report(not loose, "the executable names no other setting",
           f"setting names in the executable's strings: {sorted(names)}"
           + (f"; not read by any source this check classified: {loose}" if loose else ""))


def check_k1(app: Path, source: Path) -> None:
    allowed = rows_k1_k2.allowed_dependencies((source / "docs" / "DEPENDENCIES.md").read_text())
    problems, facts = rows_k1_k2.inspect_bundle(app, allowed)
    report(not problems, "row K1 inspection (no web view, nothing made by Element)",
           (f"{facts[1]}; no WebKit, JavaScriptCore or SafariServices linked, no web view symbol, no Rust, no "
            f"vodozemac, matrix-rust-sdk, libolm or Element names" if not problems else "; ".join(problems)))


def check_subsystem(source: Path) -> None:
    log = (source / "Sources" / "FabricCore" / "Observability" / "Log.swift").read_text()
    identity = (source / "Sources" / "FabricCore" / "Paths" / "BuildIdentity.swift").read_text()
    bundle = (source / "scripts" / "bundle.sh").read_text()
    named = f'case .{CHANNEL}: "{IDENTIFIER}"' in identity
    # The checked-in channel is the tests one; bundle.sh writes the --channel of a real bundle in its place for the build
    # (`build_channel` answers it when no --suite is given, `write_build_identity` sets it) and restores the file after.
    checked_in = "    package static let channel: Channel = .tests\n" in identity
    compiled = ('echo "$CHANNEL"' in bundle and 'BUILD_CHANNEL="$(build_channel)"' in bundle
                and 'write_build_identity "$BUILD_IDENTITY" "$BUILD_CHANNEL"' in bundle)
    how = (f"which bundle.sh compiles in for a {CHANNEL} bundle in place of the checked-in tests channel "
           "(app.fabric.mac.tests, the one every test executable and suite bundle logs under)")
    ok = "OSLog(subsystem: BuildIdentity.bundleIdentifier" in log and named and checked_in and compiled
    report(ok, "log subsystem", f'"{IDENTIFIER}": every log channel is OSLog(subsystem: BuildIdentity.bundleIdentifier), '
           f"{how}; filter with /usr/bin/log show --predicate 'subsystem == \"{IDENTIFIER}\"'")


def main(argv: List[str]) -> int:
    global CHANNEL, IDENTIFIER, DISPLAY_NAME, AGENT_LABEL
    if len(argv) == 4 and argv[2] == "--channel" and argv[3] in CHANNELS:
        CHANNEL = argv[3]
        argv = argv[:2]
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 64
    IDENTIFIER, DISPLAY_NAME = CHANNELS[CHANNEL]
    AGENT_LABEL = f"{IDENTIFIER}.agent"
    app, source = Path(argv[0]).resolve(), Path(argv[1]).resolve()
    if not (app / "Contents" / "Info.plist").is_file() or not (source / "Sources").is_dir():
        print(f"check.py: {app} is no bundle or {source} no checkout", file=sys.stderr)
        return 64
    steps: List[Callable[[], object]] = [
        lambda: check_signature(app, source), lambda: check_entitlements(app, source), lambda: check_info(app),
        lambda: check_agent(app), lambda: check_settings(app, source), lambda: check_k1(app, source),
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
