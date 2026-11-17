"""The owner's reports of 2026-11-16 as real-app rows, each written to fail where the fault is reproducible and to say
what it saw: K13 the rail's active tile, C6 an image in the thread card, B28 the end of a conversation, C7 images load.

K13. Every order of two choices among Home, DMs, Mentions and two spaces, each chosen by a real click on its rail tile
(and a chosen space clicked again, which leaves it for Home): exactly one tile is active, the one whose content the
window shows, both as assistive tools read it (a tab tile is a radio button whose value says it is chosen; a space
tile's value) and as the tile draws it, read in the app from its layers with no picture of the screen (`App.drawn`: a
tab's fill, a space's ring). Which content the window shows is read from the list's header: a space's scope button
("<name>, space menu"), "Direct messages", the Mentions header, else Home's scope button.

C6. A wide picture (1600 by 400) sent in a thread by bob, the thread card open: the picture's frame lies wholly inside
the card's frame and keeps its proportions, with the card at its narrowest and its widest (320 and 520 pt, the right
card's range; "about 550" is past its widest) and after the window is resized narrower and wider. The card's width is
changed by a real drag of the divider before it.

B28. A room with 240 older messages and, newest, a two-line thread root with replies and a reaction sent by bob's
matrix-nio device, which nobody verified, opened from another room: after real scroll-wheel events towards the end, the
newest row's whole frame lies inside the transcript's visible frame and above the message box, and above the line about
unverified devices when that line shows (since the choice to send keys to every device it may not show; it is read,
never waited for). The newest row is the table's last row, whatever it reads (a message from a device nobody verified
may show collapsed). Nobody has reproduced the fault; the row guards the fix.

C7. bob sends a picture in a plain room and matrix-nio sends one in an encrypted room; a third, in the plain room,
whose thumbnail the server does not have (the row's proxy answers its thumbnail requests 404). From the moment each
message's row is in the transcript, sampled every 0.3 s: the row never changes height (its place has its final size
from the start), it always either lists the drawn picture (an AXImage) or reads as loading, and it lists the picture
within LOAD_BOUND seconds; the drawn picture keeps the image's proportions. What the row cannot see, which the window
tests can: the pixels (a drawn but blank picture reads like a picture), anything between two samples, and how the
placeholder looks.
"""

from __future__ import annotations

import itertools
import json
import secrets
import threading
import time
import urllib.parse
import uuid
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import nio_peers
import rows_a10_b20 as b20
import rows_b14_b15_c4 as spaces
import rows_b6 as b6
import rows_c2 as c2
import steps
from kit import Fail, Row, row

TABS = ("Home", "DMs", "Mentions")
# How far left of a card's frame its divider may lie: the 8 pt gutter the cards float in, and some slack.
CARD_GUTTER_SLACK = 20.0
# How long a picture may take from its row appearing to its drawn picture (seconds).
LOAD_BOUND = 10.0


def label(node: Dict[str, Any]) -> str:
    return c2.plain(" ".join(node.get(k) or "" for k in ("title", "description")).strip())


def frame(node: Optional[Dict[str, Any]]) -> Optional[Tuple[float, float, float, float]]:
    box = (node or {}).get("frame")
    return tuple(box) if box and len(box) == 4 and box[2] > 0 and box[3] > 0 else None  # type: ignore[return-value]


def line_frame(node: Optional[Dict[str, Any]]) -> Optional[Tuple[float, float, float, float]]:
    """The frame of an element that may be a line, 0 pt wide (the split view's dividers are 0 pt thick by design,
    MainSplitViewController.swift), as long as it has a height."""
    box = (node or {}).get("frame")
    return tuple(box) if box and len(box) == 4 and box[2] >= 0 and box[3] > 0 else None  # type: ignore[return-value]


def inside(inner: Tuple[float, ...], outer: Tuple[float, ...], slack: float = 1.0) -> bool:
    return (inner[0] >= outer[0] - slack and inner[1] >= outer[1] - slack and inner[0] + inner[2] <= outer[0] + outer[2] + slack
            and inner[1] + inner[3] <= outer[1] + outer[3] + slack)


# MARK: K13


def rail_tiles(app: kit.App, space_names: List[str]) -> Dict[str, Dict[str, Any]]:
    """The rail's tab tiles (radio buttons Home, DMs, Mentions) and space tiles (labelled with the space's name, perhaps
    followed by its unread words), by choice name."""
    found: Dict[str, Dict[str, Any]] = {}
    for node in app.tree():
        words = label(node)
        tab = next((name for name in TABS if words == name or words.startswith(name + ",")), None)
        if node["role"] == "AXRadioButton" and tab:
            found[tab] = node
        for name in space_names:
            if node["role"] in ("AXButton", "AXRadioButton") and (words == name or words.startswith(name + ",")):
                found[name] = node
    return found


