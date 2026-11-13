"""L. Robustness."""

from __future__ import annotations

import threading
import time
from typing import Dict, List, Tuple

import steps
from kit import Fail, Row, row


class StoreSampler:
    """Samples, about ten times a second, which processes hold the row's account stores open for writing (lsof), and
    keeps the single writer each of the row's own waits saw (`observed`): on a fully used Mac one lsof can take a second,
    so a short ownership between two samples would otherwise be missing from the sequence, while every sample still
    counts for the check that two processes never write at once."""

    def __init__(self, t: Row, owner: int):
        self.t = t
        self.lock = threading.Lock()
        self.samples: List[Tuple[float, Dict[int, str]]] = []
        self.agents: set = set()
        self.running = True
        self.observed(owner)
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        while self.running:
            writers = self.t.store_writers()
            with self.lock:
                self.samples.append((time.monotonic(), writers))
            agent = self.t.agent_pid()
            if agent:
                self.agents.add(agent)
            time.sleep(0.1)

    def observed(self, pid: int) -> None:
        """`pid` was the one writer when a wait of the row returned."""
        with self.lock:
            self.samples.append((time.monotonic(), {pid: "seen by the row's wait"}))

    def ordered(self) -> List[Tuple[float, Dict[int, str]]]:
        with self.lock:
            return sorted(self.samples, key=lambda sample: sample[0])

    def stop(self) -> None:
        self.running = False
        self.thread.join(5)


@row("L3", "Exactly one process owns an account's store at any moment across handovers", unlocked=True)
def l3(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    sampler = StoreSampler(t, app.pid)
    agent_owns = lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None  # noqa: E731
    try:
        app.quit()
        first_agent = t.wait("the agent to hold the account store", agent_owns, 30)
        sampler.observed(first_agent)
        second = t.launch()
        t.wait("the relaunched app to hold the account store", lambda: set(t.store_writers()) == {second.pid}, 30)
        sampler.observed(second.pid)
        second.quit()
        second_agent = t.wait("the agent to hold the account store again", agent_owns, 30)
        sampler.observed(second_agent)
    finally:
        sampler.stop()
    owners: List[int] = []
    apps = {app.pid: "app", second.pid: "relaunched app"}
    agents = sampler.agents | {first_agent, second_agent}
    samples = sampler.ordered()
    for at, writers in samples:
        if len(writers) > 1:
            named = ", ".join(f"{pid} ({apps.get(pid, 'agent' if pid in agents else 'unknown')})" for pid in writers)
            raise Fail(f"two processes held the account store open for writing at once, {at - samples[0][0]:.1f} s "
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
    t.check(plain == expected, f"{len(samples)} samples over two quits and a relaunch: never two writers; the "
                               f"store passed {' -> '.join(roles)} (app {app.pid}, relaunched app {second.pid})")
