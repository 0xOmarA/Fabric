"""B18 location messages and B22 maths in messages: what the window shows for a location and for a formula another
user sends over the server's API."""

from __future__ import annotations

import json
import secrets
import uuid
from typing import Any, Dict, List, Optional

import steps
from kit import App, Fail, Row, row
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
    """The timeline row whose label holds `words`, with its height and custom actions; None while there is none."""
    found = [f for f in frames(app, f"label={words}") if f["role"] in ("AXRow", "AXGroup", "AXCell")]
    # The innermost match is the row view itself; a table row and its cell carry the same label.
    return found[-1] if found else None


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


@row("B18", "Location messages", unlocked=True)
def b18(t: Row) -> None:
    """Receiving: bob sends an `m.location` (spec `instant_messaging`, `m.location`: `body` describes the place,
    `geo_uri` locates it) over the API. The window must show it as a location: a row the window identifies as a
    location, that reads the sender's description of the place, and that shows the position or offers to open it.
    Sending: the app must offer to send a location; the composer's controls are searched for one."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Location room {secrets.token_hex(2)}")
    place = f"Meeting point {secrets.token_hex(3)}"
    geo = f"geo:{LATITUDE},{LONGITUDE};u=35"
    event = send_content(bob, t.room, {"msgtype": "m.location", "body": place, "geo_uri": geo})
    stored = server_event(bob, t.room, event)["content"]
    t.check(stored.get("msgtype") == "m.location" and stored.get("geo_uri") == geo,
            f"the server holds bob's location {event} with geo_uri {stored.get('geo_uri')}")
    verdicts = Verdicts(t)
    # A trailing text message marks when the location has been through sync: the window shows rows in order.
    marker = f"after the location {secrets.token_hex(3)}"
    bob.send_text(t.room, marker)
    wait_row(t, app, marker, 30)
    rows = [f for f in frames(app, "role=AXGroup") + frames(app, "role=AXRow")
            if bob.localpart in f["description"] or "Location" in f["description"]]
    location_rows = [f for f in rows if "Location" in f["description"] and marker not in f["description"]]
    t.note("rows of the conversation: " + " / ".join(f"“{f['description']}” {f['height']:.0f} pt" for f in rows))
    verdicts.check(bool(location_rows), "the window identifies bob's message as a location (a row labelled Location)")
    labels = " ".join(f["description"] for f in location_rows)
    verdicts.check(place in labels or steps.shows(app, place),
                   f"the window reads the sender's description of the place, “{place}”, to Accessibility")
    nodes = app.tree()
    position_shown = any(LATITUDE in text or "51.5008" in text for text in app.texts())
    open_offered = any("map" in a.lower() or "location" in a.lower() for f in location_rows for a in f["customActions"]) \
        or any(n["role"] == "AXLink" and ("map" in (n.get("description", "") + n.get("title", "")).lower()) for n in nodes)
    verdicts.check(position_shown or open_offered,
                   "the location row shows the position (the geo URI's coordinates) or offers to open it in a map "
                   f"(custom actions: {[a for f in location_rows for a in f['customActions']]})")
    send_controls = [n for n in nodes if "location" in " ".join(str(n.get(k, "")) for k in
                                                                ("title", "description", "identifier")).lower()
                     and n["role"] in ("AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton")]
    verdicts.check(bool(send_controls), "the conversation offers a control to send a location "
                   f"({[n.get('description') or n.get('title') for n in send_controls]})")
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
    fallback must be drawn instead. A formula's label reads its source either way, so the check is the row's height in
    Accessibility against controls bob sends as plain text with the same paragraphs: a typeset display fraction or a
    three-row matrix is taller by more than a line; the fallback of three paragraphs is three lines tall."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Maths room {secrets.token_hex(2)}")
    tag = secrets.token_hex(3)
    # The first message carries the sender's header; every compared row after it is a continuation row.
    bob.send_text(t.room, f"maths start {tag}")
    words = {
        "plain": f"plain {tag}",
        "block": f"block {tag}",
        "inline": f"inline {tag}",
        "matrix plain": f"matrix plain {tag}",
        "fallback": f"fallback {tag}",
        "one line": f"one line {tag}",
    }
    sent = {
        "plain": {"msgtype": "m.text", "body": f"{words['plain']} {SUM_OVER_N}"},
        "block": maths_message(f"{words['block']}\n{SUM_OVER_N}",
                               f"<p>{words['block']}</p><div data-mx-maths=\"{SUM_OVER_N}\"><code>{SUM_OVER_N}</code></div>"),
        "inline": maths_message(f"{words['inline']} {MATRIX}",
                                f"{words['inline']} <span data-mx-maths=\"{MATRIX}\"><code>{MATRIX}</code></span>"),
        "matrix plain": {"msgtype": "m.text", "body": f"{words['matrix plain']} {MATRIX}"},
        "fallback": maths_message(f"{words['fallback']}\nfirst\nsecond\nthird",
                                  f"<p>{words['fallback']}</p><div data-mx-maths=\"{UNKNOWN}\"><p>first</p><p>second</p>"
                                  f"<p>third</p></div>"),
        "one line": maths_message(f"{words['one line']}\nonly", f"<p>{words['one line']}</p><p>only</p>"),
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
    verdicts.check(SUM_OVER_N in found["block"]["description"] and SUM_OVER_N in found["plain"]["description"],
                   "the block formula's label reads its TeX source, as the plain-text control's does")
    # Each formula is compared with a control of the same paragraphs drawn as text: two paragraphs for the block
    # (whose fallback is one code line), one for the inline matrix. Drawn as text, a row matches its control within a
    # fraction of a line; typeset, a display fraction with a sum and its limits, or a three-row matrix, adds well over a
    # line. The fallback of three paragraphs is two lines taller than two paragraphs; the source alone would not be.
    line = height["one line"] - height["plain"]
    verdicts.check(line > 0, f"one more paragraph adds {line:.0f} pt (the height of one line)")
    verdicts.check(height["block"] - height["one line"] > line,
                   f"the block formula is drawn as a formula: its row is {height['block']:.0f} pt, two paragraphs of "
                   f"text {height['one line']:.0f} pt")
    verdicts.check(height["inline"] - height["matrix plain"] > line,
                   f"the inline matrix is drawn as a formula: its row is {height['inline']:.0f} pt, the same TeX as "
                   f"text {height['matrix plain']:.0f} pt")
    verdicts.check(height["fallback"] - height["one line"] > 1.5 * line,
                   f"the formula the app cannot set shows its three-paragraph fallback: {height['fallback']:.0f} pt "
                   f"against {height['one line']:.0f} pt for two paragraphs")
    verdicts.check("first" in found["fallback"]["description"] and "third" in found["fallback"]["description"],
                   f"the fallback's label reads the fallback the row draws: “{found['fallback']['description']}”")
    verdicts.finish()
