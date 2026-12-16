"""A. Launch and accounts."""

from __future__ import annotations

import json
import os
import re
import secrets
import shutil
import socket
import ssl
import threading
import time
from datetime import datetime
from typing import List, Optional, Tuple

import kit
import steps
from kit import Fail, Row, plist_value, row
from rows_b21 import Authority
from rows_i4_i5 import HoldingProxy
from rows_i1_i3 import milestone, uptime_ns


class SilentServer:
    """Listens on the server's port, accepts every connection and never answers: nothing the app shows while it runs
    can have come from the network."""

    def __init__(self, port: int):
        self.connections = 0
        self.first: float = 0.0
        self.first_uptime: Optional[int] = None
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", port))
        self.sock.listen(64)
        self.sock.settimeout(0.2)
        self.open = []
        self.running = True
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self) -> None:
        while self.running:
            try:
                connection, _ = self.sock.accept()
            except OSError:
                continue
            if self.first_uptime is None:
                self.first_uptime = uptime_ns()
                self.first = time.monotonic()
            self.connections += 1
            self.open.append(connection)

    def close(self) -> None:
        self.running = False
        for connection in self.open:
            connection.close()
        self.sock.close()


@row("A1", "First launch shows sign-in; a later launch shows cached content before any network request", unlocked=True)
def a1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.wait_shows_anywhere(t, app, "Sign in to Matrix", timeout=15)
    t.note("first launch on an empty data root shows “Sign in to Matrix”")
    steps.sign_in(t, app, server, alice)
    name = f"Cached room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    steps.wait_shows_anywhere(t, app, name)
    app.quit()
    server.stop()
    silent = SilentServer(server.port)
    try:
        launched = time.monotonic()
        report = t.folder / "cached-launch.jsonl"
        second = t.launch(agent=False, extra_env={"FABRIC_APP_REPORT": str(report)})
        t.wait(f"the second launch to show “{name}”", lambda: steps.shows_anywhere(second, name), 15)
        shown = time.monotonic()
        answered = "none could be answered"
        first = f"{silent.first - launched:.2f} s" if silent.connections else "none yet"
        t.note(f"second launch showed “{name}” from the cache {shown - launched:.2f} s after launch with the "
               f"server replaced by a listener that never answers ({silent.connections} connections, first at {first}; "
               f"{answered})")
        frame = t.wait("the cached launch's first frame in the app's report", lambda: milestone(report, "firstFrame"), 15)
        first_connection = silent.first_uptime
        frame_at = int(frame["uptimeNanoseconds"])
        if first_connection is not None and first_connection < frame_at:
            raise Fail(f"the cached launch opened a network connection {(frame_at - first_connection) / 1e6:.1f} ms "
                       "before drawing its first frame")
        rooms = int(frame["rooms"])
        if rooms == 0:
            raise Fail("the cached launch's first frame showed no saved room")
        t.note(f"the first frame showed {rooms} cached room(s) before any accepted connection")
        t.check(second.alive(), "the second launch kept running with the server unreachable")
    finally:
        silent.close()