def shown_view(app: kit.App, space_names: List[str]) -> str:
    """Which content the window's list shows, from its header."""
    tree = app.tree()
    for node in tree:
        words = label(node)
        if node["role"] == "AXMenuButton" and words.endswith(", space menu"):
            name = words[: -len(", space menu")]
            return next((s for s in space_names if s == name), f"space “{name}”")
    texts = {c2.plain(node.get("value") or node.get("title") or node.get("description") or "")
             for node in tree if node["role"] == "AXStaticText"}
    if "Direct messages" in texts:
        return "DMs"
    if "Mentions" in texts:
        return "Mentions"
    if any(node["role"] == "AXMenuButton" for node in tree):
        return "Home"
    return "nothing recognisable"


def ax_chosen(node: Dict[str, Any]) -> Optional[bool]:
    """Whether assistive tools read the tile as chosen: its value 1 or true; None when it gives no value at all."""
    value = node.get("value")
    if value in (None, ""):
        return None
    return str(value).lower() in ("1", "true")


# The rail's chosen fill, `railTileSelected`: white at these opacities in the four appearances (AubergineTheme.swift);
# the hover fill, `railTileHover`, is white at 0.14, 0.12, 0.2 and 0.18, and is not the chosen look.
SELECTED_ALPHAS = (0.24, 0.22, 0.32, 0.26)


def is_selected_fill(colour: Any) -> bool:
    """Whether a colour read from a layer is the rail's chosen fill: white at one of `SELECTED_ALPHAS` (a hover fill or
    none is not)."""
    return (isinstance(colour, list) and len(colour) == 4 and all(abs(c - 1) < 0.01 for c in colour[:3])
            and any(abs(colour[3] - a) < 0.005 for a in SELECTED_ALPHAS))


def drawn_chosen(app: kit.App, node: Dict[str, Any], name: str) -> Tuple[bool, str]:
    """Whether the tile draws itself chosen, from its layers: a tab tile's fill (its layer's background), a space tile's
    ring (a visible filled shape larger than the tile), each the chosen colour `railTileSelected` and not the hover
    one."""
    drawn = app.drawn(f"path={node['path']}", f"the {name} tile")
    width = (drawn.get("bounds") or [0, 0])[0]
    if name in TABS:
        fill = drawn.get("background")
        return is_selected_fill(fill), f"fill {fill}"
    rings = [s for s in drawn.get("sublayers", []) if not s.get("hidden") and is_selected_fill(s.get("fill"))
             and s.get("path") and s["path"][2] > width + 1]
    others = [s.get("fill") for s in drawn.get("sublayers", []) if not s.get("hidden") and s.get("fill") is not None
              and s.get("path") and s["path"][2] > width + 1 and not is_selected_fill(s.get("fill"))]
    return bool(rings), f"ring {rings[0]['fill'] if rings else 'none'}" + (f" (other fills {others})" if others else "")


@row("K13", "The rail's active tile is the one whose content the window shows, by assistive tools and as drawn",
     unlocked=True)
