"""What a row of docs/ACCEPTANCE.md uses: its own server, the real bundle on its own data root, Accessibility by
process id, the agent's launchd job, the unified log, and the clean-up of everything it started.

One run holds one instance number (`--instance`) for its whole life. Everything an instance starts is named by that
number, so runs with different numbers never meet: its folder `/private/tmp/fabric-acceptance/<n>/`, its server ports
`18600 + 10 n ...`, its windows' place on the built-in display (slot `n % 48`, `App.place`), its agent's launchd label
`app.fabric.acceptance.<n>.agent`, its bundle identifier `app.fabric.mac.acceptance.<n>`, its data root and keychain
file inside the folder, and its signal namespace (the app scopes it by data root). That identifier holds no notification
permission, so those rows post nothing on the owner's screen and never ask (a suite bundle never asks for permission).
Rows that need notification permission run on the notification test identity `app.fabric.mac.notifytest` ("Fabric
Notify Test", one fixed bundle under `.tools/notify-identity/` that is never unregistered or deleted, so macOS keeps the
permission the owner grants it once), one run at a time machine-wide, announced loudly, still on the row's own data root
and the instance's launchd job. No bundle is ever made under the owner's identities `app.fabric.mac` and
`app.fabric.mac.dev`.

Every copy, that one too, is compiled as the tests channel (`scripts/bundle.sh --suite`): its app and agent log under
`SUBSYSTEM` (`app.fabric.mac.tests`), never under a real identity's subsystem: rows read their own entries under
`kit.SUBSYSTEM`, and the owner's exported logs hold none of them.

Nothing here can run the real app by accident: `Row.launch` starts only the row's own copy of a bundle assembled with
`--suite gui` (whose roles honour the data root, keychain run and agent label below and ignore them otherwise), on a
data root inside the instance folder, with the agent as the instance's launchd job, never the login item; it refuses
anything else before launching.
"""

from __future__ import annotations

import atexit
import ctypes
import fcntl
import json
import mmap
import os
import plistlib
import re
import secrets
import select
import shutil
import signal
import socket as unix_sockets
import subprocess
import threading
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

import backends
import matrix
from instance_guard import INSTANCE_LABEL

REPO = Path(__file__).resolve().parents[2]
# The folder of every runner on this Mac: their instance locks, which say which launchd labels a live runner holds.
RUNNERS_SCRATCH = Path("/private/tmp/fabric-acceptance")
SCRATCH = RUNNERS_SCRATCH
TOOLS = REPO / ".tools"
TUWUNEL = TOOLS / "bin" / "tuwunel"
# Synapse for runs with `--server synapse` (scripts/install-synapse.sh). Its interpreter is the tools' uv Python, which
# the nio peers run on too, so the clean-up accepts it only as a Synapse homeserver whose configuration lies inside the
# instance's folder (`instance_synapse`).
SYNAPSE_PYTHON = TOOLS / "synapse" / "venv" / "bin" / "python"
SYNAPSE_MODULE = "synapse.app.homeserver"
# The homeservers a run may use (`run.py --server`); a row asks for `t.server()` and gets the run's.
HOMESERVERS = ("tuwunel", "synapse")
QUEUE = TOOLS / "testq" / "q"
WORK = REPO / ".build" / "acceptance"
AXDRIVE = WORK / "bin" / "axdrive"
# How long the outside driver's quit event may take as a whole (its consent check gives up after 5 s).
QUIT_EVENT_TIMEOUT = 15.0
# The stand-ins a copy launched with `Row.system_events()` takes for the Mac's sleep, wake and network path.
SYSTEM_NOTES = ("willSleep", "didWake", "pathLost", "pathRestored")
AXDRIVE_SOURCE = Path(__file__).resolve().parent / "axdrive.swift"
# The test identity that holds notification permission: one identifier at one fixed path that is never unregistered or
# deleted, so macOS sees one app and keeps its permission (the owner grants it once). Its contents are replaced in place
# from the shared app under the notification turn (`install_notify_identity`).
NOTIFYING = "app.fabric.mac.notifytest"
NOTIFY_NAME = "Fabric Notify Test"
NOTIFY_BUNDLE = Path(os.path.realpath(Path(__file__).resolve().parents[2] / ".tools")) / "notify-identity" / f"{NOTIFY_NAME}.app"
# The owner's identities: no bundle the runner makes or launches may ever carry one of them.
OWNER_IDENTITIES = ("app.fabric.mac", "app.fabric.mac.dev")
# How long the permission request waits for the owner to answer the system's prompt (`SelfTest.bound` of
# `requestNotificationPermission` in Sources/FabricAppRole/Launch/SelfTest.swift). Long on purpose: a request whose
# process ended before the answer left an identity decided as denied on this Mac (Tests/Platform/ManualChecks.md, "The
# two permanent changes").
PERMISSION_ANSWER_SECONDS = 1800
# A text only an executable with the permission self-tests contains (`AppLaunchOptions.selfTest(in:)`).
PERMISSION_SELF_TEST_MARK = b"request-notification-permission"
# The tests channel's entry of Packaging/Identity.plist, which every suite bundle is named by and compiled as: its
# identifier is the log and signpost subsystem of every row's app and agent, the notification identity's included.
with open(REPO / "Packaging" / "Identity.plist", "rb") as _identity:
    _TESTS_ENTRY = plistlib.load(_identity)["Bundles"]["tests"]
SUBSYSTEM: str = _TESTS_ENTRY["BundleIdentifier"]
# The `Info.plist` key in which `scripts/bundle.sh` records the channel a suite bundle was compiled as, and the value
# every bundle the runner launches must carry. A bundle without it was assembled before the tests channel, as the
# development channel, and logs under the owner's subsystem.
BUILD_CHANNEL_KEY = "FabricBuildChannel"
TESTS_CHANNEL = "tests"
PARALLEL_PREFIX = "app.fabric.mac.acceptance."
SUITE = "gui"
CHANNEL_ROOTS = [Path.home() / "Library" / "Application Support" / name for name in ("Fabric", "Fabric Dev")]
REGISTRATION_TOKEN = "fabric-acceptance"
MAX_INSTANCE = 3054
# The instance the permission commands (`run.py --request-notification-permission`, `--check-notification-permission`)
# run on unless `--instance` says otherwise: the top number, which no helper is given, so the owner's command never
# finds its instance in use.
PERMISSION_INSTANCE = MAX_INSTANCE
# The places for test windows on the built-in display, one per instance number modulo this (`axdrive place`).
WINDOW_SLOTS = 48
# Where a row's windows get their frames: a timer of the suite bundle, refreshing whether or not a display shows the
# window (every row unless it says otherwise), or the window's display link, which needs a display showing it.
FRAME_SOURCES = ("timer", "display")
# The values of a test copy's attention stand-in (`FABRIC_SUITE_ATTENTION`, `t.launch(attention=...)`).
ATTENTION_VALUES = ("attended", "idle")
# The stand-in every copy starts with unless its row names another: nobody at the Mac, nobody looking at the window and
# no input, so presence is away and nothing is read. A copy's window was never looked at before stand-ins existed (the
# runner never makes a copy the active application), and the rows were written and recorded on that; this keeps their
# meaning while no copy reads the owner's own input idle time, lock or sleep. A row whose check needs someone at the
# Mac (online presence, a read receipt, focus) launches with attention="attended".
DEFAULT_ATTENTION = "idle"
def suite_launch_arguments() -> List[str]:
    """The arguments every launch of a test copy passes (`scripts/suite-launch-arguments`, one per line, `#` lines
    left out): AutoFill off, as real launch arguments AppKit reads as the process's own defaults."""
    path = Path(__file__).resolve().parent.parent / "suite-launch-arguments"
    return [line.strip() for line in path.read_text().splitlines() if line.strip() and not line.lstrip().startswith("#")]


def appkit_strays(arguments: List[str]) -> List[str]:
    """What AppKit would open as files from a process's launch `arguments` (the program's path left out): it reads an
    argument that starts with "-" as a key and the NEXT argument, whatever it is, as its value, and anything else as a
    file to open. A launch that opens a file is not hidden and not a plain launch (row A9, 2026-11-17: the flag
    `--no-agent-registration` in front of `-NSAutoFillHeuristicsEnabled NO` took the key as its value, and "NO" was
    opened as a document)."""
    strays: List[str] = []
    index = 0
    while index < len(arguments):
        if arguments[index].startswith("-"):
            index += 2
        else:
            strays.append(arguments[index])
            index += 1
    return strays


# The flags a test copy reads that take no value: they go last in a launch, after every `-Key value` pair.
VALUELESS_FLAGS = ("--no-agent-registration",)


def copy_launch_arguments(settings: List[str], own: List[str], flags: List[str]) -> List[str]:
    """A test copy's launch arguments in the one order that leaves AppKit nothing to open (`appkit_strays`): the shared
    `-Key value` settings (`suite_launch_arguments`), then the row's own arguments (pairs, or a flag with its value),
    then the flags that take no value. Refuses a list that would still leave something over, naming it."""
    unknown = [flag for flag in flags if flag not in VALUELESS_FLAGS]
    if unknown:
        raise SetupError(f"{unknown} are not flags a copy reads without a value ({', '.join(VALUELESS_FLAGS)})")
    arguments = list(settings) + list(own) + list(flags)
    strays = appkit_strays(arguments)
    if strays:
        raise SetupError(f"AppKit would open {strays} as files from the launch arguments {arguments}: a `-Key` needs its "
                         f"value right after it, and a flag without a value goes last (scripts/suite-launch-arguments)")
    return arguments


# What the system's AutoFill list shows in a window's tree (2026-11-17, row K11: "Auto-Complete 2 Results | 1Password… |
# Passwords…" beside a test copy's password field).
AUTOFILL_TEXTS = ("Auto-Complete", "1Password", "Passwords…")


def autofill_texts(nodes: List[Dict[str, Any]]) -> List[str]:
    """The texts of `nodes` (a copy's window tree, `App.tree`) that the system's AutoFill list shows, or none."""
    return [text for text in tree_texts(nodes) if text.startswith(AUTOFILL_TEXTS)]


def refuse_autofill(app: "App", where: str) -> None:
    """Fails the row, loudly and touching nothing, when the system's AutoFill list is up in `app`'s window tree: it
    offers the owner's own password manager and the system's Passwords, and a check that finds controls by name could
    choose one (a Touch ID prompt or his manager opening on his screen)."""
    listed = autofill_texts(app.tree())
    if listed:
        raise Fail(f"the system's AutoFill list is up in the copy's window tree {where}: {listed}; nothing in it was "
                   f"touched. A test copy is launched with AutoFill off (scripts/suite-launch-arguments) and turns it off "
                   f"itself (SuiteAutoFillChoice): one of them did not hold")


LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/"
              "Support/lsregister")


class Fail(Exception):
    """A row's check that did not hold; the message is the evidence."""


# axdrive's status for a tree some of whose answers timed out (its elements' children are missing), and how many reads
# `App.walk` makes before it fails on it: a partial tree is never handed back as the window.
PARTIAL_TREE = 7
PARTIAL_TREE_READS = 3


class ReadFailed(Fail):
    """A read of the windows (`App.tree`, `texts`, `find`) the driver could not make: no window listed (status 2), the
    app too busy to answer (5) or any other failure. It is never "nothing there": a check that something is absent
    which met a failed read has looked at nothing. A row fails on it, unless it comes inside `Row.wait`, which reads
    again until its bound and then fails naming it."""

    def __init__(self, read: str, status: int, detail: str):
        self.status = status
        super().__init__(f"the window could not be read ({read}): axdrive status {status}"
                         + (f", {detail}" if detail else ""))

    @property
    def no_windows(self) -> bool:
        """Whether the driver answered that the app listed no window (status 2), as it does for a moment while a page of
        the window gives way to the next."""
        return self.status == 2


class Skip(Exception):
    """A row that cannot run now without something only the owner can give, or without disturbing him; the message
    says why in one line."""


class AutofillUp(BaseException):
    """The system's password AutoFill list is up beside the test copy (an element named "Auto-Complete…",
    "1Password…" or "Passwords…" in a read of the copy's windows): it offers the owner's own password manager, so
    the row stops at once, presses and closes nothing in it, and ends the copy the usual way (run.py). A BaseException,
    so no row's `except Exception` or part runner can swallow it and go on beside the list."""


# The names the AutoFill list's elements read (2026-11-17, row K11), until the helper switching AutoFill off in test
# copies gives the exact check: any element whose title or description starts with one of them.
AUTOFILL_NAMES = ("Auto-Complete", "1Password", "Passwords…")
AUTOFILL_STOP = "A SYSTEM AUTOFILL LIST IS UP BESIDE THE COPY: nothing was pressed"
# What a row says when it looked and the list is NOT there. It names none of the list's texts, so nothing that reads a
# row's output for a sighting (the gate, `gate.scan`) can take the all-clear for one (2026-11-17 20:15: K11's all-clear
# quoted the three names and stopped the gate after its first row).
AUTOFILL_CLEAR = "no element of the system's password AutoFill list is in the copy's window tree"


def autofill_seen(output: str) -> Optional[str]:
    """The first AutoFill name in a read's output (JSON lines with "title" and "description", or the lines of
    `texts`), or None."""
    for line in output.splitlines():
        texts: List[str] = []
        if line.startswith("{"):
            try:
                node = json.loads(line)
            except ValueError:
                continue
            texts = [str(node.get("title") or ""), str(node.get("description") or "")]
        else:
            texts = [line]
        for text in texts:
            plain = text.strip().lstrip("\u2068").strip()
            if plain.startswith(AUTOFILL_NAMES):
                return plain[:80]
    return None


class MayNotComeForward(Skip):
    """A step that needs the test copy in front (the frontmost application, its window key), refused: the copy never
    takes the front from the person at this Mac unless the runner was started with --may-come-forward, which only the
    lead passes when the owner said the Mac is free, and the Mac then had `forward_idle()` seconds without input (none
    while the lead's marker `OWNER_AWAY` says the owner is away) (`notify.raise_app`). A row or part refused this counts as not run, never as passed."""


class SetupError(Exception):
    """Something the runner needs is missing or refused; no row can run."""


STALE_HINT = ("a stale file from an older checkout of this folder: take the folder with "
              "`git checkout --no-overlay develop -- scripts/acceptance`")
LOCKED_SKIP = "skipped: the screen is locked, and macOS shows no windows to an outside process while it is"


class ClickNotDelivered(SetupError):
    """A click the driver sent whose press or release never reached the copy, by the copy's own count of what it took
    off its event queue (`App.received_clicks`): the system lost it on its way, with the copy in front and its window
    key (DECISIONS.md, "Clicks in window checks", 2026-11-26). The row ends as SETUP FAILED: nothing it judged after
    such a click is about the app."""


# How long the driver waits for the copy to count a click it sent, and how often it reads the count meanwhile.
CLICK_ARRIVAL_BOUND = 2.0
CLICK_ARRIVAL_STEP = 0.1


class WindowsUnreachable(Exception):
    """The row needs a window the driver cannot reach (`windows_unreachable`): it ends as skipped, never as failed."""


class LaunchRefused(Exception):
    """macOS refused to start the app (its security policy check timed out on an overloaded Mac): the row is skipped
    and retried once after the load drops, never failed."""


REFUSED_SKIP = "skipped: macOS refused to start the app (system overloaded)"


def launch_refusal(bundle: Path, since: datetime) -> str:
    """The kernel's refusal to start a process of `bundle` since `since` ("ASP: Security policy would not allow
    process: <pid>, <path>"), or "". The log is read by time window and a fixed phrase; the path is matched here, so no
    path or secret goes into a `log` command's arguments."""
    result = run(["/usr/bin/log", "show", "--start", since.strftime("%Y-%m-%d %H:%M:%S"), "--style", "ndjson",
                  "--predicate", 'eventMessage CONTAINS "Security policy would not allow process"'], check=False,
                 timeout=120)
    executable_path = os.path.realpath(bundle) + "/Contents/MacOS/"
    for line in result.stdout.splitlines():
        if executable_path in line and line.startswith("{"):
            try:
                return json.loads(line).get("eventMessage", "")
            except json.JSONDecodeError:
                return "ASP: Security policy would not allow process"
    return ""


def windows_unreachable() -> bool:
    """Whether the driver can reach no window now: the session's screen is locked, and the outside driver (Accessibility
    from another process, `axdrive`) is given no windows while it is, hidden or not."""
    return screen_locked()


class StoreOwnership:
    """One reading, from outside, of who owns an account store (backbone 3.2): `owner.lock` and a writer connection.

    The kernel shows no `flock` to `lsof`, and a process waiting for the lock keeps the lock file open too, so the lock
    file's openers are the holder and its waiters. A SQLite connection that can write holds the store's write-ahead log
    (`store.sqlite-wal`) open read-write; a read-only connection holds it read-only. A process whose store file is open
    read-write (`u`) without a read-write log is not a writer: that is the descriptor SQLite parks when it closes a
    writer connection beside read-only connections of the same process (closing it would drop the process's locks on
    the file); no connection uses it, and it closes with the process's last connection on the store.

    The owner is the one process with a writer connection that has `owner.lock` open. It is a violation when two
    processes have writer connections at once, or one has a writer connection without the lock file open."""

    def __init__(self, store: Path, lock_open: Dict[int, str], writers: Dict[int, str], store_writable: Dict[int, str]):
        self.store = store
        self.lock_open = lock_open
        self.writers = writers
        self.parked = {pid: name for pid, name in store_writable.items() if pid not in writers}

    @property
    def owner(self) -> Optional[int]:
        holders = [pid for pid in self.writers if pid in self.lock_open]
        return holders[0] if len(holders) == 1 and not self.violations else None

    @property
    def violations(self) -> List[str]:
        found = []
        if len(self.writers) > 1:
            found.append("writer connections in two processes at once: " + ", ".join(f"{pid} {name}" for pid, name in sorted(self.writers.items())))
        for pid, name in sorted(self.writers.items()):
            if pid not in self.lock_open:
                found.append(f"a writer connection in {pid} {name}, which does not have owner.lock open")
        return found

    def evidence(self) -> str:
        parts = [f"owner {self.owner}" if self.owner else "no owner"]
        if self.parked:
            parts.append("a parked descriptor of a closed connection in " + ", ".join(f"{pid} {name}" for pid, name in sorted(self.parked.items())))
        waiting = {pid: name for pid, name in self.lock_open.items() if pid not in self.writers}
        if waiting:
            parts.append("owner.lock open without a writer connection (waiting for it) in " + ", ".join(f"{pid} {name}" for pid, name in sorted(waiting.items())))
        parts.extend(self.violations)
        return "; ".join(parts)


def store_ownership(stores: List[Path]) -> List[StoreOwnership]:
    """The ownership of each of `stores` (`StoreOwnership`) from one `lsof` of their lock, store and log files."""
    if not stores:
        return []
    files: Dict[str, Tuple[Path, str]] = {}
    for store in stores:
        files[os.path.realpath(store)] = (store, "store")
        files[os.path.realpath(str(store) + "-wal")] = (store, "log")
        files[os.path.realpath(store.parent / "owner.lock")] = (store, "lock")
    out = run(["/usr/sbin/lsof", "-n", "-P", "-F", "pcan", *files.keys()], check=False).stdout
    seen: Dict[Path, Dict[str, Dict[int, str]]] = {store: {"lock": {}, "log": {}, "store": {}} for store in stores}
    pid, command, mode = 0, "", ""
    for line in out.splitlines():
        field, value = line[:1], line[1:]
        if field == "p":
            pid = int(value)
        elif field == "c":
            command = value
        elif field == "f":
            mode = ""
        elif field == "a":
            mode = value
        elif field == "n" and value in files:
            store, kind = files[value]
            if kind == "lock" or mode in ("u", "w"):
                seen[store][kind][pid] = command
    return [StoreOwnership(store, seen[store]["lock"], seen[store]["log"], seen[store]["store"]) for store in stores]


def run(command: List[str], check: bool = True, timeout: float = 120, env: Optional[Dict[str, str]] = None,
        cwd: Optional[Path] = None) -> subprocess.CompletedProcess:
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, env=env,
                            cwd=str(cwd) if cwd else None, stdin=subprocess.DEVNULL)
    if check and result.returncode != 0:
        raise SetupError(f"{' '.join(command)} exited {result.returncode}: {result.stderr.strip()[-800:]}")
    return result


def stamp() -> str:
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


# MARK: Instance


class Instance:
    """One instance number, held for the run through a machine-wide lock."""

    def __init__(self, number: int):
        # The bound is the ports: a row's servers take 18600 + 10 n to 18609 + 10 n, which must stay below the
        # ephemeral range (49152 up, where outgoing connections take their local ports).
        if not 1 <= number <= MAX_INSTANCE:
            raise SetupError(f"--instance must be between 1 and {MAX_INSTANCE}")
        self.number = number
        self.folder = SCRATCH / str(number)
        self.label = f"app.fabric.acceptance.{number}.agent"
        self.port_base = 18600 + 10 * number
        # The homeserver `Row.server()` starts for every row of the run (`run.py --server`, one of HOMESERVERS).
        self.homeserver = "tuwunel"
        self._lock: Optional[int] = None
        # The runner of the instance's `launchctl` commands, from `acquire` to `release` (`LaunchdRunner`).
        self.launchd: Optional[LaunchdRunner] = None
        # What boots out the instance's agent job if this runner ends without its clean-up (`InstanceGuard`).
        self.guard: Optional[InstanceGuard] = None

    def acquire(self) -> None:
        SCRATCH.mkdir(parents=True, exist_ok=True)
        path = SCRATCH / f"{self.number}.lock"
        fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o644)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            owner = path.read_text().strip() if path.exists() else "?"
            os.close(fd)
            raise SetupError(f"instance {self.number} is in use ({owner}); pick another --instance") from None
        os.ftruncate(fd, 0)
        os.write(fd, f"pid {os.getpid()} in {REPO} since {stamp()}\n".encode())
        self._lock = fd
        swept = sweep_orphan_agents(self.number)
        if swept:
            print(f"booted out the agent job(s) of instances no live runner holds: {', '.join(swept)}", flush=True)
        self.sweep()
        self.folder.mkdir(parents=True, exist_ok=True)
        self.launchd = LaunchdRunner(self).start()
        self.guard = InstanceGuard(self).start()

    def sweep(self) -> None:
        """Removes what an earlier run of this number left behind (killed before its clean-up)."""
        bootout(self.label)
        if self.folder.exists():
            stop_processes(self.folder)
            for bundle in [*self.folder.glob("*/Fabric.app"), *self.folder.glob(f"{APPS}/*/Fabric.app")]:
                run([LSREGISTER, "-u", str(bundle)], check=False)
            shutil.rmtree(guarded_folder(self.folder), ignore_errors=True)

    def release(self, keep: bool) -> None:
        # The runner's one driver process ends with the instance (`DriverServer`); a later call starts another.
        DRIVER.stop()
        if self._lock is None:
            # Never taken (refused because another live run holds the number): the agent job, the processes and the
            # folder of that number are the other run's, so nothing of theirs is touched. Until 2026-11-28 a refused
            # runner's clean-up booted out the holder's job, stopped its app and removed its folder: the lead's gate lost
            # instance 9 under H28 22 s after it took it, to a row job given --instance 9 by mistake.
            return
        if self.guard is not None:
            self.guard.stop()
            self.guard = None
        if self.launchd is not None:
            self.launchd.stop()
            self.launchd = None
        # The agent job never outlives the run, also when its folder is kept for a failed row (`--keep`): a kept job is
        # keep-alive and runs on for days (instance 394's, from 2026-11-16 01:17 to 2026-11-17 10:29).
        bootout(self.label)
        if not keep:
            self.sweep()
        if self._lock is not None:
            os.close(self._lock)
            self._lock = None


class NotificationLock:
    """The machine-wide turn on the notification test identity: one run at a time posts real notifications."""

    def __init__(self) -> None:
        self.fd: Optional[int] = None

    def __enter__(self) -> "NotificationLock":
        SCRATCH.mkdir(parents=True, exist_ok=True)
        path = SCRATCH / "notifications.lock"
        self.fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o644)
        deadline = time.monotonic() + 1800
        announced = False
        while True:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if not announced:
                    print(f"  waiting for the notification identity ({path.read_text().strip()})", flush=True)
                    announced = True
                if time.monotonic() > deadline:
                    raise SetupError("the notification identity stayed taken for 30 minutes") from None
                time.sleep(1)
        os.ftruncate(self.fd, 0)
        os.write(self.fd, f"pid {os.getpid()} in {REPO} since {stamp()}\n".encode())
        return self

    def __exit__(self, *exc: Any) -> None:
        if self.fd is not None:
            os.close(self.fd)