@row("A2", "Sign in with a password by server address and by Matrix ID", unlocked=True)
def a2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for("the main window after signing in by user name", 20, role="AXRadioButton", label="Home")
    t.note("by server address and user name: the main window replaced the sign-in pages")
    account = t.wait("the account's store", t.stores, 15)[0].parent.name
    keychain = json.loads((t.root / "host-keychain.json").read_text())
    services = sorted(item["service"] for item in keychain["items"] if item["account"] == account)
    t.check(any(service.endswith(".account") for service in services),
            f"the account's sealing key is in the run's keychain file in its data root ({', '.join(services)}), not the "
            f"login keychain")
    app.quit()
    t.new_root()
    second = t.launch(agent=False)
    steps.sign_in(t, second, server, bob, identifier=bob.user_id)
    second.wait_for("the main window after signing in by Matrix ID", 20, role="AXRadioButton", label="Home")
    t.note(f"by server address and Matrix ID {bob.user_id}: the main window replaced the sign-in pages")
    if t.instance.homeserver == "synapse":
        t.note("first-page Matrix ID discovery uses a tuwunel fixture with a server name on the instance's HTTPS port")
        return
    second.quit()
    t.new_root()
    port = t.instance.port_base + 9
    authority = Authority(t.folder / "discovery-authority")
    trusted = t.root / "discovery-authority.pem"
    shutil.copy2(authority.certificate, trusted)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(str(authority.server_certificate), str(authority.server_key))
    discovery = t.server(extra_config=(f'server_name = "127.0.0.1:{port}"',))
    proxy = HoldingProxy(discovery.url, port, tls=tls)
    t.watches.append(proxy)
    discovered = discovery.register("carol")
    start = time.monotonic()
    third = t.launch(agent=False, extra_env={"FABRIC_SUITE_TRUST": str(trusted)})
    steps.sign_in(t, third, discovery, discovered, discover_by_id=True)
    third.wait_for("the main window after sign-in through Matrix ID discovery", 20, role="AXRadioButton", label="Home")
    # Discovery falls back to the port named by the Matrix ID when the hostname's default HTTPS port has no answer.
    t.check(any(x.path == "/_matrix/client/versions" and x.status == 200 for x in proxy.since(start)),
            "the first-page Matrix ID discovered its homeserver at the named HTTPS port and signed in with a password")