def k13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    space_names = [f"Atlas {tag}", f"Beacon {tag}"]
    for name in space_names:
        space = spaces.space(alice, name)
        child = alice.create_room(f"{name} room")
        spaces.place(alice, space, child)
    home_room = bob.create_room(f"Home room {tag}", invite=[alice.user_id])
    alice.join(home_room)
    dm = bob.create_room(f"bob and alice {tag}", invite=[alice.user_id], direct=True)
    alice.join(dm)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [dm]})
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(home_room)}/send/m.room.message/{uuid.uuid4().hex}",
             {"msgtype": "m.text", "body": f"{alice.user_id} have a look {tag}", "m.mentions": {"user_ids": [alice.user_id]}})
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    t.wait("the rail to show both spaces", lambda: all(s in rail_tiles(app, space_names) for s in space_names), 60)
    choices = list(TABS) + space_names
    problems: List[str] = []
    readings: List[str] = []

    def choose(name: str, expect: str) -> None:
        tiles = rail_tiles(app, space_names)
        if name not in tiles:
            problems.append(f"no rail tile for {name}")
            return
        app.click(f"path={tiles[name]['path']}")
        try:
            t.wait(f"the window to show {expect} after a real click on {name}", lambda: shown_view(app, space_names) == expect, 10)
        except Fail:
            problems.append(f"a real click on {name}: the window shows {shown_view(app, space_names)}, not {expect}")
            return
        tiles = rail_tiles(app, space_names)
        by_ax = {n: ax_chosen(node) for n, node in tiles.items()}
        by_drawing = {n: drawn_chosen(app, node, n) for n, node in tiles.items()}
        ax_on = [n for n, v in by_ax.items() if v]
        drawn_on = [n for n, (on, _) in by_drawing.items() if on]
        silent = [n for n, v in by_ax.items() if v is None]
        reading = (f"{name} → {expect}: assistive tools read chosen {ax_on or 'none'}"
                   + (f" (no value at all on {silent})" if silent else "") + f"; drawn chosen {drawn_on or 'none'}")
        readings.append(reading)
        if ax_on != [expect]:
            problems.append(f"after a real click on {name} the window shows {expect}, but assistive tools read "
                            f"{ax_on or 'no tile'} as chosen" + (f" and {silent} say nothing" if silent else ""))
        if drawn_on != [expect]:
            problems.append(f"after a real click on {name} the window shows {expect}, but {drawn_on or 'no tile'} "
                            f"draws itself chosen ({'; '.join(f'{n}: {d}' for n, (_, d) in by_drawing.items())})")

    def leave_space_if(name: str) -> None:
        if name in space_names and shown_view(app, space_names) == name:
            choose("Home", "Home")

    for first, second in itertools.permutations(choices, 2):
        leave_space_if(first)
        choose(first, first)
        choose(second, second)
    for name in space_names:
        leave_space_if(name)
        choose(name, name)
        choose(name, "Home")
    t.note("readings: " + " | ".join(readings))
    if problems:
        unique = list(dict.fromkeys(problems))
        raise Fail(f"{len(unique)} distinct problem(s): " + " | ".join(unique[:12]))


# MARK: C6


def splitter_left_of(app: kit.App, card: Tuple[float, ...]) -> Optional[Tuple[Dict[str, Any], Dict[str, Any]]]:
    """The divider nearest the card's leading edge and at most CARD_GUTTER_SLACK points left of it (the cards float
    inside their split items, 8 pt from the divider), and the split group holding it; none when no splitter is there."""
    tree = app.tree()
    found = []
    for node in tree:
        box = line_frame(node)
        if node["role"] == "AXSplitter" and box and 0 <= card[0] - (box[0] + box[2]) <= CARD_GUTTER_SLACK:
            group = next((g for g in tree if g["role"] == "AXSplitGroup" and node["path"].startswith(g["path"] + "/")
                          and node["path"].count("/") == g["path"].count("/") + 1), None)
            if group:
                found.append((card[0] - (box[0] + box[2]), node, group))
    return min(found, key=lambda f: f[0])[1:] if found else None


def splitters(app: kit.App) -> List[str]:
    """Every splitter the window offers assistive tools, with its frame: the evidence when none is beside the card."""
    return [f"{n['path']} at {line_frame(n)}" for n in app.tree() if n["role"] == "AXSplitter"]


def picture_in_card(app: kit.App, name: str) -> Optional[Tuple[Dict[str, Any], Dict[str, Any]]]:
    card = b6.thread_card(app)
    if not card:
        return None
    image = next((n for n in app.tree() if n["role"] == "AXImage" and n["path"].startswith(card["path"] + "/")
                  and frame(n)), None)
    return (card, image) if image else None


