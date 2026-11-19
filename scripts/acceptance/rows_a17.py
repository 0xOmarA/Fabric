"""Row A17: a click from another app on Try Again and on Save Changes only brings Fabric forward. A message the server
refused shows "Not delivered" with Try Again in red; a real click on Try Again, made while Fabric is not the active
app (a test copy never is), sends nothing, and Try Again pressed after it sends the message. In Room Settings, a real
click on Save Changes in the Name sheet saves nothing, and Save Changes pressed after it renames the room. The app
reaches its server through a proxy of the row's (row D8's), which refuses one message.

Every click is a real one (`app.click`): mouse-down and mouse-up posted to the test copy's own process at a point of an
element, so the app's own hit testing decides what is reached. The press after each refused click goes through
Accessibility, as the person's next click into a window now in front would act. Text goes in through Accessibility.
"""

from __future__ import annotations

import json
import time
from http.server import BaseHTTPRequestHandler
from types import SimpleNamespace
from typing import Any, Dict, List, Optional

import kit
import rows_b11 as b11
import steps
from kit import Fail, Row, row
from rows_a16 import BOX, message_cell, messages_table
from rows_d8 import Proxy

FIRST = "First Click One"
SECOND = "First Click Two"


class RefusingProxy(Proxy):
    """Row D8's proxy between the app and its server (every request passes it, nothing is changed), which can also refuse
    the app's text messages: while `refusing`, a PUT of an `m.room.message` is answered 400 M_UNKNOWN without reaching the
    server, so the message fails as a refused send does ("Not delivered", Try Again)."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        super().__init__(t, upstream_port, port)
        self.refusing = False
        self.refusals = 0
        self.message_puts = 0

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if h.command == "PUT" and "/send/m.room.message/" in h.path:
            self.message_puts += 1
            if self.refusing:
                length = int(h.headers.get("Content-Length") or 0)
                if length:
                    h.rfile.read(length)
                data = b'{"errcode":"M_UNKNOWN","error":"refused by the row\'s proxy"}'
                self.refusals += 1
                h.send_response(400)
                h.send_header("Content-Type", "application/json")
                h.send_header("Content-Length", str(len(data)))
                h.end_headers()
                h.wfile.write(data)
                return
        super().handle(h)


def failure_line(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The failure line ("Not delivered, <reason>") of the message showing `text`, None while it shows none."""
    cell = message_cell(app, text)
    if cell is None:
        return None
    return next((n for n in app.tree() if n["path"].startswith(cell["path"] + "/")
                 and (n.get("title") or n.get("description") or "").startswith("Not delivered")), None)


def custom_action(node: Optional[Dict[str, Any]], name: str) -> Optional[str]:
    """The AX action name under which `node` offers its custom action `name`: Accessibility lists a custom action as
    "Name:<name>\nTarget:…\nSelector:…", and that whole string is what performing it takes; None when it offers none."""
    for action in (node or {}).get("actions", []):
        if action == name or action == f"Name:{name}" or action.startswith(f"Name:{name}\n"):
            return action
    return None


def fix_point(app: kit.App, line: Dict[str, Any]) -> tuple:
    """Where on the failure line the inline fix (Try Again) is, found in the app: the point, from the line's top-left, at
    which the window's own hit test meets the fix's button (`first-click`, in-app), or None; and what the probe met,
    in order, for the evidence. The inline fix is not an Accessibility element of its own (VoiceOver reaches it through
    the line's Options), so its place is found this way. The line's frame is where the row draws it (fixed on
    2026-11-16: it was read from the flipped row's bottom, over the message's words, so no probe met Try Again)."""
    # A tree node carries its frame ([x, y, width, height] in screen points), not a width and height of its own.
    frame = line.get("frame") or [0, 0, 0, 0]
    width, height = float(frame[2]), float(frame[3])
    query = f"role={line['role']};label=Not delivered"
    met: List[str] = []
    x = 4.0
    while x < width:
        result = app.ax("first-click", query, f"{x:.0f},{height / 2:.0f}", check=False, backend=kit.backends.IN_APP)
        lines = [json.loads(out) for out in result.stdout.splitlines() if out.startswith("{")]
        hit = str(lines[0].get("hit")) if lines else f"no answer ({(result.stderr or '').strip()[:60]})"
        if not met or met[-1] != hit:
            met.append(hit)
        if hit == "RowFixButton":
            return (x, height / 2), met
        x += 6
    return None, met