def app_termination(t: Row, pid: int) -> Optional[float]:
    """Seconds from AppKit's `terminate:` to its "Termination complete" in the unified log of `pid`, or None until both
    are in the log: the app's own time to quit, apart from how long Accessibility took to press the menu item."""
    entries = t.log(f'processID == {pid} AND (eventMessage == "terminate:" OR eventMessage BEGINSWITH "Termination complete")')
    stamps = {}
    for entry in entries:
        key = "start" if entry["eventMessage"] == "terminate:" else "end"
        stamps.setdefault(key, datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z"))
    if "start" not in stamps or "end" not in stamps:
        return None
    return max((stamps["end"] - stamps["start"]).total_seconds(), 0.001)


@row("A8", "Quit from the menu ends the app and the background agent takes over", unlocked=True)
def a8(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    t.note(f"before Quit: the app (pid {app.pid}) holds the account store for writing; the agent job runs (pid {agent})")
    steps.raise_for_dock(t, app.pid)
    running = t.wait("the Dock to show the copy running", lambda: (dock_tile(t) or {}).get("running") and dock_tile(t), 15)
    t.note(f"before Quit the Dock shows the copy's item running ({dock_reading(running)}), read from its own Accessibility "
           f"tree, so the readings after Quit can tell a tile that went from one that never was")
    took = app.quit()
    ended = time.monotonic()
    tiles = [dock_after(t, ended, 2)]
    termination = t.wait("the app's own record of its termination", lambda: app_termination(t, app.pid), 15)
    t.check(termination < 2, f"the app terminated {termination:.2f} s after AppKit's terminate: (its own log: terminate: to "
                             f"Termination complete); the process was gone {took:.1f} s after the Quit menu item was "
                             f"pressed from outside, which counts the Accessibility calls of a loaded machine too")
    t.check(app.asked is None, "Quit asked nothing: this identity may not notify at all, so quitting stops no notification")
    owner = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    t.wait("the agent to talk to the server", lambda: t.connected(owner, server.port), 30)
    t.check(owner == agent, f"after Quit: the agent that ran before it (pid {agent}) holds the account store for writing and "
                            f"has a connection to the server; no registration pass removed and loaded it again")
    # One read holds both lines: the load of the agent job proves the read sees the app's registration lines, so no
    # removal in it means none happened.
    lines = [e["eventMessage"] for e in t.log(f'processID == {app.pid} AND (eventMessage BEGINSWITH "loaded the agent job" '
                                              f'OR eventMessage BEGINSWITH "removed the agent job")')]
    loads = [m for m in lines if m.startswith("loaded the agent job")]
    removals = [m for m in lines if m.startswith("removed the agent job")]
    t.check(bool(loads) and not removals,
            f"the app's log shows the agent job loaded ({len(loads)} line(s)) and no removal of it, through sign-in, its "
            f"registration passes and Quit" + (f"; removals: {removals[:2]}" if removals else ""))
    tiles += [dock_after(t, ended, 10), dock_after(t, ended, 60)]
    t.check(t.agent_pid() == agent and kit.alive(agent),
            f"{tiles[-1][0]:.0f} s after Quit the same agent (pid {agent}) still runs, so every Dock reading below was "
            f"taken with the background part running")
    readings = "; ".join(f"{after:.1f} s: {dock_reading(tile)}" for after, tile in tiles)
    first = all(tile is None or not tile["running"] for _, tile in tiles)
    t.note(f"after the first Quit (the app launched before the agent ran): {readings}")
    second = t.launch()
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 60)
    steps.raise_for_dock(t, second.pid)
    shown = t.wait("the Dock to show the relaunched copy running", lambda: (dock_tile(t) or {}).get("running") and dock_tile(t), 15)
    t.note(f"relaunched with the agent (pid {agent}) running: the app (pid {second.pid}) holds the store; the Dock shows "
           f"{dock_reading(shown)}")
    second.quit()
    again = time.monotonic()
    later = [dock_after(t, again, 2), dock_after(t, again, 10), dock_after(t, again, 60)]
    t.check(t.agent_pid() == agent and kit.alive(agent), f"the same agent (pid {agent}) still runs after the second Quit")
    relaunched = "; ".join(f"{after:.1f} s: {dock_reading(tile)}" for after, tile in later)
    t.check(first and all(tile is None or not tile["running"] for _, tile in later),
            f"after each Quit the Dock shows Fabric as not running, read from the Dock's own Accessibility tree (first "
            f"Quit: {readings}; Quit after a relaunch with the agent running: {relaunched})")


@row("A14", "After Quit the Dock shows Fabric as not running, also when Fabric was opened from the Finder or the Dock "
            "while the agent ran", unlocked=True)
def a14(t: Row) -> None:
    """The copy's Dock item, read from the Dock's own Accessibility tree after Quit with the agent running on.

    The pass condition is setup 1, the runner's agent job (every row's): the copy is opened as the Finder and the Dock
    open it while the agent runs. On develop 21c8ecfeb LaunchServices handed that open to the agent, which started the
    app, and the Dock kept the tile "running" 60 s after the app quit. Readings at 2, 10 and 60 s; no running item, and
    LaunchServices lists no agent.

    Setup 2 is evidence only (`own_job_evidence`): a test copy loading its own agent job with `launchctl`, a path the
    shipping app does not have (it registers through Service Management, whose effect on the Dock only the owner's build
    can show)."""
    import notify
    idle = notify.idle_seconds()
    if idle < 120:
        raise kit.Skip(f"the row opens Fabric as the Finder does, which brings it to the front, and the Mac was used "
                       f"{idle:.0f} s ago; it runs after two minutes without input")
    before = notify.int_frontmost()
    t.cleanups.append(lambda: notify.give_back(before))
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    app.quit()
    t.wait("the agent to hold the account store", lambda: set(t.store_writers()) == {agent}, 30)
    identifier = plist_value(t.bundle, "CFBundleIdentifier")

    # 1. The runner's job; the copy opened as the Finder does.
    environment = t.launch_environment(t.frames, kit.DEFAULT_ATTENTION, False)
    pairs = [part for key, value in sorted(environment.items()) for part in ("--env", f"{key}={value}")]
    taken = time.monotonic()
    answered = int(kit.run([str(kit.AXDRIVE), "open", str(t.bundle)] + pairs).stdout.strip() or "0")
    pid = t.wait("an app process of the copy to start after the open",
                 lambda: next((p for p in app_processes(t) if p != app.pid), None), 30)
    opened = t.adopt(pid)
    t.note(f"setup 1, the runner's agent job: opened as the Finder and the Dock do with the agent (pid {agent}) running; "
           f"LaunchServices answered pid {answered} "
           f"({'the agent' if answered == agent else 'the started app' if answered == pid else 'another process'}), "
           f"and an app process (pid {pid}) started")
    t.wait("the opened app to hold the account store", lambda: set(t.store_writers()) == {opened.pid}, 60)
    steps.raise_for_dock(t, opened.pid)
    shown = t.wait("the Dock to show the copy running", lambda: (dock_tile(t) or {}).get("running") and dock_tile(t), 15)
    t.note(f"setup 1: while the opened app runs the Dock shows {dock_reading(shown)}")
    opened.quit()
    ended = time.monotonic()
    notify.give_back(before)
    held = time.monotonic() - taken
    front = notify.int_frontmost()
    t.check(not before or front == before,
            f"the row took the focus when it opened the copy and held it {held:.1f} s, until the opened app quit; it gave "
            f"the focus back to the application that was in front before the row (pid {before}), which is in front now "
            f"(pid {front})")
    tiles = [dock_after(t, ended, 2), dock_after(t, ended, 10), dock_after(t, ended, 60)]
    t.check(t.agent_pid() == agent and kit.alive(agent),
            f"setup 1: {tiles[-1][0]:.0f} s after Quit the same agent (pid {agent}) still runs, so every Dock reading of "
            f"setup 1 was taken with the background part running")
    listed = launchservices_apps(identifier)
    readings = "; ".join(f"{after:.1f} s: {dock_reading(tile)}" for after, tile in tiles)
    t.check(all(tile is None or not tile["running"] for _, tile in tiles) and agent not in listed,
            f"setup 1, the runner's agent job, copy opened as the Finder does: after Quit the Dock shows Fabric as not "
            f"running, read from the Dock's own Accessibility tree ({readings}), and LaunchServices lists "
            f"{sorted(listed) or 'no process'} as {identifier}, not the agent (pid {agent})")
    try:
        t.note(own_job_evidence(t, identifier))
    except Fail as failure:
        t.note(f"setup 2 (evidence only) could not be read: {failure}")
    finally:
        kit.bootout(t.instance.label)


def own_job_evidence(t: Row, identifier: str) -> str:
    """A14's setup 2, evidence and never a pass condition: a test copy loading its own agent job with `launchctl`
    (`Row.launch(own_agent_job=True)`), a path only test copies have; the shipping app registers through Service
    Management, whose effect on the Dock only the owner's build can show. The copy runs 10 s and quits; the Dock is read
    2 s, 10 s and 15 s after Quit, and the job is stopped at once after, well before macOS records a copy whose agent
    outlives it by about 30 s as an app with background activity. On the fixed app the tile stays "running" here,
    because the tie belongs to the job the app's own process loaded (`.build/acceptance-defects/dock-tile.md`)."""
    kit.bootout(t.instance.label)
    t.wait("the runner's agent job to be gone", lambda: kit.job(t.instance.label) is None and not t.agent_pid(), 30)
    own = t.launch(own_agent_job=True)
    tied = t.wait("the copy to load its own agent job and launchd to run it", t.agent_pid, 60)
    t.wait("the copy's own app to hold the account store", lambda: set(t.store_writers()) == {own.pid}, 60)
    steps.raise_for_dock(t, own.pid)
    running = t.wait("the Dock to show the copy running", lambda: (dock_tile(t) or {}).get("running") and dock_tile(t), 20)
    time.sleep(10)
    own.quit()
    quit_at = time.monotonic()
    tiles = [dock_after(t, quit_at, 2), dock_after(t, quit_at, 10), dock_after(t, quit_at, 15)]
    listed = tied in launchservices_apps(identifier)
    runs = t.agent_pid() == tied and kit.alive(tied)
    kit.bootout(t.instance.label)
    stopped = time.monotonic() - quit_at
    readings = "; ".join(f"{after:.1f} s: {dock_reading(tile)}" for after, tile in tiles)
    return (f"setup 2, evidence only and not a pass condition (a test copy loading its own job; the shipping app registers "
            f"through Service Management, which only the owner's build can show): the copy's own agent job (pid {tied}); "
            f"the Dock showed {dock_reading(running)} while the copy ran 10 s; after Quit: {readings}; the agent "
            f"{'ran on through every reading' if runs else 'was gone'}, {'listed' if listed else 'not listed'} by "
            f"LaunchServices as {identifier}; the job was stopped {stopped:.0f} s after the quit")


def app_processes(t: Row) -> list:
    """The app processes of the row's bundle: its own executable, not the agent role and not a self-test."""
    bundle = os.path.realpath(t.bundle) + "/"
    found = []
    for pid in kit.processes_running(bundle):
        command = kit.run(["/bin/ps", "-o", "command=", "-p", str(pid)], check=False).stdout
        if "Contents/MacOS/Fabric" in command and "--fabric-role=agent" not in command and "--self-test" not in command:
            found.append(pid)
    return found


def dock_tile(t: Row) -> Optional[dict]:
    """The Dock's item of the row's copy as the Dock's own Accessibility tree gives it (its title, badge and whether the
    Dock shows it running), or None while the Dock shows no item of the copy."""
    result = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False)
    if result.returncode == 3:
        return None
    if result.returncode != 0:
        raise Fail(f"the Dock's Accessibility tree could not be read: {result.stderr.strip() or result.returncode}")
    return json.loads(result.stdout.strip().splitlines()[-1])


