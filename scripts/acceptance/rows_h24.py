"""H24. See gaps in search coverage opens from a search whose history includes messages waiting for their keys."""

from __future__ import annotations

import json
import secrets

import backends
import kit
import rows_h as h
import steps
from kit import Fail, Row, row
from rows_a16 import open_menu_items

LINK = "See gaps in search coverage"
NOTE = f"role=AXStaticText;label={LINK}"


def link_point(app: kit.App, note: dict) -> tuple[float, float]:
    """Finds the drawn link's hit area. The rest of the note passes clicks through to the page underneath."""
    _, _, width, height = note["frame"]
    for y in range(7, int(height), 15):
        for x in range(12, int(width), 24):
            result = app.ax("first-click", NOTE, app.point((x, y)), check=False, backend=backends.IN_APP)
            if result.returncode == 0 and json.loads(result.stdout.splitlines()[0]).get("hit") == "SearchLinkTextView":
                return x, y
    raise Fail(f"the coverage note has no drawn link hit area: {h.labels(note)}")


def choose_conversation(t: Row, app: kit.App, note: dict, room: str, picture: str = "") -> list[str]:
    """Follows the link and picks a room from the native menu it produces."""
    watch = app.ax("watch-menu", room, LINK, *(["picture"] if picture else []), check=False, backend=backends.IN_APP)
    if watch.returncode not in (0, 64):
        raise Fail(f"the background menu capture did not start: {watch.stderr.strip()}")
    if t.driver == backends.IN_APP:
        action = next((item for item in note["actions"] if LINK in item), None)
        if not action:
            raise Fail(f"the coverage note has no accessibility action for {LINK}")
        app.in_app_step("action", "path=" + note["path"], "follow the coverage link with its accessibility action", action)
    else:
        app.click(NOTE, at=link_point(app, note), modifiers=("command",))
    if watch.returncode == 0:
        t.in_app_steps.append("the coverage menu captured at AppKit's pop-up call")

        def picked() -> list[str]:
            """Reads the result after AppKit receives the menu."""
            result = app.ax("pressed-menu", check=False, backend=backends.IN_APP)
            if result.returncode == 3:
                return []
            if result.returncode:
                raise Fail(result.stderr.strip())
            return json.loads(result.stdout)["items"]

        items = t.wait("See gaps in search coverage to build its menu and open the chosen room", picked, 8)
        if picture:
            import os, shutil
            from pathlib import Path
            destination = os.environ.get("FABRIC_ACTIVITY_E2E_DIR")
            files = list(t.root.rglob("last-menu-items.png"))
            t.check(len(files) == 1, "the isolated app drew the menu it validated")
            if destination:
                shutil.copyfile(files[0], Path(destination) / (picture + ".png"))
        return items

    # Old suite builds can only read a menu while it is on screen.
    items = open_menu_items(t, app, LINK)
    target = next((item for item in items if item["title"] == room and item.get("enabled")), None)
    if target is None:
        raise Fail(f"See gaps in search coverage offers no enabled item for {room}")
    if target.get("popup"):
        app.ax("popup-menu", "--press", room)
    else:
        app.press(f"role=AXMenuItem;exact={room}")
    return [item["title"] for item in items]


@row("H24", "See gaps in search coverage lists the rooms whose unreadable messages were skipped", unlocked=True)
def h24(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    suffix = secrets.token_hex(3)
    locked = [f"Locked plans {suffix}", f"Locked notes {suffix}"]
    peer_host = h.NioHost(t)
    try:
        peer = peer_host.peer(bob)
        for name in locked:
            room = peer_host.call(peer, "create_room", {"name": name, "invite": [alice.user_id],
                                                         "encrypted": True})["room_id"]
            alice.join(room)
            peer_host.call(peer, "sync_once", {"timeout_ms": 0})
            sent = peer_host.call(peer, "send_text", {"room": room, "body": f"Sealed record for {name}"})["event_id"]
            t.check(any(e.get("event_id") == sent and e["type"] == "m.room.encrypted" for e in alice.messages(room)),
                    f"{name} has a real Megolm message from before this Mac signed in")
    finally:
        peer_host.close()

    room = bob.create_room(f"Open plans {suffix}", invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_WINDOW_SIZE": "472x640"})
    h.ready(t, app, server, alice)
    words = f"coverage{suffix}"
    bob.send_text(room, words)
    h.open_results(t, app, words)
    h.hits(t, app, words, 30)
    h.open_results(t, app, "unmatchedgeode")
    app.wait_for("coverage advice on an empty search", 20, role="AXStaticText", label=LINK)
    app.in_app_picture("empty-partial", "coverage for a miss while two messages are waiting for keys")
    h.open_results(t, app, words)
    h.hits(t, app, words, 30)
    note = app.wait_for("the search coverage note with See gaps in search coverage", 30, role="AXStaticText", label=LINK)
    app.in_app_picture("search-coverage", "the narrow results page and its coverage link")
    t.check(len(h.labels(note)) < 200, f"the narrow coverage note reads {h.labels(note)!r}")

    items = choose_conversation(t, app, note, locked[0])
    t.check(set(locked) <= set(items), f"See gaps in search coverage lists both rooms with unreadable messages: {items}")
    # alice has one device and no recovery, so neither verifying this Mac nor a recovery key can bring the keys: the
    # menu offers neither (C-433), as the transcript's unreadable rows offer no fix.
    help_line = "They'll be searched if their keys reach this Mac."
    t.check(help_line in items, f"the menu says what happens to those messages, offering no remedy the account lacks: {items}")
    # Waiting wins (the owner's report 12 of 2026-11-22, the lead's rule of 2026-11-27): each locked room stands after
    # the waiting header and its help line, never under Still Downloading, also while its older history still arrives.
    waiting_header = "Can't Be Read Yet"
    t.check(waiting_header in items, f"the menu has the {waiting_header!r} group: {items}")
    if waiting_header in items and help_line in items:
        start = max(items.index(waiting_header), items.index(help_line))
        for name in locked:
            t.check(name in items[start + 1:], f"{name} stands after {waiting_header!r} and its help line: {items}")
    steps.wait_open(t, app, locked[0], 30)