class RowPlace:
    """A row's place among the acceptance rows running on this Mac: a job of the machine limiter's `row` class, whose cap
    (`classes.row.max_running` in .tools/testq/config.json, 8 to start) is counted apart from builds and tests. The job
    is a holder that ends when the place is given back or this runner process dies, so a killed run never keeps one."""

    def __init__(self, row: "Row") -> None:
        self.row = row
        self.token = SCRATCH / f"place-{row.instance.number}-{row.id}-{os.getpid()}"
        self.job: Optional[str] = None

    def take(self) -> None:
        q = ["/usr/bin/python3", str(QUEUE)]
        enclosing = self.enclosing_row_job(q)
        if enclosing:
            # A runner started inside a row-class job already holds a place: that job. A second place for it waited
            # behind the very jobs that held the class's places, and with every place held by such a job no row ran
            # (2026-11-23 10:20, four of four).
            print(f"  row place: the enclosing row job {enclosing}", flush=True)
            return
        self.token.write_text(f"{self.row.id} of instance {self.row.instance.number}\n")
        holder = ["/bin/sh", "-c", 'while [ -e "$1" ] && kill -0 "$2" 2>/dev/null; do sleep 1; done', "row-place",
                  str(self.token), str(os.getpid())]
        started = time.monotonic()
        submitted = run(q + ["submit", "--class", "row", "--label", job_label(f"acceptance {self.row.id} instance {self.row.instance.number}"),
                             "--cwd", str(REPO), "--"] + holder, check=False, timeout=60)
        if submitted.returncode != 0:
            self.row.note(f"no row place taken: the machine limiter refused the row class ({submitted.stderr.strip()[-200:]})")
            return
        self.job = submitted.stdout.strip().splitlines()[-1].split()[0]
        announced = False
        while True:
            status = run(q + ["status", self.job], check=False).stdout
            if " running " in status:
                break
            if not any(word in status for word in (" waiting ", " running ")):
                raise SetupError(f"the row place {self.job} ended before it started: {status.strip()}")
            if not announced and time.monotonic() - started > 6:
                print(f"  waiting for a row place ({self.job}; at most {row_cap()} rows run at once on this Mac)", flush=True)
                announced = True
            # The limiter admits a free place at once: look again soon, then once a second while the place is taken.
            time.sleep(0.2 if time.monotonic() - started < 10 else 1)
        waited = time.monotonic() - started
        print(f"  row place {self.job} after {waited:.0f} s", flush=True)
        if waited >= 10:
            self.row.note(f"waited {waited:.0f} s for a row place ({self.job}) before launching the app")

    @staticmethod
    def enclosing_row_job(q: List[str]) -> Optional[str]:
        """The machine limiter's job this runner runs inside (TESTQ_JOB, set by the limiter for every job it starts)
        when that job is of the row class and running, else None."""
        job = os.environ.get("TESTQ_JOB", "")
        if not re.fullmatch(r"[0-9]{4}-[0-9]{6}-[0-9a-f]{4}", job):
            return None
        status = run(q + ["status", job], check=False).stdout
        return job if re.search(rf"^{re.escape(job)} running \S+ \[row\] ", status, re.M) else None

    def give_back(self) -> None:
        self.token.unlink(missing_ok=True)


def row_cap() -> Any:
    """The row class's cap as the limiter's config.json sets it."""
    try:
        home = Path(os.environ.get("TESTQ_HOME") or os.path.dirname(os.path.realpath(QUEUE)))
        return json.loads((home / "config.json").read_text())["classes"]["row"]["max_running"]
    except (OSError, ValueError, KeyError):
        return "?"


# MARK: Processes and launchd


_LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)


def executable(pid: int) -> str:
    """The path of the file `pid` runs (proc_pidpath), or "" when the process is gone or not this user's."""
    buffer = ctypes.create_string_buffer(4096)
    length = _LIBPROC.proc_pidpath(pid, buffer, ctypes.c_uint32(len(buffer)))
    return buffer.value.decode(errors="replace") if length > 0 else ""


def processes_under(folder: Path) -> List[int]:
    """Pids of what the runner started for `folder`: processes whose executable lies inside it (the bundle copies'
    roles, the agent launchd runs from the copy, their helper tools) and tuwunel servers whose configuration lies inside
    it. Never a process matched only by a path in its arguments: a shell, `tail` or wrapper that names a file of the
    folder is someone else's and is left running."""
    prefix = guarded_folder(folder) + "/"
    out = run(["/bin/ps", "-axo", "pid=,command="], check=False).stdout
    server = os.path.realpath(TUWUNEL)
    pids = []
    for line in out.splitlines():
        pid, _, command = line.strip().partition(" ")
        if not pid.isdigit() or not valid_pid(int(pid)):
            continue
        path = executable(int(pid))
        if path.startswith(prefix) or (path == server and f" {prefix}" in f" {command}") or instance_synapse(int(pid), prefix):
            pids.append(int(pid))
    return pids


def command_of(pid: int) -> str:
    """The command line of `pid` as ps shows it, or "" when it is gone or `valid_pid` refuses it."""
    if not valid_pid(pid):
        return ""
    return run(["/bin/ps", "-o", "command=", "-p", str(pid)], check=False).stdout.strip()


def instance_synapse(pid: int, prefix: str) -> bool:
    """Whether `pid` is a Synapse the runner started for the folder `prefix` names: it runs Synapse's interpreter (the
    tools' uv Python, resolved) as `-m synapse.app.homeserver -c <a file inside the folder>`. The same interpreter
    running anything else (a nio peer, another instance's Synapse) is not."""
    if not valid_pid(pid) or executable(pid) != os.path.realpath(SYNAPSE_PYTHON):
        return False
    return f" -m {SYNAPSE_MODULE} -c {prefix}" in f" {command_of(pid)}"


class SignalRefused(SetupError):
    """A clean-up refused to signal anything: its folder or its targets failed a guard (`stop_processes`)."""


# The most processes one clean-up may signal: an app, its agent and helper tools, a few servers and peers. More means
# the selection is wrong, so it signals nothing and fails the run.
SIGNAL_CEILING = 16
# Seconds a clean-up waits after SIGTERM before it sends SIGKILL to the runner's own processes that still run.
STOP_GRACE = 5


def valid_pid(pid: Any) -> bool:
    """Whether `pid` can name one other process: an int above 1 that is not this runner or its parent. 0, -1 and every
    negative number name process groups or every process of the user to `kill`, so nothing here ever passes them on
    (on 2026-11-13 a launch macOS refused reported pid -1, and `os.kill(-1, SIGTERM)` ended the owner's session)."""
    return type(pid) is int and pid > 1 and pid not in (os.getpid(), os.getppid())


def _send(pid: int, sig: int) -> None:
    """The one place the runner signals a process. Every caller has passed `stop_processes`' guards; this checks the pid
    once more."""
    if not valid_pid(pid):
        raise SignalRefused(f"refusing to signal pid {pid!r}")
    os.kill(pid, sig)


def alive(pid: int) -> bool:
    """Whether the process `pid` exists; False for anything `valid_pid` refuses (never a broadcast check)."""
    if not valid_pid(pid):
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def running(pid: int) -> bool:
    """Whether `pid` exists and has not ended: a process that ended but whose parent has not yet collected it (a zombie,
    as a server this runner started is until `Server.stop` waits for it) counts as ended."""
    if not alive(pid):
        return False
    state = run(["/bin/ps", "-o", "stat=", "-p", str(pid)], check=False).stdout.strip()
    return bool(state) and not state.startswith("Z")


def guarded_folder(folder: Any) -> str:
    """`folder` resolved, when the runner may stop processes for it: a real, existing directory strictly inside the
    runner's root, in an instance's folder (`<root>/<number>[/...]`), and not the root, `/`, a home folder or the working
    directory, once every symlink is resolved. Anything else raises SignalRefused."""
    raw = "" if folder is None else str(folder)
    if not raw.strip():
        raise SignalRefused("refusing to clean up an empty folder path")
    resolved = os.path.realpath(raw)
    root = os.path.realpath(SCRATCH)
    forbidden = {"", "/", root, os.path.realpath(Path.home()), os.path.realpath(os.getcwd()), os.path.realpath(REPO)}
    if resolved in forbidden:
        raise SignalRefused(f"refusing to clean up {raw!r} (resolves to {resolved!r})")
    if not resolved.startswith(root + "/") or not resolved[len(root) + 1:].split("/")[0].isdigit():
        raise SignalRefused(f"refusing to clean up {raw!r}: {resolved!r} is not inside an instance folder of {root}")
    if not os.path.isdir(resolved):
        raise SignalRefused(f"refusing to clean up {raw!r}: not an existing directory")
    return resolved


def launched_process(answer: str, bundle: Path) -> int:
    """The pid the driver's `launch` printed, when it names a running process of `bundle`; 0 otherwise (the driver
    prints -1 when the process ended at once, as when macOS refuses to start it)."""
    text = answer.strip()
    pid = int(text) if text.isdigit() else 0
    if not valid_pid(pid) or not executable(pid).startswith(os.path.realpath(bundle) + "/"):
        return 0
    return pid


def children_of(pids: Any) -> List[int]:
    """Every descendant of `pids`, found by walking parent ids in one process listing."""
    out = run(["/bin/ps", "-axo", "pid=,ppid="], check=False).stdout
    parents: Dict[int, int] = {}
    for line in out.splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[0].isdigit() and fields[1].isdigit():
            parents[int(fields[0])] = int(fields[1])
    found: set = set()
    frontier = {p for p in pids if valid_pid(p)}
    while frontier:
        frontier = {child for child, parent in parents.items() if parent in frontier and child not in found} - set(pids)
        found |= frontier
    return sorted(found)


def stop_processes(folder: Any, recorded: Any = (), bundle: Optional[Path] = None) -> List[int]:
    """Stops what the runner started for `folder`: the processes it recorded (`recorded`: the apps it launched, the
    servers it started) and their descendants, plus strays an earlier run of the same folder left (`processes_under`).
    Before any signal: the folder passes `guarded_folder`; every target's executable lies inside it or is the tools'
    tuwunel; there are at most SIGNAL_CEILING targets. Otherwise nothing is signalled and SignalRefused says what was
    found. Strays get SIGTERM only; SIGKILL goes only to recorded processes and their descendants. Returns the pids.
    `bundle`: a notification row's app, which runs from the test identity's one fixed path (`NOTIFY_BUNDLE`) instead of
    the folder; its processes count as inside, and only that exact path does."""
    resolved = guarded_folder(folder)
    prefix = resolved + "/"
    notify = notify_prefix(bundle)
    server = os.path.realpath(TUWUNEL)
    own = sorted({p for p in recorded if valid_pid(p) and alive(p)})
    own += [p for p in children_of(own) if p not in own]
    strays = [p for p in processes_under(Path(resolved)) + (processes_running(notify) if notify else []) if p not in own]
    strays = list(dict.fromkeys(strays))
    targets = own + strays

    def inside(pid: int) -> bool:
        path = executable(pid)
        return bool(path) and (path.startswith(prefix) or bool(notify and path.startswith(notify)) or path == server
                               or instance_synapse(pid, prefix))

    outside = [(p, executable(p)) for p in targets if not inside(p)]
    # A process that is ending has no readable executable for a moment (an agent leaving as its app quits): give such
    # targets up to STOP_GRACE to end before deciding. One that still runs without a path is refused like any other.
    deadline = time.monotonic() + STOP_GRACE
    while any(not path and running(p) for p, path in outside) and time.monotonic() < deadline:
        time.sleep(0.1)
        outside = [(p, executable(p)) for p, _ in outside if not inside(p)]
    gone = [p for p, path in outside if not running(p)]
    outside = [(p, path) for p, path in outside if p not in gone]
    targets = [p for p in targets if p not in gone]
    if outside or len(targets) > SIGNAL_CEILING:
        listed = ", ".join(f"{p} {path or '?'}" for p, path in outside) or ", ".join(map(str, targets))
        raise SignalRefused(f"the clean-up of {resolved} signalled nothing: it found {len(targets)} processes (ceiling "
                            f"{SIGNAL_CEILING}), {len(outside)} of them running something outside the folder: {listed}")
    for pid in targets:
        try:
            _send(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + STOP_GRACE
    while time.monotonic() < deadline and any(running(p) for p in targets):
        time.sleep(0.1)
    for pid in own:
        if running(pid) and (executable(pid).startswith(prefix) or (notify and executable(pid).startswith(notify))
                             or executable(pid) == server or instance_synapse(pid, prefix)):
            try:
                _send(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
    return targets


def notify_prefix(bundle: Optional[Path]) -> str:
    """The executable prefix of the test identity's fixed bundle when `bundle` is exactly it, "" otherwise."""
    if bundle is None or os.path.realpath(bundle) != os.path.realpath(NOTIFY_BUNDLE):
        return ""
    return os.path.realpath(NOTIFY_BUNDLE) + "/"


def processes_running(prefix: str) -> List[int]:
    """Pids whose executable lies under `prefix` (the test identity's fixed bundle, of which one row at a time runs)."""
    if not prefix:
        return []
    out = run(["/bin/ps", "-axo", "pid="], check=False).stdout
    return [int(p) for p in out.split() if p.isdigit() and valid_pid(int(p)) and executable(int(p)).startswith(prefix)]


def stop_processes_under(folder: Path) -> None:
    """Stops the strays of `folder` (`stop_processes` with nothing recorded); kept for rows that call it."""
    stop_processes(folder)


def channel_state() -> List[Optional[float]]:
    """The modification times of the channels' data folders (None when absent), to see that no row touched them."""
    return [root.stat().st_mtime if root.exists() else None for root in CHANNEL_ROOTS]


def domain() -> str:
    return f"gui/{os.getuid()}"


def bootout(label: str) -> None:
    run(["/bin/launchctl", "bootout", f"{domain()}/{label}"], check=False)


def loaded_labels() -> List[str]:
    """The labels of every job launchd runs in the user's domain (`launchctl list`)."""
    lines = run(["/bin/launchctl", "list"], check=False).stdout.splitlines()
    return [line.split("\t")[-1].strip() for line in lines[1:] if line.strip()]


def sweep_orphan_agents(own: int) -> List[str]:
    """Boots out, by its launchd label only, the agent job of every other instance whose lock no live runner holds (a
    runner that ended without its clean-up, or an older runner's `--keep`), and returns the labels it booted out. Only a
    label that is exactly an instance's agent label (`INSTANCE_LABEL`, `app.fabric.acceptance.<n>.agent`) is ever
    touched, never another job and never the owner's `app.fabric.mac` ones; no process is signalled by this runner
    (launchd ends the job's process); an instance whose lock is held is left alone. A runner on a folder of its own (a
    test's: `SCRATCH` moved away from `RUNNERS_SCRATCH`) sweeps nothing: its locks say nothing of this Mac's runners, while
    the labels are the Mac's, so it could boot out a live runner's job."""
    if SCRATCH != RUNNERS_SCRATCH:
        return []
    booted: List[str] = []
    for label in loaded_labels():
        if not INSTANCE_LABEL.fullmatch(label):
            continue
        number = int(label.split(".")[3])
        if number == own or not 1 <= number <= MAX_INSTANCE:
            continue
        fd = os.open(SCRATCH / f"{number}.lock", os.O_RDWR | os.O_CREAT, 0o644)
        try:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            try:
                bootout(label)
                booted.append(label)
            finally:
                fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)
    return booted


def job(label: str) -> Optional[Dict[str, str]]:
    """launchd's view of `label`: its state and pid, or None when launchd does not know it."""
    result = run(["/bin/launchctl", "print", f"{domain()}/{label}"], check=False)
    if result.returncode != 0:
        return None
    found: Dict[str, str] = {}
    for line in result.stdout.splitlines():
        key, sep, value = line.strip().partition(" = ")
        if sep and key in ("state", "pid", "program", "last exit code") and key not in found:
            found[key] = value
    return found


# The environment variable that names the instance's launchd runner socket to a test copy (`LaunchdRunner`).
LAUNCHD_VARIABLE = "FABRIC_SUITE_LAUNCHD"
# The status a request the runner refuses gets: not one `launchctl` uses for these commands.
LAUNCHD_REFUSED = 125
# The longest request line the runner reads.
LAUNCHD_REQUEST_LIMIT = 1 << 16
# `getsockopt(SOL_LOCAL, LOCAL_PEERPID)`: the pid of the process at the other end of a Unix socket.
SOL_LOCAL = 0
LOCAL_PEERPID = 0x002


class LaunchdRunner:
    """Runs the `launchctl` commands of an instance's test copies for them, so the agent job belongs to this runner.

    macOS ties a launchd job to the process whose coalition loaded it: when a test copy loaded its own agent job, quit,
    and the agent ran on for about 30 s, macOS recorded the copy as an app running in the background and presented its
    "App Running in Background" alert the first time for each path. A copy started by `Row.launch` gets this socket in
    FABRIC_SUITE_LAUNCHD and asks here instead (`LaunchctlRunner` in the app); its job then belongs to the runner's
    coalition, and a copy's quit never makes it an app with background activity. The app still decides when to load and
    remove its agent; only who executes the command changes.

    The socket is `<instance folder>/launchd/socket`, its folder mode 700 and the socket mode 600 before it listens. A
    request is one JSON line, `{"command": "bootstrap" | "bootout" | "print", "label": ..., "plist": ...}`, and the answer
    `{"status": <launchctl's exit status>}`. Only these are accepted, and anything else is answered LAUNCHD_REFUSED,
    printed and kept in `refused`: a peer whose executable is neither inside the instance folder nor inside the
    notification identity's one fixed bundle (`NOTIFY_BUNDLE`, which a notification row runs); a label other than the
    instance's; for bootstrap, a job file that is not `<label>.plist` inside the instance folder, whose Label is not the
    instance's, whose program is in neither of those places, or that names a Mach service other than those of the
    instance's two identities (`app.fabric.mac.acceptance.<n>.mcp`, `<NOTIFYING>.mcp`). `launchctl` runs with argument
    lists made here from fixed parts (`gui/<uid>`, the instance's label, the checked file's resolved path), never with
    a string of the request."""

    def __init__(self, instance: "Instance"):
        self.instance = instance
        self.folder = instance.folder / "launchd"
        self.socket = self.folder / "socket"
        self.refused: List[str] = []
        # Every request answered: (time, command, status), for a row's evidence.
        self.history: List[Tuple[float, str, int]] = []
        self.lock = threading.Lock()
        self.listener: Optional[Any] = None
        self.thread: Optional[threading.Thread] = None

    def start(self) -> "LaunchdRunner":
        self.folder.mkdir(parents=True, exist_ok=True)
        os.chmod(self.folder, 0o700)
        if self.socket.is_socket():
            self.socket.unlink()
        listener = unix_sockets.socket(unix_sockets.AF_UNIX, unix_sockets.SOCK_STREAM)
        listener.bind(str(self.socket))
        os.chmod(self.socket, 0o600)
        listener.listen(16)
        self.listener = listener
        self.thread = threading.Thread(target=self._accept, daemon=True)
        self.thread.start()
        return self

    def stop(self) -> None:
        if self.listener is not None:
            self.listener.close()
            self.listener = None
        self.socket.unlink(missing_ok=True)

    def _accept(self) -> None:
        while self.listener is not None:
            try:
                connection, _ = self.listener.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(connection,), daemon=True).start()

    def _serve(self, connection: Any) -> None:
        with connection:
            connection.settimeout(30)
            try:
                peer = int.from_bytes(connection.getsockopt(SOL_LOCAL, LOCAL_PEERPID, 4), "little")
                line = b""
                while b"\n" not in line and len(line) <= LAUNCHD_REQUEST_LIMIT:
                    chunk = connection.recv(4096)
                    if not chunk:
                        break
                    line += chunk
                status = self.answer(line.split(b"\n", 1)[0], peer)
                connection.sendall(json.dumps({"status": status}).encode() + b"\n")
            except OSError:
                return

    def answer(self, line: bytes, peer: int) -> int:
        """The status for the request `line` from the process `peer`: launchctl's, or LAUNCHD_REFUSED."""
        try:
            request = json.loads(line)
        except (ValueError, UnicodeDecodeError):
            request = None
        command = request.get("command") if isinstance(request, dict) else None
        problem = self.problem(request, peer)
        if problem:
            message = f"the launchd runner of instance {self.instance.number} refused {str(command)[:20]!r}: {problem}"
            print(f"  !! {message}", flush=True)
            with self.lock:
                self.refused.append(message)
            return LAUNCHD_REFUSED
        label = self.instance.label
        if command == "bootstrap":
            arguments = ["bootstrap", domain(), os.path.realpath(request["plist"])]
        elif command == "bootout":
            arguments = ["bootout", f"{domain()}/{label}"]
        else:
            arguments = ["print", f"{domain()}/{label}"]
        status = run(["/bin/launchctl", *arguments], check=False, timeout=60).returncode
        with self.lock:
            self.history.append((time.monotonic(), command, status))
        return status

    def problem(self, request: Any, peer: int) -> str:
        """Why `request` from `peer` is refused, or ""."""
        prefix = os.path.realpath(self.instance.folder) + "/"
        # A notification row runs the test identity's one fixed bundle, outside every instance folder.
        places = (prefix, os.path.realpath(NOTIFY_BUNDLE) + "/")
        if not valid_pid(peer) or not executable(peer).startswith(places):
            return f"the asking process {peer} does not run from the instance folder ({executable(peer) or '?'})"
        if not isinstance(request, dict) or request.get("command") not in ("bootstrap", "bootout", "print"):
            return "not a bootstrap, bootout or print request"
        if request.get("label") != self.instance.label:
            return f"the label {str(request.get('label'))[:200]!r} is not the instance's {self.instance.label}"
        if request["command"] != "bootstrap":
            return ""
        plist = request.get("plist")
        if not isinstance(plist, str) or not plist.startswith("/"):
            return "no absolute job file"
        resolved = os.path.realpath(plist)
        if not resolved.startswith(prefix) or os.path.basename(resolved) != f"{self.instance.label}.plist" \
                or not os.path.isfile(resolved):
            return f"the job file {plist[:300]!r} is not {self.instance.label}.plist inside the instance folder"
        try:
            with open(resolved, "rb") as handle:
                values = plistlib.load(handle)
        except (OSError, plistlib.InvalidFileException, ValueError):
            return "the job file is not a property list"
        programs = [values.get("Program")] + list(values.get("ProgramArguments") or [])[:1]
        if values.get("Label") != self.instance.label:
            return f"the job file's Label {str(values.get('Label'))[:200]!r} is not the instance's"
        if not any(programs) or any(p is not None and (not isinstance(p, str) or not os.path.realpath(p).startswith(places))
                                    for p in programs):
            return "the job's program is not inside the instance folder or the notification identity's bundle"
        services = set((values.get("MachServices") or {}).keys())
        if services - {f"{parallel_identity(self.instance)}.mcp", f"{NOTIFYING}.mcp"}:
            return f"the job names Mach services {sorted(services)} other than those of the instance's identities"
        return ""


# The environment variable a test sets for the guard to mark each look ("look") and the start of bootout ("gone").
GUARD_LOOKS_VARIABLE = "FABRIC_GUARD_LOOKS"
GUARD_SCRIPT = Path(__file__).resolve().with_name("instance_guard.py")


class InstanceGuard:
    """Boots out the instance's agent job when this runner ends without its clean-up (SIGKILL, a crash), so the job
    never outlives the run: a job left running is the one way a run can still make macOS present its
    background-activity notice, for the runner's own host app if that app then quits.

    `start` runs the guard in its own session. The guard takes the instance lock when the runner releases it and
    keeps it until launchd confirms the job is gone or the guard reports a failure. `stop` and the next runner's
    `acquire` replace the token, so an old guard leaves an instance that was released normally or taken again alone.
    """

    def __init__(self, instance: "Instance"):
        self.label = instance.label
        self.token_file = SCRATCH / f"{instance.number}.guard"
        self.token = secrets.token_hex(8)
        self.process: Optional[subprocess.Popen] = None

    def start(self) -> "InstanceGuard":
        if not INSTANCE_LABEL.fullmatch(self.label):
            raise SetupError(f"refusing to guard {self.label!r}: not an instance's agent label")
        self.token_file.write_text(self.token)
        self.process = subprocess.Popen(["/usr/bin/python3", "-I", "-B", str(GUARD_SCRIPT), self.label,
                                         str(self.token_file), self.token, os.environ.get(GUARD_LOOKS_VARIABLE, "")],
                                        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, start_new_session=True)
        return self

    def stop(self) -> None:
        """Replaces the token, so the guard exits without acting at its next look."""
        try:
            if self.token_file.read_text() == self.token:
                self.token_file.write_text("released")
        except OSError:
            pass


def install_stop_signals() -> None:
    """Makes SIGTERM (the machine limiter's end of a job at its time limit or on cancel) and SIGHUP end the runner as
    Ctrl-C does: `KeyboardInterrupt`, whose handling runs the row's clean-up and releases the instance. Once one of
    them arrived, SIGTERM, SIGHUP and SIGINT are ignored, so a second one does not cut the clean-up short."""

    def stop(number: int, _frame: Any) -> None:
        for name in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(name, signal.SIG_IGN)
        raise KeyboardInterrupt(f"signal {number}")

    for name in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(name, stop)


# MARK: Bundles


def job_label(label: str) -> str:
    """A limiter job's label, after the prefix FABRIC_ACCEPTANCE_LABEL names ("OWNER rows": the label the machine's
    owner lane gives a place, 2026-11-18), or as it is."""
    prefix = os.environ.get("FABRIC_ACCEPTANCE_LABEL", "").strip()
    return f"{prefix} {label}" if prefix else label