def dock_after(t: Row, since: float, seconds: float) -> tuple:
    """Waits until `seconds` after `since` (on the monotonic clock), reads the copy's Dock item and returns how long
    after `since` it was read, with the reading (None for no item)."""
    time.sleep(max(0.0, since + seconds - time.monotonic()))
    read = time.monotonic()
    return read - since, dock_tile(t)


def dock_reading(tile: Optional[dict]) -> str:
    """A Dock reading in words."""
    if tile is None:
        return "no item of the copy"
    state = "shown running" if tile["running"] else "kept, not running"
    badge = f", badge “{tile['badge']}”" if tile.get("badge") else ""
    return f"item “{tile['title']}” {state}{badge}"


def waiting_for_acceptance(texts) -> Optional[str]:
    """The verification sheet's waiting sentence among `texts`, whatever name it gives the side it waits for, without
    its closing ellipsis; None while no text says it."""
    for text in texts:
        found = re.search(r"Waiting for (.+?) to accept", text or "")
        if found:
            return found.group(0)
    return None


@row("A15", "Quit ends the app while the first-run pages show, also while Verify this Mac waits for another device, "
            "and the other device sees the request cancelled", unlocked=True)
def a15(t: Row) -> None:
    """The owner's ⌘Q on 2026-11-13: after a sign-in a sheet is always up (the first-run pages, then the verification
    sheet in front of them while it waits for another device), and AppKit refused every quit while one was attached
    ("App termination blocked by modal sheet"). Quit Fabric by its menu with each up: the app ends within the bound, which
    the app's own log confirms. Closing the verification sheet cancels its request at the other device (the flow of
    verify-other-device), so the other device, a matrix-nio peer with the verification rows' driver, must get the
    request's m.key.verification.cancel after the Quit."""
    import nio_peers
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice, keep_first_run=True)
    page = t.wait("the first-run pages after signing in", lambda: steps.first_run_page(app), 60)
    took = app.quit(timeout=20)
    termination = t.wait("the app's own record of its termination", lambda: app_termination(t, app.pid), 15)
    t.check(termination < 2, f"with the first-run page “{page}” open, Quit Fabric by its menu ended the app "
                             f"{took:.1f} s after the press (its own log: terminate: to Termination complete in "
                             f"{termination:.2f} s)")
    host = nio_peers.NioHost(t, (nio_peers.EI,))
    phone = host.open(bob, "bob's phone")
    phone.call("ext_ei_verify_identity", password=bob.password)
    t.new_root()
    second = t.launch()
    mac = steps.sign_in(t, second, server, bob, keep_first_run=True)
    t.wait("Verify this Mac", lambda: steps.first_run_page(second) == "Verify this Mac", 90)
    phone.drain()
    events: list = []

    def at_phone(kind: str, match) -> Optional[dict]:
        events.extend(e for e in phone.drain() if e.get("sender") == bob.user_id)
        return next((e for e in events if e.get("type") == kind and match(e.get("content", {}))), None)

    second.press("role=AXButton;exact=Use Another Device")
    request = t.wait("the Mac's verification request at bob's other device",
                     lambda: at_phone("m.key.verification.request", lambda c: c.get("from_device") == mac), 30, interval=0.5)
    txn = request["content"].get("transaction_id")
    # The sheet names the side it waits for: "Waiting for Your other device to accept…" for a request to one's own
    # devices since C-36 to C-38, "Waiting for the other device to accept…" before; either is the waiting step.
    waiting = t.wait("the verification sheet to wait for the other device",
                     lambda: waiting_for_acceptance(second.texts()), 30)
    pressed = time.monotonic()
    took = second.quit(timeout=20)
    termination = t.wait("the app's own record of its termination", lambda: app_termination(t, second.pid), 15)
    t.check(termination < 2, f"with the verification sheet waiting for bob's other device (“{waiting}…”), Quit "
                             f"Fabric by its menu ended the app {took:.1f} s after the press (its own log: terminate: to "
                             f"Termination complete in {termination:.2f} s)")
    cancel = t.wait("the request's cancel at bob's other device",
                    lambda: at_phone("m.key.verification.cancel", lambda c: c.get("transaction_id") == txn), 30, interval=0.5)
    t.check(cancel is not None, f"bob's other device got the Mac's request {txn} and, {time.monotonic() - pressed:.1f} s after the Quit "
                  f"was pressed, its m.key.verification.cancel (code {cancel['content'].get('code')}, reason "
                  f"“{cancel['content'].get('reason')}”)")