def click_try_again(t: Row, app: kit.App, text: str, point: tuple) -> None:
    """A real click at `point` of the failure line of the message showing `text`, the line found again just before the
    click by what it is (that message's own "Not delivered" line), never by a path read earlier: the window's tree can
    change while the fix point is probed (2026-11-17 21:33: a path read seconds before named no element, though the line
    was still there). A line whose place in the tree changed again before the click is found once more; a line that went
    away is said so, as a person would see a button that went away."""
    for attempt in (1, 2):
        try:
            kit.act_on_message(app, f"step 1: the click on Try Again of “{text}”", lambda: failure_line(app, text),
                               lambda query, _: app.click(query, at=point),
                               gone=f"step 1: the failure line of “{text}” went away before the click on Try Again: a "
                                    f"person would see the button go")
            return
        except Fail as failure:
            if attempt == 2 or "no element matches" not in str(failure):
                raise
            t.note(f"step 1: the failure line moved in the window's tree before the click ({failure}); found again")


def try_again_after_refusal(t: Row, app: kit.App, proxy: RefusingProxy, room: str, author: Any) -> None:
    """Step 1: a message the server refused shows "Not delivered" with Try Again in red; a real click on Try Again, made
    from another app as every click of this row is, sends nothing (the proxy sees no new send for 3 s); Try Again from
    the message's actions, as the person's next click presses it, sends it, and it reaches the server."""
    text = f"first click refused {int(time.time())}"
    proxy.refusing = True
    app.set(BOX, text)
    app.press("role=AXButton;exact=Send")
    try:
        line = t.wait(f"“{text}” to show Not delivered", lambda: failure_line(app, text), 60)
    finally:
        proxy.refusing = False
    t.note(f"step 1: the proxy refused {proxy.refusals} send(s) of “{text}”; the message shows "
           f"“{line.get('title') or line.get('description')}”")
    point, met = fix_point(app, line)
    t.note(f"step 1: across the failure line at {line.get('frame')} the window's hit test met {' then '.join(met)}")
    if point is None:
        raise Fail(f"step 1: the failure line of “{text}” has no Try Again where the window's hit test meets it "
                   f"(probed across its {(line.get('frame') or [0, 0, 0])[2]} pt in the app, meeting {', '.join(met)})")
    before = proxy.message_puts
    click_try_again(t, app, text, point)
    refused_until = time.monotonic() + 3
    while time.monotonic() < refused_until:
        if proxy.message_puts > before or [m for m in author.texts(room) if m["body"] == text]:
            raise Fail(f"step 1: a click on Try Again of “{text}”, made from another app, sent the message again: that "
                       "click may only bring the window forward")
        time.sleep(0.25)
    # The 3 s of nothing count only from reads that worked: the proxy did see the refused sends, and the room's whole
    # history, read back to its beginning, holds no copy of the text.
    absent, why = author.text_absent(room, text)
    if proxy.refusals == 0 or not absent:
        raise Fail(f"step 1: the proxy saw {proxy.refusals} refused send(s) and the room's history: {why}, so “sent "
                   f"nothing” after the click on Try Again cannot be vouched for")
    t.note(f"step 1: a real click on Try Again at {point} of the failure line, from another app, sent nothing in 3 s "
           f"(no send reached the proxy, which had refused {proxy.refusals}; {why})")
    cell = message_cell(app, text)
    try_again = custom_action(cell, "Try Again")
    if try_again is None:
        raise Fail(f"step 1: the message “{text}” offers no Try Again action after the refused click (its actions: "
                   f"{[a.split(chr(10))[0] for a in (cell or {}).get('actions', [])]})")
    # The transcript's own cell, by its path: the sidebar's row of the conversation quotes the newest message, this one,
    # in its label and comes first in the window's tree, so a query by the words met it and refused Try Again
    # (AXError -25206, 2026-11-17).
    kit.act_on_message(app, f"step 1: Try Again on “{text}”", lambda: message_cell(app, text),
                       lambda query, node: app.ax("action", query, custom_action(node, "Try Again") or try_again),
                       last_seen=(cell or {}).get("path"))
    try:
        t.wait(f"“{text}” at the server after Try Again", lambda: [m for m in author.texts(room) if m["body"] == text], 60)
    except Fail:
        raise Fail(f"step 1: Try Again pressed after the refused click did not send “{text}”: the other person would "
                   "never get it") from None
    t.note(f"step 1: Try Again pressed after the refused click sent “{text}”; it is at the server")