def queue(arguments: List[str], label: str) -> None:
    """Runs a build through the machine limiter and waits for it."""
    q = ["/usr/bin/python3", str(QUEUE)]
    group = str(REPO / ".build" / "b")
    # The lead's build of the shared app sets FABRIC_ACCEPTANCE_PRIORITY, so it does not wait behind every helper's.
    priority = os.environ.get("FABRIC_ACCEPTANCE_PRIORITY", "1")
    submitted = run(q + ["submit", "--class", "build", "--label", job_label(label), "--priority", priority, "--cwd", str(REPO),
                         "--group", group, "--"] + arguments, timeout=60)
    job_id = submitted.stdout.strip().splitlines()[-1].split()[0]
    print(f"  queued build {job_id}", flush=True)
    while True:
        waited = run(q + ["wait", "--max", "540", job_id], check=False, timeout=600)
        if waited.returncode != 3:
            break
    status = run(q + ["status", job_id], check=False).stdout
    if "exit=0" not in status:
        tail = run(q + ["log", job_id, "--tail", "40"], check=False).stdout
        raise SetupError(f"build {job_id} failed: {status.strip()}\n{tail}")


def parallel_identity(instance: "Instance") -> str:
    return f"{PARALLEL_PREFIX}{instance.number}"


# The folder of an instance's copies of the app, one per identity: `<instance folder>/apps/<identifier>/Fabric.app`.
APPS = "apps"


def app_folder(instance: "Instance", identity: str) -> Path:
    """Where every row of `instance` runs its copy under `identity`: one path per instance and identity, the same for
    each row and run. macOS presents its background-activity notice ("App Running in Background") once for each app path
    it records, and it records a path when the app quits while a launchd job the app loaded keeps running for about
    30 s (`BackgroundWatch`), so a path per row would make every new row and instance pair able to show it once more."""
    return instance.folder / APPS / identity


CONFIGURATIONS = ("debug", "release")
# The identifier the shared gui-suite bundle is assembled under: never the authorised one, so the bundle every copy is
# made from can never register the owner's login item, data folder or notification settings if something starts it.
SHARED = f"{PARALLEL_PREFIX}shared"


def shared_identity_plist() -> Path:
    """Packaging/Identity.plist with the tests channel's bundle identifier replaced by `SHARED`, for `bundle.sh
    --identity-plist`: the build still compiles the tests channel, signs with the same identity and keeps the display
    name, but the assembled bundle and its agent plist name `SHARED`."""
    with open(REPO / "Packaging" / "Identity.plist", "rb") as handle:
        values = plistlib.load(handle)
    values["Bundles"]["tests"]["BundleIdentifier"] = SHARED
    WORK.mkdir(parents=True, exist_ok=True)
    path = WORK / "shared-identity.plist"
    with open(path, "wb") as handle:
        plistlib.dump(values, handle, fmt=plistlib.FMT_XML)
    return path


def permission_step(permission: Dict[str, Any]) -> str:
    """What the owner's permission command does with a reading (`Row.notification_permission`): "given" when the test
    identity may post; "ask" while macOS has not had an answer (undecided, or provisional, whose request shows the
    prompt); "settings" when an answer or a setting refuses it (denied, or alerts switched off), which only System
    Settings can change, so asking again would show nothing; "unknown" when the self-test reported no reading."""
    status = permission.get("status")
    if permission_given(permission):
        return "given"
    if status in ("notDetermined", "provisional"):
        return "ask"
    if status in ("denied", "authorized", "ephemeral"):
        return "settings"
    return "unknown"


def supports_permission_self_tests(bundle: Path) -> bool:
    """Whether `bundle`'s executable has the permission self-tests. One built before them ignores `--self-test
    notification-permission` and would start its interface instead, so the permission commands refuse it."""
    executable = bundle / "Contents" / "MacOS" / "Fabric"
    try:
        with open(executable, "rb") as handle, mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as content:
            return content.find(PERMISSION_SELF_TEST_MARK) >= 0
    except (OSError, ValueError):
        return False


SOURCE_RECORD = "source.json"


def source_state() -> Dict[str, Any]:
    """The checkout the shared bundle is assembled from, read before the build: its commit and whether the app's sources
    (Sources, Package.swift) differ from it."""
    commit = run(["/usr/bin/git", "-C", str(REPO), "rev-parse", "HEAD"], check=False).stdout.strip()
    changed = run(["/usr/bin/git", "-C", str(REPO), "status", "--porcelain", "--", "Sources", "Package.swift"],
                  check=False).stdout.strip()
    return {"commit": commit or "unknown", "uncommitted": bool(changed)}


def built_from(copy: Path) -> str:
    """The commit a test copy was assembled from, as `build_shared` recorded it beside the shared debug bundle, for a
    row's evidence; says so when the record is missing or belongs to another build (a release copy's included)."""
    record = WORK / "bundle" / SOURCE_RECORD
    try:
        source = json.loads(record.read_text())
    except (OSError, ValueError):
        return "an unknown commit (the shared bundle was assembled before the runner recorded its source)"
    if source.get("buildID") != plist_value(copy, "FabricBuildID"):
        return "an unknown commit (the recorded source belongs to another build of the shared bundle)"
    return f"commit {source['commit']}" + (" with uncommitted changes to the app's sources" if source.get("uncommitted") else "")


def build_shared(skip_build: bool, configuration: str = "debug") -> Path:
    """The gui-suite bundle of this folder, assembled under `SHARED` unless `skip_build` and it exists."""
    if configuration not in CONFIGURATIONS:
        raise SetupError(f"configuration must be one of {', '.join(CONFIGURATIONS)}, not {configuration!r}")
    suffix = "" if configuration == "debug" else f"-{configuration}"
    output = WORK / f"bundle{suffix}"
    shared = output / "Fabric.app"
    if not skip_build or not shared.exists():
        source = source_state()
        queue([str(REPO / "scripts" / "bundle.sh"), "assemble", "--suite", "gui", "--configuration", configuration,
               "--identity-plist", str(shared_identity_plist()), "--scratch-path", str(REPO / ".build" / "b"),
               "--output", str(output)], f"acceptance-bundle{suffix}")
        (output / SOURCE_RECORD).write_text(json.dumps(dict(source, buildID=plist_value(shared, "FabricBuildID"))) + "\n")
    if plist_value(shared, "FabricTestSuite") != SUITE:
        raise SetupError(f"{shared} was not assembled with --suite {SUITE}; refusing it")
    if plist_value(shared, "CFBundleIdentifier") != SHARED:
        raise SetupError(f"{shared} is not under {SHARED}; assemble it again without --no-build")
    compiled = plist_value(shared, BUILD_CHANNEL_KEY)
    if compiled != TESTS_CHANNEL:
        found = f"its Info.plist has no {BUILD_CHANNEL_KEY}" if compiled is None else f"{BUILD_CHANNEL_KEY} is {compiled!r}"
        raise SetupError(f"{shared} was not compiled as the tests channel ({found}): it was assembled by an older "
                         "checkout and would log under the owner's subsystem app.fabric.mac.dev; run again without "
                         "--no-build to assemble it from this checkout")
    return shared


def prepare_notify_identity(skip_build: bool, configuration: str = "debug") -> Path:
    """Assembles the shared bundle (unless `skip_build`) and installs it as the test identity's fixed bundle, under the
    notification turn. Launches nothing and asks nothing: what is left for the owner's command is the question."""
    shared = build_shared(skip_build, configuration)
    if not supports_permission_self_tests(shared):
        raise SetupError(f"{shared} has no permission self-tests; it was built from an older checkout")
    with NotificationLock():
        bundle = install_notify_identity(shared)
    if not supports_permission_self_tests(bundle):
        raise SetupError(f"{bundle} has no permission self-tests after the install")
    return bundle


def permission_given(permission: Dict[str, Any]) -> bool:
    """Whether a reading of the notification permission (`Row.notification_permission`) lets the test identity post:
    authorised with alerts on. Provisional, denied, undecided or alerts off is not given."""
    return permission.get("status") == "authorized" and permission.get("alerts") == "enabled"


def build_bundles(skip_build: bool, instance: "Instance", configuration: str = "debug",
                  notifying: bool = True) -> Dict[str, Path]:
    """The gui-suite bundle of this folder, assembled under `SHARED`, its copy under the instance's own identity and,
    when `notifying`, its copy under the notification test identity (made only for a run that has a notification row).
    `configuration` is the SwiftPM configuration; a release build keeps its own folders beside the debug one's."""
    shared = build_shared(skip_build, configuration)
    suffix = "" if configuration == "debug" else f"-{configuration}"
    build_id = plist_value(shared, "FabricBuildID")
    bundles: Dict[str, Path] = {}
    identity = parallel_identity(instance)
    copy = WORK / f"bundle{suffix}-{identity}" / "Fabric.app"
    if not copy.exists() or plist_value(copy, "FabricBuildID") != build_id:
        derive_identity(shared, copy, identity)
    bundles[identity] = copy
    if notifying:
        # Not a copy: the shared app a notification row installs at the test identity's fixed path, in place, once it
        # holds the notification turn (`install_notify_identity`).
        bundles[NOTIFYING] = shared
    return bundles


def clear_defaults(identity: str) -> None:
    """Deletes the user defaults of a test copy's identity, so each row starts from clean settings: a copy keeps them
    under its bundle identifier, not in its data root, so without this a row inherits what earlier rows and runs on the
    same identity left (Settings reopening on the last pane chosen, `FabricSettingsRow`). Only an instance identity
    (`app.fabric.mac.acceptance.<n>`) or the notification test identity: the owner's identities are refused by name, and
    so is every other domain. The notification permission is no default: Notification Center keeps it in a store of its
    own, which this never touches; the only commands are `defaults delete` and `defaults read` of that one domain."""
    if identity in OWNER_IDENTITIES:
        raise SetupError(f"refusing to clear the user defaults of the owner's identity {identity}")
    if identity != NOTIFYING and not re.fullmatch(re.escape(PARALLEL_PREFIX) + r"[0-9]+", identity):
        raise SetupError(f"refusing to clear the user defaults of {identity}: not a test copy's identity")
    run(["/usr/bin/defaults", "delete", identity], check=False)
    left = run(["/usr/bin/defaults", "read", identity], check=False)
    # A domain just deleted can still read as an empty dictionary, "{ }".
    if left.returncode == 0 and "".join(left.stdout.split()) not in ("", "{}"):
        raise SetupError(f"the user defaults of {identity} are still there after the delete: {left.stdout.strip()[:200]}")


def install_notify_identity(source: Path) -> Path:
    """The test identity's bundle at its one fixed path, its contents replaced in place from `source` when `source` is
    another build: signed under `NOTIFYING`, shown as `NOTIFY_NAME`, never unregistered and never deleted, so macOS keeps
    one app and its notification permission. Compiled as the tests channel like every copy (`source` is the shared app,
    which `build_shared` admits only so), so it logs under `SUBSYSTEM`; a bundle at the path that is not (one an older
    runner installed, compiled as the development channel) is replaced in place like another build, which keeps the
    identifier, the name, the path and so the permission. Called only while the notification turn is held."""
    target = NOTIFY_BUNDLE
    if target.exists() and plist_value(target, "FabricBuildID") == plist_value(source, "FabricBuildID") \
            and plist_value(target, "CFBundleIdentifier") == NOTIFYING \
            and plist_value(target, BUILD_CHANNEL_KEY) == TESTS_CHANNEL:
        return target
    if not supports_permission_self_tests(source):
        # A checkout that took develop's runner folder but not its app would put an app without the permission
        # self-tests at the fixed path: every notification row and the owner's step would then fail on it.
        raise SetupError(f"{source} has no permission self-tests (its checkout predates them): merge develop before "
                         f"running a notification row; {target} was left as it is")
    if plist_value(source, BUILD_CHANNEL_KEY) != TESTS_CHANNEL:
        raise SetupError(f"{source} was not compiled as the tests channel (it has no {BUILD_CHANNEL_KEY} "
                         f"{TESTS_CHANNEL!r}); {target} was left as it is")
    staging = target.parent / ".staging" / target.name
    derive_identity(source, staging, NOTIFYING, display_name=NOTIFY_NAME)
    if target.exists():
        old = target / ".replaced-Contents"
        shutil.rmtree(old, ignore_errors=True)
        os.rename(target / "Contents", old)
        os.rename(staging / "Contents", target / "Contents")
        shutil.rmtree(old, ignore_errors=True)
    else:
        os.rename(staging, target)
    shutil.rmtree(staging.parent, ignore_errors=True)
    run([LSREGISTER, "-f", str(target)], check=False)
    return target


def plist_value(app: Path, key: str) -> Any:
    with open(app / "Contents" / "Info.plist", "rb") as handle:
        return plistlib.load(handle).get(key)


def derive_identity(source: Path, target: Path, identifier: str, display_name: Optional[str] = None) -> None:
    """A copy of `source` under `identifier` (shown as `display_name` when given), its agent plist renamed and the copy
    signed again by bundle.sh. Never under one of the owner's identities. A copy bundle.sh refuses to sign or verify is
    removed with its folder, so no later run takes it for a copy of this build."""
    if identifier in OWNER_IDENTITIES:
        raise SetupError(f"refusing to make a bundle under the owner's identity {identifier}")
    if target.parent.exists():
        shutil.rmtree(target.parent)
    target.parent.mkdir(parents=True)
    run(["/bin/cp", "-cR", str(source), str(target)])
    info = target / "Contents" / "Info.plist"
    with open(info, "rb") as handle:
        values = plistlib.load(handle)
    old = values["CFBundleIdentifier"]
    values["CFBundleIdentifier"] = identifier
    if display_name:
        values["CFBundleDisplayName"] = display_name
    for entry in values.get("CFBundleURLTypes", []):
        entry["CFBundleURLSchemes"] = [identifier if s == old else s for s in entry.get("CFBundleURLSchemes", [])]
    with open(info, "wb") as handle:
        plistlib.dump(values, handle, fmt=plistlib.FMT_XML)
    agents = target / "Contents" / "Library" / "LaunchAgents"
    os.rename(agents / f"{old}.agent.plist", agents / f"{identifier}.agent.plist")
    run(["/usr/bin/plutil", "-replace", "Label", "-string", f"{identifier}.agent", str(agents / f"{identifier}.agent.plist")])
    run(["/usr/bin/plutil", "-replace", "AssociatedBundleIdentifiers", "-json", json.dumps([identifier]),
         str(agents / f"{identifier}.agent.plist")])
    run(["/usr/bin/plutil", "-replace", "MachServices", "-json", json.dumps({f"{identifier}.mcp": True}),
         str(agents / f"{identifier}.agent.plist")])
    try:
        run([str(REPO / "scripts" / "bundle.sh"), "sign", str(target)], timeout=300)
    except (SetupError, subprocess.TimeoutExpired):
        shutil.rmtree(target.parent, ignore_errors=True)
        raise


def driver_fresh() -> bool:
    return AXDRIVE.exists() and AXDRIVE.stat().st_mtime >= AXDRIVE_SOURCE.stat().st_mtime