@row("A13", "Log out, restart and shut down end both roles at once without asking; a quit addressed to Fabric reaches "
            "only the app, and the agent keeps running")
def a13(t: Row) -> None:
    import signal
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    identifier = plist_value(t.bundle, "CFBundleIdentifier")
    listed = launchservices_apps(identifier)
    t.check(app.pid in listed and agent not in listed,
            f"LaunchServices lists the app (pid {app.pid}) as the application {identifier} and not the agent (pid "
            f"{agent}, listed: {sorted(listed)}): a quit addressed to Fabric, a Finder or Dock open and the Dock's tile reach "
            f"only the app")
    sent = time.monotonic()
    path = t.quit_event(app.pid)
    t.note(QUIT_PATHS[path])
    t.wait("the app to quit on the quit event", lambda: not app.alive(), 20)
    t.check(t.agent_pid() == agent and kit.alive(agent),
            f"a quit event sent to the app, as `tell application id \u2026 to quit` sends it, quit the app "
            f"{time.monotonic() - sent:.1f} s later and left the agent (pid {agent}) running")
    owner = t.wait("the agent to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    t.check(owner == agent, f"the same agent (pid {agent}) took the account over")
    second = t.launch()
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 30)
    sent = time.monotonic()
    t.note(QUIT_PATHS[t.quit_event(second.pid, logout=True)] + " (with loginwindow's log-out reason)")
    t.signal(agent, signal.SIGTERM)
    t.wait("the app to end at the log out", lambda: not second.alive(), 10)
    app_ended = time.monotonic() - sent
    t.wait("the agent to end at the log out", lambda: not kit.alive(agent), 10)
    agent_ended = time.monotonic() - sent
    t.check(app_ended < 6 and agent_ended < 6,
            f"at a log out, loginwindow's quit event ended the app {app_ended:.1f} s and launchd's SIGTERM ended the agent "
            f"{agent_ended:.1f} s after they were sent, without a question (launchd starts the agent again, since no log "
            f"out happened)")


