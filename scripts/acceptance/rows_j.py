"""J. Logging."""

from __future__ import annotations

import collections
import json
import secrets
import struct
import time
import urllib.request
import zlib
from typing import Dict, List

import kit
import matrix
import nio_peer
import steps
from kit import Fail, Row, row

SUBSYSTEM = "app.fabric.mac.dev"


@row("J1", "Everything is in the unified log under the app's subsystem with categories")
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


def png(width: int = 96, height: int = 64) -> bytes:
    """A small PNG of coloured bands, written without any imaging library."""
    rows = b"".join(b"\x00" + bytes(v for x in range(width) for v in (x * 2 % 256, y * 4 % 256, 160))
                    for y in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def send_image(user, room: str, name: str = "bands.png") -> str:
    """Uploads a PNG as `user` and sends it to `room` as an m.image; returns the event id."""
    data = png()
    request = urllib.request.Request(f"{user.base}/_matrix/media/v3/upload?filename={name}", data=data, method="POST")
    request.add_header("Content-Type", "image/png")
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=30) as answer:
        uri = json.loads(answer.read())["content_uri"]
    content = {"msgtype": "m.image", "body": name, "url": uri,
               "info": {"mimetype": "image/png", "w": 96, "h": 64, "size": len(data)}}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                     content)["event_id"]


def signposts(t: Row, pid: int) -> List[dict]:
    """The signpost entries of `pid` under Fabric's subsystem since the row began (`/usr/bin/log show --signpost`)."""
    start = t.wall_start.strftime("%Y-%m-%d %H:%M:%S")
    out = kit.run(["/usr/bin/log", "show", "--start", start, "--signpost", "--style", "ndjson", "--predicate",
                   f'subsystem == "{SUBSYSTEM}" AND processID == {pid}'], check=False, timeout=180).stdout
    found = []
    for line in out.splitlines():
        if line.startswith("{"):
            try:
                entry = json.loads(line)
            except json.JSONDecodeError:
                continue
            if entry.get("signpostName"):
                found.append(entry)
    return found


# What the requirement names, and the signpost names (Signposts.swift) that mark each.
NAMED_INTERVALS = {
    "app launch": ["launch.firstFrame"],
    "sync processing": ["sync.request", "sync.parse", "sync.normalize", "sync.prepare", "sync.commit", "sync.segment"],
    "database transactions": ["store.transaction"],
    "decryption": ["crypto.megolmBatch", "crypto.olm", "crypto.toDevice"],
    "timeline layout": ["timeline.layout"],
    "image decoding": ["media.decode"],
}


def closed_intervals(entries: List[dict]) -> Dict[str, int]:
    """Per signpost name, how many intervals both began and ended (matched by category and signpost id)."""
    begun: Dict[tuple, str] = {}
    closed: Dict[str, int] = collections.Counter()
    for entry in entries:
        key = (entry.get("category"), entry.get("signpostID"))
        kind = entry.get("signpostType")
        if kind == "begin":
            begun[key] = entry["signpostName"]
        elif kind == "end" and key in begun:
            closed[begun.pop(key)] += 1
    return dict(closed)


@row("J4", "Signposts for the named intervals", unlocked=True)
def j4(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(alice, device), 30)
    host = nio_peer.NioHost(t.folder / "nio")
    try:
        peer = host.peer(bob)
        name = f"Signpost room {secrets.token_hex(2)}"
        room = peer.create_room(name, [alice.user_id], encrypted=True)
        alice.join(room)
        steps.wait_shows(t, app, name)
        text = f"encrypted for the signposts {secrets.token_hex(3)}"
        peer.send_text(room, text)
        send_image(bob, room)
        app.select(f"role=AXCell;label={name}")
        steps.wait_shows(t, app, text, timeout=30)
        t.note(f"the app shows nio's encrypted message “{text}” in the open conversation, with a picture")
    finally:
        host.close()
    read: Dict[str, List[dict]] = {}

    def missing_now() -> List[str]:
        read["entries"] = signposts(t, app.pid)
        closed = closed_intervals(read["entries"])
        return [what for what, names in NAMED_INTERVALS.items() if not any(n in closed for n in names)]

    try:
        t.wait("a closed interval of every named kind in the unified log", lambda: not missing_now(), 60, interval=5)
    except Fail:
        pass
    entries = read["entries"]
    closed = closed_intervals(entries)
    missing = [what for what, names in NAMED_INTERVALS.items() if not any(n in closed for n in names)]
    t.note(f"{len(entries)} signpost entries of the app (pid {app.pid}) under {SUBSYSTEM}; closed intervals: "
           + ", ".join(f"{k} {v}" for k, v in sorted(closed.items())))
    if missing:
        raise Fail(f"no closed interval in the unified log for: {', '.join(missing)} "
                   f"(looked for {', '.join(n for m in missing for n in NAMED_INTERVALS[m])})")
    t.note("every named interval has at least one interval begun and ended: "
           + "; ".join(f"{what}: {', '.join(n for n in names if n in closed)}" for what, names in NAMED_INTERVALS.items()))
