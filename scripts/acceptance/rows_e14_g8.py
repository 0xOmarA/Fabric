"""E14 and G8: a wake reaches the background part, which syncs again at once; a call survives the network going and
coming back. Both as far as a row may go on this Mac: it may not put the Mac to sleep or take its network away.

The copy and its agent are launched with `t.system_events()` (`FABRIC_SUITE_SYSTEM_EVENTS`, read behind the suite gate):
the runner then posts distributed notes under the run's own prefix (`t.system_note`, `axdrive system-note`) that the
copy's system events source turns into the events the system's own would give, beside them: `willSleep` and
`didWake` as NSWorkspace's sleep and wake notifications, `pathLost` and `pathRestored` as the path monitor's report of a
network that went and came back (through the interface it last named). Everything after that event is the app's own
code: the request coordinator's network epoch, the sync loop, the call registry's ICE restart.

What stays a step by hand (docs/ACCEPTANCE.md E14 and G8 keep the steps), because only a real sleep or a real network
loss does it: the process suspended through a sleep (timers frozen, the clock jumping on wake, connections the server
closed meanwhile), sockets failing when an interface goes down, and new local addresses and host candidates after the
network comes back. In G8 the route between the two sides is cut by the aiortc peer dropping every ICE datagram both
ways (`cut_route`), not by the Mac; Fabric's own sockets stay up.
"""

from __future__ import annotations

import statistics
import time
from typing import Any, Dict, List

import callpeer
import rows_a10_b20 as b20
import rows_g as g
import steps
from kit import Row, row

# How soon after the wake the background part's next /sync must arrive.
WAKE_SYNC_WITHIN = 5.0


def syncs(proxy: b20.TokenProxy, after: float = 0.0) -> List[Dict[str, Any]]:
    """The /sync requests that reached the proxy after `after` and were answered, in arrival order."""
    return sorted((r for r in proxy.seen(after) if "/sync" in r["path"]), key=lambda r: r["at"])


@row("E14", "A wake of the Mac reaches the background part, which syncs again at once (stand-in sleep and wake)",
     unlocked=True)