# What each path of `Row.quit_event` is, for the evidence: neither can ask the person at the Mac for consent.
QUIT_PATHS = {
    kit.Row.QUIT_OUTSIDE: "the quit event came from the runner's driver: macOS said it needed no Automation consent "
                          "(asked without prompting), and it was sent with kAEDoNotPromptForUserConsent",
    kit.Row.QUIT_SELF: "the quit event came from the app to its own process through its in-app driver socket: the runner's "
                       "driver would have needed Automation consent (checked without prompting; nothing sent), an event "
                       "to one's own process needs none, and it was sent with kAEDoNotPromptForUserConsent",
}


def launchservices_apps(identifier: str) -> set:
    """The pids LaunchServices counts as applications of `identifier`, as `axdrive apps` reads them."""
    result = kit.run([str(kit.AXDRIVE), "apps", identifier], check=False)
    return {int(line) for line in result.stdout.split() if line.strip().isdigit()}


# Seconds the hidden launch runs after it connected, for its engine to sync what was sent while the app was closed.
HIDDEN_SYNC_S = 15


def hidden_screen_reading(t: Row, app: kit.App, launched: float, after: float) -> Tuple[int, List[str]]:
    """`after` seconds after the hidden launch at `launched`: how many of `app`'s windows show at the normal level, and,
    when any does, each described (`kit.onscreen_window_report`)."""
    t.wait(f"{after:g} s after the hidden launch", lambda: time.monotonic() - launched >= after, after + 5, interval=0.05)
    count = t.onscreen_windows(app.pid)
    if count == 0:
        return 0, []
    try:
        nodes = app.tree()
    except Exception as error:  # noqa: BLE001 - a tree that cannot be read is said, never the reading's end
        return count, [f"the app's tree could not be read ({error})"] + kit.onscreen_window_report(app.pid, [], count)
    return count, kit.onscreen_window_report(app.pid, nodes, count)


