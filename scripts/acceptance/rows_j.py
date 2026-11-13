"""J. Logging."""

from __future__ import annotations

import collections
import secrets

import kit
import steps
from kit import Fail, Row, row

# The tests channel every test copy is compiled as, whose identifier is its log subsystem.
SUBSYSTEM = kit.SUBSYSTEM


@row("J1", "Everything is in the unified log under the app's subsystem with categories", unlocked=True)
def j1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = bob.create_room(f"Log room {secrets.token_hex(2)}", invite=[alice.user_id])
    alice.join(room)
    bob.send_text(room, f"log check {secrets.token_hex(3)}")
    t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    app.quit()
    agent = t.wait("the agent launchd runs to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 60)
    pids = {app.pid: "app", agent: "agent"}
    entries = t.log(" OR ".join(f"processID == {pid}" for pid in pids))
    own = [e for e in entries if str(e.get("senderImagePath", "")).endswith("/Contents/MacOS/Fabric")
           and e.get("messageType") != "Signpost" and e.get("eventType") == "logEvent"]
    if not own:
        raise Fail(f"no log entry from Fabric's code in either process ({len(entries)} entries in all)")
    system = [e for e in own if str(e.get("subsystem", "")).startswith("com.apple.")]
    own = [e for e in own if e not in system]
    for entry in system:
        t.note(f"the system reported about Fabric's code [{entry.get('subsystem')}]: {entry.get('eventMessage', '')[:140]}")
    stray = [e for e in own if e.get("subsystem") != SUBSYSTEM or not e.get("category")]
    categories = collections.Counter(f"{pids.get(e['processID'], '?')}:{e.get('category')}" for e in own if e not in stray)
    t.note(f"{len(own)} entries from Fabric's code in the app (pid {app.pid}) and the agent (pid {agent}); "
           f"categories: {', '.join(f'{k} {v}' for k, v in sorted(categories.items()))}")
    if stray:
        sample = "; ".join(f"[{e.get('subsystem')}/{e.get('category')}] {e.get('eventMessage', '')[:80]}" for e in stray[:5])
        raise Fail(f"{len(stray)} entries are outside {SUBSYSTEM} or have no category: {sample}")
    t.note(f"every one is under {SUBSYSTEM} with a category")