def cell_words(node: Dict[str, Any]) -> str:
    """What a transcript cell says to Accessibility: its title, description and value together."""
    return node.get("title", "") + node.get("description", "") + str(node.get("value", ""))


def failed_cells(app: kit.App, text_prefix: str) -> List[Dict[str, Any]]:
    """The transcript's cells holding `text_prefix` whose failure line ("Not delivered") shows, read now."""
    table = messages_table(app)
    if table is None:
        return []
    tree = app.tree()
    cells = [n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table + "/") and text_prefix in cell_words(n)]
    return [c for c in cells if any(n["path"].startswith(c["path"] + "/")
                                     and (n.get("title") or n.get("description") or "").startswith("Not delivered") for n in tree)]


def leave_nothing_failed(t: Row, app: kit.App, text_prefix: str, attempts: int = 5) -> None:
    """A message step 1 left failed holds its conversation's serial lane (a failed send waits for the person, and
    everything after it in that conversation waits behind it), so it is deleted before the row goes on: Delete Message
    from the message's actions, only where its failure line shows. One message at a time, found again just before its
    delete (the transcript reflows after each, so a path read earlier can name another message: 2026-11-17), and
    checked gone by its own words afterwards, so a delete that reached another message fails instead of passing."""
    for _ in range(attempts):
        failed = failed_cells(app, text_prefix)
        if not failed:
            return
        acted: Dict[str, Any] = {}

        def delete(query: str, target: Dict[str, Any]) -> Any:
            action = custom_action(target, "Delete Message")
            if action is None:
                raise Fail(f"a message step 1 left failed offers no Delete Message ({target.get('actions')}); its "
                           f"conversation's lane stays held")
            acted.update(target)
            return app.ax("action", query, action, check=False)

        # Found at the act; no read back, the message is meant to go: its own words are checked gone below.
        kit.act_on_message(app, "Delete Message on a message step 1 left failed",
                           lambda: next(iter(failed_cells(app, text_prefix)), None), delete, last_seen=failed[0]["path"])
        words = cell_words(acted)
        try:
            t.wait("the failed message gone after Delete Message",
                   lambda: not any(cell_words(c) == words for c in failed_cells(app, text_prefix)), 10)
        except Fail as failure:
            raise Fail(f"{failure}: Delete Message at the place the failed message was a moment before did not remove it, "
                       f"so it may have removed another message") from None
        t.note("a message step 1 left failed was deleted (Delete Message) so its conversation's lane goes on; it is gone")
    if failed_cells(app, text_prefix):
        raise Fail(f"messages step 1 left failed remain after {attempts} deletions")


def open_settings_tab(t: Row, app: kit.App, name: str) -> None:
    """Details › Settings of `name`, as row B11 opens them, with waits long enough for a loaded Mac."""
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 60)
    try:
        b11.open_details(t, app, name)
    except Fail:
        app.menu("View/Show Details")
        app.wait_for("the Details sheet's About tab", 60, role="AXRadioButton", exact="About")
    app.wait_for("the Settings tab", 60, role="AXRadioButton", exact="Settings")
    app.press("role=AXRadioButton;exact=Settings")
    t.wait("the Settings tab's Who can join row", lambda: b11.setting_row(app, "Who can join"), 60)