@row("A9", "The engine starts although no display shows the window", unlocked=True, frames="display")
def a9(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Hidden room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app.quit()
    said = f"sent while the app was closed {secrets.token_hex(3)}"
    bob.send_text(room, said)
    launched = time.monotonic()
    hidden = t.launch(agent=False, hidden=True)
    # OWNER A9 (2026-11-17): the window count is read twice, 0.5 s and 3 s after the launch, so a window that flashes
    # and goes is told apart from one that stays, and every window counted is described.
    early = hidden_screen_reading(t, hidden, launched, 0.5)
    t.wait("the hidden app to hold the account store", lambda: set(t.store_writers()) == {hidden.pid}, 30)
    t.wait("the hidden app's engine to connect to the server", lambda: t.connected(hidden.pid, server.port), 30)
    took = time.monotonic() - launched
    late = hidden_screen_reading(t, hidden, launched, 3.0)
    t.check(early[0] == 0 and late[0] == 0 and hidden.alive(),
            f"launched hidden, no window on screen (0.5 s after launch: {early[0]}; 3 s: {late[0]}); {took:.1f} s after "
            f"launch the app holds the account store and has a connection to the server, which nothing opens before the "
            f"engine starts" + "".join(f"\n      at {when}: {line}" for when, reading in (("0.5 s", early), ("3 s", late))
                                          for line in reading[1]))
    # A connection is not a sync: the hidden engine must have stored bob's message. After HIDDEN_SYNC_S the hidden app
    # quits, the server is replaced by a listener that never answers, and a visible launch must show the message from
    # what the hidden one stored.
    synced = time.monotonic()
    while time.monotonic() - synced < HIDDEN_SYNC_S and hidden.alive():
        time.sleep(1)
    hidden.quit()
    server.stop()
    silent = SilentServer(server.port)
    try:
        shown = t.launch(agent=False)
        steps.wait_shows_anywhere(t, shown, name, timeout=30)
        shown.select(f"role=AXCell;label={name}")
        steps.wait_open(t, shown, name, 30)
        steps.wait_transcript_shows(t, shown, name, said, timeout=30)
        t.note(f"with the server silent ({silent.connections} connections, none answered), a visible launch shows "
               f"“{said}” in the transcript of “{name}”: the hidden launch's engine synced it")
    finally:
        silent.close()
