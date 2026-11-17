"""J. Logging."""

from __future__ import annotations

import collections
import secrets
from typing import Any, Dict, List, Optional

import kit
import steps
from kit import Fail, Row, row

# The tests channel every test copy is compiled as, whose identifier is its log subsystem.
SUBSYSTEM = kit.SUBSYSTEM


# How long J1 waits for logd to show the processes' entries: logd writes its store on its own schedule, later still on
# a loaded Mac, as J3 waits for the agent's (row J1 failed on 2026-11-16 reading once, at once, while J3 of the same run
# on the same copy found the entries).
STORE_WAIT = 120


def own_entries(entries: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """The log events among `entries` that Fabric's own code wrote, signposts left out: the sender is the process's own
    executable (the same image UUID), not a framework it loaded. Never by the sender's path: logd names an image by the
    first path it saw that UUID at, so the bundle copy's entries read as the build product's
    (`.build/b/out/Products/Debug/Fabric`) when a test ran that binary first (row J1, 2026-11-17: 126 entries of the
    copy, none under `…/Contents/MacOS/Fabric`)."""
    return [e for e in entries if e.get("senderImageUUID") and e.get("senderImageUUID") == e.get("processImageUUID")
            and e.get("messageType") != "Signpost" and e.get("eventType") == "logEvent"]


def fabric_entries(t: Row, pids: List[int], timeout: float = STORE_WAIT) -> List[Dict[str, Any]]:
    """Every entry of the processes `pids` once the unified log shows one that Fabric's code wrote, read again every 5 s
    up to `timeout`. When none comes, fails naming what the log did hold of them: how many entries, under which
    subsystems and from which images, so a row run tells a copy that logs nothing from a log read in the wrong place."""
    predicate = " OR ".join(f"processID == {pid}" for pid in pids)
    seen: List[List[Dict[str, Any]]] = [[]]

    def read() -> Optional[List[Dict[str, Any]]]:
        seen[0] = t.log(predicate)
        return seen[0] if own_entries(seen[0]) else None

    try:
        return t.wait("an entry of Fabric's code from the app or the agent in the unified log", read, timeout, interval=5)
    except Fail:
        entries = seen[0]
        subsystems = collections.Counter(str(e.get("subsystem") or "-") for e in entries)
        senders = collections.Counter(str(e.get("senderImagePath") or "-").rsplit("/", 1)[-1] for e in entries)
        kinds = collections.Counter(f"{e.get('eventType')}/{e.get('messageType')}/"
                                    f"{'own image' if e.get('senderImageUUID') == e.get('processImageUUID') else 'other'}"
                                    for e in entries if e.get("subsystem") == SUBSYSTEM)
        raise Fail(f"no log entry from Fabric's code in either process within {timeout:g} s ({len(entries)} entries in all; "
                   f"subsystems {dict(subsystems.most_common(4))}; senders {dict(senders.most_common(4))}; "
                   f"{SUBSYSTEM} entries by event, message type and sender {dict(kinds.most_common(4))})") from None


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
    entries = fabric_entries(t, list(pids))
    own = own_entries(entries)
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
