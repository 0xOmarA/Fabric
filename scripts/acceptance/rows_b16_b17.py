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
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

HEADER = re.compile(r"^(.+), (\d+) conversations?, (expanded|collapsed)$")  # "1 conversation" is singular
PICKER = "Emoji picker"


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


REACT = "Name:React\nTarget:0x0\nSelector:(null)"


def picker_nodes(app) -> List[Dict[str, Any]]:
    """Every element inside the open reaction picker's emoji grid (its scroll area), whatever it exposes."""
    tree = app.tree()
    picker = next((n for n in tree if n["role"] == "AXGroup" and n.get("description") == PICKER), None)
    if picker is None:
        return []
    area = next((n for n in tree if n["path"].startswith(picker["path"] + "/") and n["role"] == "AXScrollArea"), None)
    return [n for n in tree if area and n["path"].startswith(area["path"] + "/")
            and n.get("subrole") not in ("AXIncrementPage", "AXDecrementPage", "AXIncrementArrow", "AXDecrementArrow")
            and n["role"] not in ("AXScrollBar", "AXValueIndicator")]


def open_picker(t: Row, app, text: str) -> List[Dict[str, Any]]:
    """Performs the React action of bob's transcript row reading `text`, as VoiceOver offers it (Conversation ›
    Tapback… does not act when pressed through Accessibility; see the defect file); returns the elements of the
    picker's emoji grid once it shows."""
    def bobs_row() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXCell" and labels(n).startswith("bob") and text in labels(n)
                     and REACT in n["actions"]), None)

    cell = t.wait(f"bob's row “{text}” with its React action", bobs_row, 20)
    kit.act_on_message(app, f"React on bob's “{text}”", bobs_row, lambda query, _: app.ax("action", query, REACT),
                       last_seen=cell["path"])
    return t.wait("the reaction picker to show its emoji grid", lambda: picker_nodes(app), 20)


def expect(t: Row, problems: List[str], condition: bool, evidence: str) -> None:
    """A check whose failure is recorded and the row goes on, so one run shows every defect; the row fails at its
    end when any did not hold."""
    if condition:
        t.note(evidence)
    else:
        problems.append(evidence)
        t.note(f"FAILED CHECK: {evidence}")


def send_from_composer(t: Row, app, text: str) -> None:
    app.set("role=AXTextArea;label=Message", text)
    app.press("role=AXButton;exact=Send")


def star(t: Row, app, label: str) -> None:
    """Presses the conversation header's star, which reads `label` (Add to or Remove from Favourites)."""
    app.wait_for(f"the header's {label}", 20, role="AXButton", exact=label)
    app.press(f"role=AXButton;exact={label}")


def open_by_name(t: Row, app, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=30)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the conversation “{name}” to open", 20, role="AXTextArea", label="Message")


def app_log(t: Row, pid: int, words: str) -> List[str]:
    """The app's own log lines since the row started whose text matches the regular expression `words`."""
    pattern = re.compile(words, re.IGNORECASE)
    return [f"[{e.get('category')}] {e['eventMessage'][:200]}" for e in t.log(f'processID == {pid}')
            if e.get("subsystem") == kit.SUBSYSTEM and pattern.search(e["eventMessage"])]


def leaked(t: Row, secrets_: List[str]) -> List[str]:
    """The log entries of the row's app processes that hold one of the test's own texts (`kit.LeakScan`, made before
    the first launch as `t.leak_scan`: the texts are never put in a `log` predicate, and a read that does not return
    the app's own debug marker fails instead of finding nothing)."""
    return t.leak_scan.leaks(secrets_)


# MARK: B16


