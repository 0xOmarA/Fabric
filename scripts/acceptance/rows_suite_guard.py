"""K9. A test copy started without a data folder of its own refuses to run.

Every test copy is compiled as the tests channel, whose names no real identity uses; this refusal is the second
barrier, for a copy that still reaches a real folder or starts with none of its own. macOS starts it with no
environment at all through LaunchServices (a notification click, a `matrix:` link, the Finder) and launchd starts its
Login Items job the same way, so its executable must refuse before it opens, creates or registers anything (`SuiteIsolation`, the first statement of
`main.swift`). This row starts the row's own copy's executable directly, never through LaunchServices, and reads only
what is outside the app: the exit status, standard error, the folders.

The copy's `Info.plist` must claim no URL scheme and no document type (`scripts/bundle-app.sh` strips them from every
test copy), so nothing but a test can start it.

A failed guard must not be able to harm the owner, so every start is wrapped three ways:
- `sandbox-exec` with a profile that denies every Mach service lookup (no window server, keychain, Login Items,
  notifications or LaunchServices), all networking, and every write under the owner's home directory;
- `CFFIXED_USER_HOME` and `HOME` set to a scratch folder inside the row's folder: Foundation ignores `HOME` for its
  Library folders, but takes the fixed home, so an unguarded copy's "real" folders would land there;
- a data root, when one is given, only inside that scratch folder.
The owner's real channel folders are computed from the user database (never from `HOME`), checked before and after, and
never opened: absent before and absent after, or, if one exists, the same modification time and listing.
"""

from __future__ import annotations

import os
import plistlib
import pwd
import subprocess
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import kit
from kit import Fail, Row, row

# The status `SuiteIsolation.refuse` exits with (`EX_CONFIG`).
REFUSED = 78
# The one argument that selects the agent role (`LaunchRole.agentArgument`).
AGENT_ARGUMENT = "--fabric-role=agent"
# How long one start may take before the row ends it and fails: the check runs before anything else, so a refused
# start ends at once; this bound is for a loaded Mac.
START_BOUND = 30.0
PREFIX = "fabric: refused to start: "
NO_DATA_ROOT = PREFIX + "a test copy started without FABRIC_DATA_ROOT, which would put it on the real app's data folder\n"
CHANNEL_DATA = PREFIX + "a test copy's FABRIC_DATA_ROOT reaches the development channel's real data folder\n"
CHANNEL_NAMES = ("Fabric", "Fabric Dev")
# The Info.plist keys through which LaunchServices chooses an app for a link or a file, or lists its Service
# (scripts/bundle-app.sh).
CLAIM_KEYS = ("CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations", "UTImportedTypeDeclarations", "NSServices")


def owner_home() -> Path:
    """The account's home directory from the user database, whatever `HOME` says."""
    return Path(pwd.getpwuid(os.getuid()).pw_dir)


def owner_folders() -> List[Path]:
    """The real data and cache folders of both channels in the owner's Library."""
    library = owner_home() / "Library"
    return [library / kind / name for kind in ("Application Support", "Caches") for name in CHANNEL_NAMES]


def snapshot(folders: List[Path]) -> Dict[str, Optional[Tuple[int, List[str]]]]:
    """For each folder: None when it does not exist, else its modification time and the names it lists (nothing inside
    is opened)."""
    found: Dict[str, Optional[Tuple[int, List[str]]]] = {}
    for folder in folders:
        try:
            found[str(folder)] = (os.stat(folder).st_mtime_ns, sorted(os.listdir(folder)))
        except FileNotFoundError:
            found[str(folder)] = None
    return found


def sandbox_profile(home: Path) -> str:
    """The sandbox a start runs in: everything a refused start needs (reading files, writing standard error) and nothing
    an unguarded app could use to reach the owner's data."""
    return ("(version 1)(allow default)(deny mach-lookup)(deny network*)"
            f'(deny file-write* (subpath "{home}"))')


