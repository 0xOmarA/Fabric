"""I. Performance."""

from __future__ import annotations

import time

import steps
from kit import Fail, Row, alive, process_usage, row

# What idling costs at most, per role: wakeups a second (idle and interrupt together) and CPU.
BUDGET = {"app": (10.0, 0.5), "agent": (2.0, 0.1)}
WINDOW = 30.0


@row("I5", "Idle wakeups of app and agent")
def i5(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    t.wait("the app to talk to the server", lambda: t.connected(app.pid, server.port), 30)
    before = {"app": process_usage(app.pid), "agent": process_usage(agent)}
    deadline = time.monotonic() + WINDOW
    t.wait(f"{WINDOW:g} s of idling", lambda: time.monotonic() >= deadline, WINDOW + 5, interval=1.0)
    after = {"app": process_usage(app.pid), "agent": process_usage(agent)}
    for role, pid in (("app", app.pid), ("agent", agent)):
        first, last = before[role], after[role]
        if first is None or last is None or not alive(pid):
            raise Fail(f"the {role} (pid {pid}) ended while idling")
        wakeups = (last["idle"] + last["interrupt"] - first["idle"] - first["interrupt"]) / WINDOW
        cpu = 100 * (last["cpu"] - first["cpu"]) / WINDOW
        limit_wakeups, limit_cpu = BUDGET[role]
        t.check(wakeups <= limit_wakeups and cpu <= limit_cpu,
                f"the {role} (pid {pid}) idling {WINDOW:g} s signed in with nothing arriving: {wakeups:.2f} wakeups/s "
                f"(budget {limit_wakeups:g}), {cpu:.3f} % CPU (budget {limit_cpu:g}), footprint {last['footprint']:.0f} MB "
                f"(its own counters, proc_pid_rusage)")
