"""B16 favourites, low priority and the server notices room; B17 stickers, image packs and recent emoji."""

from __future__ import annotations

import json
import re
import secrets
import struct
import time
import urllib.request
import uuid
import zlib
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import matrix
import steps
from kit import Fail, Row, row

HEADER = re.compile(r"^(.+), (\d+) conversations, (expanded|collapsed)$")
PICKER = "Emoji picker"
PICKER_SECTIONS = {"Frequently used", "Smileys & people", "Nature", "Food & drink", "Activity", "Travel & places",
                   "Objects", "Symbols", "Flags", "Search results"}


# MARK: The server's side


def tags(user: matrix.User, room: str) -> Dict[str, Any]:
    path = f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}/tags"
    return user.call("GET", path).get("tags", {})


def put_tag(user: matrix.User, room: str, tag: str, content: Dict[str, Any]) -> None:
    path = f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}/tags/{matrix.quote(tag)}"
    user.call("PUT", path, content)


def delete_tag(user: matrix.User, room: str, tag: str) -> None:
    path = f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/rooms/{matrix.quote(room)}/tags/{matrix.quote(tag)}"
    user.call("DELETE", path)


def account_data(user: matrix.User, kind: str) -> Optional[Dict[str, Any]]:
    try:
        return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/{kind}")
    except matrix.MatrixError as error:
        if error.status == 404:
            return None
        raise


def put_account_data(user: matrix.User, kind: str, content: Dict[str, Any]) -> None:
    user.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/{kind}", content)


def send_event(user: matrix.User, room: str, kind: str, content: Dict[str, Any]) -> str:
    path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}"
    return user.call("PUT", path, content)["event_id"]


def pin(user: matrix.User, room: str, events: List[str]) -> None:
    user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.pinned_events", {"pinned": events})


def upload(user: matrix.User, data: bytes, name: str, mime: str) -> str:
    """Uploads `data` to the server's media repository; returns its mxc URI."""
    request = urllib.request.Request(f"{user.base}/_matrix/media/v3/upload?filename={matrix.quote(name)}", data=data,
                                     method="POST")
    request.add_header("Content-Type", mime)
    request.add_header("Authorization", "Bearer " + user.token)
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read().decode())["content_uri"]