def start(t: Row, arguments: List[str], scratch_home: Path, extra: Optional[Dict[str, str]] = None) -> Tuple[int, str, float]:
    """Starts the row's copy's executable with `arguments` and only the scratch home (and `extra`) in its environment,
    in the sandbox; returns its status, standard error and seconds taken. A start still running after `START_BOUND` is
    ended through its own Popen and fails the row."""
    executable = t.bundle / "Contents" / "MacOS" / "Fabric"
    environment = {"HOME": str(scratch_home), "CFFIXED_USER_HOME": str(scratch_home)}
    environment.update(extra or {})
    command = ["/usr/bin/sandbox-exec", "-p", sandbox_profile(owner_home()), str(executable)] + arguments
    began = time.monotonic()
    process = subprocess.Popen(command, env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, cwd=str(t.folder), start_new_session=True)
    try:
        _, error = process.communicate(timeout=START_BOUND)
    except subprocess.TimeoutExpired:
        process.kill()
        process.communicate()
        raise Fail(f"{executable.name} {' '.join(arguments)} was still running after {START_BOUND:g} s: the test copy "
                   "did not refuse to start") from None
    return process.returncode, error.decode(errors="replace"), time.monotonic() - began


def listing(folder: Path) -> List[str]:
    """Every path below `folder`, relative to it."""
    return sorted(str(path.relative_to(folder)) for path in folder.rglob("*"))


@row("K9", "A test copy started without a data folder of its own refuses to run")
def k9(t: Row) -> None:
    info = plistlib.loads((t.bundle / "Contents" / "Info.plist").read_bytes())
    if info.get("FabricTestSuite") != kit.SUITE:
        raise Fail(f"{t.bundle} carries no FabricTestSuite {kit.SUITE}; refusing to start it")
    if info.get("CFBundleIdentifier") in ("app.fabric.mac", "app.fabric.mac.dev"):
        raise Fail(f"{t.bundle} carries the real app's identifier {info['CFBundleIdentifier']}; refusing to start it")
    t.note(f"the row's copy {info['CFBundleIdentifier']}, FabricTestSuite {info['FabricTestSuite']}")
    claims = [key for key in CLAIM_KEYS if key in info]
    t.check(not claims, "the copy's Info.plist claims no URL scheme and no document type, so LaunchServices never "
                        "chooses it for a matrix: link, a sign-in callback or a file" if not claims
            else f"the copy's Info.plist carries {', '.join(claims)}: LaunchServices could start it for a link or a file")

    folders = owner_folders()
    before = snapshot(folders)
    present = [name for name, state in before.items() if state is not None]
    if present:
        t.note(f"ALREADY PRESENT, only compared, never opened: {', '.join(present)}")
    t.note("the owner's channel folders before: " + ", ".join(
        f"{Path(name).parent.name}/{Path(name).name} {'absent' if state is None else 'present'}" for name, state in before.items()))

    scratch_home = t.folder / "home"
    scratch_home.mkdir()
    fake_data = scratch_home / "Library" / "Application Support" / "Fabric Dev"
    link = t.folder / "root-link"
    link.symlink_to(fake_data)
    run = {"FABRIC_KEYCHAIN_RUN": t.keychain_run}

    cases = [
        ("the app role with no environment", [], None, NO_DATA_ROOT),
        ("the agent role with no environment", [AGENT_ARGUMENT], None, NO_DATA_ROOT),
        ("the app role on the channel's data folder", [], dict(run, FABRIC_DATA_ROOT=str(fake_data)), CHANNEL_DATA),
        ("the app role on a link to it", [], dict(run, FABRIC_DATA_ROOT=str(link)), CHANNEL_DATA),
        ("the agent role on a link to it", [AGENT_ARGUMENT], dict(run, FABRIC_DATA_ROOT=str(link)), CHANNEL_DATA),
    ]
    for what, arguments, extra, line in cases:
        status, error, seconds = start(t, arguments, scratch_home, extra)
        t.check(status == REFUSED, f"{what}: exit {status} after {seconds:.2f} s (refused is {REFUSED}); "
                                   f"standard error “{error.strip()[-300:]}”")
        t.check(error == line, f"{what}: standard error is the one line “{line.strip()}”")
        created = listing(scratch_home)
        t.check(created == [], f"{what}: nothing created in the scratch home ({created[:5] or 'empty'})")
    t.check(not fake_data.exists() and link.is_symlink(), "the stand-in channel folder was never made, the link is as it was")

    after = snapshot(folders)
    changed = [name for name in folders if before[str(name)] != after[str(name)]]
    t.check(not changed, "the owner's channel folders are as before: " + ", ".join(
        f"{name.parent.name}/{name.name} {'absent' if after[str(name)] is None else 'unchanged'}" for name in folders)
        if not changed else f"the owner's channel folders changed: {', '.join(str(name) for name in changed)}")
