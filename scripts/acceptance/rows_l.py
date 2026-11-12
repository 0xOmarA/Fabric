"""L. Robustness."""

from __future__ import annotations

import os
import secrets
import signal
import threading
import time
import types
from typing import Dict, List, Tuple

import steps
import wire
from kit import Fail, Row, row


class StoreSampler:
    """Samples, about ten times a second, which processes hold the row's account stores open for writing (lsof)."""

    def __init__(self, t: Row):
        self.t = t
        self.samples: List[Tuple[float, Dict[int, str]]] = []
        self.agents: set = set()
        self.running = True
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        while self.running:
            self.samples.append((time.monotonic(), self.t.store_writers()))
            agent = self.t.agent_pid()
            if agent:
                self.agents.add(agent)
            time.sleep(0.1)

    def stop(self) -> None:
        self.running = False
        self.thread.join(5)


@row("L3", "Exactly one process owns an account's store at any moment across handovers")
def l3(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    sampler = StoreSampler(t)
    agent_owns = lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None  # noqa: E731
    try:
        app.quit()
        first_agent = t.wait("the agent to hold the account store", agent_owns, 30)
        second = t.launch()
        t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 30)
        second.quit()
        second_agent = t.wait("the agent to hold the account store again", agent_owns, 30)
    finally:
        sampler.stop()
    owners: List[int] = []
    apps = {app.pid: "app", second.pid: "relaunched app"}
    agents = sampler.agents | {first_agent, second_agent}
    for at, writers in sampler.samples:
        if len(writers) > 1:
            named = ", ".join(f"{pid} ({apps.get(pid, 'agent' if pid in agents else 'unknown')})" for pid in writers)
            raise Fail(f"two processes held the account store open for writing at once, {at - sampler.samples[0][0]:.1f} s "
                       f"into the handovers: {named}")
        for pid in writers:
            if not owners or owners[-1] != pid:
                owners.append(pid)
    strangers = [pid for pid in owners if pid not in apps and pid not in agents]
    if strangers:
        raise Fail(f"processes that are neither the app nor the agent job held the store: {strangers}")
    roles = [apps.get(pid, f"agent {pid}") for pid in owners]
    expected = ["app", "agent", "relaunched app", "agent"]
    plain: List[str] = []
    for role in ("agent" if r.startswith("agent") else r for r in roles):
        if not plain or plain[-1] != role:
            plain.append(role)
    t.check(plain == expected, f"{len(sampler.samples)} samples over two quits and a relaunch: never two writers; the "
                               f"store passed {' -> '.join(roles)} (app {app.pid}, relaunched app {second.pid})")


def through(proxy) -> object:
    """What `steps.sign_in` needs of a server, pointing at the proxy in front of it."""
    return types.SimpleNamespace(url=proxy.url)


def kill_hard(t: Row, app) -> None:
    os.kill(app.pid, signal.SIGKILL)
    t.wait(f"the app (pid {app.pid}) to be gone after kill -9", lambda: not app.alive(), 10)


def copies(user, room: str, text: str) -> list:
    return [m for m in user.texts(room, 100) if m["body"] == text]


def settled_sync(t: Row, proxy, after: float, count: int = 2) -> None:
    """Waits until the app has completed `count` sync requests that started after `after` (monotonic): what it had to
    send by then it has sent."""
    t.wait(f"{count} completed syncs of the app after {after:.0f}",
           lambda: len([s for s in proxy.requests("GET", "/sync") if s.at > after and s.status]) >= count, 60)


@row("L1", "kill -9 during a send: the message is sent once after relaunch", unlocked=True)
def l1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = wire.Proxy(t.instance.port_base + 5, server.port)
    try:
        app = t.launch(agent=False)
        steps.sign_in(t, app, through(proxy), alice)
        steps.open_room(t, app, alice, bob, f"Kill room {secrets.token_hex(2)}")
        room = t.room
        is_send = lambda method, path: method == "PUT" and "/send/" in path  # noqa: E731
        for case, before in (("its request never reached the server", True),
                             ("the server stored it but its answer never reached the app", False)):
            text = f"killed during send {secrets.token_hex(4)}"
            if before:
                proxy.hold_before = is_send
            else:
                proxy.hold = is_send
            app.set("role=AXTextArea;label=Message", text)
            app.press("role=AXButton;exact=Send")
            held = t.wait("the proxy to hold the app's send", lambda: [s for s in proxy.requests("PUT", "/send/")
                                                                      if s.held], 15)[-1]
            on_server = len(copies(bob, room, text))
            t.check(on_server == (0 if before else 1),
                    f"case “{case}”: the proxy holds {held}; the server holds {on_server} copies of “{text}”")
            kill_hard(t, app)
            proxy.release_held()
            relaunched = time.monotonic()
            app = t.launch(agent=False)
            t.note(f"killed with SIGKILL while the send waited, then relaunched (pid {app.pid})")
            t.wait(f"“{text}” on the server after the relaunch", lambda: copies(bob, room, text), 60)
            settled_sync(t, proxy, time.monotonic())
            resent = [s for s in proxy.requests("PUT", "/send/") if s.at > relaunched]
            found = copies(bob, room, text)
            txns = sorted({s.path.split("?")[0].rsplit("/", 1)[-1] for s in proxy.requests("PUT", "/send/")
                           if s is held or s.at > relaunched})
            t.check(len(found) == 1 and found[0]["sender"] == alice.user_id,
                    f"case “{case}”: after the relaunch and two more syncs the server holds “{text}” exactly once "
                    f"({len(found)} copies, event {found[0]['event_id'] if found else '-'}); the relaunched app sent "
                    f"{len(resent)} PUT /send ({', '.join(map(repr, resent)) or 'none'}); transaction ids used: {txns}")
    finally:
        proxy.close()


@row("L2", "Offline: sends queue and go out on reconnect", unlocked=True)
def l2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    proxy = wire.Proxy(t.instance.port_base + 5, server.port)
    try:
        app = t.launch(agent=False)
        steps.sign_in(t, app, through(proxy), alice)
        steps.open_room(t, app, alice, bob, f"Offline room {secrets.token_hex(2)}")
        room = t.room
        proxy.refuse()
        t.note(f"the server's port as the app knows it ({proxy.port}) now refuses connections; the server itself runs")
        texts = [f"queued offline {n} {secrets.token_hex(3)}" for n in range(2)]
        for text in texts:
            app.set("role=AXTextArea;label=Message", text)
            app.press("role=AXButton;exact=Send")
            steps.wait_shows(t, app, text, timeout=10)
        offline_since = time.monotonic()
        t.wait("the composer to be empty", lambda: all(n.get("value") in ("", None) for n in app.tree()
                                                        if n["role"] == "AXTextArea"), 10)
        t.check(not any(copies(bob, room, x) for x in texts),
                "while unreachable: both messages show in the conversation and none is on the server")
        proxy.accept()
        reconnected = time.monotonic()
        t.note(f"the port accepts connections again {reconnected - offline_since:.1f} s later")
        t.wait("both messages on the server", lambda: all(copies(bob, room, x) for x in texts), 120)
        took = time.monotonic() - reconnected
        settled_sync(t, proxy, time.monotonic())
        found = [m["body"] for m in reversed(bob.texts(room, 100)) if m["body"] in texts]
        t.check(found == texts,
                f"after reconnecting, the server holds each queued message exactly once and in the order sent "
                f"({found}), the first {took:.1f} s after the port opened; the app sent "
                f"{len(proxy.requests('PUT', '/send/'))} PUT /send in all")
    finally:
        proxy.close()