def build_driver() -> None:
    """Compiles the driver when its source is newer than the binary. Runs of one checkout start at the same moment: one
    compiles under a lock file beside the binary while the others wait for it, and the binary appears only whole, by a
    rename of the compiler's output, so no run ever executes a half-written file."""
    if driver_fresh():
        return
    AXDRIVE.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(AXDRIVE.parent / "axdrive.build.lock", os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if driver_fresh():
            return
        partial = AXDRIVE.parent / f".axdrive.{os.getpid()}.partial"
        try:
            run(["/usr/bin/xcrun", "swiftc", "-O", "-swift-version", "5", "-o", str(partial), str(AXDRIVE_SOURCE)], timeout=300)
            os.replace(partial, AXDRIVE)
        finally:
            partial.unlink(missing_ok=True)
    finally:
        os.close(fd)


# MARK: The driver process


class DriverServer:
    """The runner's one outside driver process (`axdrive serve`), started at the first driver call and ended when the
    instance is released: calls go to it as lines on its standard input, answers come back in order. macOS checks a
    process's Accessibility trust when it starts, and a freshly started driver process was now and then refused for a
    moment (kAXErrorAPIDisabled, which read as "no windows" or "no menu bar"); one process per run is checked once,
    and saves a process start per call. FABRIC_DRIVER_SPAWN=1 starts a process per call as before.

    The runner ends the server only through the Popen it holds: by closing its standard input, or with `kill()` when a
    call outlasts its timeout (a call that hangs, as a process per call was killed before). A server that ended is
    started again at the next call."""

    def __init__(self) -> None:
        self.process: Optional[subprocess.Popen] = None
        self.lock = threading.Lock()

    def call(self, argv: List[str], overrides: Dict[str, str], timeout: float) -> subprocess.CompletedProcess:
        with self.lock:
            if self.process is not None and self.process.poll() is not None:
                self.end(self.process)
                self.process = None
            if self.process is None:
                self.process = self.start()
            process = self.process
            try:
                result = self.exchange(process, argv, overrides, timeout)
            except subprocess.TimeoutExpired:
                self.end(process)
                self.process = None
                raise
            if result.returncode == 70:
                self.end(process)
                self.process = None
            elif result.returncode == 5 and f"AXError {AX_API_DISABLED}" in result.stderr:
                # macOS refused this process Accessibility, and a refusal can stay with a process for its life: end it, so
                # the runner's next try (it asks again on status 5) goes to a process of its own.
                self.end(process)
                self.process = None
            return result

    def start(self) -> subprocess.Popen:
        """A driver process that macOS trusts for Accessibility: one that answers "trusted" with no is ended and another
        started, up to DRIVER_STARTS times (at 8 rows at once a process was refused at its start and stayed refused).
        The last one is kept whatever it answers, so a shell that may not use Accessibility is told so."""
        process: Optional[subprocess.Popen] = None
        for attempt in range(DRIVER_STARTS):
            if process is not None:
                self.end(process)
                time.sleep(0.5)
            process = subprocess.Popen([str(AXDRIVE), "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, text=True, bufsize=1)
            try:
                answer = self.exchange(process, ["trusted"], {}, 30)
            except subprocess.TimeoutExpired:
                continue
            if answer.returncode == 0 and answer.stdout.strip() == "yes":
                return process
        assert process is not None
        if process.poll() is not None:
            self.end(process)
            process = subprocess.Popen([str(AXDRIVE), "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, text=True, bufsize=1)
        return process

    @staticmethod
    def exchange(process: subprocess.Popen, argv: List[str], overrides: Dict[str, str],
                 timeout: float) -> subprocess.CompletedProcess:
        """Sends one request to `process` and reads its answer; status 70 when the process is gone. A call that outlasts
        `timeout` raises subprocess.TimeoutExpired."""
        assert process.stdin is not None and process.stdout is not None
        try:
            process.stdin.write(json.dumps({"argv": argv, "env": overrides}) + "\n")
            process.stdin.flush()
        except (BrokenPipeError, OSError):
            return subprocess.CompletedProcess(argv, 70, "", f"the driver process ended before {argv[0]}")
        ready, _, _ = select.select([process.stdout], [], [], timeout)
        if not ready:
            raise subprocess.TimeoutExpired(["axdrive", *argv], timeout)
        line = process.stdout.readline()
        if not line:
            return subprocess.CompletedProcess(argv, 70, "", f"the driver process ended during {argv[0]}")
        answer = json.loads(line)
        return subprocess.CompletedProcess(argv, int(answer["status"]), answer.get("out", ""), answer.get("err", ""))

    @staticmethod
    def end(process: subprocess.Popen) -> None:
        """Ends `process` through its Popen: its input closed, then kill() if it has not ended within 5 s; its pipes are
        closed."""
        try:
            if process.stdin is not None:
                process.stdin.close()
            process.wait(5)
        except (OSError, subprocess.TimeoutExpired):
            process.kill()
            process.wait(10)
        if process.stdout is not None:
            process.stdout.close()

    def stop(self) -> None:
        with self.lock:
            process, self.process = self.process, None
        if process is not None:
            self.end(process)


# How many driver processes a start tries before it keeps one that macOS does not trust (`DriverServer.start`).
DRIVER_STARTS = 5
# kAXErrorAPIDisabled: macOS refused the process Accessibility.
AX_API_DISABLED = -25211

DRIVER = DriverServer()
atexit.register(DRIVER.stop)


def drive(argv: List[str], overrides: Optional[Dict[str, str]] = None, timeout: float = 60,
          check: bool = False) -> subprocess.CompletedProcess:
    """Runs the outside driver's command `argv` (`axdrive <argv>`) with the settings `overrides` added to its
    environment: on the runner's driver process (`DriverServer`), or on a process of its own with FABRIC_DRIVER_SPAWN=1.
    `check`: a status other than 0 raises SetupError, as `run` does."""
    if os.environ.get("FABRIC_DRIVER_SPAWN") == "1":
        result = run([str(AXDRIVE), *argv], check=False, timeout=timeout,
                     env=dict(os.environ, **overrides) if overrides else None)
    else:
        result = DRIVER.call(argv, dict(overrides or {}), timeout)
    if check and result.returncode != 0:
        raise SetupError(f"axdrive {' '.join(argv)} exited {result.returncode}: {result.stderr.strip()[-800:]}")
    return result


def windows() -> List[Dict[str, Any]]:
    """Every on-screen window with its owner's pid and name, layer, bounds and the owner's window titles. A browser
    window or sheet another process draws for the app: diff this list around the action that opens it, then drive the
    owner with `App(row, pid)` like the app itself."""
    return [json.loads(line) for line in drive(["windows"], check=True).stdout.splitlines() if line.startswith("{")]


# The process that draws macOS's "<app> quit unexpectedly" window, and how long a crashed row looks for a new one.
PROBLEM_REPORTER = "Problem Reporter"
PROBLEM_REPORTER_WAIT = 10.0


def problem_reporter_windows() -> List[Dict[str, Any]]:
    """The on-screen windows of macOS's Problem Reporter, by owner name (`axdrive windows`: CGWindowListCopyWindowInfo
    and the owner's Accessibility titles; nothing is captured), or none when the windows cannot be read now."""
    try:
        return [window for window in windows() if window.get("owner") == PROBLEM_REPORTER]
    except (SetupError, subprocess.SubprocessError, OSError, ValueError):
        return []


def new_problem_reporter_windows(before: List[Dict[str, Any]], wait: float) -> List[Dict[str, Any]]:
    """The Problem Reporter windows on screen that were not in `before`, looked for over `wait` seconds (macOS opens the
    window a few seconds after the crash report is written)."""
    known = {window.get("number") for window in before}
    deadline = time.monotonic() + wait
    while True:
        appeared = [window for window in problem_reporter_windows() if window.get("number") not in known]
        if appeared or time.monotonic() >= deadline:
            return appeared
        time.sleep(0.5)


def screen_locked() -> bool:
    """Whether the login session's screen is locked (CGSSessionScreenIsLocked)."""
    return drive(["locked"], check=True).stdout.strip() == "yes"


def check_accessibility() -> None:
    if drive(["trusted"], check=True).stdout.strip() != "yes":
        raise SetupError("this shell may not use Accessibility; run the runner from a terminal the owner granted "
                         "Accessibility (System Settings > Privacy & Security > Accessibility); nothing was prompted")


# MARK: Server


class Server:
    """A tuwunel of the row's own, on the instance's ports, with a fresh database. `stop()` then `start()` restarts it
    on the same database (a row's retry part), its log continued; `restart(changes)` does the same with changed
    configuration; a `start()` while it still runs first ends the process this object started, through its own Popen,
    so two servers never share one database. `log_text()` is the server's own log."""

    # The file the server writes its log to, in its folder.
    LOG = "tuwunel.log"

    def __init__(self, folder: Path, port: int, extra_config: Sequence[str] = ()):
        self.folder = folder
        self.port = port
        self.extra_config = list(extra_config)
        self.url = f"http://127.0.0.1:{port}"
        self.process: Optional[subprocess.Popen] = None
        self.users: Dict[str, matrix.User] = {}
        # Whether this server has started once: a later start is a restart on the same database.
        self.started = False

    def start(self) -> "Server":
        if self.process is not None and self.process.poll() is None:
            self.stop()
        restart = self.started
        self.folder.mkdir(parents=True, exist_ok=True)
        config = self.folder / "tuwunel.toml"
        settings = [
            'server_name = "localhost"', f'database_path = "{self.folder / "db"}"',
            'address = ["127.0.0.1"]', f"port = {self.port}", "allow_registration = true",
            f'registration_token = "{REGISTRATION_TOKEN}"', "allow_federation = false", "allow_encryption = true",
            "allow_guest_registration = true", "grant_admin_to_first_user = false", "create_admin_room = false",
            "admin_room_notices = false", "startup_netburst = false", "media_startup_check = false",
            "rocksdb_direct_io = false", "argon2_m_cost = 8", "argon2_t_cost = 1", "db_pool_workers = 4",
            "db_pool_max_workers = 8", "rocksdb_parallelism_threads = 2", "trusted_servers = []", 'log = "warn"',
            "log_colors = false", "client_sync_timeout_min = 0",
        ]
        config.write_text("\n".join(["[global]"] + merged_settings(settings, self.extra_config, self.SEPARATOR)) + "\n")
        # The server writes its own copy of the log's descriptor; the runner's is closed once it started.
        with open(self.folder / "tuwunel.log", "a" if restart else "w") as log:
            self.process = subprocess.Popen([str(TUWUNEL), "-c", str(config)], stdout=log, stderr=subprocess.STDOUT,
                                            stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            matrix.wait_until_up(self.url, 30)
            self.answered_by_own_process("tuwunel")
        except TimeoutError:
            self.stop()
            raise SetupError(f"tuwunel did not start on port {self.port}; see {self.folder / 'tuwunel.log'}") from None
        self.started = True
        return self

    def answered_by_own_process(self, name: str) -> None:
        """Refuses a start whose port is answered by another process than the one this object started: a server an
        earlier run left on the port, which the row would otherwise talk to. Synapse binds its port seconds after it
        starts, so the process being alive is not enough: the port's listener must be it. The other server is left to
        the runner's guard (`stop_processes`), never ended here."""
        alive = self.process is not None and self.process.poll() is None
        listening = listens(self.process.pid, self.port) if alive and self.process is not None else False
        if not alive or listening is False:
            state = "exited" if not alive else f"pid {self.process.pid}, not listening there"
            self.stop()
            raise SetupError(f"{name} on port {self.port} ({state}) is not what answers there: another process holds the "
                             f"port; see {self.folder}")

    def restart(self, changes: Sequence[str]) -> "Server":
        """Restarts the server on its own state (database, media, secrets, log continued) with `changes` to its
        configuration, each a line in the server's own words that replaces the line of the same key or adds one:
        tuwunel's `key = value` of `[global]` (`access_token_ttl = 40`), Synapse's top-level `key: value` in YAML
        (`refresh_token_lifetime: 2s`; a nested value in flow style, `presence: {"enabled": false}`). The changes stay
        for later restarts. The app keeps running and reconnects."""
        self.extra_config = merged_settings(self.extra_config, changes, self.SEPARATOR)
        self.stop()
        return self.start()

    def log_text(self) -> str:
        """The server's own log as text, all of it since its first start ("" before it wrote one)."""
        path = self.folder / self.LOG
        return path.read_text(errors="replace") if path.exists() else ""

    # What separates a configuration line's key from its value.
    SEPARATOR = "="

    def register(self, localpart: str) -> matrix.User:
        user = matrix.register(self.url, localpart, "pw-" + secrets.token_hex(8), REGISTRATION_TOKEN)
        self.users[localpart] = user
        return user

    def stop(self) -> None:
        if self.process and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(10)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(5)


def merged_settings(lines: Sequence[str], changes: Sequence[str], separator: str) -> List[str]:
    """`lines` with each line of `changes` replacing the line of the same key (the text before `separator`) or added at
    the end, so a server's configuration never names a key twice (tuwunel refuses a duplicate TOML key)."""
    def key(line: str) -> str:
        return line.split(separator, 1)[0].strip()
    changed = {key(line) for line in changes}
    return [line for line in lines if key(line) not in changed] + list(changes)


def listens(pid: int, port: int) -> Optional[bool]:
    """Whether `pid` listens on TCP `port`, as lsof reads that one process (`-a -p`, never the whole system, which took
    over two minutes on the busy Mac; `-b` skips calls that can block); `None` when lsof cannot say in time."""
    try:
        out = run(["/usr/sbin/lsof", "-a", "-b", "-w", "-nP", "-p", str(pid), f"-iTCP:{port}", "-sTCP:LISTEN", "-t"],
                  check=False, timeout=20).stdout
    except subprocess.TimeoutExpired:
        return None
    return str(pid) in out.split()


class SynapseServer(Server):
    """A Synapse of the row's own (`run.py --server synapse`), on the instance's port, with a fresh database cloned from
    the machine's template (`synapse_template`). Like the tuwunel server: server name `localhost`, the runner's
    registration token accepted (`/register` asks for it, then for `m.login.dummy`, which `matrix.register` answers),
    federation off. Unlike it: the runner's own users come through the shared secret, rate limits are raised so rows
    are not throttled, and the directory lets anyone publish, as the tests' Synapse does (the default forbids it).

    `stop()` then `start()` restarts it with its state: the same database and media store, the same configuration
    and secrets (so tokens, the admin and the registration token stay valid), its log continued. Only the first start
    clones the template, and a first start on a folder that already holds a database starts from an empty one."""

    LOG = "synapse.log"
    SEPARATOR = ":"

    def start(self) -> "SynapseServer":
        if not os.access(SYNAPSE_PYTHON, os.X_OK):
            raise SetupError(f"no Synapse at {SYNAPSE_PYTHON}: run scripts/install-synapse.sh")
        if self.process is not None and self.process.poll() is None:
            self.stop()
        restart = self.started
        self.folder.mkdir(parents=True, exist_ok=True)
        if not restart:
            for kept in ("db", "media"):
                shutil.rmtree(self.folder / kept, ignore_errors=True)
            # Built inside the row's folder, so a Synapse of an interrupted build is the row's to end (`processes_under`).
            template = synapse_template(self.folder / "template-build")
            shutil.copytree(template / "db", self.folder / "db")
            self.secret = secrets.token_hex(16)
            self.main_config = write_synapse_config(self.folder, self.port, self.secret)
        # The row's own settings go in a second file, whose top-level keys replace the runner's; written at every start,
        # so a restart with changes (`restart`) takes them.
        configs = ["-c", str(self.main_config)]
        extra = self.folder / "extra.yaml"
        if self.extra_config:
            extra.write_text("\n".join(self.extra_config) + "\n")
            configs += ["-c", str(extra)]
        with open(self.folder / "synapse.log", "a" if restart else "w") as log:
            self.process = subprocess.Popen([str(SYNAPSE_PYTHON), "-I", "-m", SYNAPSE_MODULE, *configs], stdout=log,
                                            stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            matrix.wait_until_up(self.url, 60)
            self.answered_by_own_process("Synapse")
            if not restart:
                admin = matrix.register_shared_secret(self.url, "acceptance-admin", "pw-" + secrets.token_hex(8),
                                                      self.secret, admin=True)
                matrix.request(self.url, "POST", "/_synapse/admin/v1/registration_tokens/new", admin.token,
                               {"token": REGISTRATION_TOKEN})
        except (TimeoutError, matrix.MatrixError) as error:
            self.stop()
            raise SetupError(f"Synapse did not start on port {self.port} ({error}); see {self.folder / 'synapse.log'}") from None
        self.started = True
        return self

    def register(self, localpart: str) -> matrix.User:
        user = matrix.register_shared_secret(self.url, localpart, "pw-" + secrets.token_hex(8), self.secret)
        self.users[localpart] = user
        return user

    def register_admin(self, localpart: str) -> matrix.User:
        """A server admin through the shared secret, for a row's checks through Synapse's admin API."""
        user = matrix.register_shared_secret(self.url, localpart, "pw-" + secrets.token_hex(8), self.secret, admin=True)
        self.users[localpart] = user
        return user

    @property
    def oidc_callback(self) -> str:
        """Where an OpenID Connect provider sends the browser back to this Synapse: the redirect URI a stand-in accepts."""
        return f"{self.url}/_synapse/client/oidc/callback"


def write_synapse_config(folder: Path, port: int, secret: str) -> Path:
    """Writes Synapse's configuration and logging files into `folder` (whose `db/` holds the database and signing key)
    and returns the configuration file. JSON is YAML, so nothing needs quoting."""
    raised = {"per_second": 100000, "burst_count": 100000}
    limits = {name: raised for name in ("rc_message", "rc_registration", "rc_registration_token_validity", "rc_admin_redaction",
                                        "rc_joins_per_room", "rc_3pid_validation", "rc_third_party_invite", "rc_media_create",
                                        "rc_delayed_event_mgmt", "rc_reports", "rc_room_creation", "rc_send_knock")}
    limits.update({"rc_login": {"address": raised, "account": raised, "failed_attempts": raised},
                   "rc_joins": {"local": raised, "remote": raised},
                   "rc_invites": {"per_room": raised, "per_user": raised, "per_issuer": raised},
                   "rc_presence": {"per_user": raised}})
    logging_config = {"version": 1, "formatters": {"p": {"format": "%(asctime)s - %(name)s - %(levelname)s - %(message)s"}},
                      "handlers": {"c": {"class": "logging.StreamHandler", "formatter": "p", "stream": "ext://sys.stderr"}},
                      "loggers": {"synapse.storage.SQL": {"level": "WARNING"}, "twisted": {"level": "WARNING"}},
                      "root": {"level": "INFO", "handlers": ["c"]}, "disable_existing_loggers": False}
    (folder / "log.json").write_text(json.dumps(logging_config))
    (folder / "media").mkdir(exist_ok=True)
    settings = {
        "server_name": "localhost", "public_baseurl": f"http://127.0.0.1:{port}/", "pid_file": str(folder / "homeserver.pid"),
        "listeners": [{"port": port, "bind_addresses": ["127.0.0.1"], "type": "http", "tls": False, "x_forwarded": False,
                       "resources": [{"names": ["client"], "compress": False}]}],
        "database": {"name": "sqlite3", "args": {"database": str(folder / "db" / "homeserver.db")}},
        "log_config": str(folder / "log.json"), "media_store_path": str(folder / "media"),
        "signing_key_path": str(folder / "db" / "signing.key"), "registration_shared_secret": secret,
        "macaroon_secret_key": secrets.token_hex(16), "form_secret": secrets.token_hex(16), "report_stats": False,
        "enable_metrics": False, "trusted_key_servers": [], "suppress_key_server_warning": True,
        "federation_domain_whitelist": [], "url_preview_enabled": False, "enable_registration": True,
        "registration_requires_token": True, "enable_registration_without_verification": True,
        "allow_guest_access": True, "room_list_publication_rules": [{"action": "allow"}], **limits,
        # Synapse answers a /sync the same way for two minutes when the request is the same (user, device, since,
        # filter, timeout) and the answer moved the token; rows that read the account from outside ask the same
        # initial /sync more than once and must see what changed in between. The app never repeats a request.
        "caches": {"sync_response_cache_duration": "0"},
    }
    config = folder / "homeserver.json"
    config.write_text(json.dumps(settings, indent=1))
    return config


def synapse_template(work: Path) -> Path:
    """The machine's Synapse template for server name `localhost`: a database with Synapse's schema and a signing key,
    in `.tools/cache/synapse-templates/acceptance-localhost-<digest of the Synapse build>/`. Built once (under a lock,
    by starting Synapse on an empty database, which creates the schema in about three seconds, and stopping it through
    its own Popen) and copied by every start. The build runs in `work`, a folder of the row's: a run killed while the
    build's Synapse runs leaves it inside the instance, where the runner's guard ends it, never in the tools folder."""
    packages = sorted((SYNAPSE_PYTHON.parent.parent / "lib").glob("python3*/site-packages/synapse/__init__.py"))
    identity = "|".join(f"{p}:{p.stat().st_size}:{p.stat().st_mtime_ns}" for p in packages) + "|recipe-1"
    digest = __import__("hashlib").sha256(identity.encode()).hexdigest()[:16]
    cache = TOOLS / "cache" / "synapse-templates"
    folder = cache / f"acceptance-localhost-{digest}"
    cache.mkdir(parents=True, exist_ok=True)
    with open(cache / f"{folder.name}.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if (folder / "ready").exists():
            return folder
        partial = work
        shutil.rmtree(partial, ignore_errors=True)
        (partial / "db").mkdir(parents=True)
        seed = __import__("base64").b64encode(os.urandom(32)).decode().rstrip("=")
        (partial / "db" / "signing.key").write_text(f"ed25519 a_tmpl {seed}\n")
        with socket_port() as port:
            pass
        config = write_synapse_config(partial, port, secrets.token_hex(16))
        with open(partial / "synapse.log", "w") as log:
            process = subprocess.Popen([str(SYNAPSE_PYTHON), "-I", "-m", SYNAPSE_MODULE, "-c", str(config)], stdout=log,
                                       stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            matrix.wait_until_up(f"http://127.0.0.1:{port}", 120)
        finally:
            process.terminate()
            try:
                process.wait(30)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(10)
        # The finished template goes to the cache in two steps (the row's folder may be on another volume): copied
        # beside it under a name of its own, then renamed into place.
        staged = cache / f".{folder.name}-{os.getpid()}"
        shutil.rmtree(staged, ignore_errors=True)
        shutil.copytree(partial / "db", staged / "db")
        shutil.rmtree(partial, ignore_errors=True)
        shutil.rmtree(folder, ignore_errors=True)
        staged.rename(folder)
        (folder / "ready").write_text(identity + "\n")
        return folder


class socket_port:
    """A free loopback port for the template build: bound, read and released on exit (the template's Synapse binds it
    right after)."""

    def __enter__(self) -> int:
        import socket
        self.socket = socket.socket()
        self.socket.bind(("127.0.0.1", 0))
        return self.socket.getsockname()[1]

    def __exit__(self, *_: Any) -> None:
        self.socket.close()


# MARK: The app


def first_match(nodes: List[Dict[str, Any]], role: Optional[str] = None, label: Optional[str] = None,
                subrole: Optional[str] = None, exact: Optional[str] = None,
                within: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """`App.find` over tree lines already read."""
    for node in nodes:
        if within is not None and not node["path"].startswith(within + "/") and node["path"] != within:
            continue
        if role and node["role"] != role:
            continue
        if subrole and node["subrole"] != subrole:
            continue
        fields = [node.get(k, "") for k in ("title", "description", "value", "placeholder", "identifier")]
        if exact is not None and exact not in (node.get("title"), node.get("description")):
            continue
        if label is not None and not any(label.lower() in f.lower() for f in fields if f):
            continue
        return node
    return None


# The direction marks and isolates the app wraps a name in (FabricStrings' BidiIsolation), left out when names compare.
NAME_MARKS = dict.fromkeys(map(ord, "\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"))


def name_of(node: Dict[str, Any]) -> str:
    """The name an assistive tool reads for `node`: its title, else its description, without direction marks. A SwiftUI
    control with an accessibility label (and an AppKit view given one) leaves its title empty and carries its name as
    the description (row A7, 2026-11-17: a Continue looked up by title was never found)."""
    return (node.get("title") or node.get("description") or "").translate(NAME_MARKS).strip()


def named(node: Dict[str, Any], name: str) -> bool:
    """Whether `node` is named `name` by its title or by its description (`name_of`), compared without direction
    marks. Use it for every control looked up by its name; a window, sheet or menu item by title is fine as it is."""
    wanted = name.translate(NAME_MARKS).strip()
    return any((node.get(key) or "").translate(NAME_MARKS).strip() == wanted for key in ("title", "description"))


Node = Dict[str, Any]


def one_change(ticks: List[Dict[str, Any]], shape: Callable[[Dict[str, Any]], Any], what: str) -> Tuple[List[str], Optional[int]]:
    """The rule every row that reads the frames of a person's act judges by (DECISIONS "Motion" rules 2, 3 and 7): the
    first tick is the frame before the press; every tick up to the first that differs from it is that frame, and every
    tick from that one on is the last frame: one change, whole, in one frame, nothing after it. `shape(tick)` is what the
    row compares (rows and dates in points, the scroller), leaving out what may change (the pressed look of the control
    under the pointer, the caret). Returns the problems and the index of the changed tick (None when nothing changed)."""
    if len(ticks) < 2:
        return [f"{what}: only {len(ticks)} frame(s) recorded"], None
    before, last = shape(ticks[0]), shape(ticks[-1])
    first = next((index for index, tick in enumerate(ticks) if shape(tick) != before), None)
    if first is None:
        return [], None
    problems = []
    for tick in ticks[first:]:
        now = shape(tick)
        if now != last:
            problems.append(f"{what}: at {tick.get('at')} s a frame between the change and the end differs from the last one: "
                            f"{_shape_difference(now, last)}")
            break
    return problems, first


def _shape_difference(now: Any, last: Any) -> str:
    """A short account of how two shapes differ: the parts of each not in the other, when they are collections."""
    try:
        extra, missing = sorted(set(now) - set(last)), sorted(set(last) - set(now))
        return f"has {extra[:3]}, lacks {missing[:3]}"
    except TypeError:
        return f"{str(now)[:160]} against {str(last)[:160]}"


def act_on_message(app: Any, what: str, find: Callable[[], Optional[Node]], act: Callable[[str, Node], Any], *,
                   part: Optional[Callable[[Node], Optional[Node]]] = None, last_seen: Optional[str] = None,
                   read_back: bool = False, gone: Optional[str] = None) -> Any:
    """The one way a row acts on a message of the transcript (rowcheck's seventh rule). The transcript recycles and
    reorders its row views, so a path read before the act can name no element (A17 failed so, 2026-11-17 21:33) or
    another message, and the act would reach that one. So the row says HOW to find its target, not where it was:

    - `find()` reads the window as it is now and returns the message (by its words or what it holds: the row's own
      finder), or directly the element inside it the act is for; None when it shows none, and the row fails with
      `gone` (the row's sentence), else with `what`.
    - `part(message)`, when given, returns the element inside the message the act is for (its failure line, its Edit
      button, a reaction pill, a link), found in the same moment.
    - `act(query, element)` acts at once on `query` ("path=…" of the element just found); `element` is that node, so
      the action names an act needs (a custom action's full name) come from it as it is now. Returns what act returns.
    - `last_seen`, the path where the row saw the message before (its earlier read): when the message has moved since,
      the row's evidence says so (`Row.note`), and the act is made where it is now.
    - `read_back`: for an act whose outcome the row then reads from the window alone (a card, a menu: nothing at the
      server names the message), the message is found again just after the act and must be where the act was made;
      otherwise the transcript moved under the act and the row fails rather than read another message's answer. An
      act that removes or changes the message (Delete, Try Again) leaves it off and checks its own outcome. The place is
      the message's within its own window (`window_place`): a window the act opens (B24's click opened the profile card
      as a window of its own, 2026-11-18) renumbers the windows, w0 becoming w1, and moves nothing inside them."""
    message = find()
    if message is None:
        raise Fail(gone or f"{what}: the message is not in the window at the moment of the act")
    target = message if part is None else part(message)
    if target is None:
        raise Fail(f"{what}: the message shows (“{name_of(message)[:80]}”), but not the part of it the row acts on")
    note = getattr(getattr(app, "row", None), "note", None)
    if last_seen is not None and message["path"] != last_seen and note is not None:
        note(f"{what}: the message moved in the window's tree since the row looked ({last_seen} -> {message['path']}); "
             f"acted where it is now")
    before = window_place(app.tree(), message["path"]) if read_back else None
    result = act(f"path={target['path']}", target)
    if read_back:
        again = find()
        after = window_place(app.tree(), again["path"]) if again is not None else None
        if not same_place(before, after):
            now = f"is now at {again['path']} {after}" if again is not None else "no longer shows"
            raise Fail(f"{what}: the transcript moved under the act: the message was at {message['path']} {before} and "
                       f"{now}, so the act may have reached another message")
    return result


def same_place(before: Optional[Tuple[Optional[str], str]], after: Optional[Tuple[Optional[str], str]]) -> bool:
    """Whether two `window_place` reads name the same place. A window read without a title (its AXTitle empty for an
    instant while a card opened beside the transcript, row K17 on 2026-11-23) names no window, so the place below it
    decides; two different titles are two windows."""
    if before is None or after is None:
        return before == after
    if before[1] != after[1]:
        return False
    return before[0] == after[0] or not before[0] or not after[0]


def window_place(tree: List[Node], path: str) -> Tuple[Optional[str], str]:
    """Where `path` lies within its own window: the window's title (None when the tree shows no such window) and the
    path below the window. The driver numbers windows by their order (w0, w1, …), so a window that opens or closes
    renumbers the others without moving anything inside them; this place stays the same."""
    window, _, below = path.partition("/")
    title = next((name_of(n) for n in tree if n.get("path") == window and n.get("role") == "AXWindow"), None)
    return title, below


def act_again(app: Any, what: str, node: Node, act: Callable[[str, Node], Any], *, read_back: bool = False) -> Any:
    """`act_on_message` for an element of the transcript the row knows only as a node it read (a link, a card): found
    again at the act by its role and its name (`name_of`), never by its old path. An element without a name cannot be
    found again so, and fails."""
    name = name_of(node)
    if not name:
        raise Fail(f"{what}: the {node.get('role') or 'element'} has no name to be found again by at the act")
    return act_on_message(app, what, lambda: next((n for n in app.tree() if n.get("role") == node.get("role")
                                                   and name_of(n) == name), None),
                          act, last_seen=node.get("path"), read_back=read_back)


def find_named(nodes: List[Dict[str, Any]], role: str, name: str, within: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The first of `nodes` (one tree read) of `role` named `name` (`named`), only below the path `within` when given."""
    return next((n for n in nodes if n["role"] == role and named(n, name)
                 and (within is None or n["path"].startswith(within.rstrip("/") + "/"))), None)


# The window server's list of a process's on-screen windows, read as `axdrive onscreen` reads it (no capture, nothing
# asked): one JSON line per window. The title is there only for a reader with Screen Recording permission, so it is
# usually absent; the row's own tree gives it.
WINDOW_SERVER_LIST = ("ObjC.import('CoreGraphics'); ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo("
                      "$.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements, 0)))"
                      ".filter(w => w.kCGWindowOwnerPID == __FABRIC_PID__).map(w => JSON.stringify({number: w.kCGWindowNumber, "
                      "layer: w.kCGWindowLayer, name: w.kCGWindowName, bounds: w.kCGWindowBounds, alpha: w.kCGWindowAlpha, "
                      "onscreen: w.kCGWindowIsOnscreen}))"
                      ".join('\\n')")
# Where a process id goes in the scripts above: a placeholder no key of the window server's or AppKit's can hold (OWNER
# A9: "PID" rewrote `kCGWindowOwnerPID` itself, so the filter kept nothing).
PID_PLACEHOLDER = "__FABRIC_PID__"

def with_pid(script: str, pid: int) -> str:
    """`script` with the process id `pid` in place of its placeholder."""
    return script.replace(PID_PLACEHOLDER, str(int(pid)))


def window_server_windows(pid: int) -> List[Dict[str, Any]]:
    """`pid`'s on-screen windows in the window server's list, every layer: number, layer, name (usually absent), bounds
    {X, Y, Width, Height} (top-left origin, as the tree's frames) and alpha."""
    script = with_pid(WINDOW_SERVER_LIST, pid)
    answer = run(["/usr/bin/osascript", "-l", "JavaScript", "-e", script], check=False, timeout=30)
    return [json.loads(line) for line in answer.stdout.splitlines() if line.strip().startswith("{")]


def onscreen_window_report(pid: int, nodes: List[Dict[str, Any]], counted: int = 0) -> List[str]:
    """What shows of `pid` when `Row.onscreen_windows` counted `counted`: one line for each of its on-screen windows at the
    normal layer, the window server's number,
    layer, bounds, alpha and on-screen flag, with the window of the app's own tree (`nodes`, `App.tree`) at the same frame,
    its title, role and subrole; a line when the window server lists none for `pid` although the count read some; then
    each window of the tree no on-screen window matched."""
    lines: List[str] = []
    matched = set()
    windows = [node for node in nodes if node.get("role") == "AXWindow"]
    listed = window_server_windows(pid)
    if counted > 0 and not [shown for shown in listed if shown.get("layer") == 0]:
        lines.append(f"the window server's list holds no window of pid {pid} at the normal layer although the count read "
                     f"{counted}: the two reads disagree (or the window went between them)")
    for shown in listed:
        if shown.get("layer") != 0:
            continue
        bounds = shown.get("bounds") or {}
        frame = [round(bounds.get(key, 0)) for key in ("X", "Y", "Width", "Height")]
        twin = next((node for node in windows if [round(v) for v in (node.get("frame") or [])] == frame), None)
        if twin is not None:
            matched.add(twin.get("path"))
        lines.append(f"window server: number {shown.get('number')}, layer {shown.get('layer')}, frame {frame}, alpha "
                     f"{shown.get('alpha')}, on screen {shown.get('onscreen')}" + (f", name “{shown['name']}”" if shown.get("name") else "")
                     + (f"; the app's window {twin.get('path')}: title “{twin.get('title') or ''}”, role {twin.get('role')}, "
                        f"subrole {twin.get('subrole') or 'none'}" if twin is not None else "; no window of the app's tree has that frame"))
    for node in windows:
        if node.get("path") not in matched:
            lines.append(f"the app's tree, not on screen at its frame: {node.get('path')} title “{node.get('title') or ''}”, "
                         f"subrole {node.get('subrole') or 'none'}, frame {node.get('frame')}")
    return lines


def tree_texts(nodes: List[Dict[str, Any]]) -> List[str]:
    """`App.texts` over tree lines already read."""
    return [node[key] for node in nodes for key in ("title", "description", "value") if node.get(key)]


class DriverCheck:
    """With AXDRIVE_REFERENCE=<an older axdrive>, every outside read a row makes is checked against that driver on the
    same window: its tree before and after the read, and when the two agree (the window did not change), what the
    read returned must be what the older driver's tree gives (the same tree, the same first match, the same texts).
    For proving a change to the driver; the differences go into the row's evidence."""

    def __init__(self, reference: str):
        self.reference_driver = reference
        self.reads = 0
        self.settled = 0
        self.differences: List[str] = []

    def reference(self, app: "App") -> List[Dict[str, Any]]:
        out = run([self.reference_driver, "tree", str(app.pid)], check=False, timeout=120).stdout
        return [json.loads(line) for line in out.splitlines() if line.startswith("{")]

    def bracket(self, app: "App", read: Callable[[], Any]) -> Tuple[Any, Optional[List[Dict[str, Any]]]]:
        """Runs `read` between two reads of the reference driver's tree; returns what `read` gave and the reference
        tree when the two agree (the window did not change across the read), else None."""
        self.reads += 1
        before = self.reference(app)
        value = read()
        after = self.reference(app)
        if before != after:
            return value, None
        self.settled += 1
        return value, before

    def differ(self, what: str, got: Any, wanted: Any) -> None:
        line = f"driver check: {what}: the new driver gave {str(got)[:200]}, the reference {str(wanted)[:200]}"
        if line not in self.differences:
            self.differences.append(line)

    def tree(self, lines: List[Dict[str, Any]], wanted: Optional[List[Dict[str, Any]]]) -> None:
        if wanted is not None and wanted != lines:
            self.differ("tree", f"{len(lines)} lines", f"{len(wanted)} lines")

    def find(self, query: Dict[str, Any], node: Optional[Dict[str, Any]], wanted: Optional[List[Dict[str, Any]]]) -> None:
        if wanted is not None:
            match = first_match(wanted, **query)
            if node != match:
                self.differ(f"find {query}", node and node.get("path"), match and match.get("path"))

    def texts(self, shown: List[str], wanted: Optional[List[Dict[str, Any]]]) -> None:
        if wanted is not None and tree_texts(wanted) != shown:
            self.differ("texts", f"{len(shown)} strings", f"{len(tree_texts(wanted))} strings")

    def summary(self) -> str:
        return (f"driver check against {self.reference_driver}: {self.reads} reads, {self.settled} with the window settled, "
                f"{len(self.differences)} differences")


# The driver's commands that act on an element of a window (axdrive.swift's `case "press", "action", ...`).
ACTIONS = ("press", "action", "set", "focus", "insert", "select", "click", "right-click", "drag", "scroll")
# The modifiers a real click may hold (`App.click`).
CLICK_MODIFIERS = ("command", "shift", "option", "control")
# Seconds an action that met no window waits for the next one (`App.ax`).
ACTION_WINDOW_WAIT = 5.0
# Seconds a press or a select waits for its target, and then for the app's answer to it (`App.act_waiting`): the same
# for every row.
TARGET_WAIT = 10.0
# What a press or a select whose target is not there yet waited for, by the driver's status (`App.act_waiting`).
TARGET_MISSING = {2: "a window of the app", 3: "{target}", 5: "the app to answer Accessibility"}
# The driver's words for a selection the table did not take (status 4, axdrive.swift's select): asked for again.
SELECT_NOT_TAKEN = "select did not take"


class App:
    """One running UI-role process of the row's bundle, driven by its pid only."""

    def __init__(self, row: "Row", pid: int, launched: bool = False, socket: Optional[Path] = None):
        self.row = row
        self.pid = pid
        self.launched = launched
        self.placed = 0.0
        self.shown = ""
        # The in-app backend's socket of a process the row launched (`FABRIC_SUITE_DRIVER`); None for a process another
        # program started, such as a browser sheet, which only the outside backend drives.
        self.socket = socket
        self.asked: Optional[str] = None

    def in_app(self, command: str) -> bool:
        """Whether `command` goes to the in-app backend: the row runs on it, this process has its socket, and the
        backend answers the command."""
        return self.row.driver == backends.IN_APP and self.socket is not None and command in backends.IN_APP_COMMANDS

    def ax(self, *arguments: str, check: bool = True, backend: Optional[str] = None,
           quick: bool = False, once: bool = False, settings: Optional[Dict[str, str]] = None) -> subprocess.CompletedProcess:
        """Runs `axdrive <command> <pid> ...` on the row's backend (`backend` forces one). `quick`: one call into the app
        may take one second and nothing is asked again, for a look at a process that may be ending. `once`: asked once,
        for a caller that keeps its own deadline (`act_waiting`). `settings`: more of the driver's environment."""
        inside = self.in_app(arguments[0]) if backend is None else (backend == backends.IN_APP and self.socket is not None)
        if inside and getattr(self.row, "measures", False) is True:
            raise SetupError(f"{self.row.id} measures the app, so it makes no in-app request: one would set the app's "
                             f"AXEnhancedUserInterface, as VoiceOver does, and change what the row measures "
                             f"(axdrive {arguments[0]} {' '.join(arguments[1:])[:80]})")
        prefix = ["--in-app", str(self.socket)] if inside else []
        argv = [*prefix, arguments[0], str(self.pid), *arguments[1:]]
        overrides = {"AXDRIVE_TIMEOUT": "1"} if quick else {}
        overrides.update(settings or {})

        def call() -> subprocess.CompletedProcess:
            # The in-app backend talks to the copy's own socket, where Accessibility trust plays no part: a process of
            # its own, as before. Outside calls go to the runner's driver process (`drive`).
            if inside:
                return run([str(AXDRIVE), *argv], check=False, timeout=60,
                           env=dict(os.environ, **overrides) if overrides else None)
            return drive(argv, overrides, timeout=60)

        started = time.monotonic()
        result = call()
        if os.environ.get("AXDRIVE_TIMING"):
            # One line per driver call (command, seconds, status), to see what share of a row the driver takes.
            with open(os.environ["AXDRIVE_TIMING"], "a") as log:
                log.write(f"{self.row.id}\t{arguments[0]}\t{time.monotonic() - started:.3f}\t{result.returncode}\n")
        # Status 5: the app was too busy to answer Accessibility in time; ask again rather than fail the row on load.
        for _ in range(0 if quick or once else 3):
            if result.returncode != 5:
                break
            time.sleep(1)
            result = call()
        # Status 2 to an action: the app listed no window at that moment, as it does for seconds while a page of the
        # window gives way to the next (Continue on the server page, the password page, Done on the last first-run
        # page). A person waits for the next page; so does the action, for up to ACTION_WINDOW_WAIT, while the screen is
        # lit (a locked screen gives an outside client no windows at all). The driver acts on nothing before it has a
        # window, so asking again never acts twice.
        if not quick and not once and not inside and arguments[0] in ACTIONS:
            deadline = time.monotonic() + ACTION_WINDOW_WAIT
            while result.returncode == 2 and time.monotonic() < deadline and not windows_unreachable():
                time.sleep(0.5)
                result = call()
        if arguments[0] in AUTOFILL_READS:
            seen = autofill_seen(result.stdout or "")
            if seen:
                raise AutofillUp(f"{AUTOFILL_STOP} (axdrive {arguments[0]} read “{seen}” in pid {self.pid})")
        if check and result.returncode != 0:
            state = "still running" if alive(self.pid) else "no longer running"
            raise Fail(f"axdrive {' '.join(arguments)}{' (in-app)' if inside else ''}: {result.stderr.strip()} "
                       f"(pid {self.pid} {state})")
        return result

    def walk(self, depth: int, backend: Optional[str] = None) -> List[Dict[str, Any]]:
        outside = backend == backends.OUTSIDE or (backend is None and not self.in_app("tree"))
        check = self.row.driver_check if outside and depth == 60 else None
        read = lambda: self.ax("tree", str(depth), check=False, backend=backend)  # noqa: E731
        for _ in range(PARTIAL_TREE_READS):
            try:
                result, wanted = check.bracket(self, read) if check else (read(), None)
            except subprocess.TimeoutExpired as error:
                # A copy that answers no read within the driver's bound is too busy to read, as status 5 says: a failed
                # read, which `Row.wait` reads again until its own bound, never a row ended by a stray exception (K21,
                # 2026-11-28: one read outlasted 60 s at a load of 47 inside the row's wait for list rows).
                raise ReadFailed(f"tree {depth}{'' if outside else ', in-app'}", 5,
                                 f"no answer within {error.timeout:g} s") from None
            if result.returncode != PARTIAL_TREE:
                break
        if result.returncode != 0:
            self.unreachable(result, outside)
            raise ReadFailed(f"tree {depth}{'' if outside else ', in-app'}", result.returncode, result.stderr.strip())
        lines = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        if check:
            check.tree(lines, wanted)
        return lines

    def unreachable(self, result: subprocess.CompletedProcess, outside: bool) -> None:
        """A locked session hands the outside driver no window (it then answers "no windows", status 2): the row is
        marked blind, so the failed read that follows ends it as skipped, not failed (run.py)."""
        if result.returncode == 2 and outside and windows_unreachable():
            self.row.blind = True

    def searches(self) -> bool:
        """Whether a search runs in the outside driver itself (`axdrive find` and `texts`, which read only what they test
        and stop at the match) rather than over a whole tree here: on the outside backend, outside a comparison run."""
        return not self.in_app("tree") and self.row.comparison is None

    def before_read(self) -> None:
        """What every read of a window the row launched on the outside backend does first: puts and raises the window
        at its place, at most once a second (`place`)."""
        if self.launched and self.row.driver == backends.OUTSIDE and time.monotonic() - self.placed > 1.0:
            self.place()

    def found(self, query: str, backend: str) -> Optional[Dict[str, Any]]:
        result = self.ax("find", query, check=False, backend=backend)
        lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
        return json.loads(lines[0]) if result.returncode == 0 and lines else None

    # In-app steps: the one way a run on the outside driver may use the in-app backend. A test copy is never the
    # frontmost application, and in that state macOS closes a pop-up or context menu by itself or never shows its items
    # to an outside client, so a row reads and picks a control's menu here. Each call is named in the row's evidence
    # and on its result line ("step done in-app: Space menu › Browse Conversations").

    def in_app_menu_items(self, query: str, what: str) -> List[Dict[str, Any]]:
        """The items of the menu the element `query` matches carries, read in the app without showing it, after the
        app's own validation: one dict per item with path, title, enabled, state ("on", "off", "mixed"), separator,
        submenu, hidden and alternate. `what` names the menu in the evidence, such as "Space menu". An in-app step."""
        result = self.in_app_step("popup-items", query, f"read {what}")
        return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]

    def in_app_menu(self, query: str, item: str, what: str) -> None:
        """Performs the item `item` (titles joined by "/" for a submenu) of the menu the element `query` matches
        carries, as a person's pick does, without showing the menu; refuses a disabled item. `what` names the menu in
        the evidence. An in-app step."""
        shown = " \u203a ".join(item.split("/"))
        self.in_app_step("popup-pick", query, f"{what} \u203a {shown}", item)

    def in_app_built_menu(self, query: str, item: str, what: str, timeout: float = 8) -> Dict[str, Any]:
        """Performs the item `item` (titles joined by "/" for a submenu) of the menu the control `query` matches builds
        when it is pressed (an AppKit action that pops a menu up, SwiftUI's Menu), as the app's own menu machinery
        delivers a pick: the control is pressed as an assistive client presses it, the menu it built is taken at AppKit's
        pop-up call before it shows, brought up to date by the app and the item performed through it
        (`MenuBuiltAtPress`); the menu never shows. Refuses a disabled or missing item. Returns the answer (control,
        item, the menu's titles). `what` names the menu in the evidence. An in-app step."""
        shown = " \u203a ".join(item.split("/"))
        step = f"{what} \u203a {shown} (the menu its press builds, taken at AppKit's pop-up call)"
        self.in_app_step("press-pick", query, step, item)
        deadline = time.monotonic() + timeout
        while True:
            result = self.ax("pressed-menu", check=False, backend=backends.IN_APP)
            if result.returncode == 0:
                answer = json.loads(result.stdout.strip().splitlines()[-1])
                self.row.note(f"{what}: the press built a menu of {answer.get('items')}; {shown} was performed in it")
                return answer
            if result.returncode != 3 or time.monotonic() > deadline:
                raise Fail(f"step done in-app: {step}: {result.stderr.strip()}")
            time.sleep(0.2)

    def in_app_step(self, command: str, query: str, step: str, *rest: str) -> subprocess.CompletedProcess:
        if self.socket is None:
            raise SetupError(f"{step}: an in-app step needs a process the row launched (it has the driver's socket)")
        result = self.ax(command, query, *rest, check=False, backend=backends.IN_APP)
        if result.returncode != 0:
            raise Fail(f"step done in-app: {step}: {result.stderr.strip()}")
        self.row.in_app_steps.append(step)
        self.row.note(f"step done in-app: {step}")
        return result

    def in_app_picture(self, name: str, what: str, *, including_sheets: bool = False, window_of: Optional[str] = None) -> Dict[str, Any]:
        """The copy's first window as it draws itself, read back by the copy (`axdrive picture`, `SuitePicture`): its
        frame view drawn with `cacheDisplay(in:to:)` into a 32-bit top-down BMP named `name` beside the driver's socket,
        in the appearance and layout direction this process was given. Never the screen: no Screen Recording, and the
        window need not be in front or on a display. Returns the answer (path, width, height, frame, scale, appearance,
        direction), its path checked to lie in the socket's folder. `what` names the picture in the evidence. An in-app
        step. When supplied, window_of names the window or one of its controls by Accessibility query."""
        extra = ["stack"] if including_sheets else []
        if window_of is not None:
            extra.append(window_of)
        result = self.in_app_step("picture", name, f"draw {what} into a picture", *extra)
        lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
        if not lines:
            raise Fail(f"step done in-app: draw {what} into a picture: the app answered no line ({result.stdout.strip()[:200]})")
        answer = json.loads(lines[0])
        assert self.socket is not None
        path = Path(str(answer.get("path", "")))
        if path.parent != self.socket.parent or path.name != f"{name}.bmp" or not path.is_file():
            raise Fail(f"step done in-app: draw {what} into a picture: the app answered a picture at {path}, not "
                       f"{self.socket.parent / (name + '.bmp')}")
        return answer

    def in_app_drop(self, query: str, files: List[Path], what: str, point: str = "middle") -> Dict[str, Any]:
        """Drops `files` on the element `query` matches, at its middle or at `point` ("x,y" from its top left), as a drag
        from Finder would end there: the app hands the drop to the view AppKit would hand it (the hit view or the first
        of its superviews registered for file URLs) through the same dragging-destination calls, with a stand-in
        dragging info on a privately named pasteboard of the drop's own, released after it (`SuiteDrop`); no drag session,
        no pointer moved, never the general or the drag pasteboard.
        Returns the step's answer: the window, the destination's class (None when no view takes file URLs there), each
        call with its answer and whether the drop was performed. `what` names the place in the evidence. An in-app
        step."""
        names = ", ".join(f.name for f in files)
        result = self.in_app_step("drop", query, f"drop {names} on {what}", point, *[str(f) for f in files])
        lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
        if not lines:
            raise Fail(f"step done in-app: drop {names} on {what}: the app answered no line ({result.stdout.strip()[:200]})")
        answer = json.loads(lines[0])
        self.row.note(f"the drop on {what} reached {answer.get('destination') or 'no view'}: "
                      f"{'; '.join(answer.get('calls') or []) or 'no call'}")
        return answer

    def set_attention(self, attention: str) -> None:
        """Switches the stand-in person of a copy launched with `attention=` (`FABRIC_SUITE_ATTENTION`) to `attention`,
        "attended" or "idle", through the in-app driver's socket: no keystroke, no activation. Named in the evidence."""
        if attention not in ATTENTION_VALUES:
            raise SetupError(f"attention must be one of {', '.join(ATTENTION_VALUES)}, not {attention!r}")
        if self.socket is None:
            raise SetupError("set_attention needs a process the row launched (it has the driver's socket)")
        result = self.ax("attention", attention, check=False, backend=backends.IN_APP)
        if result.returncode != 0 or result.stdout.strip() != attention:
            raise Fail(f"the app did not switch its attention stand-in to {attention}: {result.stderr.strip() or result.stdout.strip()}")
        self.row.note(f"attention stand-in set to {attention} (in-app driver)")

    def compare_query(self, command: str, query: str) -> None:
        """In a comparison run, what each backend's `query` finds before the outside backend acts on it."""
        if self.row.comparison is not None and self.socket is not None:
            self.row.comparison.query(command, query, self.found(query, backends.OUTSIDE),
                                      self.found(query, backends.IN_APP))

    def place(self) -> str:
        """Puts the windows at the instance's slot on the built-in display and raises them over the other test windows
        without activating the app (`axdrive place`), so a display shows them and their frames keep coming while
        other instances' windows open over them; returns what the driver saw (`visible <percent>%`). Only for a process
        the row launched with its windows shown, never a browser or sheet another process draws."""
        self.placed = time.monotonic()
        result = self.ax("place", str(self.row.instance.number % WINDOW_SLOTS), str(WINDOW_SLOTS), "--raise", check=False)
        seen = (result.stdout.strip() or result.stderr.strip()).splitlines()[-1:] or [""]
        if seen[0].startswith("visible") and seen[0].split()[1] == "0%" and seen[0] != self.shown:
            self.row.note(f"the window of pid {self.pid} was {seen[0]} after it was placed and raised")
        self.shown = seen[0]
        return seen[0]

    def tree(self, depth: int = 60) -> List[Dict[str, Any]]:
        self.before_read()
        if self.row.comparison is not None and self.socket is not None:
            self.row.comparison.trees(lambda: self.walk(depth, backends.OUTSIDE), lambda: self.walk(depth, backends.IN_APP))
        return self.walk(depth)

    def texts(self) -> List[str]:
        """Every non-empty title, description and value the windows show. A read the driver could not make raises
        `ReadFailed`, never an empty list (`tree` and `find` likewise)."""
        if self.searches():
            self.before_read()
            check = self.row.driver_check
            read = lambda: self.ax("texts", check=False)  # noqa: E731
            result, wanted = check.bracket(self, read) if check else (read(), None)
            if result.returncode != 0:
                self.unreachable(result, True)
                raise ReadFailed("texts", result.returncode, result.stderr.strip())
            shown = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
            if check:
                check.texts(shown, wanted)
            return shown
        found = []
        for node in self.tree():
            for key in ("title", "description", "value"):
                if node.get(key):
                    found.append(node[key])
        return found

    def find(self, role: Optional[str] = None, label: Optional[str] = None, subrole: Optional[str] = None,
             exact: Optional[str] = None, within: Optional[str] = None, quick: bool = False) -> Optional[Dict[str, Any]]:
        """The first element of the windows, in the tree's order, with that role and subrole, whose title or description
        is `exact`, and with `label` in its title, description, value, placeholder or identifier (ignoring case); only
        below the path `within` when given. The outside driver searches itself and stops at the match. None only when
        the driver read the windows and nothing matched (status 3); a failed read raises `ReadFailed`, except with
        `quick`, a look at a process that may be ending (`quit`), which answers None."""
        given = [(key, value) for key, value in (("role", role), ("subrole", subrole), ("exact", exact), ("text", label),
                                                 ("within", within)) if value is not None]
        if self.searches() and all(value and ";" not in value for _, value in given):
            self.before_read()
            query = ";".join(f"{key}={value}" for key, value in given)
            check = self.row.driver_check
            read = lambda: self.ax("find", query, check=False, quick=quick)  # noqa: E731
            result, wanted = check.bracket(self, read) if check else (read(), None)
            lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
            node = json.loads(lines[0]) if result.returncode == 0 and lines else None
            if result.returncode not in (0, 3):
                self.unreachable(result, True)
            if check:
                check.find(dict(role=role, label=label, subrole=subrole, exact=exact, within=within), node, wanted)
            if node is None and result.returncode != 3 and not quick:
                raise ReadFailed(f"find {query}", result.returncode,
                                 result.stderr.strip() or ("" if result.returncode else "the driver printed no element"))
            return node
        try:
            nodes = self.tree()
        except ReadFailed:
            if quick:
                return None
            raise
        return first_match(nodes, role=role, label=label, subrole=subrole, exact=exact, within=within)

    def wait_for(self, what: str, timeout: float = 20, **query: Any) -> Dict[str, Any]:
        """Waits for `find(**query)`; `within=<path>` re-reads only that part of the window."""
        return self.row.wait(what, lambda: self.find(**query), timeout)

    def press(self, query: str, real_click: bool = False) -> None:
        """Presses the element `query` finds: through Accessibility, or with `real_click` as a person's left click at its
        middle (`click`). Through Accessibility it follows the rule of `act_waiting`."""
        if real_click:
            self.click(query)
            return
        self.compare_query("press", query)
        self.act_waiting("press", query, f"the window to show {query}")

    # Real clicks: mouse-down and mouse-up the outside driver posts to this app's own process, never to the session, at
    # a point of an element, with the window under it named, so the app's own hit testing decides what is reached. The
    # real pointer does not move and the frontmost application does not change (scripts/acceptance/click_probe.py).
    # A test copy is never the active application, and AppKit treats a plain left click (and a double click, and a
    # drag) on a view that does not take the first click of an inactive window, a table row or text, as the click that
    # would activate the app, and drops it, as it drops a person's first click there: such a click shows nothing about
    # the view. A button or any view that takes the first click, a right click, a control-click and a command-click
    # reach the view. They need the outside
    # driver: on the in-app one (a locked screen) the row is skipped.

    def click(self, query: str, at: Optional[Tuple[float, float]] = None, modifiers: Sequence[str] = (),
              count: int = 1, real_pointer: bool = False) -> None:
        """A real left click on the element `query` finds: at its middle, or at `at` (x, y points from its top-left),
        holding `modifiers` (any of CLICK_MODIFIERS), `count` times in a row (2: a double click). With `real_pointer`,
        for a copy a row brought in front, the real pointer goes there and the click goes to the session, after a check
        that the window in front under the point is the app's (a button tracks its click against the real cursor)."""
        if count not in (1, 2, 3):
            raise SetupError(f"a click's count is 1, 2 or 3, not {count!r}")
        self.post_click("click", query, at, modifiers, (["--count", str(count)] if count != 1 else [])
                        + self.real_pointer_options(real_pointer))

    def hover(self, query: str, at: Optional[Tuple[float, float]] = None, real_pointer: bool = False) -> None:
        """Moves the pointer, as this app sees it, onto the element `query` finds (its middle, or `at` from its top
        left): mouse-moved events posted to the app's own process, naming its window as a real click's do, so its
        mouse-moved handlers see them; the real pointer does not move, nothing is clicked. With `real_pointer`, for a copy
        a row brought in front (`notify.raise_app`), the real pointer moves there, after a check that the window in front
        under the point is the app's: tracking areas' entered and exited events (a message's hover bar) follow the real
        cursor only. The outside driver's."""
        if self.row.driver == backends.IN_APP:
            raise WindowsUnreachable()
        self.ax("hover", query, *(["--at", self.point(at)] if at is not None else []), *self.real_pointer_options(real_pointer))

    def right_click(self, query: str, at: Optional[Tuple[float, float]] = None, modifiers: Sequence[str] = ()) -> None:
        """A real right click on the element `query` finds, at its middle or at `at`, holding `modifiers`."""
        self.post_click("right-click", query, at, modifiers, [])

    def drag(self, query: str, start: Tuple[float, float], end: Tuple[float, float], modifiers: Sequence[str] = ()) -> None:
        """A real left drag within the element `query` finds, from `start` to `end` (x, y points from its top-left)."""
        self.post_click("drag", query, start, modifiers, ["--to", self.point(end)])

    def post_click(self, command: str, query: str, at: Optional[Tuple[float, float]], modifiers: Sequence[str],
                   rest: List[str]) -> None:
        if self.row.driver == backends.IN_APP:
            # Real clicks are the outside driver's: a locked screen gives it no windows.
            raise WindowsUnreachable()
        unknown = [m for m in modifiers if m not in CLICK_MODIFIERS]
        if unknown:
            raise SetupError(f"unknown modifiers {unknown}; any of {', '.join(CLICK_MODIFIERS)}")
        options = ([("--from" if command == "drag" else "--at"), self.point(at)] if at is not None else [])
        options += ["--modifiers", ",".join(modifiers)] if modifiers else []
        before = self.received_clicks()
        self.ax(command, query, *options, *rest)
        if before is not None:
            self.check_arrival(command, query, [*options, *rest], before)

    def received_clicks(self) -> Optional[Dict[str, int]]:
        """The presses and releases of the left and right buttons the copy has taken off its event queue so far
        (`axdrive clicks`, `SuiteClicks`: "left-down", "left-up", "right-down", "right-up"), or None where it cannot be
        read in the app: no socket, a row that measures the app (an in-app request changes it), or a copy built before
        the count existed. An in-app read that reads no window and changes nothing in the app."""
        if self.socket is None or getattr(self.row, "measures", False) is True:
            return None
        result = self.ax("clicks", check=False, backend=backends.IN_APP)
        words = result.stdout.split() if result.returncode == 0 else []
        try:
            counts = {words[i]: int(words[i + 1]) for i in range(0, len(words) - 1, 2)}
        except ValueError:
            return None
        return counts if {"left-down", "left-up", "right-down", "right-up"} <= counts.keys() else None

    def check_arrival(self, command: str, query: str, arguments: List[str], before: Dict[str, int]) -> None:
        """Waits up to `CLICK_ARRIVAL_BOUND` for the copy to count every press and release of the click `command` sent
        (`count` of them for a click with --count, one for a right click or a drag). A press that never arrived is sent
        once more, and the row's note says so; a press still missing, or a release missing after its press arrived
        (sending again would press twice), raises `ClickNotDelivered`, so the row never judges the app on a click the
        app never got."""
        button = "right" if command == "right-click" else "left"
        wanted = int(arguments[arguments.index("--count") + 1]) if "--count" in arguments else 1
        what = f"{command} on {query}"
        for attempt in (1, 2):
            presses = releases = 0
            deadline = time.monotonic() + CLICK_ARRIVAL_BOUND
            while True:
                after = self.received_clicks()
                if after is None:
                    return
                presses = after[f"{button}-down"] - before[f"{button}-down"]
                releases = after[f"{button}-up"] - before[f"{button}-up"]
                if (presses >= wanted and releases >= wanted) or time.monotonic() >= deadline:
                    break
                time.sleep(CLICK_ARRIVAL_STEP)
            if presses >= wanted and releases >= wanted:
                if attempt == 2:
                    self.row.note(f"the press of the {what} did not reach the app; sent once more, and it arrived")
                return
            received = f"the app received {presses} of {wanted} presses and {releases} of {wanted} releases"
            if presses >= wanted:
                raise ClickNotDelivered(f"the release did not reach the app: {what}, {received}")
            if attempt == 2:
                raise ClickNotDelivered(f"the press did not reach the app: {what}, sent twice, {received} the second time")
            before = after
            self.ax(command, query, *arguments)

    def scroll(self, query: str, by: int, times: int = 1, at: Optional[Tuple[float, float]] = None,
               lines: bool = False, real_pointer: bool = False) -> None:
        """Real scrolling over the element `query` finds: `times` scroll-wheel events of `by` points each (positive
        moves the content up, towards the end of a transcript), posted to this app's own process at the element's middle
        or at `at`, as a real click is; the pointer does not move. With `lines`, `by` counts a mouse wheel's notches in
        lines, and 0 is a notch that moves nothing up or down. With `real_pointer`, for a copy a row brought in front, the
        real pointer goes to the point and the wheel events go to the session there, after a check that the window in
        front under the point is the app's. The outside driver's (a locked screen skips the row)."""
        if self.row.driver == backends.IN_APP:
            raise WindowsUnreachable()
        if not isinstance(by, int) or (by == 0 and not lines) or abs(by) > 2000 or not 1 <= times <= 200:
            raise SetupError(f"scroll takes a distance of 1 to 2000 points and 1 to 200 events, not {by!r} x {times!r}")
        options = (["--by", str(by), "--times", str(times)] + (["--lines", "yes"] if lines else [])
                   + (["--at", self.point(at)] if at is not None else []) + self.real_pointer_options(real_pointer))
        self.ax("scroll", query, *options)

    def real_pointer_options(self, real_pointer: bool) -> List[str]:
        """The driver's options for a gesture of the real pointer, the one exception to lint rule L45 (the owner's lift of
        2026-11-21 while he travels): refused here, and again in the driver at the act (`realPointerAct`), unless the runner
        was started with --may-come-forward and the lead's marker that the owner is away exists; the driver also checks
        that the window in front under the point is the copy's. None for a gesture posted to the copy's process."""
        if not real_pointer:
            return []
        if not MAY_COME_FORWARD:
            raise Fail("the real pointer moves only for a row whose runner was started with --may-come-forward")
        if not OWNER_AWAY.exists():
            raise Fail(f"the real pointer moves only while the marker that the owner is away ({OWNER_AWAY}) exists")
        return ["--pointer", "real", "--may-come-forward", "yes", "--away-marker", str(OWNER_AWAY)]

    def resize(self, width: int, height: int) -> str:
        """Sets the app's standard window to `width` by `height` points through Accessibility, inside the built-in
        display's visible area; returns the driver's line (the size it took)."""
        if self.row.driver == backends.IN_APP:
            raise WindowsUnreachable()
        result = drive(["resize", str(self.pid), str(int(width)), str(int(height))], timeout=30)
        if result.returncode != 0:
            raise Fail(f"axdrive resize {width} {height}: {result.stderr.strip()}")
        return result.stdout.strip()

    def drawn(self, query: str, what: str) -> Dict[str, Any]:
        """What the view of the element `query` finds draws, read in the app from its layers, never from pixels: its
        layer's background colour, its sublayers' fills and their path boxes (`SuiteDrawnState`). `what` names it in the
        evidence. An in-app read."""
        if self.socket is None:
            raise SetupError(f"read what {what} draws: an in-app read needs a process the row launched")
        result = self.ax("drawn", query, check=False, backend=backends.IN_APP)
        if result.returncode != 0:
            raise Fail(f"read in-app what {what} draws: {result.stderr.strip()}")
        step = "drawn states read from the views' layers"
        if step not in self.row.in_app_steps:
            self.row.in_app_steps.append(step)
        lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
        if not lines:
            raise Fail(f"the app answered no drawn state for {what}")
        return json.loads(lines[0])

    def marks(self, query: str, what: str) -> List[Dict[str, Any]]:
        """The text fields of the element `query` finds and its descendants, each with the runs drawn with a background
        colour (a search result's marks), read in the app (`SuiteDrawnState.marks`): one dict per field with `text` and
        `marked` (start, length and text of each run). `what` names it in the evidence. An in-app read."""
        if self.socket is None:
            raise SetupError(f"read the marks of {what}: an in-app read needs a process the row launched")
        result = self.ax("marks", query, check=False, backend=backends.IN_APP)
        if result.returncode != 0:
            raise Fail(f"read in-app the marks of {what}: {result.stderr.strip()}")
        step = "marked text read from the views"
        if step not in self.row.in_app_steps:
            self.row.in_app_steps.append(step)
        return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]

    @staticmethod
    def point(at: Tuple[float, float]) -> str:
        if len(at) != 2 or any(not isinstance(v, (int, float)) or v < 0 for v in at):
            raise SetupError(f"a point is (x, y), points from the element's top-left, not {at!r}")
        return f"{at[0]:g},{at[1]:g}"

    def set(self, query: str, value: str) -> None:
        self.compare_query("set", query)
        self.ax("set", query, value)

    def select(self, query: str) -> None:
        """Selects the table row of the cell `query` finds, by the rule of `act_waiting`. A list redraws its rows while
        rooms arrive and change (the row of an invitation gives way to the joined room's as the join syncs), so a cell
        the row saw a moment before can be out of the window for that moment (B46, 2026-11-24, one run in eleven on a
        loaded Mac)."""
        self.compare_query("select", query)
        label = dict(part.split("=", 1) for part in query.split(";") if "=" in part).get("label", query)
        self.act_waiting("select", query, f"the list to show {label}", refused_again=True)

    def act_waiting(self, command: str, query: str, target: str, refused_again: bool = False) -> None:
        """The one rule of a press and a select, the same for every row. A target that is not there yet (the driver's
        status 2, no window; 3, no match; 5, the app did not answer the reads that look for it; each before anything is
        sent) is asked for again until TARGET_WAIT from the first ask. The press or select itself is sent once and the
        app has TARGET_WAIT to answer it; when it does not (status 8) the row fails and nothing is sent again, since a
        busy app acts on the call when it gets to it (H28, 2026-11-24: Continue was not answered within 5 s on a loaded
        Mac). Any other answer, the app's refusal among them, fails at once. A failure says what was waited for and for
        how long. On a locked screen (no windows for an outside client) a missing window is not waited for.
        With `refused_again` (a select), a selection the table did not take (the driver's "select did not take": the
        table holds another place than the row's, as while the sidebar swaps an invitation row for the joined room's)
        is asked for again by the same rule, from a fresh read of the cell (B46, gate 89, 2026-11-27: "the row is place
        1 of 3; the table holds places 2"; K24's own repair of 11-26 made shared)."""
        inside = self.in_app(command)
        started = time.monotonic()
        settings = {"AXDRIVE_ACTION_TIMEOUT": f"{TARGET_WAIT:g}"}

        def again(result: subprocess.CompletedProcess) -> bool:
            if result.returncode in TARGET_MISSING:
                return not (result.returncode == 2 and (inside or windows_unreachable()))
            return refused_again and result.returncode == 4 and result.stderr.strip().startswith(SELECT_NOT_TAKEN)

        result = self.ax(command, query, check=False, once=True, settings=settings)
        while again(result) and time.monotonic() - started < TARGET_WAIT:
            time.sleep(0.25)
            result = self.ax(command, query, check=False, once=True, settings=settings)
        if result.returncode == 0:
            return
        state = "still running" if alive(self.pid) else "no longer running"
        said = result.stderr.strip()
        if result.returncode in TARGET_MISSING:
            waited = TARGET_MISSING[result.returncode].format(target=target)
            said = f"waited {time.monotonic() - started:.1f} s for {waited} (TARGET_WAIT {TARGET_WAIT:g} s): {said}"
        elif again(result):
            said = f"waited {time.monotonic() - started:.1f} s for the table to take {target[len('the list to show '):]} (TARGET_WAIT {TARGET_WAIT:g} s): {said}"
        raise Fail(f"axdrive {command} {query}{' (in-app)' if inside else ''}: {said} (pid {self.pid} {state})")

    def press_found(self, what: str, find: Callable[[], Optional[Dict[str, Any]]]) -> Dict[str, Any]:
        """Presses the element `find` returns, found again from a fresh read of the tree just before each try and pressed
        by the path of that read, so a window that comes, goes or is renumbered between a row's read and its press meets
        the element as it is at the press, never a path read earlier (gate 87, 2026-11-27: B4 read the mention suggestion
        at w1, and 10 s later w1 named nothing). Waits as `act_waiting` does: until TARGET_WAIT for `find` to return an
        element the driver reaches; the press itself is sent once, and any other answer fails at once. Returns the
        element pressed."""
        started = time.monotonic()
        settings = {"AXDRIVE_ACTION_TIMEOUT": f"{TARGET_WAIT:g}"}
        said = "no element found"
        while True:
            node = find()
            if node is not None:
                query = f"path={node['path']}"
                self.compare_query("press", query)
                result = self.ax("press", query, check=False, once=True, settings=settings)
                if result.returncode == 0:
                    return node
                said = f"{node['path']}: {result.stderr.strip()}"
                if result.returncode not in TARGET_MISSING:
                    state = "still running" if alive(self.pid) else "no longer running"
                    raise Fail(f"axdrive press {what} at {said} (pid {self.pid} {state})")
            if time.monotonic() - started >= TARGET_WAIT:
                state = "still running" if alive(self.pid) else "no longer running"
                raise Fail(f"waited {time.monotonic() - started:.1f} s to press {what}, found again before each try "
                           f"(TARGET_WAIT {TARGET_WAIT:g} s): {said} (pid {self.pid} {state})")
            time.sleep(0.25)

    def menu(self, path: str) -> None:
        self.ax("menu", path)

    def alive(self) -> bool:
        return alive(self.pid)

    # Ending or stopping the app on purpose: the one way a row signals a process. A rows file never calls os.kill, a
    # signal function, pkill or killall, or imports _send (run.py refuses such a file, `rows_rules`).

    def signal(self, sig: int) -> None:
        """Sends `sig` to this app: only a process the row launched (`t.launch`) that still runs the row's own bundle,
        through the runner's one signal call (`_send`, which checks the pid again). Anything else raises SignalRefused
        and sends nothing. A process that already ended is not an error."""
        mine = any(app is self for app in getattr(self.row, "apps", []))
        bundle = os.path.realpath(self.row.bundle) + "/"
        if not mine or not valid_pid(self.pid) or not executable(self.pid).startswith(bundle):
            raise SignalRefused(f"refusing to signal pid {self.pid!r}: not a running app this row launched from {bundle}")
        try:
            _send(self.pid, sig)
        except ProcessLookupError:
            pass

    def kill(self, timeout: float = 30) -> None:
        """Ends the app at once, as `kill -9` does (SIGKILL: no clean-up of its own runs), and waits until it is gone."""
        self.signal(signal.SIGKILL)
        self.row.wait(f"the app (pid {self.pid}) to end after kill -9", lambda: not running(self.pid), timeout)

    def freeze(self) -> None:
        """Stops the app where it is (SIGSTOP), as a hung process: it answers nothing until `resume`."""
        self.signal(signal.SIGSTOP)

    def resume(self) -> None:
        """Lets a frozen app run on (SIGCONT)."""
        self.signal(signal.SIGCONT)

    # The questions the app may ask on the way out, in the order it asks them, each with the button that quits: "Quit
    # Fabric?" over a box that holds typed work or a choice (DESIGN.md 3.30.4, `FabricApplication`), found by the name
    # the app gives its sheet; then the notifications dialog, when quitting would stop notifications that arrive while
    # it is open, found by its button.
    QUIT_QUESTIONS = (("Quit Fabric?", "Quit"), (None, "Quit Anyway"))

    def quit(self, timeout: float = 20) -> float:
        """Quits through the app's own Quit menu item; returns the seconds until the process ended. When the app first
        asks whether to quit (`QUIT_QUESTIONS`), the step answers each question once with its quitting button, keeps
        the app's words in `asked` (both questions' words, in order, when it asked both) and quotes them in the
        evidence."""
        started = time.monotonic()
        name = plist_value(self.row.bundle, "CFBundleName")
        self.menu(f"{name}/Quit {name}")
        deadline = time.monotonic() + timeout
        answered: List[str] = []
        unanswered: List[str] = []
        while self.alive():
            # An ending app answers no Accessibility call: look only while it runs, and with a one-second timeout, so a
            # look that meets the end costs a second, not the driver's whole patience (7 s measured).
            for title, button in self.QUIT_QUESTIONS:
                if button in answered or not self.alive():
                    continue
                if title is not None:
                    sheet = self.find(role="AXSheet", exact=title, quick=True)
                    if not sheet:
                        continue
                    # The sheet's title is its name, which Accessibility does not list among its texts.
                    words = self.sheet_words(sheet["path"])
                    words = words if title in words else [title] + words
                    complaint = self.press_to_quit(f"role=AXButton;exact={button};within={sheet['path']}")
                else:
                    found = self.find(role="AXButton", exact=button, quick=True)
                    if not found:
                        continue
                    # The words of the sheet that holds the button: another box may still be open behind it.
                    tree = self.tree()
                    holders = [n["path"] for n in tree if n["role"] == "AXSheet" and found["path"].startswith(n["path"] + "/")]
                    words = self.sheet_words(max(holders, key=len, default="-"), tree)
                    complaint = self.press_to_quit(f"role=AXButton;exact={button}")
                answered.append(button)
                if complaint:
                    unanswered.append(f"{button}: {complaint}")
                    self.row.note(f"the press of {button} got no answer from the app ({complaint}); the step waits for "
                                  f"the app to end")
                said = ' '.join(words)
                self.asked = said if self.asked is None else f"{self.asked} {said}"
                self.row.note(f"Quit {'first ' if len(answered) == 1 else 'then '}asked: \u201c{said}\u201d; answered {button}")
            if time.monotonic() > deadline:
                pressed = f" (the press of {'; '.join(unanswered)})" if unanswered else ""
                raise Fail(f"the app process to end after Quit did not happen within {timeout:g} s{pressed}")
            time.sleep(0.2)
        return time.monotonic() - started

    def press_to_quit(self, query: str) -> str:
        """Presses `query`, a question's quitting button, and returns the driver's complaint, empty when the app answered.
        The press starts the app's quit, and an app inside AppKit's wait to terminate may not answer it within the
        driver's timeout (AXError -25204, seen on "Quit Fabric?"'s Quit on 2026-11-13), so the step judges the press by
        whether the process ends, as the composer's Add judges its press by the menu it opens."""
        self.compare_query("press", query)
        result = self.ax("press", query, check=False)
        return "" if result.returncode == 0 else result.stderr.strip()

    def sheet_words(self, sheet: str, tree: Optional[List[Dict[str, Any]]] = None) -> List[str]:
        """The texts the sheet at the path `sheet` shows, in the tree's order (read now unless `tree` is given)."""
        nodes = self.tree() if tree is None else tree
        return [n["value"] for n in nodes if n["path"].startswith(sheet + "/") and n["role"] == "AXStaticText" and n.get("value")]


# MARK: Crashes


# A test copy's crash file (Sources/FabricCrashFile): `crash-<role>-<pid>.txt` in its data root, written by the handler
# of a fatal signal, which then ends the process with CRASH_EXIT_BASE plus the signal instead of letting it die of it.
CRASH_FILE = re.compile(r"^crash-(app|agent)-(\d+)\.txt$")
CRASH_HEADER = re.compile(r"^fabric test crash: (\w+) \(signal (\d+)\) in the (\w+) role, pid (\d+)")
CRASH_EXIT_BASE = 96
# Where macOS writes the crash reports of the user's processes, in case a crash bypasses the handler.
DIAGNOSTIC_REPORTS = Path.home() / "Library" / "Logs" / "DiagnosticReports"
# Images whose frames say how the process crashed rather than where Fabric's code was: the handler and the signal
# trampoline, the Swift runtime's trap, and the C library's abort.
CRASH_MACHINERY = ("libsystem_platform", "libsystem_kernel", "libsystem_pthread", "libsystem_c", "libswiftCore",
                   "libdyld", "dyld")
CRASH_HANDLER_FRAMES = ("handleCrash", "_sigtramp")
# How long a row whose app died waits for macOS's report to appear when no crash file explains the death.
CRASH_REPORT_WAIT = 10.0
# The crash point every launch of this run traps at (`run.py --plant-crash`), or None.
PLANTED_CRASH: Optional[str] = None
# The search engine every launch of this run asks for (`run.py --search-engine`, or `ACCEPTANCE_SEARCH_ENGINE`), or None
# for the copy's shipped choice (the search file). The app forwards an explicit choice to its agent job.
# Suite bundles read the variable.
SEARCH_ENGINE: Optional[str] = None
# The variable a suite bundle reads the search switch from (`SearchEngineChoice.variable`).
SEARCH_ENGINE_VARIABLE = "FABRIC_SUITE_SEARCH_ENGINE"
# The engines the switch names (`SearchEngineChoice`'s raw values).
SEARCH_ENGINES = ("blind-index", "search-file")
# Every driver command that reads the copy's windows; each read is searched for the AutoFill list (`autofill_seen`).
AUTOFILL_READS = ("tree", "find", "texts", "audit", "frames", "focused")
# Whether a step may bring the test copy to the front (`notify.raise_app`): set only by run.py's --may-come-forward,
# and even then only after `forward_idle()` seconds without input at the Mac.
MAY_COME_FORWARD = False
FORWARD_IDLE = 600.0
# The lead's marker that the owner is away from this Mac and has given it to the work, in the main checkout's .build
# (every worktree's .tools links there): while it exists, other helpers' pointer events are the only input, so a raise
# need not wait for FORWARD_IDLE. The lead creates it on his word and deletes it the minute he is back; nothing else
# lowers the wait (2026-11-23: a raise refused all morning by helpers' pointer events, none of them his).
OWNER_AWAY = TOOLS.resolve().parent / ".build" / "owner-away"


def forward_idle() -> float:
    """Seconds without input at the Mac that a raise needs: none while `OWNER_AWAY` exists, else FORWARD_IDLE."""
    return 0.0 if OWNER_AWAY.exists() else FORWARD_IDLE


class Crash:
    """One crash of a row's process: from the copy's crash file or from a macOS crash report."""

    def __init__(self, source: str, role: str, pid: int, signal_name: str, frames: List[Tuple[str, str]], path: Path):
        self.source = source
        self.role = role
        self.pid = pid
        self.signal_name = signal_name
        # (image, symbol) from the crashing frame outwards.
        self.frames = frames
        self.path = path

    def top_frames(self, count: int = 3) -> List[str]:
        """The first `count` frames of the crash that are Fabric's or a framework's code, not the crash machinery."""
        own = [(image, symbol) for image, symbol in self.frames
               if not image.startswith(CRASH_MACHINERY) and not symbol.startswith(CRASH_HANDLER_FRAMES)]
        chosen = (own or self.frames)[:count]
        return [f"{symbol} ({image})" for image, symbol in chosen]

    def summary(self) -> str:
        return (f"the app crashed: {self.signal_name} in the {self.role} role (pid {self.pid}); top frames: "
                + " \u2190 ".join(self.top_frames()) + f" ({self.source} {self.path})")


def demangle(symbols: List[str]) -> List[str]:
    """Swift symbols as `swift-demangle --simplified` prints them; anything else as it was."""
    if not any(symbol.startswith(("$s", "_$s")) for symbol in symbols):
        return symbols
    try:
        result = subprocess.run(["/usr/bin/xcrun", "swift-demangle", "--simplified"], capture_output=True, text=True,
                                timeout=60, input="\n".join(symbols) + "\n")
    except (OSError, subprocess.SubprocessError):
        return symbols
    lines = result.stdout.splitlines()
    return lines if result.returncode == 0 and len(lines) == len(symbols) else symbols


def read_crash_file(path: Path) -> Optional[Crash]:
    """The crash a copy's crash file records, or None when the file holds no account."""
    try:
        lines = path.read_text(errors="replace").splitlines()
    except OSError:
        return None
    header = next((CRASH_HEADER.match(line) for line in lines if CRASH_HEADER.match(line)), None)
    if header is None:
        return None
    entries: List[Tuple[str, str, str]] = []
    loaded: Dict[str, Tuple[str, str]] = {}
    section = ""
    for line in lines:
        # `backtrace_symbols_fd`: "<n> <image> 0x<address> <symbol> + <offset>"; then "image <load address> <path>".
        # A stack frame's address is a return address, named by the byte before it (the call), as crash tools do; the
        # interrupted frame's is the faulting instruction itself, and the stack repeats it after the trampoline.
        parts = line.split()
        if line in ("crashed at:", "stack:"):
            section = line
        elif len(parts) >= 4 and parts[0].isdigit() and parts[2].startswith("0x"):
            address = parts[2] if section == "crashed at:" else hex(max(int(parts[2], 16) - 1, 0))
            if section == "stack:" and entries and entries[0][1] == parts[2]:
                continue
            entries.append((parts[1], address, " ".join(parts[3:]).rsplit(" + ", 1)[0]))
        elif len(parts) >= 3 and parts[0] == "image" and parts[1].startswith("0x"):
            image_path = line.split(" ", 2)[2]
            loaded[Path(image_path).name] = (parts[1], image_path)
        elif line == "end of stack":
            break
    names = demangle([symbol for _, _, symbol in entries])
    for image, (base, image_path) in loaded.items():
        positions = [i for i, (name, _, _) in enumerate(entries) if name == image]
        if not positions or not Path(image_path).is_file():
            continue
        # atos reads the image file only (it attaches to nothing) and names internal symbols too.
        try:
            named = subprocess.run(["/usr/bin/atos", "-o", image_path, "-l", base] + [entries[i][1] for i in positions],
                                   capture_output=True, text=True, timeout=60)
        except (OSError, subprocess.SubprocessError):
            continue
        answers = named.stdout.splitlines()
        if named.returncode == 0 and len(answers) == len(positions):
            for i, answer in zip(positions, answers):
                if not answer.startswith("0x"):
                    names[i] = answer.split(" (in ", 1)[0]
    frames = [(image, name) for (image, _, _), name in zip(entries, names)]
    return Crash("crash file", header.group(3), int(header.group(4)), header.group(1), frames, path)


def system_crash_reports(since: datetime, identifiers: Sequence[str],
                         folder: Optional[Path] = None) -> List[Crash]:
    """macOS's crash reports written since `since` for a process signed under one of `identifiers` (the report names a
    crashed agent by its signing identifier only), with the crashed thread's frames as the report symbolises them."""
    folder = folder or DIAGNOSTIC_REPORTS
    found: List[Crash] = []
    try:
        candidates = [p for p in folder.glob("*.ips") if p.stat().st_mtime >= since.timestamp() - 1]
    except OSError:
        return found
    for path in sorted(candidates):
        try:
            with open(path, errors="replace") as handle:
                header = json.loads(handle.readline())
                body = json.loads(handle.read())
        except (OSError, ValueError):
            continue
        if not isinstance(body, dict) or not ({header.get("bundleID"), body.get("codeSigningID")} & set(identifiers)):
            continue
        images = body.get("usedImages") or []
        threads = body.get("threads") or []
        index = body.get("faultingThread", 0)
        thread = threads[index] if isinstance(index, int) and index < len(threads) else {}
        frames = []
        for frame in thread.get("frames", []):
            position = frame.get("imageIndex", -1)
            image = images[position].get("name", "?") if 0 <= position < len(images) else "?"
            frames.append((image, frame.get("symbol", hex(frame.get("imageOffset", 0)))))
        exception = body.get("exception") or {}
        role = "agent" if "--fabric-role=agent" in json.dumps(body.get("procArgs", "")) or not header.get("bundleID") \
            else "app"
        found.append(Crash("macOS crash report", role, int(body.get("pid", 0)),
                           exception.get("signal") or exception.get("type") or "crash", frames, path))
    return found


# MARK: A row's scope


class Row:
    """One row's run: its folder, server, bundle copy, data root, launches and evidence; cleans up after itself."""

    def __init__(self, instance: Instance, row_id: str, identity: str, bundles: Dict[str, Path], hidden: bool = False,
                 frames: str = "timer", driver: str = backends.OUTSIDE, comparison: Optional[backends.Comparison] = None,
                 place: bool = True, measures: bool = False):
        # Whether the row measures the app (`row(..., measures=True)`): it then makes no in-app request (`App.ax`).
        self.measures = measures
        # Whether the row takes a place among the rows running on this Mac (`RowPlace`) at its first launch: every row
        # does; the permission commands, which only start the test identity's self-tests, do not wait for one.
        self.uses_place = place
        # The driver's backend for the row's own app (`backends.choose`), and in a comparison run the record of how the
        # in-app backend differs from the outside one.
        self.driver = driver
        self.comparison = comparison
        # The steps done through the in-app backend on purpose (`App.in_app_menu`), named on the result line.
        self.in_app_steps: List[str] = []
        # With AXDRIVE_REFERENCE set, every outside read is checked against that older driver (`DriverCheck`).
        self.driver_check: Optional[DriverCheck] = (DriverCheck(os.environ["AXDRIVE_REFERENCE"])
                                                    if os.environ.get("AXDRIVE_REFERENCE") else None)
        self.instance = instance
        self.id = row_id
        self.identity = identity
        self.folder = instance.folder / row_id
        self.folder.mkdir(parents=True, exist_ok=True)
        self.root = self.folder / "root"
        self.root.mkdir(exist_ok=True)
        self.keychain_run = f"acceptance-{instance.number}-{secrets.token_hex(4)}"
        self.source = bundles[identity]
        # The copy lives at one path per instance and identity, the same for every row and run (`app_folder`); the
        # notification test identity's is its one fixed bundle instead (`install_notify_identity`).
        self.app_folder = app_folder(instance, identity)
        self.bundle = self.app_folder / "Fabric.app"
        # Steps that end something the row started besides the apps (a matrix-nio peer), run first by the clean-up.
        self.cleanups: List[Callable[[], None]] = []
        # The self-test processes the row started (`self_test`), which the clean-up stops if one still runs.
        self.self_tests: List[int] = []
        self.evidence: List[str] = []
        self.hidden = hidden
        # Where the windows' frames come from (`row(frames=...)`): "timer" or "display".
        self.frames = frames
        self.servers: List[Server] = []
        self.apps: List[App] = []
        self.started = time.monotonic()
        self.wall_start = datetime.now()
        self.watches: List[LogWatch] = []
        # Whether a read found the windows unreachable (`windows_unreachable`) during the row.
        self.blind = False
        # The row's place among the rows running on this Mac, taken at its first launch (`RowPlace`).
        self.place: Optional[RowPlace] = None
        # What could make macOS show its background-activity notice for this row's copy, started at the first launch.
        self.background: Optional[BackgroundWatch] = None
        if identity in OWNER_IDENTITIES:
            raise SetupError(f"refusing a row under the owner's identity {identity}")
        # The launchd runner's refusals before this row, so the clean-up fails on the row's own (`LaunchdRunner`).
        self.launchd_refused = len(instance.launchd.refused) if instance.launchd else 0
        self.launchd_answered = len(instance.launchd.history) if instance.launchd else 0
        if identity == NOTIFYING:
            self.bundle = install_notify_identity(self.source)
            clear_defaults(identity)
            return
        if self.app_folder.exists():
            stop_processes(self.app_folder)
            shutil.rmtree(guarded_folder(self.app_folder))
        # After the copy's old processes are gone, which could write their cached settings back on the way out.
        clear_defaults(identity)
        self.app_folder.mkdir(parents=True)
        run(["/bin/cp", "-cR", str(self.source), str(self.bundle)])

    # Evidence and waits

    def note(self, text: str) -> None:
        self.evidence.append(text)

    def crashes(self, passed: bool) -> List[Crash]:
        """Every crash of the row's processes: the crash files in the row's data roots (a test copy's handler wrote
        them), then macOS's crash reports since the row began for the row's identity, for a crash that bypassed the
        handler. When the row did not pass and one of its apps died without a crash file, macOS's report is waited for
        up to CRASH_REPORT_WAIT seconds, since ReportCrash writes it after the process is gone."""
        found = [crash for path in sorted(self.folder.glob("root*/crash-*.txt")) if CRASH_FILE.match(path.name)
                 for crash in [read_crash_file(path)] if crash is not None]
        explained = {crash.pid for crash in found}
        died = [app.pid for app in getattr(self, "apps", []) if not alive(app.pid) and app.pid not in explained]
        deadline = time.monotonic() + (CRASH_REPORT_WAIT if died and not passed else 0)
        while True:
            reports = [crash for crash in system_crash_reports(self.wall_start, [self.identity])
                       if crash.pid not in explained]
            if reports or time.monotonic() >= deadline:
                return found + reports
            time.sleep(0.5)

    def check(self, condition: bool, evidence: str) -> None:
        if not condition:
            raise Fail(evidence)
        self.note(evidence)

    def wait(self, what: str, predicate: Callable[[], Any], timeout: float, interval: float = 0.25) -> Any:
        deadline = time.monotonic() + timeout
        last_error: Optional[Exception] = None
        while True:
            try:
                value = predicate()
                if value:
                    return value
            except (matrix.MatrixError, OSError, ReadFailed) as error:
                # A read of the window that failed is read again until the bound, never taken as an answer.
                last_error = error
            if time.monotonic() > deadline:
                suffix = f" (last error: {last_error})" if last_error else ""
                raise Fail(f"{what} did not happen within {timeout:g} s{suffix}")
            time.sleep(interval)

    # Parts

    def server(self, extra_config: Sequence[str] = ()) -> Server:
        """A new homeserver of the run's kind (`Instance.homeserver`) on the instance's next port. `extra_config`: for
        tuwunel, lines added to its `[global]` section; for Synapse, YAML lines of a second configuration file whose
        top-level keys replace the runner's (`password_config: {enabled: false}`)."""
        kind = SynapseServer if self.instance.homeserver == "synapse" else Server
        server = kind(self.folder / f"server{len(self.servers)}", self.instance.port_base + len(self.servers), extra_config)
        self.servers.append(server.start())
        return server

    def new_root(self) -> Path:
        """Moves the row onto a fresh data root and keychain run (another first launch)."""
        self.root = self.folder / f"root{len(list(self.folder.glob('root*'))) + 1}"
        self.root.mkdir()
        self.keychain_run = f"acceptance-{self.instance.number}-{secrets.token_hex(4)}"
        return self.root

    def launch_environment(self, frames: str, attention: str, own_agent_job: bool) -> Dict[str, str]:
        """The test settings a launch of the row's copy gets (`launch`): its data root, keychain run, display and agent
        label, the runner's launchd socket unless `own_agent_job` (which needs the instance's job unloaded), the frame
        source, the attention stand-in, the in-app driver's socket, and the run's search engine when it names one."""
        env = {"FABRIC_DATA_ROOT": str(self.root), "FABRIC_KEYCHAIN_RUN": self.keychain_run,
               "FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_AGENT_LABEL": self.instance.label}
        if own_agent_job:
            if job(self.instance.label) is not None:
                raise SetupError(f"own_agent_job needs the instance's job {self.instance.label} unloaded first")
        elif self.instance.launchd is not None:
            # The copy asks the runner to run its agent job's launchctl commands (`LaunchdRunner`).
            env[LAUNCHD_VARIABLE] = str(self.instance.launchd.socket)
        if frames == "timer":
            env["FABRIC_SUITE_FRAMES"] = "timer"
        if attention not in ATTENTION_VALUES:
            # No launch reads the owner's own facts: a copy always has a stand-in person (`DEFAULT_ATTENTION`).
            raise SetupError(f"attention must be one of {', '.join(ATTENTION_VALUES)}, not {attention!r}")
        env["FABRIC_SUITE_ATTENTION"] = attention
        env["FABRIC_SUITE_DRIVER"] = str(self.root / "driver" / "socket")
        if PLANTED_CRASH:
            env["FABRIC_CRASH_POINTS"] = f"{PLANTED_CRASH}=trap"
        if SEARCH_ENGINE:
            env[SEARCH_ENGINE_VARIABLE] = SEARCH_ENGINE
        return env

    def suite_arguments(self) -> List[str]:
        """The arguments every launch of this row's copy passes (`suite_launch_arguments`), or none when the row turned
        them off on purpose (`without_suite_arguments`)."""
        return [] if getattr(self, "suite_arguments_off", False) else suite_launch_arguments()

    def without_suite_arguments(self, why: str) -> None:
        """From now on this row launches its copies without the shared launch arguments, on purpose: a row mode that shows
        what the copy does with its own in-process settings alone (K11's `FABRIC_K11_LAUNCH_ARGUMENTS=off`). Noted."""
        self.suite_arguments_off = True
        self.note(f"launches WITHOUT scripts/suite-launch-arguments, on purpose: {why}")

    def launch(self, agent: bool = True, extra_env: Optional[Dict[str, str]] = None, hidden: bool = False,
               frames: Optional[str] = None, arguments: Optional[List[str]] = None,
               attention: str = DEFAULT_ATTENTION, own_agent_job: bool = False) -> App:
        """Launches a new UI-role process of the row's bundle on the row's data root, in the background (`hidden`:
        with its windows hidden, so no display shows them). `frames` overrides the row's frame source for this launch:
        "timer" refreshes the window whether or not a display shows it (`FABRIC_SUITE_FRAMES=timer`), "display" keeps
        the window's display link, whose window is then placed and raised on the built-in display before each read.
        `arguments` go to that process alone; AppKit reads `-Key value` pairs among them as the process's own defaults
        (`-AppleInterfaceStyle Dark`). No row registers anything through Service Management, which would change the
        owner's own background-item record: the agent is always the instance's launchd job (`refuse_unless_contained`).
        `attention` starts the copy with a stand-in person (`FABRIC_SUITE_ATTENTION`): "attended" counts the main window
        as looked at (active, key, recent input) so read receipts go out and the person is online, "idle" as nobody
        there (away, no receipt, the window not looked at, as a copy's window always was); `App.set_attention` switches
        it while the app runs. A launch that names none gets `DEFAULT_ATTENTION`, "idle": no copy ever reads the owner's
        own input idle time, lock or sleep.

        `own_agent_job`: the copy runs its agent job's launchctl commands itself instead of asking the runner
        (`LaunchdRunner`), so the job is tied to the copy's process, as the shipping app's own registration ties its
        agent; a row uses it only to read what that tie shows (the Dock keeps the tile of a copy whose agent is its own
        "running" after Quit, E4). The instance's job must not be loaded (the copy's own load would fail and leave the
        job the runner's), and the row stops the job well within BACKGROUND_AFTER of the copy's quit, before macOS can
        record the copy as an app with background activity; `BackgroundWatch` fails the clean-up otherwise."""
        if self.driver == backends.OUTSIDE and windows_unreachable():
            raise WindowsUnreachable()
        if self.place is None:
            self.place = RowPlace(self)
            self.place.take()
        if self.background is None:
            self.background = BackgroundWatch(self)
        frames = frames or self.frames
        if frames not in FRAME_SOURCES:
            raise SetupError(f"frames must be one of {', '.join(FRAME_SOURCES)}, not {frames!r}")
        env = self.launch_environment(frames, attention, own_agent_job)
        env.update(extra_env or {})
        self.refuse_unless_contained(env)
        hidden = hidden or self.hidden
        command = [str(AXDRIVE), "launch", str(self.bundle)] + (["--hide"] if hidden else [])
        for key, value in env.items():
            command += ["--env", f"{key}={value}"]
        # The shared `-Key value` settings first, the row's own arguments next, the flag that takes no value last:
        # AppKit reads an argument that starts with "-" as a key and the next argument as its value, and anything left
        # over as a file to open, and a launch that opens a file is not hidden (row A9, 2026-11-17: with
        # `--no-agent-registration` in front, "NO" was opened as a document from 18:41). `copy_launch_arguments` refuses
        # any list that would still leave something over.
        flags = [] if agent else ["--no-agent-registration"]
        for argument in copy_launch_arguments(self.suite_arguments(), arguments or [], flags):
            command += ["--arg", argument]
        launched_at = datetime.now()
        launch = run(command, check=False, timeout=90)
        answer = (launch.stdout.strip().splitlines() or [""])[-1] if launch.returncode == 0 else launch.stderr.strip()
        pid = launched_process(answer, self.bundle)
        if not pid:
            # No process of the row's bundle came of it (the driver prints -1 then): never record it as the app.
            refusal = launch_refusal(self.bundle, launched_at)
            if refusal:
                raise LaunchRefused(refusal)
            raise Fail(f"the launch of {self.bundle.name} reported no running process of it ({answer[-200:]})")
        app = App(self, pid, launched=not hidden and frames == "display",
                  socket=Path(env["FABRIC_SUITE_DRIVER"]) if env.get("FABRIC_SUITE_DRIVER") else None)
        self.apps.append(app)
        if not hidden:
            try:
                self.wait("the app's first window", lambda: app.tree(1), 30)
            except Fail:
                refusal = launch_refusal(self.bundle, launched_at)
                if refusal:
                    raise LaunchRefused(refusal) from None
                raise
        return app

    def system_events(self) -> Dict[str, str]:
        """The launch setting (`FABRIC_SUITE_SYSTEM_EVENTS`) under which the row's copy, and the agent its launchd job
        runs, take the runner's stand-ins for the Mac's sleep, wake and network path (`system_note`) beside the system's
        own: distributed notes under a prefix of the run's own, which nothing else on the Mac observes."""
        self.events_prefix = f"app.fabric.test.{self.keychain_run}.events"
        return {"FABRIC_SUITE_SYSTEM_EVENTS": self.events_prefix}

    def system_note(self, note: str) -> float:
        """Posts the stand-in `note` (willSleep, didWake, pathLost or pathRestored) to the copy and agent launched with
        `system_events()`, delivered at once; returns the monotonic time it was posted. A stand-in only: the Mac does not
        sleep and its network is untouched (`SuiteSystemEvents` says what that leaves out)."""
        if note not in SYSTEM_NOTES:
            raise SetupError(f"note must be one of {', '.join(SYSTEM_NOTES)}, not {note!r}")
        if not getattr(self, "events_prefix", None):
            raise SetupError("system_note needs a launch with t.system_events() first")
        posted = time.monotonic()
        result = run([str(AXDRIVE), "system-note", f"{self.events_prefix}.{note}"], check=False, timeout=30)
        if result.returncode != 0:
            raise Fail(f"axdrive system-note {note}: {result.stderr.strip()}")
        self.note(f"stand-in {note} posted to the copy and its agent (a distributed note of the run's own; the Mac "
                  f"{'did not sleep' if note in ('willSleep', 'didWake') else 'kept its network'})")
        return posted

    def choose_files(self, *files: Path) -> Dict[str, str]:
        """Empties the row's chooser folder and copies `files` into it; returns the launch setting
        (`FABRIC_SUITE_CHOOSE`) under which the app shows no open or save panel: an open request answers the folder's
        files sorted by name, a save request writes the suggested name into the folder. Calling it again while the app
        runs changes what the next request answers."""
        folder = self.folder / "choose"
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir()
        for file in files:
            shutil.copy2(file, folder / file.name)
        return {"FABRIC_SUITE_CHOOSE": str(folder)}

    def self_test(self, name: str, timeout: float = 40,
                  waiting: Optional[Callable[[float], None]] = None) -> List[Dict[str, Any]]:
        """Runs the suite self-test `name` in a new hidden process of the row's bundle on the row's data root, waits at
        most `timeout` seconds for it to exit and returns its report lines; `waiting` is called with the seconds waited
        so far, every tenth of a second while it runs. The self-tests run before the app takes `app.lock`, so they run
        beside the row's app and agent."""
        if self.place is None and self.uses_place:
            self.place = RowPlace(self)
            self.place.take()
        report = self.folder / f"self-test-{secrets.token_hex(4)}.jsonl"
        env = {"FABRIC_DATA_ROOT": str(self.root), "FABRIC_KEYCHAIN_RUN": self.keychain_run, "FABRIC_WINDOW_SCREEN": "builtin",
               "FABRIC_AGENT_LABEL": self.instance.label, "FABRIC_APP_REPORT": str(report)}
        self.refuse_unless_contained(env)
        command = [str(AXDRIVE), "launch", str(self.bundle), "--hide"]
        for argument in copy_launch_arguments(self.suite_arguments(), ["--self-test", name], []):
            command += ["--arg", argument]
        for key, value in env.items():
            command += ["--env", f"{key}={value}"]
        answer = run(command, timeout=90).stdout.strip().splitlines()
        # 0 when the self-test already ended (or never started): its report says which.
        pid = launched_process(answer[-1] if answer else "", self.bundle)
        if pid:
            self.self_tests.append(pid)
        started = time.monotonic()
        deadline = started + timeout
        while pid and alive(pid):
            if time.monotonic() > deadline:
                self.signal(pid, signal.SIGKILL)
                raise Fail(f"the self-test {name} did not end within {timeout:g} s")
            if waiting is not None:
                waiting(time.monotonic() - started)
            time.sleep(0.1)
        lines = [json.loads(line) for line in report.read_text().splitlines() if line.startswith("{")] if report.exists() else []
        report.unlink(missing_ok=True)
        if not any(line.get("event") == "selfTest" and line.get("outcome") == "passed" for line in lines):
            raise Fail(f"the self-test {name} did not pass: {lines}")
        return lines

    def delivered(self) -> List[Dict[str, Any]]:
        """Every notification Notification Center holds for the row's bundle identifier, with its text, read by a
        process of that identifier (the only kind that may list them): identifier, category, thread, title, subtitle,
        body, activation (the x-fabric-open URL) and deliveredMilliseconds."""
        lines = self.self_test("delivered-notifications")
        listed = next((line["notifications"] for line in lines if line.get("event") == "delivered"), None)
        if listed is None:
            # A self-test that listed nothing is no read of Notification Center: never "no notification there".
            raise Fail(f"the delivered-notifications self-test answered no list: {[l.get('event') for l in lines][:6]}")
        return listed

    def remove_notifications(self) -> int:
        """Removes every delivered and pending notification of the row's identifier; returns how many the center still
        lists afterwards (0 once the removal took)."""
        lines = self.self_test("remove-notifications")
        return len(next((line["notifications"] for line in lines if line.get("event") == "delivered"), []))

    def notification_permission(self) -> Dict[str, Any]:
        """The test identity's notification permission as macOS reports it to a process of it: status (authorized,
        denied, notDetermined, provisional, ephemeral), alerts (enabled, disabled) and alertStyle (none, banner,
        alert). Reading it never asks for it."""
        lines = self.self_test("notification-permission")
        return next((line for line in lines if line.get("event") == "notificationPermission"), {})

    def request_notification_permission(self, waiting: Optional[Callable[[float], None]] = None) -> Dict[str, Any]:
        """Asks macOS for the test identity's notification permission and returns it as `notification_permission` does.
        macOS shows its prompt while the permission is undecided, and the self-test waits up to PERMISSION_ANSWER_SECONDS
        for the answer (`SelfTest.bound`), calling `waiting` meanwhile (`self_test`). Only `scripts/acceptance.sh
        --request-notification-permission`, the owner's one grant at the Mac, calls this; no row does."""
        if self.identity != NOTIFYING:
            raise SetupError(f"only the notification test identity {NOTIFYING} asks for the permission, not {self.identity}")
        lines = self.self_test("request-notification-permission", timeout=PERMISSION_ANSWER_SECONDS + 20, waiting=waiting)
        return next((line for line in lines if line.get("event") == "notificationPermission"), {})

    def require_notification_permission(self) -> None:
        """Skips a notification row with one line when the test identity may not post: only the owner can grant it."""
        permission = self.notification_permission()
        if not permission_given(permission):
            raise Skip(f"{NOTIFYING} has no notification permission (status {permission.get('status', '?')}, alerts "
                       f"{permission.get('alerts', '?')}); only the owner can grant it, once, at the Mac: "
                       f"scripts/acceptance.sh --request-notification-permission")
        self.note(f"{NOTIFYING} may post: status authorized, alert style {permission.get('alertStyle', '?')}")

    def clear_notifications(self) -> None:
        """Takes every notification of the test identity off Notification Center (banners and the list) once the row's
        app and agent are gone, through the bundle's own removal, and says so in the evidence."""
        deadline = time.monotonic() + 10
        while any(running(app.pid) for app in self.apps) and time.monotonic() < deadline:
            time.sleep(0.1)
        left = self.remove_notifications()
        self.note(f"clean-up: Notification Center lists {left} notifications of {NOTIFYING} after the removal")
        if left:
            raise Fail(f"{left} notifications of {NOTIFYING} are still listed after the clean-up")

    def adopt(self, pid: int) -> "App":
        """The app process the row's agent started for it (a notification click launches the app), as one of the row's
        apps: only a process running the row's bundle's own executable, not the agent role and not a self-test."""
        command = run(["/bin/ps", "-o", "command=", "-p", str(pid)], check=False).stdout.strip() if valid_pid(pid) else ""
        if executable(pid) != os.path.realpath(self.bundle / "Contents" / "MacOS" / "Fabric") \
                or "--fabric-role=agent" in command or "--self-test" in command:
            raise SignalRefused(f"refusing to adopt pid {pid!r}: not an app process of the row's bundle")
        app = App(self, pid)
        self.apps.append(app)
        return app

    def signal(self, pid: int, sig: int) -> None:
        """Sends `sig` to a process of the row that is not an app (an app ends or stops through `App.kill`,
        `App.freeze` and `App.resume`): the agent its instance's launchd job runs, or a self-test it started, and only
        while that process runs the row's own bundle. Anything else is refused before a signal is sent (`_send`, the
        runner's one place that signals, checks the pid again). For E8 and E10, which crash or freeze the agent, and A13,
        which sends it the SIGTERM launchd sends at a log out."""
        bundle = os.path.realpath(self.bundle) + "/"
        agent = self.agent_pid()
        own = set(self.self_tests) | ({agent} if agent else set())
        if not valid_pid(pid) or pid not in own or not executable(pid).startswith(bundle):
            raise SignalRefused(f"refusing to signal pid {pid!r}: not the row's agent or self-test running {bundle}")
        _send(pid, sig)

    def refuse_unless_contained(self, env: Dict[str, str]) -> None:
        """Refuses a launch that could run as the real app: a bundle other than the row's copy, one assembled without
        `--suite gui` (it would ignore the data root and use the channel's folder, keychain and login item), an
        identifier other than the row's, or a data root, keychain run or agent label outside the instance's own."""
        problems = []
        identifier = plist_value(self.bundle, "CFBundleIdentifier")
        if identifier in OWNER_IDENTITIES or self.identity in OWNER_IDENTITIES:
            problems.append(f"the bundle is under the owner's identity {identifier}")
        fixed = self.identity == NOTIFYING and os.path.realpath(self.bundle) == os.path.realpath(NOTIFY_BUNDLE)
        if self.bundle != app_folder(self.instance, self.identity) / "Fabric.app" and not fixed:
            problems.append(f"the bundle {self.bundle} is not the row's copy")
        if plist_value(self.bundle, "FabricTestSuite") != SUITE:
            problems.append("the bundle was assembled without --suite gui, so it would run as the real app")
        if plist_value(self.bundle, "CFBundleIdentifier") != self.identity:
            problems.append(f"the bundle's identifier is not {self.identity}")
        if not env.get("FABRIC_DATA_ROOT", "").startswith(str(self.instance.folder) + "/"):
            problems.append("the data root is not inside the instance folder")
        if env.get("FABRIC_SUITE_DRIVER") and not env["FABRIC_SUITE_DRIVER"].startswith(env.get("FABRIC_DATA_ROOT", "") + "/"):
            problems.append("the in-app driver's socket is not inside the data root")
        if not env.get("FABRIC_KEYCHAIN_RUN") or env.get("FABRIC_AGENT_LABEL") != self.instance.label:
            problems.append("the keychain run or the agent's launchd label is not the instance's")
        if env.get(LAUNCHD_VARIABLE) and (self.instance.launchd is None
                                          or env[LAUNCHD_VARIABLE] != str(self.instance.launchd.socket)):
            problems.append("the launchd runner's socket is not the instance's")
        if "FABRIC_SUITE_CHOOSE" in env and not env["FABRIC_SUITE_CHOOSE"].startswith(str(self.instance.folder) + "/"):
            problems.append("the file chooser's folder is not inside the instance folder")
        if "FABRIC_SUITE_TRUST" in env and not env["FABRIC_SUITE_TRUST"].startswith(env.get("FABRIC_DATA_ROOT", "") + "/"):
            problems.append("the certificate authority the copy is to trust is not inside the data root")
        if problems:
            raise SetupError("refusing to launch: " + "; ".join(problems))

    # How a quit event reached the copy (`quit_event`): sent by the outside driver, or by the copy to itself.
    QUIT_OUTSIDE, QUIT_SELF = "outside", "self"

    def quit_event(self, pid: int, logout: bool = False) -> str:
        """Delivers the quit Apple event to the copy `pid`, with loginwindow's log-out reason when `logout`, as the system
        does at log out and a script's `tell application id … to quit` does, by one of two paths, neither of which can
        ask the person at the Mac anything, and nothing else: the outside driver sends it only when macOS says no
        Automation consent is needed (`AEDeterminePermissionToAutomateTarget`, never asking) and with
        `kAEDoNotPromptForUserConsent`; otherwise (it answered "would ask", exit 5, nothing sent) the copy's in-app
        driver has the app send the same event to its own process (`quit-event`), which needs no consent and is sent
        with the same flag. `NSRunningApplication.terminate()` is never used: it sends the event from the caller
        without that flag, so it could ask. Returns the path taken (`QUIT_OUTSIDE` or `QUIT_SELF`)."""
        if not valid_pid(pid):
            raise SignalRefused(f"refusing to send a quit event to pid {pid!r}")
        reason = ["logout"] if logout else []
        try:
            # The driver's own consent check answers or gives up in 5 s; 15 s bounds the whole call.
            result = run([str(AXDRIVE), "quit-event", str(pid)] + reason, check=False, timeout=QUIT_EVENT_TIMEOUT)
        except subprocess.TimeoutExpired:
            raise Fail(f"axdrive quit-event {pid} did not end within {QUIT_EVENT_TIMEOUT:.0f} s (nothing is known to have "
                       f"been sent to pid {pid}; the driver's consent check is bounded at 5 s, so the driver itself hung)") from None
        if result.returncode == 0 and result.stdout.strip() == "sent":
            return self.QUIT_OUTSIDE
        if result.returncode != 5 or not result.stdout.startswith("would ask"):
            raise Fail(f"axdrive quit-event {pid}: exit {result.returncode}: {result.stderr.strip() or result.stdout.strip()}")
        mine = next((app for app in self.apps if app.pid == pid and app.socket is not None), None)
        if mine is None:
            raise SetupError(f"a quit event to pid {pid} would ask for Automation consent from outside "
                             f"({result.stdout.strip()}), and the row did not launch it, so it has no in-app socket to "
                             f"deliver it by; nothing was sent or prompted")
        answer = mine.ax("quit-event", *reason, check=False, backend=backends.IN_APP)
        if answer.returncode != 0 or answer.stdout.strip() != f"sending {'logout' if logout else 'quit'}":
            raise Fail(f"the copy's in-app driver did not take the quit event: exit {answer.returncode}: "
                       f"{answer.stderr.strip() or answer.stdout.strip()}")
        return self.QUIT_SELF

    def onscreen_windows(self, pid: int) -> int:
        """How many of `pid`'s windows show at the normal level: from the window server, or on the in-app backend from
        the app itself (the window server lists no window of the app while the screen is locked)."""
        mine = next((app for app in self.apps if app.pid == pid), None)
        if mine is not None and mine.in_app("onscreen"):
            return int(mine.ax("onscreen").stdout.strip() or "0")
        return int(drive(["onscreen", str(pid)], check=True).stdout.strip() or "0")

    def stores(self) -> List[Path]:
        """The account stores of the row's data root (`store.sqlite`; the inbox beside it is where a process that does
        not own the account hands its commands to the owner, so both have it open)."""
        return sorted(self.root.glob("accounts/*/store.sqlite"))

    def store_writers(self) -> Dict[int, str]:
        """The processes with a writer connection on an account store of the row (`store_ownership`), with their command
        names: who writes the store now. A read-write descriptor SQLite parked for a closed writer connection is not
        one."""
        writers: Dict[int, str] = {}
        for reading in self.store_ownership():
            writers.update(reading.writers)
        return writers

    def store_ownership(self) -> List["StoreOwnership"]:
        """How each account store of the row is owned now, as the kernel lists the open files (`lsof`)."""
        return store_ownership(self.stores())

    def connected(self, pid: int, port: int) -> bool:
        """Whether `pid` has an established TCP connection to the server on `port` (lsof)."""
        out = run(["/usr/sbin/lsof", "-a", "-p", str(pid), f"-iTCP@127.0.0.1:{port}", "-sTCP:ESTABLISHED", "-F", "p"],
                  check=False).stdout
        return f"p{pid}" in out

    def watch_log(self, predicate: str) -> "LogWatch":
        watch = LogWatch(predicate)
        self.watches.append(watch)
        return watch

    def agent(self) -> Optional[Dict[str, str]]:
        return job(self.instance.label)

    def agent_pid(self) -> Optional[int]:
        state = self.agent()
        if state and state.get("pid", "").isdigit():
            return int(state["pid"])
        return None

    def log(self, predicate: str, since: Optional[datetime] = None) -> List[Dict[str, Any]]:
        """Unified log entries since `since` (the row's start by default) matching `predicate`, as /usr/bin/log
        prints them in ndjson (`log` is a zsh builtin, so the full path)."""
        start = (since or self.wall_start).strftime("%Y-%m-%d %H:%M:%S")
        result = run(["/usr/bin/log", "show", "--start", start, "--style", "ndjson", "--info", "--debug", "--predicate",
                      predicate], check=False, timeout=120)
        entries = []
        for line in result.stdout.splitlines():
            if line.startswith("{"):
                try:
                    entries.append(json.loads(line))
                except json.JSONDecodeError:
                    continue
        return [e for e in entries if "eventMessage" in e]

    def clean(self, keep: bool) -> None:
        try:
            self._clean(keep)
        finally:
            if self.place:
                self.place.give_back()

    def _clean(self, keep: bool) -> None:
        for watch in self.watches:
            watch.stop()
        if self.background is not None:
            self.background.stop()
        bootout(self.instance.label)
        fixed = self.identity == NOTIFYING
        launched = [app.pid for app in self.apps] + self.self_tests
        servers = [s.process.pid for s in self.servers if s.process]
        if fixed:
            # The fixed bundle lies outside the instance: its processes count as the row's only by that exact path.
            stop_processes(self.folder, launched + servers, bundle=self.bundle)
        else:
            # The copy's processes are under its app folder, the servers' and peers' under the row's folder.
            stop_processes(self.app_folder, launched)
            stop_processes(self.folder, servers)
        for cleanup in reversed(self.cleanups):
            try:
                cleanup()
            except Exception as error:  # noqa: BLE001 - every clean-up step runs
                print(f"  - clean-up step failed: {error}")
        if fixed:
            self.clear_notifications()
        for server in self.servers:
            server.stop()
        if not fixed:
            run([LSREGISTER, "-u", str(self.bundle)], check=False)
        if not keep:
            shutil.rmtree(guarded_folder(self.folder), ignore_errors=True)
            # The test identity's row has no copy folder: its app is the fixed bundle, which stays.
            if self.app_folder.exists():
                shutil.rmtree(guarded_folder(self.app_folder), ignore_errors=True)
        refused = self.instance.launchd.refused[self.launchd_refused:] if self.instance.launchd else []
        answered = self.instance.launchd.history[self.launchd_answered:] if self.instance.launchd else []
        if answered:
            counts = {name: sum(1 for _, command, _ in answered if command == name) for name in ("bootstrap", "bootout", "print")}
            print("  - the runner ran the copy's agent job commands: " + ", ".join(f"{n} {c}" for n, c in counts.items() if c)
                  + f" ({len(refused)} refused)", flush=True)
        if refused:
            raise SetupError(f"the launchd runner refused {len(refused)} request(s) of the row's copy: {refused[0]}")
        self.check_background()

    def check_background(self) -> None:
        """Fails the clean-up when macOS presented its background-activity notice for the row's copy after one of the
        row's app processes quit while the agent ran on; prints what it read when it read anything."""
        if self.background is None or not self.background.quits():
            return
        notices = self.background.presented()
        quits = len(self.background.quits())
        if notices:
            raise SetupError(f"macOS presented {len(notices)} background-activity notice(s) (\u201cApp Running in "
                             f"Background\u201d) on the owner's screen for {self.background.path}, after {quits} quit(s) "
                             f"of the app that left the agent running: {', '.join(notices)}")
        print(f"  - background-activity notices for {self.background.path}: none presented after {quits} quit(s) of "
              f"the app that left the agent running" + (" (the agent ran on 30 s or more)" if self.background.met else ""),
              flush=True)


# MARK: Background-activity notices


# Seconds after an app process quits while a launchd job it loaded runs on before macOS records the app as running in
# the background (31.6 to 33.3 s in all 18 records of 2026-11-13 03:20 to 05:20); the watch counts from 30.
BACKGROUND_AFTER = 30.0
# The part of the log read after each such quit: macOS's record and its notice fall 30 to 34 s after it.
BACKGROUND_WINDOW = (20.0, 50.0)
# Seconds between the watch's looks.
BACKGROUND_POLL = 2.0
# The log entries that show a presented background-activity notice and the app path it was for: the background task
# daemon's record of an app path (`itemWithAppURL: appURL=<path>, type=background tasks`), its decision to post for
# it (`should post background tasks=true ... id=<request>`), and the notification service presenting that request
# (`Presenting <NotificationRecord app:"com.apple.BTMNotificationAgent" ... req:"<request>"`).
BACKGROUND_PREDICATE = (
    '(process == "backgroundtaskmanagementd" AND (eventMessage BEGINSWITH "itemWithAppURL: appURL=file://'
    + os.path.realpath(SCRATCH) + '/" OR eventMessage BEGINSWITH "should post background tasks=true")) OR '
    '(process == "usernoted" AND eventMessage BEGINSWITH "Presenting <NotificationRecord app:\\"com.apple.BTMNotificationAgent\\"")')


class BackgroundWatch:
    """Watches one row for what makes macOS present its "App Running in Background" notice for the row's copy: one of
    the row's app processes quits while a launchd job that process loaded keeps running, and about BACKGROUND_AFTER
    seconds later macOS records the copy's path as an app with background activity, presenting the notice the first
    time it records that path. Since the copy asks the runner to load its agent job (`LaunchdRunner`), no quit should
    lead to one; `presented()` reads the log after each quit that left the agent running and returns the notices
    presented for the row's own path, which the clean-up turns into a failure.

    `apps`, `agent`, `now` and `wall` are what it reads: the pids of the row's launched app processes, the agent's pid
    (None when launchd runs none), a monotonic clock and the wall clock; `read_log` takes a start and an end and returns
    the log's ndjson entries of BACKGROUND_PREDICATE between them."""

    def __init__(self, row: Optional["Row"] = None, apps: Optional[Callable[[], List[int]]] = None,
                 agent: Optional[Callable[[], Optional[int]]] = None, now: Callable[[], float] = time.monotonic,
                 wall: Callable[[], datetime] = datetime.now, path: Optional[Path] = None,
                 read_log: Optional[Callable[[datetime, datetime], List[Dict[str, Any]]]] = None,
                 sleep: Callable[[float], None] = time.sleep, poll: Optional[float] = BACKGROUND_POLL):
        self.apps = apps or (lambda: [app.pid for app in row.apps])
        self.agent = agent or (lambda: row.agent_pid())
        self.now = now
        self.wall = wall
        self.sleep = sleep
        self.read_log = read_log or background_log
        self.path = os.path.realpath(path or row.bundle)
        # The app processes seen ended: pid -> (monotonic time, wall time, the agent's pid then).
        self.ended: Dict[int, Tuple[float, datetime, Optional[int]]] = {}
        # Whether an agent outlived an app process by BACKGROUND_AFTER, and the agent's pid at the last look.
        self.met = False
        self.last_agent: Optional[int] = None
        self.lock = threading.Lock()
        self.stopped = threading.Event()
        self.thread: Optional[threading.Thread] = None
        if poll is not None:
            self.thread = threading.Thread(target=self._loop, args=(poll,), daemon=True)
            self.thread.start()

    def _loop(self, poll: float) -> None:
        while not self.stopped.wait(poll):
            try:
                self.look()
            except (OSError, subprocess.SubprocessError):
                continue

    def look(self) -> None:
        """One look: notes app processes that ended and whether the agent running when one ended has outlived it by
        BACKGROUND_AFTER seconds."""
        agent = self.agent()
        moment = self.now()
        with self.lock:
            self.last_agent = agent
            for pid in self.apps():
                if pid not in self.ended and not running(pid):
                    self.ended[pid] = (moment, self.wall(), agent)
            for ended_at, _, agent_then in self.ended.values():
                if agent_then is not None and agent == agent_then and moment - ended_at >= BACKGROUND_AFTER - BACKGROUND_POLL:
                    self.met = True

    def stop(self) -> None:
        """Ends the looks, after one last look, before the clean-up stops the agent."""
        self.stopped.set()
        if self.thread is not None:
            self.thread.join(BACKGROUND_POLL + 5)
        try:
            self.look()
        except (OSError, subprocess.SubprocessError):
            pass

    def quits(self) -> List[Tuple[float, datetime]]:
        """The app processes' ends that left the agent running, as (monotonic, wall) times."""
        with self.lock:
            return sorted((at, wall) for at, wall, agent in self.ended.values() if agent is not None)

    def presented(self) -> List[str]:
        """The request ids of the background-activity notices presented for the row's path after a quit that left the
        agent running. A quit whose agent still ran at the last look and that macOS may still be recording (less than
        BACKGROUND_WINDOW's end ago, more than 25 s before that look) is waited for first."""
        quits = self.quits()
        if not quits:
            return []
        with self.lock:
            still = self.last_agent is not None
        if still:
            latest = quits[-1][0]
            remaining = latest + BACKGROUND_WINDOW[1] - self.now()
            if 0 < remaining and self.now() - latest >= 25:
                self.sleep(remaining)
        windows: List[List[datetime]] = []
        for _, wall in quits:
            start = wall + timedelta(seconds=BACKGROUND_WINDOW[0])
            end = wall + timedelta(seconds=BACKGROUND_WINDOW[1])
            if windows and start <= windows[-1][1]:
                windows[-1][1] = max(windows[-1][1], end)
            else:
                windows.append([start, end])
        found: List[str] = []
        for start, end in windows:
            found += presented_for(self.read_log(start, min(end, self.wall())), self.path)
        return found


def background_log(start: datetime, end: datetime) -> List[Dict[str, Any]]:
    """The ndjson entries of BACKGROUND_PREDICATE between `start` and `end` (a fixed predicate: no path, secret or
    message text goes into the command)."""
    if end <= start:
        return []
    result = run(["/usr/bin/log", "show", "--start", start.strftime("%Y-%m-%d %H:%M:%S"), "--end",
                  (end + timedelta(seconds=1)).strftime("%Y-%m-%d %H:%M:%S"), "--style", "ndjson", "--info", "--debug",
                  "--predicate", BACKGROUND_PREDICATE], check=False, timeout=180)
    entries = []
    for line in result.stdout.splitlines():
        if line.startswith("{"):
            try:
                entries.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return entries


def presented_for(entries: List[Dict[str, Any]], path: str) -> List[str]:
    """The request ids of the notices `entries` show presented for the app at `path`: the daemon's thread records the
    app path, then decides to post a request on that same thread, and the notification service presents it."""
    url = "file://" + path.rstrip("/") + "/"
    last_path: Dict[Any, str] = {}
    requests: Dict[str, str] = {}
    presented = []
    for entry in entries:
        message = entry.get("eventMessage", "")
        thread = entry.get("threadID")
        if message.startswith("itemWithAppURL: appURL=") and ", type=background tasks" in message:
            last_path[thread] = message[len("itemWithAppURL: appURL="):].split(",", 1)[0]
        elif message.startswith("should post background tasks=true") and " id=" in message:
            request = message.split(" id=", 1)[1].split(",", 1)[0].strip()
            requests[request] = last_path.get(thread, "")
        elif message.startswith("Presenting <NotificationRecord") and ' req:"' in message:
            request = message.split(' req:"', 1)[1].split('"', 1)[0]
            if requests.get(request) == url:
                presented.append(request)
    return presented


# MARK: The unified log


class LogWatch:
    """`log stream` over `predicate` from now on, read on a thread: waits for an entry without polling `log show`."""

    def __init__(self, predicate: str):
        self.entries: List[Dict[str, Any]] = []
        self.lock = threading.Lock()
        self.process = subprocess.Popen(["/usr/bin/log", "stream", "--style", "ndjson", "--level", "debug", "--predicate",
                                         predicate], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                        stdin=subprocess.DEVNULL, text=True)
        self.thread = threading.Thread(target=self._read, daemon=True)
        self.thread.start()
        time.sleep(1.0)

    def _read(self) -> None:
        assert self.process.stdout is not None
        for line in self.process.stdout:
            if not line.startswith("{"):
                continue
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue
            entry["_received"] = time.time()
            with self.lock:
                self.entries.append(entry)

    def matching(self, match: Callable[[Dict[str, Any]], bool]) -> List[Dict[str, Any]]:
        with self.lock:
            return [e for e in self.entries if match(e)]

    def stop(self) -> None:
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(5)
            except subprocess.TimeoutExpired:
                self.process.kill()


# MARK: Secrets in the log


# OSLogPreferences that keep the subsystem's debug entries and show its private values, as a developer's Mac with
# private data enabled shows them: a leak check reads what the app wrote, private or not, at every level.
PRIVATE_LOGGING = {SUBSYSTEM: {"DEFAULT-OPTIONS": {"Level": {"Enable": "Debug", "Persist": "Debug"},
                                                   "Enable-Private-Data": True}}}
# What the in-app driver's `log-marker` writes (SuiteDriverCommands.swift): at debug level, the text as a private value.
LOG_MARKER = "suite driver log marker "
# How long the leak check waits for its marker to come back from `log show`.
LOG_MARKER_WAIT = 90


class LeakScan:
    """The one check that the app wrote no secret and no message text into the unified log. Made before the row's first
    launch, it gives the row's bundle copy `PRIVATE_LOGGING` (and signs it again), so the log keeps debug entries and
    shows private values of the copy's processes. `leaks` then has every running app of the row write a marker line of
    its own through the in-app driver, at debug level and as a private value, the level and form a secret would most
    likely take, and reads the log back by process id: only when every marker comes back in clear does it search, so a
    read that saw nothing, or saw only the persisted levels, or saw private values as <private>, fails the row instead
    of passing it. The words are matched here and never put in a `log` predicate, since macOS logs each `log` command
    line."""

    def __init__(self, row: "Row", prepared: bool = False):
        """`prepared`: the row already gave its copy `PRIVATE_LOGGING` and signed it (J2's own `private_bundle`), so
        the scan only marks and reads."""
        if row.apps:
            raise SetupError("a leak scan is made before the row's first launch: its bundle copy is changed and signed "
                             "again, which a running copy would not see")
        self.row = row
        # The marker each app process wrote, by pid (`mark`).
        self.marked: Dict[int, str] = {}
        if prepared:
            return
        info = row.bundle / "Contents" / "Info.plist"
        run(["/usr/bin/plutil", "-replace", "OSLogPreferences", "-json", json.dumps(PRIVATE_LOGGING), str(info)])
        run([str(REPO / "scripts" / "bundle.sh"), "sign", str(row.bundle)], timeout=300)
        row.note(f"leak scan: the row's bundle copy keeps debug entries and shows private values of {SUBSYSTEM} "
                 f"(OSLogPreferences, signed again); no setting of the Mac changed")

    def mark(self) -> Dict[int, str]:
        """Has every running app of the row that has the driver's socket and has not written one yet log its own
        marker; returns every marker written so far, {pid: marker}. A row whose app does not run to the end (killed,
        quit before the scan) marks while it runs; the marker stays in the log, which keeps debug entries."""
        for app in self.row.apps:
            if app.socket is None or app.pid in self.marked or not app.alive():
                continue
            text = f"leak-scan-marker-{secrets.token_hex(6)}"
            result = app.ax("log-marker", text, check=False, backend=backends.IN_APP)
            if result.returncode != 0:
                raise Fail(f"leak scan: the app (pid {app.pid}) did not log its marker: "
                           f"{result.stderr.strip() or result.stdout.strip()}")
            self.marked[app.pid] = text
        return dict(self.marked)

    def entries(self, pids: Sequence[int]) -> List[Dict[str, Any]]:
        """Every unified log entry of `pids` since the row began, at every level."""
        chosen = " OR ".join(f"processID == {pid}" for pid in sorted(set(pids)))
        result = run(["/usr/bin/log", "show", "--start", self.row.wall_start.strftime("%Y-%m-%d %H:%M:%S"), "--style",
                      "ndjson", "--info", "--debug", "--predicate", chosen], check=False, timeout=600)
        found = []
        for line in result.stdout.splitlines():
            if line.startswith("{"):
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if "eventMessage" in entry:
                    found.append(entry)
        return found

    def checked_entries(self, pids: Sequence[int] = ()) -> List[Dict[str, Any]]:
        """The log entries since the row began of the row's apps (and of `pids`, such as the agent's), at every level,
        from a read that returned every marker the row's apps wrote (`mark`, which this calls first) in clear; fails
        otherwise."""
        marked = self.mark()
        if not marked:
            raise Fail("leak scan: no app of the row wrote the marker that proves the log read works, so nothing could "
                       "be checked; mark while an app runs (`LeakScan.mark`)")
        every = sorted(set(pids) | {app.pid for app in self.row.apps})
        seen: Dict[int, str] = {}
        entries: List[Dict[str, Any]] = []

        def returned() -> bool:
            entries[:] = self.entries(every)
            for entry in entries:
                pid = entry.get("processID")
                message = entry.get("eventMessage", "")
                if pid in marked and message.startswith(LOG_MARKER):
                    seen[pid] = message[len(LOG_MARKER):]
            return all(seen.get(pid) == text for pid, text in marked.items())

        try:
            self.row.wait("the leak scan's markers in the unified log", returned, LOG_MARKER_WAIT, interval=3)
        except Fail:
            said = {pid: seen.get(pid, "nothing") for pid in marked}
            raise Fail(f"leak scan: the log read did not return the marker each app wrote at debug level as a private "
                       f"value (read back: {said}; {len(entries)} entries of pids {every}), so a search that found no "
                       f"secret would prove nothing") from None
        levels = sorted({str(e.get("messageType", "?")) for e in entries})
        self.row.note(f"leak scan: {len(entries)} unified log entries of pids {every} since the row began, levels "
                      f"{levels}; the debug marker of each of {sorted(marked)} came back in clear")
        return [e for e in entries if not e.get("eventMessage", "").startswith(LOG_MARKER)]

    def leaks(self, words: Sequence[str], pids: Sequence[int] = ()) -> List[str]:
        """The log entries since the row began of the row's apps (and of `pids`, such as the agent's) that hold any of
        `words`, described by process, category, level and the length of the word, never the word. Fails, before
        searching, when the read does not return every running app's marker in clear (`checked_entries`)."""
        values = [w for w in words if w]
        entries = self.checked_entries(pids)
        found: List[str] = []
        for entry in entries:
            message = entry.get("eventMessage", "")
            hit = next((w for w in values if w in message), None)
            if hit is not None:
                found.append(f"pid {entry.get('processID')} {entry.get('subsystem', '')}/{entry.get('category', '')} "
                             f"{entry.get('messageType', '')}: a secret or text of {len(hit)} characters")
        return found


# MARK: Rows


# The debug-only facility a row may need: fault injection (`FABRIC_CRASH_POINTS`, CrashPoint.swift), which `#if DEBUG`
# leaves out of a release build, so a row that needs it cannot run on a `--configuration release` copy.
FAULT_INJECTION = "fault injection (FABRIC_CRASH_POINTS), which only a debug build compiles in"


class RowSpec:
    def __init__(self, row_id: str, title: str, body: Callable[[Row], None], notifications: bool, unlocked: bool,
                 frames: str = "timer", pixels: bool = False, measures: bool = False, debug_only: str = ""):
        self.frames = frames
        self.debug_only = debug_only
        self.pixels = pixels
        self.measures = measures or row_id in MEASUREMENT_ROWS
        self.id = row_id
        self.title = title
        self.body = body
        self.notifications = notifications
        self.unlocked = unlocked


ROWS: Dict[str, RowSpec] = {}
# Rows that measure the app (timings, wake-ups), counted as `row(..., measures=True)` until their own files say so. An
# in-app request sets the application's AXEnhancedUserInterface, as VoiceOver does, which changes how the app behaves,
# so such a row never makes one (`App.ax`), never runs on the in-app driver and is never compared (run.py).
MEASUREMENT_ROWS = ("I1", "I4", "I5")


def row(row_id: str, title: str, notifications: bool = False, unlocked: bool = False,
        frames: str = "timer", pixels: bool = False,
        measures: bool = False, debug_only: str = "") -> Callable[[Callable[[Row], None]], Callable[[Row], None]]:
    """Declares an automated row: `body(t)` raises `Fail` with the evidence when the app does not do it.
    `notifications`: it needs real notification permission (the notification test identity, one run at a time).
    `unlocked`: it needs pixels on a lit screen or something macOS refuses while the screen is locked, which includes
    driving any window through Accessibility from outside (a locked session gives an outside process no windows); the
    runner skips it while the screen is locked on the outside driver, and runs it on the in-app driver, which reaches
    the windows while the screen is locked.
    `pixels`: it needs something a locked screen cannot give whichever driver runs it (pixels on a lit screen, a
    window the window server lists, another process's window); the runner always skips it while the screen is locked.
    `frames`: "timer" (the default) gives the windows a timer frame source, so they update hidden or covered; "display"
    keeps the real display link, for the few rows that prove the display path.
    `debug_only`: the debug-only facility the row needs (`FAULT_INJECTION`); on a `--configuration release` copy the
    runner does not run it and counts it as not applicable, with this reason. rowcheck.py refuses a rows file whose row
    names such a facility without declaring it."""

    def register(body: Callable[[Row], None]) -> Callable[[Row], None]:
        if row_id in ROWS:
            files = sorted({f"{ROWS[row_id].body.__module__}.py", f"{body.__module__}.py"})
            where = f"in {files[0]} and {files[1]}" if len(files) == 2 else f"twice in {files[0]}"
            raise SetupError(f"row {row_id} is declared {where}. If one of them is not yours, it is {STALE_HINT}")
        if frames not in FRAME_SOURCES:
            raise SetupError(f"row {row_id}: frames must be one of {', '.join(FRAME_SOURCES)}, not {frames!r}")
        ROWS[row_id] = RowSpec(row_id, title, body, notifications, unlocked, frames, pixels, measures, debug_only)
        return body

    return register