def save_changes_after_refusal(t: Row, app: kit.App, room: str, name: str, admin: Any, author: Any) -> None:
    """Step 2: Room Settings' Save Changes. `admin` makes the account an administrator of `room`; in Details › Settings,
    Edit on the Name row and a new name typed in; a real click on Save Changes, from another app, saves nothing (the
    server's name is unchanged and the sheet stays for 3 s); Save Changes pressed after it saves the name."""
    levels = b11.state(admin, room, "m.room.power_levels") or {}
    levels.setdefault("users", {})[author.user_id] = 100
    b11.put_state(admin, room, "m.room.power_levels", levels)
    open_settings_tab(t, app, name)
    edit = t.wait("Edit on the Name row once the account may rename the room", lambda: b11.edit_of(app, "Name"), 60)
    app.press(f"path={edit['path']}")
    app.wait_for("the Name sheet's Save Changes", 15, role="AXButton", exact="Save Changes")
    renamed = f"Basic Path Renamed {int(time.time())}"
    app.set("role=AXTextField;label=e.g. Design Review", renamed)
    t.wait("Save Changes to be enabled", lambda: (app.find(role="AXButton", exact="Save Changes") or {}).get("enabled"), 10)
    app.click("role=AXButton;exact=Save Changes")
    refused_until = time.monotonic() + 3
    current = None
    while time.monotonic() < refused_until:
        current = (b11.state(admin, room, "m.room.name") or {}).get("name")
        if current == renamed:
            raise Fail(f"step 2: a click on Save Changes, made from another app, renamed the room to “{renamed}”: that "
                       "click may only bring the window forward")
        time.sleep(0.25)
    # The reads that saw no rename must have read the room's name: the one it had before.
    if current != name:
        raise Fail(f"step 2: the server's m.room.name read “{current}” during the 3 s, not the room's name “{name}”, so "
                   f"“saved nothing” cannot be vouched for")
    if not app.find(role="AXButton", exact="Save Changes"):
        raise Fail("step 2: a click on Save Changes, made from another app, closed the Name sheet")
    t.note("step 2: a real click on Save Changes from another app saved nothing in 3 s and the sheet stayed")
    app.press("role=AXButton;exact=Save Changes")
    try:
        t.wait("m.room.name at the server to hold the new name",
               lambda: (b11.state(admin, room, "m.room.name") or {}).get("name") == renamed, 60)
    except Fail:
        raise Fail("step 2: Save Changes pressed after the refused click did not rename the room") from None
    t.note(f"step 2: Save Changes pressed after the refused click renamed the room to “{renamed}” at the server")
    b11.close_details(t, app)


@row("A17", "A click from another app on Try Again and on Save Changes only brings Fabric forward", unlocked=True)
def a17(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    # Every request of the app passes the row's proxy, which step 1 has refuse one message.
    proxy = RefusingProxy(t, server.port, t.instance.port_base + 7)
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    first = steps.open_room(t, app, alice, bob, FIRST)
    second = bob.create_room(SECOND, invite=[alice.user_id])
    alice.join(second)
    steps.wait_shows_anywhere(t, app, SECOND, timeout=30)
    app.select(f"role=AXCell;label={SECOND}")
    steps.wait_open(t, app, SECOND, 30)
    t.note(f"the copy was built from {kit.built_from(t.bundle)}; signed in through the row's proxy; “{SECOND}” is open")

    failures: List[str] = []
    # Step 2 renames the first conversation, not the one step 1 used: a message that failed there would hold that
    # conversation's lane, and the rename behind it, until the person tries it again or deletes it.
    for step, body in (("1", lambda: try_again_after_refusal(t, app, proxy, second, alice)),
                       ("2", lambda: save_changes_after_refusal(t, app, first, FIRST, bob, alice))):
        try:
            body()
        except Fail as failure:
            failures.append(f"step {step}: {failure}" if not str(failure).startswith("step") else str(failure))
        if step == "1":
            leave_nothing_failed(t, app, "first click refused")
    if failures:
        raise Fail(f"{len(failures)} step(s) failed: " + " | ".join(failures))
