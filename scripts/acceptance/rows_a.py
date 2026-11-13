"""A. Launch and accounts."""

from __future__ import annotations

import json
import secrets
import socket
import threading
import time
from datetime import datetime
from typing import Optional

import kit
import steps
from kit import Fail, Row, plist_value, row


class SilentServer:
    """Listens on the server's port, accepts every connection and never answers: nothing the app shows while it runs
    can have come from the network."""

    def __init__(self, port: int):
        self.connections = 0
        self.first: float = 0.0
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
            if not self.connections:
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
    steps.wait_shows(t, app, "Sign in to Matrix", timeout=15)
    t.note("first launch on an empty data root shows “Sign in to Matrix”")
    steps.sign_in(t, app, server, alice)
    name = f"Cached room {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    steps.wait_shows(t, app, name)
    app.quit()
    server.stop()
    silent = SilentServer(server.port)
    try:
        launched = time.monotonic()
        second = t.launch(agent=False)
        t.wait(f"the second launch to show “{name}”", lambda: steps.shows(second, name), 15)
        shown = time.monotonic()
        answered = "none could be answered"
        first = f"{silent.first - launched:.2f} s" if silent.connections else "none yet"
        t.note(f"second launch showed “{name}” from the cache {shown - launched:.2f} s after launch with the "
               f"server replaced by a listener that never answers ({silent.connections} connections, first at {first}; "
               f"{answered})")
        t.check(second.alive(), "the second launch kept running with the server unreachable")
    finally:
        silent.close()


@row("A2", "Sign in with a password by server address and by Matrix ID", unlocked=True, frames="display")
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
    t.note("not covered: a Matrix ID typed on the first page, whose discovery is https only and so cannot reach a "
           "local test server")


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
    took = app.quit()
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
    removals = t.log(f'processID == {app.pid} AND eventMessage BEGINSWITH "removed the agent job"')
    t.check(not removals, "the app's log shows no removal of the agent job, through sign-in, its registration passes and Quit")


@row("A13", "Log out, restart and shut down end both roles at once without asking; a quit addressed to Fabric that "
            "reaches the agent quits the app and keeps the agent")
def a13(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    t.note(f"both roles of the copy run under one identifier {plist_value(t.bundle, 'CFBundleIdentifier')}: the app "
           f"(pid {app.pid}) owns the account, the agent (pid {agent}) runs; a quit addressed to the identifier can reach "
           f"either")
    sent = time.monotonic()
    t.quit_event(agent)
    t.wait("the app to quit after the agent passed the quit on", lambda: not app.alive(), 20)
    t.check(t.agent_pid() == agent and kit.alive(agent),
            f"a quit event sent to the agent (pid {agent}), as `tell application id \u2026 to quit` reached it, quit the "
            f"app {time.monotonic() - sent:.1f} s later and left the agent running")
    owner = t.wait("the agent to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    t.check(owner == agent, f"the same agent (pid {agent}) took the account over")
    second = t.launch()
    t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 30)
    sent = time.monotonic()
    t.quit_event(second.pid, logout=True)
    t.quit_event(agent, logout=True)
    t.wait("the app to end at the log out", lambda: not second.alive(), 10)
    app_ended = time.monotonic() - sent
    t.wait("the agent to end at the log out", lambda: not kit.alive(agent), 10)
    agent_ended = time.monotonic() - sent
    t.check(app_ended < 6 and agent_ended < 6,
            f"loginwindow's quit event at a log out ended the app {app_ended:.1f} s and the agent {agent_ended:.1f} s "
            f"after it was sent, without a question (launchd starts the agent again, since no log out happened)")


@row("A9", "The engine starts although no display shows the window", unlocked=True, frames="display")
def a9(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = bob.create_room(f"Hidden room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    app.quit()
    bob.send_text(room, "sent while the app was closed")
    launched = time.monotonic()
    hidden = t.launch(agent=False, hidden=True)
    t.wait("the hidden app to hold the account store", lambda: set(t.store_writers()) == {hidden.pid}, 30)
    t.wait("the hidden app's engine to connect to the server", lambda: t.connected(hidden.pid, server.port), 30)
    took = time.monotonic() - launched
    on_screen = t.onscreen_windows(hidden.pid)
    t.check(on_screen == 0 and hidden.alive(),
            f"launched hidden, no window on screen ({on_screen}); {took:.1f} s after launch the app holds the account "
            f"store and has a connection to the server, which nothing opens before the engine starts")