@row("B16", "Favourites, low priority, server notices")
def b16(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    t.leak_scan = kit.LeakScan(t)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    fav_name, low_name, far_name = f"Fav room {tag}", f"Low room {tag}", f"Far room {tag}"
    rooms = {}
    for name in (fav_name, low_name, far_name):
        rooms[name] = bob.create_room(name, invite=[alice.user_id])
        alice.join(rooms[name])
    for name in (fav_name, low_name, far_name):
        steps.wait_shows_anywhere(t, app, name, timeout=30)
    t.check(all(section_of(app, n) == "Rooms" for n in rooms), f"before any tag the three rooms sit under Rooms: "
                                                              f"{describe(app)}")

    # Add to Favourites from the conversation header's star: m.favourite with an order at the server, the room under
    # Favourites. (The Conversation menu's Pin and Move to Low Priority do not act when pressed through
    # Accessibility; see the defect file.)
    open_by_name(t, app, fav_name)
    t.note(f"the app runs as pid {app.pid}")
    star(t, app, "Add to Favourites")
    try:
        fav = t.wait(f"m.favourite on “{fav_name}” at the server",
                     lambda: tags(alice, rooms[fav_name]).get("m.favourite"), 30)
    except Fail:
        for line in app_log(t, app.pid, r"tag|command|lane|document|refus|fail")[-15:]:
            t.note(f"app log: {line}")
        raise
    order = fav.get("order")
    t.check(isinstance(order, (int, float)) and 0 <= order <= 1,
            f"the header's Add to Favourites: the server holds m.favourite on “{fav_name}” with order {order} "
            f"(inside [0, 1])")
    try:
        t.wait(f"“{fav_name}” under Favourites", lambda: section_of(app, fav_name) == "Favourites", 20)
    except Fail:
        t.note(f"the sidebar then: {describe(app)}")
        raise
    t.wait("the star to read Remove from Favourites", lambda: app.find(role="AXButton", exact="Remove from Favourites"),
           20)
    t.note(f"the sidebar shows “{fav_name}” under Favourites and the star reads Remove from Favourites: "
           f"{describe(app)}")

    # Another session moves the open room to low priority: the app follows; the star then swaps the tags.
    open_by_name(t, app, low_name)
    put_tag(alice, rooms[low_name], "m.lowpriority", {})
    t.wait("“Low priority” to list one conversation, set by another session",
           lambda: section_count(app, "Low priority") == 1 and section_of(app, low_name) in (None, "Low priority"), 20)
    t.note(f"another session's m.lowpriority on “{low_name}” moved it into the collapsed Low priority: "
           f"{describe(app)}")
    star(t, app, "Add to Favourites")
    t.wait(f"“{low_name}” to swap m.lowpriority for m.favourite at the server",
           lambda: set(tags(alice, rooms[low_name])) == {"m.favourite"}, 20)
    t.wait(f"“{low_name}” under Favourites", lambda: section_of(app, low_name) == "Favourites", 20)
    t.note("Add to Favourites on the low-priority room: the server holds only m.favourite (the app removed "
           "m.lowpriority), and the sidebar shows it under Favourites")
    star(t, app, "Remove from Favourites")
    t.wait(f"“{low_name}” without tags at the server", lambda: not tags(alice, rooms[low_name]), 20)
    t.wait(f"“{low_name}” back under Rooms", lambda: section_of(app, low_name) == "Rooms", 20)
    t.note("Remove from Favourites: the server holds no tag on it and the sidebar shows it under Rooms again")

    # Another session tags a room the app does not show: the app follows, in the tag's order.
    put_tag(alice, rooms[far_name], "m.favourite", {"order": 0.9})
    t.wait(f"“{far_name}”, tagged m.favourite by another session, under Favourites",
           lambda: section_of(app, far_name) == "Favourites", 20)
    favs = next(rows for title, _, _, rows in sidebar(app) if title == "Favourites")
    names = [label.split(",")[0] for label in favs]
    t.check(fav_name in names and names.index(fav_name) < names.index(far_name),
            f"another session's m.favourite (order 0.9) put “{far_name}” under Favourites after “{fav_name}” "
            f"(order {order}): {names}")
    delete_tag(alice, rooms[far_name], "m.favourite")
    put_tag(alice, rooms[far_name], "m.lowpriority", {})
    t.wait(f"“{far_name}”, moved to m.lowpriority by another session, out of Favourites into Low priority",
           lambda: section_of(app, far_name) in (None, "Low priority") and section_count(app, "Low priority") == 1, 20)
    t.note(f"another session swapped m.favourite for m.lowpriority on “{far_name}”: the sidebar follows "
           f"({describe(app)})")
    t.note("not driven from the app: Move to Low Priority, offered only in the Conversation menu and the header's "
           "More menu, neither of which acts or opens through Accessibility (defect file)")

    # The server notices room. Tuwunel sends no notices, so bob plays the server: he makes a room only he may post
    # in, invites alice, and her own session tags it m.server_notice (`server_notices.md`: the tag identifies it).
    notice_name = f"Server notices {tag}"
    notices = bob.call("POST", "/_matrix/client/v3/createRoom", {
        "name": notice_name, "preset": "private_chat", "invite": [alice.user_id],
        "power_level_content_override": {"events_default": 50}})["room_id"]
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
    took = steps.wait_shows_anywhere(t, app, real, timeout=30)
    card = [text for text in app.texts() if text.startswith("Message from")]
    t.check(bool(card), f"the pinned notice in the tagged room shows as the window's notice card "
                        f"({card[:1]}, body “{real}”, {took:.1f} s after the pin)")
    shown = steps.texts_with(app, real)
    t.check(not any(fake in text or "more notice" in text for text in shown),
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
    t.wait(f"“{notice_name}” to open", lambda: any(n["role"] == "AXCell" and labels(n).startswith("bob") and real in labels(n)
                            for n in app.tree()), 20)
    level = bob.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(notices)}/state/m.room.power_levels")
    t.note(f"the room's power levels at the server: events_default {level.get('events_default')}, alice "
           f"{level.get('users', {}).get(alice.user_id, level.get('users_default', 0))}")
    box = app.find(role="AXTextArea", label="Message")
    leaks = leaked(t, [real, fake])
    if leaks:
        raise Fail(f"the app wrote the notices' text into the unified log: {leaks}")
    t.check(box is None or not box.get("enabled", True),
            f"the server notices room, where the power levels let only the server post, offers alice no message box "
            f"(found: {'an enabled message box' if box else 'none'})")


# MARK: B17


def shows_within(t: Row, what: str, shown: Callable[[], bool], seconds: float) -> Optional[bool]:
    """True when `shown` holds within `seconds`; None when it does not, so a wait around the try can make another
    (`t.wait` raises Fail at its own deadline, which inside another wait's step ends that wait at the first try)."""
    try:
        return t.wait(what, lambda: shown() or None, seconds)
    except Fail:
        return None


@row("B17", "Stickers, image packs, recent emoji")
def b17(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    t.leak_scan = kit.LeakScan(t)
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
                       lambda: next((labels(n) for n in app.tree() if n["role"] == "AXCell" and "Sticker" in labels(n)
                                     and "bob" in labels(n)), None), 20)
    t.note(f"bob's m.sticker {sticker[:12]}… shows as a transcript row read as “{row_label}”")
    cache = t.root

    def fetched() -> List[bytes]:
        """The complete image files the media cache holds since the send (a partial download is a hidden file)."""
        found = []
        for file in cache.rglob("*"):
            if file.parent.name != "media" or file.name.startswith("."):
                continue
            try:
                if file.stat().st_mtime < sent - 1:
                    continue
                data = file.read_bytes()
            except OSError:
                continue
            if data.startswith(b"\x89PNG") or data.startswith(b"\xff\xd8") or data[8:12] == b"WEBP":
                found.append(data)
        return found

    files = t.wait("the sticker's image in the app's media cache", fetched, 20)
    same = any(data == image for data in files)
    t.check(bool(files), f"the app fetched the sticker's image for drawing: {len(files)} image file(s) in its media "
                         f"cache since the send ({'the uploaded bytes' if same else 'a server thumbnail'})")

    # Recent emoji through a message: the spec counts emoji sent in messages as uses (`recent_emoji.md`), and the
    # reaction picker cannot be driven (its emoji have no accessibility; see below and the defect file).
    first = f"fox for you {secrets.token_hex(3)} 🦊"
    send_from_composer(t, app, first)
    t.wait("alice's 🦊 message at the server", lambda: [m for m in bob.texts(room) if m["body"] == first], 20)
    recents = t.wait("🦊 first in alice's m.recent_emoji at the server",
                     lambda: (lambda r: r if r and r[0].get("emoji") == "🦊" else None)(recent_emoji(alice)), 20)
    t.check(recents[0].get("total", 0) >= 1, f"a message with 🦊 sent from the composer put it first in the account's "
                                              f"m.recent_emoji, where every session reads it: {recents[:3]}")

    # Another session writes the document; the app's next use merges onto it and keeps what it does not understand.
    unknown = {"emoji": "x-fabric-acceptance-unknown", "total": 5}
    put_account_data(alice, "m.recent_emoji", {"recent_emoji": [{"emoji": "🐙", "total": 2}, recents[0], unknown]})
    second = f"crab for you {secrets.token_hex(3)} 🦀"
    send_from_composer(t, app, second)
    t.wait("alice's 🦀 message at the server", lambda: [m for m in bob.texts(room) if m["body"] == second], 20)
    after = t.wait("🦀 first in m.recent_emoji",
                   lambda: (lambda r: r if r and r[0].get("emoji") == "🦀" else None)(recent_emoji(alice)), 20)
    expected = [{"emoji": "🦀", "total": 1}, {"emoji": "🐙", "total": 2}, recents[0], unknown]
    problems: List[str] = []
    expect(t, problems, after == expected,
           f"after another session wrote [🐙 2, 🦊 {recents[0].get('total')}, an entry Fabric cannot show], the "
           f"app's one 🦀 use moved 🦀 to the front at 1 and changed nothing else (`recent_emoji.md`; the unknown "
           f"entry MUST be preserved): the server holds {after}, expected {expected}")

    leaks = leaked(t, [sticker_body, first, second])
    t.check(not leaks, "no message or sticker text of this row in the app's unified log" if not leaks
            else f"the app wrote message text into the unified log: {leaks}")
    # Sending a sticker: bob defines a pack in the room; the composer's + carries the Add menu, read and picked in the
    # app without showing it; the picker's stickers are buttons named by their body, pressed through Accessibility.
    pack_body = f"party wave {secrets.token_hex(3)}"
    path = f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.image_pack/party"
    bob.call("PUT", path, {"pack": {"display_name": "Party", "usage": ["sticker"]},
                           "images": {"wave": {"url": url, "body": pack_body,
                                               "info": {"w": 64, "h": 64, "mimetype": "image/png"}}}})
    plus = "role=AXButton;exact=Add"
    items = t.wait("Stickers in the composer's Add menu", lambda: (lambda found: found if "Stickers" in found else None)(
        [i["title"] for i in app.in_app_menu_items(plus, "the composer's Add menu")
         if i.get("title") and not i.get("hidden") and i.get("enabled", True)]), 20)
    t.note(f"the composer's Add menu offers {items}")
    before = [e for e in bob.messages(room) if e.get("sender") == alice.user_id and e.get("type") == "m.sticker"]

    def opened() -> Optional[bool]:
        # One try: open the picker and give it 5 s to show the pack's sticker; a try that sees none answers None, so the
        # wait around it opens the picker again (the pack is a state event bob just sent, which reaches the copy with
        # its next sync). The gate's run of 2026-11-18 08:21 failed here at the first try's 5 s: its own wait raised.
        app.in_app_menu(plus, "Stickers", "the composer's Add menu")
        return shows_within(t, "the sticker picker's sticker", lambda: any(
            n["role"] == "AXButton" and labels(n) == pack_body for n in app.tree()), 5)

    t.wait("the sticker picker with bob's pack", opened, 30)
    opened_only = [e for e in bob.messages(room) if e.get("sender") == alice.user_id and e.get("type") == "m.sticker"]
    t.check(opened_only == before, "opening the sticker picker sent nothing")
    app.press(f"role=AXButton;exact={pack_body}")
    sticker_sent = t.wait("alice's m.sticker at the server", lambda: next(
        (e for e in bob.messages(room) if e.get("sender") == alice.user_id and e.get("type") == "m.sticker"), None), 20)
    content = sticker_sent.get("content", {})
    t.check(content.get("body") == pack_body and content.get("url") == url
            and content.get("info", {}).get("mimetype") == "image/png",
            f"pressing the sticker sent one m.sticker with the pack image's body, url and info: {content}")
    # Choosing a pack: bob defines a second pack; the picker opens again (on Recents, which now holds the sticker just
    # sent), the second pack's tab, a button named by the pack's name, is pressed, and its sticker is sent.
    work_body = f"work thumbs {secrets.token_hex(3)}"
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.image_pack/work",
             {"pack": {"display_name": "Work", "usage": ["sticker"]},
              "images": {"thumbs": {"url": url, "body": work_body, "info": {"w": 64, "h": 64, "mimetype": "image/png"}}}})

    def opened_with_work() -> Optional[bool]:
        app.in_app_menu(plus, "Stickers", "the composer's Add menu")
        return shows_within(t, "the second pack's tab", lambda: any(
            n["role"] == "AXButton" and labels(n) == "Work" for n in app.tree()), 5)

    t.wait("the sticker picker with bob's second pack", opened_with_work, 30)
    app.press("role=AXButton;exact=Work")
    t.wait("the second pack's sticker", lambda: any(n["role"] == "AXButton" and labels(n) == work_body for n in app.tree()) or None, 10)
    app.press(f"role=AXButton;exact={work_body}")
    second = t.wait("alice's sticker from the second pack at the server", lambda: next(
        (e for e in bob.messages(room) if e.get("sender") == alice.user_id and e.get("type") == "m.sticker"
         and e.get("content", {}).get("body") == work_body), None), 20)
    t.check(second.get("content", {}).get("url") == url,
            f"choosing the second pack's tab and pressing its sticker sent that pack's sticker: {second.get('content')}")
    sticker_leaks = leaked(t, app.pid, [pack_body, work_body])
    t.check(not sticker_leaks, "the sent sticker's body is not in the app's unified log" if not sticker_leaks
            else f"the app wrote the sticker's body into the unified log: {sticker_leaks}")

    # The picker offers the recent ones first: open it from bob's row and read its emoji.
    anchor = f"react to me {secrets.token_hex(3)}"
    bob.send_text(room, anchor)
    steps.wait_transcript_shows(t, app, name, anchor, timeout=20)
    grid = open_picker(t, app, anchor)
    named = [labels(n) for n in grid if n["role"] == "AXButton" and labels(n) and "AXPress" in n["actions"]]
    expect(t, problems, bool(named), f"the reaction picker opened from the row's React action exposes its emoji to Accessibility "
                         f"({len(named)} of {len(grid)} grid elements are named buttons); so it can offer the recent "
                         f"ones first to VoiceOver and to this row")
    if named:
        expect(t, problems, named[:1] == ["crab"] and "octopus" in named[:3],
               f"the picker offers the account's recent emoji first: {', '.join(named[:4])}")
    if problems:
        raise Fail(f"{len(problems)} check(s) failed: " + " | ".join(problems))

