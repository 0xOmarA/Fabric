"""L. Robustness."""

from __future__ import annotations

import threading
import time
from typing import Dict, List, Optional, Tuple

import mcp_client
import steps
from kit import App, Fail, Row, row


class StoreSampler:
    """Samples, about ten times a second, who owns the row's account stores (`Row.store_ownership`: the process with a
    writer connection that has owner.lock open), and keeps the single owner each of the row's own waits saw
    (`observed`): on a fully used Mac one lsof can take a second, so a short ownership between two samples would
    otherwise be missing from the sequence, while every sample still counts for the check that two processes never
    write at once. A read-write descriptor SQLite parked for a closed writer connection and a process waiting for the
    lock are kept as evidence; they are not owners."""

    def __init__(self, t: Row, owner: int):
        self.t = t
        self.lock = threading.Lock()
        self.samples: List[Tuple[float, Dict[int, str]]] = []
        self.violations: List[Tuple[float, str]] = []
        self.parked: Dict[int, str] = {}
        self.agents: set = set()
        # The times of the sampler's own readings, the times the row's waits saw one owner, and every reading that
        # failed: a sampler that stopped reading must not pass on the row's own few samples.
        self.real: List[float] = []
        self.marks: List[float] = []
        self.errors: List[str] = []
        self.running = True
        self.observed(owner)
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self) -> None:
        while self.running:
            try:
                readings = self.t.store_ownership()
                now = time.monotonic()
                with self.lock:
                    writers: Dict[int, str] = {}
                    for reading in readings:
                        writers.update(reading.writers)
                        self.parked.update(reading.parked)
                        self.violations.extend((now, f"{reading.store.parent.name}: {v}") for v in reading.violations)
                    self.samples.append((now, writers))
                    self.real.append(now)
                agent = self.t.agent_pid()
                if agent:
                    self.agents.add(agent)
            except Exception as error:  # noqa: BLE001 - a failed reading is recorded and fails the row, never ends the thread
                with self.lock:
                    self.errors.append(f"{type(error).__name__}: {str(error)[:160]}")
            time.sleep(0.1)

    def observed(self, pid: int) -> None:
        """`pid` was the one owner when a wait of the row returned."""
        with self.lock:
            now = time.monotonic()
            self.samples.append((now, {pid: "seen by the row's wait"}))
            self.marks.append(now)

    # The fewest readings of its own the sampler must make between two of the row's waits.
    MIN_BETWEEN = 5
    # The longest the row waits for them.
    SETTLE_BOUND = 30

    def settle(self, t: Row, what: str) -> None:
        """Waits, at most SETTLE_BOUND seconds, until the sampler has made MIN_BETWEEN readings of its own since the
        row's last wait, so the stretch that ends at this wait is watched by the sampler and not only by the row (a
        hand-over can take under a second, less than five readings of `lsof` on a loaded Mac: 2026-11-16, 2 readings
        in 0.6 s). Fails when they do not come: the sampler stopped reading."""
        def enough() -> bool:
            with self.lock:
                since = self.marks[-1] if self.marks else 0.0
                return sum(1 for at in self.real if at > since) >= self.MIN_BETWEEN
        try:
            t.wait(f"{what}: {self.MIN_BETWEEN} readings of the owner sampler since the row's last wait", enough,
                   self.SETTLE_BOUND, interval=0.1)
        except Fail:
            raise Fail(f"{what}: the owner sampler made fewer than {self.MIN_BETWEEN} readings in {self.SETTLE_BOUND} s "
                       f"({len(self.errors)} failed): it cannot vouch for the hand-over") from None

    def gaps(self) -> List[str]:
        """Why the samples cannot vouch for "never two owners": failed readings, a sampler no longer running, or fewer
        than MIN_BETWEEN readings of its own between two of the row's waits."""
        found = [f"{len(self.errors)} readings failed (first: {self.errors[0]})"] if self.errors else []
        if self.running and not self.thread.is_alive():
            found.append("the sampler's thread has ended")
        with self.lock:
            marks, real = list(self.marks), list(self.real)
        for start, end in zip(marks, marks[1:]):
            between = sum(1 for at in real if start < at < end)
            if between < self.MIN_BETWEEN:
                found.append(f"only {between} readings of its own over {end - start:.1f} s between two of the row's waits")
        return found

    def ordered(self) -> List[Tuple[float, Dict[int, str]]]:
        with self.lock:
            return sorted(self.samples, key=lambda sample: sample[0])

    def stop(self) -> None:
        self.running = False
        self.thread.join(5)


def owned_by(t: Row, pid: Optional[int]) -> Optional[int]:
    """`pid` when it is the one owner of every account store of the row (`StoreOwnership.owner`), else None."""
    readings = t.store_ownership()
    return pid if pid and readings and all(reading.owner == pid for reading in readings) else None


