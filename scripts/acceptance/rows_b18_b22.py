"""B18 location messages and B22 maths in messages: what the window shows for a location and for a formula another
user sends over the server's API."""

from __future__ import annotations

import json
import re
import secrets
import uuid
from typing import Any, Dict, List, Optional

import steps
from kit import App, Fail, Row, act_on_message, row
from matrix import User, quote


def send_content(user: User, room: str, content: Dict[str, Any]) -> str:
    """`user` sends an `m.room.message` with `content` over the API; returns its event id."""
    txn = uuid.uuid4().hex
    return user.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/send/m.room.message/{txn}", content)["event_id"]


def server_event(user: User, room: str, event_id: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/event/{quote(event_id)}")


def frames(app: App, query: str) -> List[Dict[str, Any]]:
    """Every element matching `query`, with its size in points and custom action names (`axdrive frames`)."""
    result = app.ax("frames", query, check=False)
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def message_row(app: App, words: str) -> Optional[Dict[str, Any]]:
    """The row of the open conversation's transcript (the table "Messages", `steps.conversation`) whose label holds
    `words`, with its height and custom actions; None while there is none. Never the room list's cell, whose preview
    quotes the last message."""
    table = steps.conversation(app).table
    if table is None:
        return None
    found = [f for f in frames(app, f"label={words};within={table}") if f["role"] in ("AXRow", "AXGroup", "AXCell")]
    # The innermost match is the row view itself; a table row and its cell carry the same label.
    return found[-1] if found else None


def transcript_row(nodes: List[Dict[str, Any]], table: Optional[str], words: str) -> Optional[Dict[str, Any]]:
    """The cell of the open conversation's transcript (inside the table at path `table`, "Messages":
    `steps.conversation`) whose label holds `words`. Never the conversation list's cell, which quotes the room's last
    message as its preview and comes first in the window's tree; AppKit's own empty cell around a message's cell holds no
    words, so the message's cell is the one found."""
    if not table:
        return None
    return next((n for n in nodes if n["role"] == "AXCell" and n["path"].startswith(table + "/")
                 and words in (n.get("description") or "") + (n.get("title") or "")), None)


def wait_row(t: Row, app: App, words: str, timeout: float = 30) -> Dict[str, Any]:
    return t.wait(f"a timeline row whose label holds “{words}”", lambda: message_row(app, words), timeout)


class Verdicts:
    """Collects a row's separate requirements so one run reports every one of them, then fails on any that failed."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def check(self, condition: bool, evidence: str) -> None:
        self.t.note(("ok: " if condition else "FAILED: ") + evidence)
        if not condition:
            self.failed.append(evidence)

    def finish(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} requirement(s) failed: " + " | ".join(self.failed))


# MARK: B18


LATITUDE, LONGITUDE = "51.50081", "-0.12472"
# The coordinates as the card writes them for the copy's locale: four decimals, the hemisphere in words; the decimal
# separator is the locale's (a full stop, a comma or the Arabic one).
POSITION = re.compile(r"51[.,\u066b]5008° N, 0[.,\u066b]1247° W, within 35 m")
# The position the test copy reads instead of Core Location (`FABRIC_SUITE_LOCATION`, SuiteLocationChoice): no prompt.
OWN_FIX = ("25.2854", "51.531", "20")


def custom_actions(node: Dict[str, Any]) -> List[str]:
    """The custom actions Accessibility lists for `node`, whole ("Name:…" and what follows)."""
    return list(node.get("actions", []))


def action_names(node: Dict[str, Any]) -> List[str]:
    return [a.split("\n")[0].removeprefix("Name:") for a in custom_actions(node)]


def opened_links(t: Row) -> List[str]:
    """What the copy's stand-in opener received (`RecordedLinkOpener`: one line per link in its data root); nothing opens."""
    file = t.root / "opened-links.txt"
    return file.read_text().splitlines() if file.exists() else []


@row("B18", "Location messages", unlocked=True)
def b18(t: Row) -> None:
    """Receiving: bob sends an `m.location` (spec `instant_messaging`, `m.location`: `body` describes the place,
    `geo_uri` locates it) and one whose `geo_uri` is past the pole, over the API. The first row must read as a location
    with the sender's description and the position (the coordinates and the accuracy, DESIGN C42) and offer Open in
    Maps, which hands an Apple Maps link to the copy's stand-in opener only when performed; the second must read the
    description alone and offer no Open in Maps. Sending: the composer's + carries the Add menu, read in the app (a
    test copy is never frontmost); its Location reads the copy's fixed position (`FABRIC_SUITE_LOCATION`, never Core
    Location), shows the sheet, and Send Location puts alice's `m.location` with that position on the server."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_LOCATION": ",".join(OWN_FIX)})
    steps.sign_in(t, app, server, alice)
    room_name = f"Location room {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, room_name)
    place = f"Meeting point {secrets.token_hex(3)}"
    nowhere = f"Nowhere {secrets.token_hex(3)}"
    geo = f"geo:{LATITUDE},{LONGITUDE};u=35"
    event = send_content(bob, t.room, {"msgtype": "m.location", "body": place, "geo_uri": geo})
    stored = server_event(bob, t.room, event)["content"]
    t.check(stored.get("msgtype") == "m.location" and stored.get("geo_uri") == geo,
            f"the server holds bob's location {event} with geo_uri {stored.get('geo_uri')}")
    send_content(bob, t.room, {"msgtype": "m.location", "body": nowhere, "geo_uri": "geo:91,0"})
    verdicts = Verdicts(t)
    # A trailing text message marks when the locations have been through sync: the window shows rows in order.
    marker = f"after the location {secrets.token_hex(3)}"
    bob.send_text(t.room, marker)
    wait_row(t, app, marker, 30)
    # Each row by the words bob sent, never by its place (a date line or an activity line between them moved the place),
    # in the transcript's table alone, and waited for: a single read can come before a row is in the tree (2026-11-18:
    # one read found no row for the absurd location, which the window drew).
    def row_saying(words: str) -> Optional[Dict[str, Any]]:
        nodes = app.tree()
        return transcript_row(nodes, steps.conversation(app, nodes).table, words)

    def wait_saying(words: str) -> Optional[Dict[str, Any]]:
        try:
            return t.wait(f"the conversation's row reading “{words}”", lambda: row_saying(words), 15)
        except Fail:
            return None

    location = wait_saying(place)
    absurd = wait_saying(nowhere)
    nodes = app.tree()
    (t.folder / "tree.jsonl").write_text("\n".join(json.dumps(n) for n in nodes))
    table = steps.conversation(app, nodes).table
    cells = [n for n in nodes if table and n["role"] == "AXCell" and n["path"].startswith(table + "/") and n.get("description")]
    t.note("rows of the conversation: " + " / ".join(f"“{n['description']}”" for n in cells))
    label = location["description"] if location else f"no row of the conversation reads “{place}”"
    verdicts.check(location is not None, f"the location row reads the sender's description of the place, “{place}”, "
                   f"to Accessibility (the row draws it): {'a row reads it' if location else 'no row reads it'}")
    verdicts.check(location is not None and "Location: " in label,
                   f"the window identifies bob's message as a location: the row reads “{label}”")
    verdicts.check(bool(POSITION.search(label)), "the location row reads the position its card shows (the geo URI's "
                   f"coordinates for the locale and its accuracy, “51.5008° N, 0.1247° W, within 35 m”): “{label}”")
    names = action_names(location) if location else []
    verdicts.check("Open in Maps" in names, f"the location row offers Open in Maps (its actions: {sorted(set(names))})")
    before = opened_links(t)
    verdicts.check(not before, f"nothing was opened before Open in Maps was chosen ({before})")
    open_maps = next((a for a in (custom_actions(location) if location else []) if a.startswith("Name:Open in Maps")), None)
    if location and open_maps:
        act_on_message(app, "Open in Maps on bob's location", lambda: row_saying(place),
                       lambda query, node: app.ax("action", query, next(
                           (a for a in custom_actions(node) if a.startswith("Name:Open in Maps")), open_maps), check=False),
                       last_seen=location["path"])
        expected = f"maps://?ll={LATITUDE},{LONGITUDE}&q={quote(place)}&spn="
        try:
            links = t.wait("the stand-in opener to receive Open in Maps' link", lambda: opened_links(t) or None, 10)
        except Fail:
            links = []
        verdicts.check(len(links) == 1 and links[0].startswith(expected),
                       f"Open in Maps handed one Apple Maps link with the position and the description to the opener: "
                       f"{links} (expected one starting “{expected}”)")
    absurd_label = absurd["description"] if absurd else f"no row of the conversation reads “{nowhere}”"
    absurd_names = action_names(absurd) if absurd else []
    verdicts.check(nowhere in absurd_label and "°" not in absurd_label and "Open in Maps" not in absurd_names,
                   f"the location whose geo URI is past the pole reads its description alone, with no position and no "
                   f"Open in Maps: “{absurd_label}”, actions {sorted(set(absurd_names))}")
    # Sending: the + carries the Add menu, which the in-app driver reads without showing it.
    plus = "role=AXButton;exact=Attach"
    items = [i["title"] for i in app.in_app_menu_items(plus, "the composer's Add menu")
             if i.get("title") and not i.get("hidden") and i.get("enabled", True)]
    verdicts.check("Location" in items, f"the composer's Add menu offers Location (its items: {items})")
    if "Location" in items:
        app.in_app_menu(plus, "Location", "the composer's Add menu")
        app.wait_for("the Location sheet's Send Location", 15, role="AXButton", exact="Send Location")
        app.press("role=AXButton;exact=Send Location")
        lat, lon, accuracy = OWN_FIX
        own_geo = f"geo:{lat},{lon};u={accuracy}"

        def sent() -> Optional[Dict[str, Any]]:
            return next((e for e in bob.messages(t.room) if e.get("sender") == alice.user_id
                         and e.get("content", {}).get("msgtype") == "m.location"), None)

        try:
            mine = t.wait("alice's location on the server", sent, 20)
        except Fail:
            mine = None
        verdicts.check(bool(mine) and mine["content"].get("geo_uri") == own_geo,
                       f"Send Location put alice's m.location on the server with the copy's position {own_geo}: "
                       f"{mine['content'] if mine else 'none'}")
    verdicts.finish()


# MARK: B22


SUM_OVER_N = r"\frac{\sum_{i=1}^{n} x_i}{n}"
MATRIX = r"\begin{pmatrix} a & b \\ c & d \\ e & f \end{pmatrix}"
UNKNOWN = r"\fabricnosuchcommand{a}"


def maths_message(plain: str, html: str) -> Dict[str, Any]:
    return {"msgtype": "m.text", "body": plain, "format": "org.matrix.custom.html", "formatted_body": html}


@row("B22", "Maths in messages", unlocked=True)
def b22(t: Row) -> None:
    """bob sends, over the API, messages whose `formatted_body` carries `data-mx-maths` (spec `instant_messaging`,
    mathematical messages): a block formula, an inline formula, and a block whose TeX the app cannot set, whose
    fallback must be drawn instead. A typeset formula's label reads its source, so the check of the drawing is the row's
    height in Accessibility against controls bob sends as plain text with the same paragraphs: a typeset display
    fraction or a three-row matrix is taller by more than a line; the fallback of three paragraphs is three lines tall.
    The fallback's label must read the fallback it draws, and not the source (DESIGN C41)."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Maths room {secrets.token_hex(2)}")
    tag = secrets.token_hex(3)
    # The first message carries the sender's header; every compared row after it is a continuation row.
    bob.send_text(t.room, f"maths start {tag}")
    words = {
        "fraction text": f"fraction text {tag}",
        "block": f"block {tag}",
        "inline": f"inline {tag}",
        "matrix plain": f"matrix plain {tag}",
        "fallback": f"fallback {tag}",
        "one line": f"one line {tag}",
    }
    sent = {
        "fraction text": {"msgtype": "m.text", "body": f"{words['fraction text']} {SUM_OVER_N}"},
        "block": maths_message(f"{words['block']}\n{SUM_OVER_N}",
                               f"<p>{words['block']}</p><div data-mx-maths=\"{SUM_OVER_N}\"><code>{SUM_OVER_N}</code></div>"),
        "inline": maths_message(f"{words['inline']} {MATRIX}",
                                f"{words['inline']} <span data-mx-maths=\"{MATRIX}\"><code>{MATRIX}</code></span>"),
        "matrix plain": {"msgtype": "m.text", "body": f"{words['matrix plain']} {MATRIX}"},
        "fallback": maths_message(f"{words['fallback']}\nfirst\nsecond\nthird",
                                  f"<p>{words['fallback']}</p><div data-mx-maths=\"{UNKNOWN}\"><p>first</p><p>second</p>"
                                  f"<p>third</p></div>"),
        "one line": maths_message(f"{words['one line']}\n{SUM_OVER_N}",
                                  f"<p>{words['one line']}</p><p><code>{SUM_OVER_N}</code></p>"),
    }
    for key in words:
        event = send_content(bob, t.room, sent[key])
        if "formatted_body" in sent[key]:
            stored = server_event(bob, t.room, event)["content"]
            t.check(stored.get("formatted_body") == sent[key]["formatted_body"],
                    f"the server holds bob's {key} message {event} with its data-mx-maths markup intact")
    found = {key: wait_row(t, app, text, 40) for key, text in words.items()}
    t.note("rows: " + " / ".join(f"{key} {f['height']:.0f} pt “{f['description']}”" for key, f in found.items()))
    height = {key: f["height"] for key, f in found.items()}
    verdicts = Verdicts(t)
    verdicts.check(SUM_OVER_N in found["block"]["description"] and SUM_OVER_N in found["fraction text"]["description"],
                   "the block formula's label reads its TeX source, as the plain-text control's does")
    # Each formula is compared with a control bob sends as text: for the block, exactly its fallback (two paragraphs,
    # the second the TeX in code); for the inline matrix, the same TeX in one line. Drawn as text, a row matches its
    # control; typeset, a display fraction with a sum and its limits, or a three-row matrix, adds about a line (30 pt
    # rows: 91 and 64 pt against 60 and 30 pt on 2026-11-13), so more than half a line is required. The fallback of three paragraphs is two lines taller than two paragraphs; the source alone would not be.
    line = height["one line"] - height["fraction text"]
    verdicts.check(line > 0, f"one more paragraph adds {line:.0f} pt (the height of one line)")
    verdicts.check(height["block"] - height["one line"] > 0.5 * line,
                   f"the block formula is drawn as a formula: its row is {height['block']:.0f} pt, its fallback drawn as "
                   f"text (two paragraphs, the second the TeX in code) {height['one line']:.0f} pt")
    verdicts.check(height["inline"] - height["matrix plain"] > 0.5 * line,
                   f"the inline matrix is drawn as a formula: its row is {height['inline']:.0f} pt, the same TeX as "
                   f"text {height['matrix plain']:.0f} pt")
    verdicts.check(height["fallback"] - height["one line"] > 1.5 * line,
                   f"the formula the app cannot set shows its three-paragraph fallback: {height['fallback']:.0f} pt "
                   f"against {height['one line']:.0f} pt for two paragraphs")
    verdicts.check("first" in found["fallback"]["description"] and "third" in found["fallback"]["description"]
                   and UNKNOWN not in found["fallback"]["description"],
                   f"the fallback's label reads the fallback the row draws, not its source: “{found['fallback']['description']}”")
    verdicts.finish()