def png(width: int, height: int, rgb: Tuple[int, int, int]) -> bytes:
    """A plain RGB PNG of one colour, built without an imaging library."""
    def chunk(kind: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def reactions(user: matrix.User, room: str, sender: str, target: str) -> List[str]:
    """The keys of the reactions `sender` holds on `target` that the server still has unredacted."""
    keys = []
    for event in user.messages(room, 100):
        relation = event.get("content", {}).get("m.relates_to", {})
        if (event.get("type") == "m.reaction" and event.get("sender") == sender and relation.get("event_id") == target
                and relation.get("rel_type") == "m.annotation"):
            keys.append(relation.get("key"))
    return keys


def recent_emoji(user: matrix.User) -> List[Dict[str, Any]]:
    return (account_data(user, "m.recent_emoji") or {}).get("recent_emoji", [])


# MARK: The window's side


BIDI = dict.fromkeys(map(ord, "⁦⁧⁨⁩‎‏"))


def labels(node: Dict[str, Any]) -> str:
    """The node's description or title without the direction isolates the app wraps names in."""
    return (node.get("description") or node.get("title") or "").translate(BIDI)


def sidebar(app) -> List[Tuple[str, int, str, List[str]]]:
    """The room list as the window exposes it, in its order: (section, count, expanded or collapsed, row labels)."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] in ("AXTable", "AXOutline") and n.get("description") == "Rooms"), None)
    if table is None:
        return []
    sections: List[Tuple[str, int, str, List[str]]] = []
    seen = set()
    for node in tree:
        if not node["path"].startswith(table["path"] + "/"):
            continue
        text = labels(node)
        header = HEADER.match(text)
        if header:
            sections.append((header.group(1), int(header.group(2)), header.group(3), []))
        elif sections and text and node["role"] in ("AXRow", "AXCell") and text not in seen:
            seen.add(text)
            sections[-1][3].append(text)
    return sections


def section_of(app, name: str) -> Optional[str]:
    for section, _, _, rows in sidebar(app):
        if any(label.startswith(name) for label in rows):
            return section
    return None


def section_count(app, section: str) -> Optional[int]:
    return next((count for title, count, _, _ in sidebar(app) if title == section), None)


def describe(app) -> str:
    return "; ".join(f"{title} ({count}, {state}): {', '.join(r.split(',')[0] for r in rows) or '-'}"
                     for title, count, state, rows in sidebar(app))


def picker_cells(app) -> List[str]:
    """The emoji the open reaction picker offers, in its order (Frequently used first), by name."""
    tree = app.tree()
    picker = next((n for n in tree if n["role"] == "AXGroup" and n.get("description") == PICKER), None)
    if picker is None:
        return []
    return [labels(n) for n in tree if n["path"].startswith(picker["path"] + "/") and n["role"] == "AXButton"
            and labels(n) and labels(n) not in PICKER_SECTIONS]


def open_picker(t: Row, app) -> List[str]:
    """Conversation › Tapback… on the newest message; returns the picker's emoji once it shows."""
    app.menu("Conversation/Tapback…")
    return t.wait("the reaction picker to show its emoji", lambda: picker_cells(app), 20)


def open_by_name(t: Row, app, name: str) -> None:
    steps.wait_shows(t, app, name, timeout=30)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the conversation “{name}” to open", 20, role="AXTextArea", label="Message")


def leaked(t: Row, pid: int, secrets_: List[str]) -> List[str]:
    """The test's own texts that the app's process wrote into the unified log."""
    found = []
    for text in secrets_:
        if t.log(f'processID == {pid} AND eventMessage CONTAINS "{text}"'):
            found.append(text)
    return found


# MARK: B16


@row("B16", "Favourites, low priority, server notices", unlocked=True)
def b16(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    fav_name, low_name, far_name = f"Fav room {tag}", f"Low room {tag}", f"Far room {tag}"
    rooms = {}
    for name in (fav_name, low_name, far_name):
        rooms[name] = bob.create_room(name, invite=[alice.user_id])
        alice.join(rooms[name])
    for name in (fav_name, low_name, far_name):
        steps.wait_shows(t, app, name, timeout=30)
    t.check(all(section_of(app, n) == "Rooms" for n in rooms), f"before any tag the three rooms sit under Rooms: "
                                                              f"{describe(app)}")

    # Pin from the app's menu: m.favourite with an order at the server, the room under Favourites.
    open_by_name(t, app, fav_name)
    app.menu("Conversation/Pin")
    fav = t.wait(f"m.favourite on “{fav_name}” at the server", lambda: tags(alice, rooms[fav_name]).get("m.favourite"),
                 20)
    order = fav.get("order")
    t.check(isinstance(order, (int, float)) and 0 <= order <= 1,
            f"Conversation › Pin: the server holds m.favourite on “{fav_name}” with order {order} (inside [0, 1])")
    t.wait(f"“{fav_name}” under Favourites", lambda: section_of(app, fav_name) == "Favourites", 20)
    t.note(f"the sidebar shows “{fav_name}” under Favourites: {describe(app)}")

    # Move to Low Priority from the app's menu: m.lowpriority at the server, the room in the collapsed Low priority.
    open_by_name(t, app, low_name)
    app.menu("Conversation/Move to Low Priority")
    t.wait(f"m.lowpriority on “{low_name}” at the server", lambda: "m.lowpriority" in tags(alice, rooms[low_name]), 20)
    t.check("m.favourite" not in tags(alice, rooms[low_name]), f"Conversation › Move to Low Priority: the server holds "
                                                               f"m.lowpriority and no m.favourite on “{low_name}”")
    t.wait("“Low priority” to list one conversation", lambda: section_count(app, "Low priority") == 1, 20)
    t.check(section_of(app, low_name) in (None, "Low priority"),
            f"the sidebar moved “{low_name}” out of Rooms into Low priority: {describe(app)}")

    # Pin the low-priority room: Pin takes it out of Low Priority (the server loses m.lowpriority).
    app.menu("Conversation/Pin")
    t.wait(f"“{low_name}” to swap m.lowpriority for m.favourite at the server",
           lambda: set(tags(alice, rooms[low_name])) == {"m.favourite"}, 20)
    t.wait(f"“{low_name}” under Favourites", lambda: section_of(app, low_name) == "Favourites", 20)
    t.note(f"Pin on the low-priority room: the server holds only m.favourite, the sidebar shows it under Favourites")
    app.menu("Conversation/Unpin")
    t.wait(f"“{low_name}” without tags at the server", lambda: not tags(alice, rooms[low_name]), 20)
    t.wait(f"“{low_name}” back under Rooms", lambda: section_of(app, low_name) == "Rooms", 20)
    t.note("Unpin: the server holds no tag on it and the sidebar shows it under Rooms again")

    # Another session of alice tags a room: the app follows.
    put_tag(alice, rooms[far_name], "m.favourite", {"order": 0.9})
    t.wait(f"“{far_name}”, tagged m.favourite by another session, under Favourites",
           lambda: section_of(app, far_name) == "Favourites", 20)
    favs = next(rows for title, _, _, rows in sidebar(app) if title == "Favourites")
    names = [label.split(",")[0] for label in favs]
    t.check(names.index(fav_name) < names.index(far_name),
            f"another session's m.favourite (order 0.9) put “{far_name}” under Favourites after “{fav_name}” "
            f"(order {order}): {names}")
    delete_tag(alice, rooms[far_name], "m.favourite")
    put_tag(alice, rooms[far_name], "m.lowpriority", {})
    t.wait(f"“{far_name}”, moved to m.lowpriority by another session, out of Favourites into Low priority",
           lambda: section_of(app, far_name) in (None, "Low priority") and section_count(app, "Low priority") == 1, 20)
    t.note(f"another session swapped m.favourite for m.lowpriority on “{far_name}”: the sidebar follows "
           f"({describe(app)})")

    # The server notices room. Tuwunel sends no notices, so bob plays the server: he makes a room only he may post
    # in, invites alice, and her own session tags it m.server_notice (`server_notices.md`: the tag identifies it).
    notice_name = f"Server notices {tag}"
    notices = bob.call("POST", "/_matrix/client/v3/createRoom", {
        "name": notice_name, "preset": "private_chat", "invite": [alice.user_id],
        "power_level_content_override": {"events_default": 50, "users": {bob.user_id: 100}}})["room_id"]
    alice.join(notices)
    put_tag(alice, notices, "m.server_notice", {})
    fake = f"untagged notice {secrets.token_hex(3)}"
    fake_event = send_event(bob, rooms[fav_name], "m.room.message",
                            {"msgtype": "m.server_notice", "body": fake, "server_notice_type": "m.server_notice.custom"})
    pin(bob, rooms[fav_name], [fake_event])
    real = f"account notice {secrets.token_hex(3)}"
    real_event = send_event(bob, notices, "m.room.message",
                            {"msgtype": "m.server_notice", "body": real, "server_notice_type": "m.server_notice.custom"})
    pin(bob, notices, [real_event])
    took = steps.wait_shows(t, app, real, timeout=30)
    card = [text for text in app.texts() if text.startswith("Message from")]
    t.check(bool(card), f"the pinned notice in the tagged room shows as the window's notice card "
                        f"({card[:1]}, body “{real}”, {took:.1f} s after the pin)")
    t.check(not steps.shows(app, fake) and not any("more notice" in text for text in app.texts()),
            f"the same pinned m.server_notice in a room without the tag (“{fav_name}”) shows nowhere, as "
            f"`server_notices.md` requires, and the card counts no second notice")
    t.wait(f"“{notice_name}” in the sidebar", lambda: section_of(app, notice_name) is not None, 20)
    direct = account_data(alice, "m.direct") or {}
    place = section_of(app, notice_name)
    t.check(place == "Direct messages" and not any(notices in v for v in direct.values()),
            f"the tagged room, a group room the server's m.direct does not list, sits under {place}, where Fabric "
            f"puts the server notices room")
    t.note("not checkable from outside: the seal badge on its avatar is drawn and has no accessibility text")
    t.note("leaving it stays offered: `server_notices.md` says servers should not prevent leaving after joining; "
           "declining its invitation is refused only by a server that runs notices, which tuwunel does not")

    # Its message box: only bob may post there (events_default 50, alice at 0).
    app.select(f"role=AXCell;label={notice_name}")
    t.wait(f"“{notice_name}” to open", lambda: any(n["role"] == "AXRow" and labels(n).startswith("bob") and real in labels(n)
                            for n in app.tree()), 20)
    level = bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(notices)}/state/m.room.power_levels")
    t.note(f"the room's power levels at the server: events_default {level.get('events_default')}, alice "
           f"{level.get('users', {}).get(alice.user_id, level.get('users_default', 0))}")
    box = app.find(role="AXTextArea", label="Message")
    leaks = leaked(t, app.pid, [real, fake])
    if leaks:
        raise Fail(f"the app wrote the notices' text into the unified log: {leaks}")
    t.check(box is None or not box.get("enabled", True),
            f"the server notices room, where the power levels let only the server post, offers alice no message box "
            f"(found: {'an enabled message box' if box else 'none'})")


# MARK: B17


@row("B17", "Stickers, image packs, recent emoji", unlocked=True)
def b17(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Emoji room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)

    # A received sticker: bob uploads an image and sends m.sticker over the server's API.
    image = png(64, 64, (0x2E, 0x8B, 0x57))
    url = upload(bob, image, "sticker.png", "image/png")
    sticker_body = f"sticker {secrets.token_hex(3)}"
    sent = time.time()
    sticker = send_event(bob, room, "m.sticker", {"body": sticker_body, "url": url,
                                                  "info": {"w": 64, "h": 64, "mimetype": "image/png",
                                                           "size": len(image)}})
    row_label = t.wait("the sticker's row in the transcript",
                       lambda: next((labels(n) for n in app.tree() if n["role"] == "AXRow" and "Sticker" in labels(n)
                                     and "bob" in labels(n)), None), 20)
    t.note(f"bob's m.sticker {sticker[:12]}… shows as a transcript row read as “{row_label}”")
    cache = t.root

    def fetched() -> List[Path]:
        found = []
        for file in cache.rglob("*"):
            if file.is_file() and "/media/" in str(file) and "/tmp/" not in str(file) and file.stat().st_mtime >= sent - 1:
                head = file.read_bytes()[:12]
                if head.startswith(b"\x89PNG") or head.startswith(b"\xff\xd8") or head[8:12] == b"WEBP":
                    found.append(file)
        return found

    files = t.wait("the sticker's image in the app's media cache", fetched, 20)
    same = any(f.read_bytes() == image for f in files)
    t.check(bool(files), f"the app fetched the sticker's image for drawing: {len(files)} image file(s) in its media "
                         f"cache since the send ({'the uploaded bytes' if same else 'a server thumbnail'})")

    # Recent emoji: react from the picker, the account data follows, the picker offers it first.
    anchor = f"react to me {secrets.token_hex(3)}"
    target = bob.send_text(room, anchor)
    steps.wait_shows(t, app, anchor, timeout=20)
    before = open_picker(t, app)
    t.note(f"the picker first offered: {', '.join(before[:3])} ({len(before)} emoji in all)")
    app.press("role=AXButton;exact=fox face")
    t.wait("alice's 🦊 reaction on bob's message at the server",
           lambda: "🦊" in reactions(bob, room, alice.user_id, target), 20)
    recents = t.wait("🦊 first in alice's m.recent_emoji at the server",
                     lambda: (lambda r: r if r and r[0].get("emoji") == "🦊" else None)(recent_emoji(alice)), 20)
    t.check(recents[0].get("total", 0) >= 1, f"the reaction reached the server and the account data: m.recent_emoji "
                                              f"starts {recents[:3]}")
    t.wait("the picker to offer 🦊 first", lambda: open_picker(t, app)[:1] == ["fox face"], 30)
    t.note(f"opened again, the picker offers first: {', '.join(picker_cells(app)[:3])}")

    # Survives a relaunch.
    app.quit(timeout=60)
    app = t.launch(agent=False)
    open_by_name(t, app, name)
    steps.wait_shows(t, app, anchor, timeout=20)
    t.wait("the relaunched app's picker to offer 🦊 first", lambda: open_picker(t, app)[:1] == ["fox face"], 30)
    t.note(f"after a relaunch the picker still offers first: {', '.join(picker_cells(app)[:3])}")

    # Another session writes the document: the app follows, and keeps what it does not understand.
    unknown = {"emoji": "x-fabric-acceptance-unknown", "total": 5}
    put_account_data(alice, "m.recent_emoji", {"recent_emoji": [{"emoji": "🐙", "total": 2}, recents[0], unknown]})
    t.wait("the picker to follow another session's 🐙 first", lambda: open_picker(t, app)[:1] == ["octopus"], 30)
    shown = picker_cells(app)
    t.check("x-fabric-acceptance-unknown" not in shown,
            f"another session put 🐙 first: the picker offers {', '.join(shown[:3])} and hides the unknown entry")
    app.press("role=AXButton;exact=crab")
    t.wait("alice's 🦀 reaction at the server", lambda: "🦀" in reactions(bob, room, alice.user_id, target), 20)
    after = t.wait("🦀 first in m.recent_emoji",
                   lambda: (lambda r: r if r and r[0].get("emoji") == "🦀" else None)(recent_emoji(alice)), 20)
    kept = [e.get("emoji") for e in after]
    t.check("🐙" in kept and "🦊" in kept and unknown in after,
            f"the app's next reaction put 🦀 first and kept the other session's entries, the unknown one untouched "
            f"(`recent_emoji.md`: clients MUST preserve them): {after}")

    leaks = leaked(t, app.pid, [sticker_body, anchor])
    t.check(not leaks, "no message or sticker text of this row in the app's unified log" if not leaks
            else f"the app wrote message text into the unified log: {leaks}")
    t.note("not automated yet: sending a sticker and choosing from image packs, which the app offers no control for "
           "(see the defect file)")