def e14(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    try:
        e14_body(t, proxy)
    finally:
        proxy.close()


def e14_body(t: Row, proxy: b20.TokenProxy) -> None:
    alice = proxy.upstream.register("alice")
    app = t.launch(extra_env=t.system_events())
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    agent = t.wait("the agent's launchd job to run", t.agent_pid, 30)
    t.wait("the app to hold the account store", lambda: set(t.store_writers()) == {app.pid}, 30)
    app.quit()
    quit_at = time.monotonic()
    owner = t.wait("the agent to hold the account store",
                   lambda: t.agent_pid() if set(t.store_writers()) == {t.agent_pid()} else None, 30)
    t.check(owner == agent, f"after Quit only the agent (pid {agent}) runs and owns the account, as row A8 shows")
    # The agent's idle long polls: each /sync is answered after the server's long-poll timeout, the next one starts at
    # once. Two of them give the cadence a wake must beat.
    idle = t.wait("two idle long polls of the agent", lambda: (
        lambda found: found if len(found) >= 2 else None)([r for r in syncs(proxy, quit_at) if r["done"] - r["at"] > 10]), 120)
    poll = statistics.median(r["done"] - r["at"] for r in idle)
    last = idle[-1]
    t.note(f"the agent's idle /sync long polls take {poll:.1f} s each (median of {len(idle)})")
    # Wake in the middle of the long poll that started when the last one ended: the next /sync of the plain cadence is
    # then about half a poll away, so one within WAKE_SYNC_WITHIN of the wake is the wake's.
    t.wait("the middle of the agent's current long poll", lambda: time.monotonic() > last["done"] + poll / 2, poll + 5,
           interval=0.2)
    t.system_note("willSleep")
    t.wait("a second of stand-in sleep", lambda: time.monotonic() > last["done"] + poll / 2 + 1, 5, interval=0.2)
    woke = t.system_note("didWake")
    due = last["done"] + poll
    after = t.wait("the agent's first /sync after the wake", lambda: next(iter(syncs(proxy, woke)), None),
                   poll + 15, interval=0.5)
    took = after["at"] - woke
    t.check(took <= WAKE_SYNC_WITHIN and after["at"] < due - 1,
            f"the agent sent /sync {took:.1f} s after the stand-in wake (within {WAKE_SYNC_WITHIN:.0f} s), "
            f"{due - after['at']:.1f} s before its plain long-poll cadence would have (the poll then running had begun "
            f"{woke - last['done']:.1f} s before the wake)")
    t.check(t.agent_pid() == agent, f"the same agent (pid {agent}) still runs after the wake")
    t.note("by hand still (docs/ACCEPTANCE.md E14): a real sleep, which also freezes the agent's timers and lets the "
           "server close its connections; this row's sleep is a notification only")


@row("G8", "A call survives the network going and coming back (stand-in path loss, route cut by the peer)",
     unlocked=True)
def g8(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    peer = callpeer.start(t, server, bob, auto_answer=True)
    app = t.launch(extra_env=t.system_events())
    g.sign_in(t, app, server, alice)
    room = g.call_room(t, app, alice, bob)
    g.place_from_header(t, app)
    invite = t.wait("Alice's m.call.invite on the server",
                    lambda: [e for e in callpeer.call_events(bob, room, "invite") if e["sender"] == alice.user_id], 15)[0]
    call_id = invite["content"]["call_id"]
    callpeer.wait_phase(t, peer, "connected", 30, call_id)
    t.wait("aiortc to hear Fabric's audio", lambda: peer.matching("audio_heard", lambda d: d.get("call_id") == call_id), 30)
    before = peer.send("stats")
    negotiated = len([e for e in callpeer.call_events(bob, room, "negotiate") if e["sender"] == alice.user_id])

    # The network goes: no ICE datagram passes either way, and the app's path monitor reports no network.
    peer.send("cut_route")
    t.system_note("pathLost")
    cut = time.monotonic()
    t.wait("five seconds without a route", lambda: time.monotonic() - cut > 5, 10, interval=0.5)
    during = peer.send("stats")
    t.note(f"route cut for 5 s: aiortc received {during['inbound_packets']['audio'] - before['inbound_packets']['audio']} "
           f"audio packets meanwhile (its own sockets drop them)")

    # The network comes back: datagrams pass again and the path monitor reports the network.
    peer.send("restore_route")
    back = t.system_note("pathRestored")
    restarts = t.wait("Fabric's ICE restart offer (m.call.negotiate) after the network came back", lambda: (
        lambda found: found if len(found) > negotiated else None)(
            [e for e in callpeer.call_events(bob, room, "negotiate") if e["sender"] == alice.user_id
             and e["content"].get("call_id") == call_id]), 20)
    restart = restarts[negotiated:]
    t.note(f"Fabric sent {len(restart)} m.call.negotiate offer(s) after the network came back "
           f"({time.monotonic() - back:.1f} s after it was reported)")
    resumed = t.wait("a second of audible audio from Fabric after recovery", lambda: (
        lambda s: s if s["audio_voiced_frames"] >= during["audio_voiced_frames"] + 50 else None)(peer.send("stats")), 15)
    took = time.monotonic() - back
    call = peer.send("state").get("call") or {}
    hangups = [e for e in callpeer.call_events(bob, room, "hangup") if e["content"].get("call_id") == call_id]
    t.check(not hangups and took <= 15 and call.get("phase") == "connected",
            f"the call came back {took:.1f} s after the network did: aiortc received "
            f"{resumed['audio_voiced_frames'] - during['audio_voiced_frames']} more audible audio frames from Fabric, "
            f"answered {call.get('negotiations_answered', '?')} renegotiation(s), its call is {call.get('phase')}, and "
            f"nobody hung up")
    lines = [e["eventMessage"] for e in t.log(f'processID == {app.pid} AND eventMessage CONTAINS "reaches the calls"')]
    t.note(f"the app's log: {lines[-2:] or 'no network epoch line (log not readable)'}")
    app.wait_for("the call window's Leave Call", 15, role="AXButton", label="hangUp")
    app.press("role=AXButton;id=hangUp")
    callpeer.wait_phase(t, peer, "ended", 15, call_id)
    t.note("by hand still (docs/ACCEPTANCE.md G8): the Mac's own interface going down and coming back with new "
           "addresses, which a cut route between the two processes and a path report do not make")