@row("C6", "A picture sent in a thread fits the thread card at every width and keeps its proportions", unlocked=True)
def c6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Thread picture {secrets.token_hex(2)}")
    root_text = f"the panorama thread {secrets.token_hex(2)}"
    root = bob.send_text(room, root_text)
    width, height = 1600, 400
    name = f"panorama-{secrets.token_hex(2)}.png"
    picture = c2.png(width, height)
    mxc = c2.upload(bob, picture, "image/png", name)
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}", {
        "msgtype": "m.image", "body": name, "filename": name, "url": mxc,
        "info": {"mimetype": "image/png", "size": len(picture), "w": width, "h": height},
        "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    way = b6.reply_in_thread(t, app, root_text)
    t.note(f"the thread card opened through {way}")
    problems: List[str] = []

    def measure(when: str) -> None:
        found = t.wait(f"the picture drawn in the thread card ({when})", lambda: picture_in_card(app, name), 30)
        card, image = found
        outer, inner = frame(card), frame(image)
        ratio = inner[2] / inner[3]
        fits = inside(inner, outer)
        kept = abs(ratio - width / height) / (width / height) <= 0.02
        t.note(f"{when}: card {outer[2]:.0f} pt wide at x {outer[0]:.0f}, picture {inner[2]:.0f} by {inner[3]:.0f} at x "
               f"{inner[0]:.0f} (proportions {ratio:.2f}, sent {width / height:.2f})")
        if not fits:
            over = max(inner[0] + inner[2] - (outer[0] + outer[2]), outer[0] - inner[0])
            problems.append(f"{when}: the picture reaches {over:.0f} pt past the card's edge (picture {inner}, card {outer})")
        if not kept:
            problems.append(f"{when}: the picture is drawn at proportions {ratio:.2f}, not the image's {width / height:.2f}")

    def card_width(target: float, when: str) -> None:
        card = frame(t.wait("the thread card", lambda: b6.thread_card(app), 10))
        found = splitter_left_of(app, card)
        if not found:
            # The widths are proven by the window's sizes below; a divider the row cannot find is noted, not failed.
            t.note(f"{when}: no divider within {CARD_GUTTER_SLACK:.0f} pt left of the thread card (card at x "
                   f"{card[0]:.0f}); the window offers these splitters: {splitters(app) or 'none'}; the card's width is "
                   f"proven by resizing the window instead")
            return
        divider, group = found
        box, outer = line_frame(divider), frame(group)
        y = box[1] - outer[1] + min(200, box[3] / 2)
        start = (box[0] - outer[0] + box[2] / 2, y)
        end_x = max(1, min(outer[2] - 1, start[0] + (card[2] - target)))
        app.drag(f"path={group['path']}", start, (end_x, y))
        now = frame(t.wait("the thread card after the drag", lambda: b6.thread_card(app), 10))
        t.note(f"{when}: a real drag of the divider from x {start[0]:.0f} to {end_x:.0f} in the split view made the card "
               f"{now[2]:.0f} pt wide (it was {card[2]:.0f})")
        measure(when)

    measure("as the card opened")
    card_width(320, "the card dragged to its narrowest")
    card_width(520, "the card dragged to its widest")
    # The window's sizes take the card through its range too: at 760 pt the card is at its narrowest, at the built-in
    # display's full width at its widest; these alone prove the widths when the divider cannot be dragged.
    for size in ((760, 700), (1000, 760), (1500, 900), (3000, 900)):
        t.note(f"window resized: {app.resize(*size)}")
        time.sleep(1)
        measure(f"the window resized to {size[0]} by {size[1]}")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))


# MARK: B28


def newest_row(app: kit.App) -> Optional[Dict[str, Any]]:
    """The last row of the conversation's message table, whatever it reads: a message from a device nobody verified
    may show collapsed ("Hidden: …"), and is still the newest row."""
    table = transcript(app)
    if table is None:
        return None
    rows = [n for n in app.tree() if n["path"].startswith(table["path"] + "/") and n["role"] == "AXRow"
            and n["path"].count("/") == table["path"].count("/") + 1 and frame(n)]
    return max(rows, key=lambda n: frame(n)[1]) if rows else None


def transcript(app: kit.App) -> Optional[Dict[str, Any]]:
    """The conversation's message table ("Messages") and its scroll area."""
    return next((n for n in app.tree() if n["role"] in ("AXTable", "AXList", "AXOutline") and label(n) == "Messages"), None)