@row("L3", "Exactly one process owns an account's store at any moment across handovers", unlocked=True)
def l3(t: Row) -> None:
    """Two passes of the same hand-overs (app, quit, agent, relaunch, app, quit, agent): the first with no agent-access
    client, the second with a client approved at Read Only that stays connected through every hand-over and calls once
    after each change of owner, so the agent serves the account while it owns it and holds readers while it does not."""
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    handovers(t, app, "without a client", None)
    third = t.launch()
    t.wait("the app launched for the second pass to hold the account store", lambda: owned_by(t, third.pid), 60)
    mcp_client.agent_settled(t, third)
    client = mcp_client.connect(t, third, label="l3-client")
    client.initialize()
    approval = mcp_client.approve(t, third, client, "Read Only")
    t.note(f"second pass: the client is approved at Read Only (request {approval['code']}); its next call answered "
           f"{str(approval['answer'])[:120]}")
    try:
        handovers(t, third, "with an approved client", client)
    finally:
        client.close()


def handovers(t: Row, app: App, name: str, client: Optional[mcp_client.Client]) -> str:
    """One pass: `app` owns, quits, the agent owns, a relaunched app owns, quits, the agent owns; sampled throughout.
    With `client`, one call of it after each change of owner. Fails on two owners in one sample, on a writer connection
    outside owner.lock, and on any other order of owners; returns the pass's evidence."""
    calls: List[str] = []

    def call(after: str) -> None:
        if client is not None:
            answer = client.call("wait_for_events", {"timeout_seconds": 0})
            calls.append(f"{after}: {'error' if answer.get('isError') else 'answered'}")

    t.wait(f"{name}: the app to hold the account store", lambda: owned_by(t, app.pid), 30)
    sampler = StoreSampler(t, app.pid)
    agent_owns = lambda: owned_by(t, t.agent_pid())  # noqa: E731
    try:
        call("the app owning")
        app.quit()
        first_agent = t.wait(f"{name}: the agent to hold the account store", agent_owns, 30)
        sampler.settle(t, name)
        sampler.observed(first_agent)
        call("the agent owning")
        second = t.launch()
        t.wait(f"{name}: the relaunched app to hold the account store", lambda: owned_by(t, second.pid), 30)
        sampler.settle(t, name)
        sampler.observed(second.pid)
        call("the relaunched app owning")
        second.quit()
        second_agent = t.wait(f"{name}: the agent to hold the account store again", agent_owns, 30)
        sampler.settle(t, name)
        sampler.observed(second_agent)
        call("the agent owning again")
    finally:
        sampler.stop()
    owners: List[int] = []
    apps = {app.pid: "app", second.pid: "relaunched app"}
    agents = sampler.agents | {first_agent, second_agent}
    samples = sampler.ordered()
    gaps = sampler.gaps()
    if gaps:
        raise Fail(f"{name}: the owner sampler cannot vouch for the handovers: {'; '.join(gaps)}")
    if sampler.violations:
        at, violation = sampler.violations[0]
        raise Fail(f"{name}: {violation}, {at - samples[0][0]:.1f} s into the handovers")
    for at, writers in samples:
        if len(writers) > 1:
            named = ", ".join(f"{pid} ({apps.get(pid, 'agent' if pid in agents else 'unknown')})" for pid in writers)
            raise Fail(f"{name}: two processes had writer connections on the account store at once, "
                       f"{at - samples[0][0]:.1f} s into the handovers: {named}")
        for pid in writers:
            if not owners or owners[-1] != pid:
                owners.append(pid)
    strangers = [pid for pid in owners if pid not in apps and pid not in agents]
    if strangers:
        raise Fail(f"{name}: processes that are neither the app nor the agent job held the store: {strangers}")
    roles = [apps.get(pid, f"agent {pid}") for pid in owners]
    expected = ["app", "agent", "relaunched app", "agent"]
    plain: List[str] = []
    for role in ("agent" if r.startswith("agent") else r for r in roles):
        if not plain or plain[-1] != role:
            plain.append(role)
    if client is not None and any(c.endswith("error") for c in calls):
        raise Fail(f"{name}: the client's calls after the changes of owner: {', '.join(calls)}")
    parked = ", ".join(f"{pid} ({apps.get(pid, 'agent' if pid in agents else 'unknown')})" for pid in sorted(sampler.parked))
    evidence = (f"{name}: {len(samples)} samples over two quits and a relaunch: never two owners and no writer "
                f"connection outside owner.lock; the store passed {' -> '.join(roles)} (app {app.pid}, relaunched app "
                f"{second.pid})" + (f"; a parked descriptor of a closed connection in {parked}" if parked else "")
                + (f"; the client's calls: {', '.join(calls)}" if calls else ""))
    t.check(plain == expected, evidence)
    return evidence