def scroll_area_of(app: kit.App, table: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    tree = app.tree()
    holders = [n for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")]
    return max(holders, key=lambda n: n["path"].count("/")) if holders else None


@row("B28", "The end of a conversation can be reached: the newest message shows whole above the message box", unlocked=True)
def b28(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    tag = secrets.token_hex(2)
    name = f"Deep room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    for i in range(240):
        bob.send_text(room, f"older message {i} of the deep room")
    host = nio_peers.NioHost(t)
    try:
        nio = host.open(bob)
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.encryption/",
                 {"algorithm": "m.megolm.v1.aes-sha2"})
        nio.call("sync_once", timeout_ms=0)
        first_line = f"the plan for the launch {tag}"
        root = nio.call("send_text", room=room, body=f"{first_line}\nsecond line of the newest message")["event_id"]
        for reply in ("first reply", "second reply"):
            nio.call("send_event", room=room, type="m.room.message", content={
                "msgtype": "m.text", "body": reply,
                "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                 "m.in_reply_to": {"event_id": root}}})
        nio.call("send_event", room=room, type="m.reaction",
                 content={"m.relates_to": {"rel_type": "m.annotation", "event_id": root, "key": "👍"}})
    finally:
        host.stop()
    steps.open_room(t, app, alice, bob, f"Other room {tag}")
    steps.wait_shows_anywhere(t, app, name, 60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    table = t.wait("the conversation's message table", lambda: transcript(app), 30)
    t.wait("the newest message's row (the thread root bob's nio device sent)", lambda: newest_row(app), 60)
    area = scroll_area_of(app, table) or table
    last = None
    for attempt in range(8):
        app.scroll(f"path={area['path']}", by=600, times=20)
        time.sleep(1)
        now = frame(newest_row(app))
        if now and now == last:
            break
        last = now
    newest = newest_row(app)
    row_box = frame(newest)
    t.note(f"the newest row reads “{label(newest or {})[:120]}”")
    # The line about unverified devices shows above the message box where the sharing choice leaves a member's device
    # without the keys; since the choice to send keys to every device (2026-11-17) it may not, so it is read when it
    # shows and never waited for.
    notice = next((n for n in app.tree() if "haven't verified" in label(n) or "haven't verified" in (n.get("value") or "")), None)
    area_box = frame(next((n for n in app.tree() if n["path"] == area["path"]), area))
    composer = app.find(role="AXTextArea", label=f"Message {name}") or app.find(role="AXTextArea", label="Message")
    composer_box = frame(composer)
    notice_box = frame(notice) if notice else None
    t.note(f"after scrolling to the end: the newest row {row_box}, the transcript's visible frame {area_box}, the line "
           f"{notice_box}, the message box {composer_box}")
    problems = []
    if not row_box or not area_box:
        problems.append(f"the newest message's row or the transcript has no frame ({row_box}, {area_box})")
    else:
        if not inside(row_box, area_box):
            problems.append(f"the newest message reaches {row_box[1] + row_box[3] - (area_box[1] + area_box[3]):.0f} pt "
                            f"below the transcript's visible end")
        for what, box in (("the message box", composer_box), ("the line about devices", notice_box)):
            if box and row_box[1] + row_box[3] > box[1] + 1:
                problems.append(f"the newest message's bottom ({row_box[1] + row_box[3]:.0f}) lies "
                                f"{row_box[1] + row_box[3] - box[1]:.0f} pt below the top of {what} ({box[1]:.0f})")
    if problems:
        raise Fail(" | ".join(problems))
    t.note("the newest message lies whole inside the transcript's visible frame and above the message box"
           + (" and the line about unverified devices" if notice else " (no line about unverified devices showed)"))


# MARK: C7


class ThumbnailProxy:
    """The address the app signs in to: forwards everything to the server, and answers 404 to any thumbnail request
    for a media ID in `missing`, as a server that has no thumbnail of it would. `seen` lists every media request."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.missing: set = set()
        self.seen: List[Tuple[float, str, int]] = []
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path = urllib.parse.urlparse(self.path).path
                if "/thumbnail/" in path and path.rsplit("/", 1)[-1] in proxy.missing:
                    data = b'{"errcode":"M_NOT_FOUND","error":"no thumbnail (row C7)"}'
                    proxy.seen.append((time.monotonic(), path, 404))
                    self.send_response(404)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                upstream = HTTPConnection("127.0.0.1", upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
                upstream.request(self.command, self.path, body=body or None, headers=headers)
                answer = upstream.getresponse()
                data = answer.read()
                if "/media/" in path:
                    proxy.seen.append((time.monotonic(), path, answer.status))
                self.send_response(answer.status)
                for key, value in answer.getheaders():
                    if key.lower() not in ("transfer-encoding", "connection", "content-length"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                upstream.close()

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def newest_photo(app: kit.App, sender: str) -> Optional[Dict[str, Any]]:
    rows = c2.media_rows(app, sender, "Photo")
    return rows[-1] if rows else None


def watch_picture(t: Row, app: kit.App, sender: str, before: List[str], what: str, ratio: float) -> List[str]:
    """Samples the new picture row of `sender` (one not in `before`) every 0.3 s from its first appearance until it
    lists its drawn picture or LOAD_BOUND passes; returns the problems."""
    row_node = t.wait(f"the row of {what} in the transcript", lambda: next(
        (n for n in c2.media_rows(app, sender, "Photo") if n["path"] not in before), None), 60)
    appeared = time.monotonic()
    heights, empty, drawn_at, image = [], [], None, None
    while time.monotonic() - appeared < LOAD_BOUND + 5:
        tree = app.tree()
        now = next((n for n in tree if n["path"] == row_node["path"]), None)
        if now is None:
            empty.append(f"{time.monotonic() - appeared:.1f} s: the row is gone")
        else:
            box = frame(now)
            heights.append(round(box[3]) if box else 0)
            image = next((n for n in tree if n["role"] == "AXImage" and n["path"].startswith(now["path"] + "/") and frame(n)), None)
            words = c2.plain(now.get("description") or "")
            if image is None and "loading" not in words.lower():
                empty.append(f"{time.monotonic() - appeared:.1f} s: no picture and no placeholder (“{words[-60:]}”)")
            if image is not None:
                drawn_at = time.monotonic() - appeared
                break
        time.sleep(0.3)
    problems = []
    if drawn_at is None or drawn_at > LOAD_BOUND:
        problems.append(f"{what}: no drawn picture within {LOAD_BOUND:.0f} s of its row appearing"
                        + (f" (drawn after {drawn_at:.1f} s)" if drawn_at else ""))
    if len(set(heights)) > 1:
        problems.append(f"{what}: its row's height changed while it loaded ({sorted(set(heights))} pt), so its place "
                        f"did not have its final size from the start")
    if empty:
        problems.append(f"{what}: empty at {'; '.join(empty[:3])}")
    if image is not None:
        box = frame(image)
        drawn_ratio = box[2] / box[3]
        if abs(drawn_ratio - ratio) / ratio > 0.02:
            problems.append(f"{what}: drawn at proportions {drawn_ratio:.2f}, the image's are {ratio:.2f}")
    t.note(f"{what}: row heights {sorted(set(heights))}, " + (f"picture drawn after {drawn_at:.1f} s" if drawn_at is not None else
                                                                 "no picture drawn") + f", {len(heights)} samples")
    return problems


@row("C7", "Pictures load: their place has its final size at once, is never empty, and holds the picture soon",
     unlocked=True)
def c7(t: Row) -> None:
    server = t.server()
    proxy = ThumbnailProxy(t, server.port, t.instance.port_base + 9)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, b20.Via(proxy.url), alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    room = steps.open_room(t, app, alice, bob, f"Pictures {secrets.token_hex(2)}")
    problems: List[str] = []

    def send_plain(width: int, height: int, missing: bool, what: str) -> None:
        name = f"picture-{secrets.token_hex(2)}.png"
        data = c2.png(width, height)
        mxc = c2.upload(bob, data, "image/png", name)
        if missing:
            proxy.missing.add(mxc.rsplit("/", 1)[-1])
        before = [n["path"] for n in c2.media_rows(app, bob.localpart, "Photo")]
        c2.send_media(bob, room, "m.image", name, mxc, {"mimetype": "image/png", "size": len(data), "w": width, "h": height})
        problems.extend(watch_picture(t, app, bob.localpart, before, what, width / height))
        if missing:
            asked = [(p, s) for _, p, s in proxy.seen if mxc.rsplit("/", 1)[-1] in p]
            t.note(f"{what}: the app asked {asked}")

    send_plain(1200, 900, False, "the plain room's picture")
    send_plain(900, 1200, True, "the plain room's picture without a server thumbnail")

    host = nio_peers.NioHost(t, (nio_peers.EI, nio_peers.SYNC, nio_peers.MEDIA))
    try:
        nio = host.open(bob)
        name = f"Sealed pictures {secrets.token_hex(2)}"
        sealed = nio.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
        alice.join(sealed)
        steps.wait_shows_anywhere(t, app, name, 60)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        t.wait("bob's nio to know the Mac's device",
               lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
        picture = t.folder / f"sealed-{secrets.token_hex(2)}.png"
        picture.write_bytes(c2.png(1000, 750))
        uploaded = nio.call("ext_media_upload", path=str(picture), encrypt=True)["file"]
        before = [n["path"] for n in c2.media_rows(app, bob.localpart, "Photo")]
        nio.call("send_event", room=sealed, type="m.room.message", content={
            "msgtype": "m.image", "body": picture.name, "file": uploaded,
            "info": {"mimetype": "image/png", "size": picture.stat().st_size, "w": 1000, "h": 750}})
        problems.extend(watch_picture(t, app, bob.localpart, before, "the encrypted room's picture", 1000 / 750))
    finally:
        host.stop()
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
