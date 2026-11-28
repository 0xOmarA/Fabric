"""The owner's reports fixed on the night of 2026-11-16, as real-app rows: K14 the message rows' lit look, D11 a message
that arrived unencrypted in an encrypted conversation. (The list that swapped between two sets of rows is row B29, in
rows_b29.py.)

K14. What can be proven in the real window, and what only in the test targets. A row's pointer look comes from
tracking areas that answer only in the key window (`activeInKeyWindow`), and a test copy's window is never key (making
it key would take the owner's focus): a pointer position cannot be given to the copy within the rules, and a posted
mouse-moved event would reach no tracking area. So "only the row under the pointer is lit" and "after a scroll under a
resting pointer the row now under it is lit" are proven only in the test targets (FabricUITests `RowPointerTests` and the
timeline's hover tests). In the real window the row proves the keyboard part: the message table is given the keyboard
focus and a message row is chosen through Accessibility (the selection the arrow keys move), and read from the views in
the app (`App.drawn`, no picture): the chosen row draws its 2 pt accent bar and its 2 pt ring, and no other row draws a
bar, a ring or a fill; choosing another row moves both, and no row is left lit. The row's messages are plain ones (no
thread root, whose 2 pt thread bar would read as a bar).

D11. A matrix-nio peer's encrypted conversation: nio sends an encrypted message, then bob sends one unencrypted over the
API. The unencrypted row's spoken summary carries the short state words "not encrypted", and the shield it draws is an
element of its own that carries the full sentence "This message was sent without encryption." (its label or help, what
VoiceOver says on the shield); the encrypted row carries neither. The sidebar's row of the conversation reads "Not
encrypted" while the unencrypted message is the newest, and no longer once nio sends another encrypted one. (The lead's
decision of 2026-11-25: short words in the row, the sentence on the shield.)
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import nio_peers
import rows_a10_b20 as b20
import rows_b6 as b6
import rows_c2 as c2
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row


def message_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The rows of the conversation's message table, in order."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] in ("AXTable", "AXList", "AXOutline") and owner.label(n) == "Messages"), None)
    if table is None:
        return []
    return [n for n in tree if n["path"].startswith(table["path"] + "/") and n["role"] == "AXRow"
            and n["path"].count("/") == table["path"].count("/") + 1]


def row_words(app: kit.App, node: Dict[str, Any]) -> str:
    tree = app.tree()
    cell = next((n for n in tree if n["path"].startswith(node["path"] + "/") and n["role"] == "AXCell" and owner.label(n)), None)
    return owner.label(cell or node)


# MARK: K14


def row_look(app: kit.App, node: Dict[str, Any]) -> Dict[str, bool]:
    """What a message row draws, from the views of the table row around the message's element (the drawn read's `row`;
    the element's own views never hold the row's look, which is why this row failed while the window drew it, 11-23): a
    fill (the row view's layer background), the accent bar (a visible view at most 3 pt wide with a background) and the
    ring (a visible view with a border)."""
    drawn = app.drawn(f"path={node['path']}", "a message row")
    look = drawn.get("row")
    if not isinstance(look, dict):
        raise Fail("the drawn read answers no table row around the message's element: the app predates the row's look "
                   "in that read, so this row cannot tell what the row draws")
    views = [v for v in look.get("views", []) if not v.get("hidden") and v.get("frame")]
    bar = any(v["frame"][2] <= 3 and v["frame"][3] >= 10 and painted(v.get("background")) for v in views)
    ring = any((v.get("borderWidth") or 0) >= 1.5 and painted(v.get("border")) for v in views)
    return {"fill": painted(look.get("background")), "bar": bar, "ring": ring}


def painted(colour: Any) -> bool:
    """Whether a colour read from a layer paints anything: present and not fully transparent (a row at rest has a clear
    background, not none)."""
    return isinstance(colour, list) and len(colour) == 4 and colour[3] > 0


def keyboard_holder(app: kit.App) -> str:
    """Which element has the keyboard (the app's focused element), for a failure's explanation."""
    result = app.ax("focused", check=False)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    if result.returncode != 0 or not lines:
        return "nothing in the window has the keyboard"
    focused = json.loads(lines[0])
    return f"the keyboard is on {focused.get('role')} “{focused.get('description') or focused.get('title') or ''}”"


@row("K14", "A chosen message row draws its bar and ring and no other row is lit (the pointer's part is proven in the "
            "test targets)", unlocked=True)
def k14(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Lit rows {secrets.token_hex(2)}")
    texts = [f"row number {i} {secrets.token_hex(2)}" for i in range(6)]
    for text in texts:
        bob.send_text(room, text)
    t.wait("the six messages drawn", lambda: all(b6.message_row(app, text) for text in texts), 30)
    table = t.wait("the conversation's message table", lambda: owner.transcript(app), 10)
    problems: List[str] = []

    def looks() -> Dict[str, Dict[str, bool]]:
        return {text: row_look(app, b6.message_row(app, text)) for text in texts if b6.message_row(app, text)}

    resting = looks()
    lit = [text for text, look in resting.items() if any(look.values())]
    t.note(f"no row chosen and no pointer over the window: lit rows {lit or 'none'}")
    if lit:
        problems.append(f"with no row chosen and no pointer over the window, {lit} draw a fill, bar or ring")
    focused = app.ax("focus", f"path={table['path']}", check=False)
    t.note(f"after the focus command on the message table (exit {focused.returncode}), {keyboard_holder(app)}")
    for chosen in (texts[2], texts[4]):
        kit.act_on_message(app, f"choose “{chosen}”", lambda: b6.message_row(app, chosen), lambda query, _: app.select(query))
        time.sleep(0.5)
        now = looks()
        mine = now.get(chosen, {})
        others = [text for text, look in now.items() if text != chosen and any(look.values())]
        node = b6.message_row(app, chosen) or {}
        t.note(f"“{chosen}” chosen through Accessibility (the table focused: exit {focused.returncode}): it draws "
               f"{mine}; other rows lit: {others or 'none'}; its element reads selected {node.get('selected')}; "
               f"{keyboard_holder(app)}")
        if not (mine.get("bar") and mine.get("ring")):
            problems.append(f"the chosen row “{chosen}” draws {mine}, not its accent bar and ring")
        if others:
            problems.append(f"with “{chosen}” chosen, {others} are lit too")
    if problems:
        raise Fail(" | ".join(problems))


# MARK: D11


CLEAR_WORDS = "not encrypted"
CLEAR_SENTENCE = "This message was sent without encryption."
# What a shield drawn as an element of its own can be, for Accessibility.
SHIELD_ROLES = ("AXImage", "AXButton", "AXStaticText")


def shield_with(app: kit.App, row_node: Dict[str, Any], sentence: str) -> Optional[str]:
    """The role of the element inside the message row `row_node` (an image, a button or a text; not the row or its cell,
    which carry the sentence as the whole row's help) whose title, description, value, help or identifier holds
    `sentence`, or None. The driver's `label=` reads help, which the tree's lines do not hold."""
    for role in SHIELD_ROLES:
        found = app.ax("find", f"role={role};label={sentence};within={row_node['path']}", check=False)
        if found.returncode == 0:
            return role
    return None


def sidebar_cell(app: kit.App, name: str) -> Optional[Dict[str, Any]]:
    tree = app.tree()
    lists = {n["path"] for n in tree if n["role"] in ("AXTable", "AXOutline") and owner.label(n) == "Rooms"}
    return next((n for n in tree if n["role"] == "AXCell" and name in owner.label(n)
                 and any(n["path"].startswith(p + "/") for p in lists)), None)


@row("D11", "A message that arrives unencrypted in an encrypted conversation says Not encrypted on its row and in the "
            "sidebar", unlocked=True)
def d11(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    tag = secrets.token_hex(2)
    name = f"Sealed talk {tag}"
    host = nio_peers.NioHost(t)
    try:
        nio = host.open(bob)
        room = nio.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
        alice.join(room)
        steps.wait_shows_anywhere(t, app, name, 60)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        nio.call("sync_once", timeout_ms=0)
        t.wait("bob's nio to know the Mac's device",
               lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
        sealed = f"sealed hello {tag}"
        nio.call("send_text", room=room, body=sealed)
        t.wait("the encrypted message's row", lambda: b6.message_row(app, sealed), 60)
        clear = f"clear hello {tag}"
        bob.send_text(room, clear)
        held = [e for e in alice.messages(room, 10) if e.get("type") == "m.room.message"
                and e.get("content", {}).get("body") == clear]
        t.check(bool(held), f"the server holds bob's “{clear}” as an unencrypted m.room.message in the encrypted room")
        clear_row = t.wait("the unencrypted message's row", lambda: b6.message_row(app, clear), 60)
        problems: List[str] = []
        clear_words = row_words(app, clear_row)
        sealed_words = row_words(app, b6.message_row(app, sealed))
        if CLEAR_WORDS not in clear_words.lower():
            problems.append(f"the unencrypted message's row summary does not say “{CLEAR_WORDS}”: “{clear_words[:160]}”")
        if CLEAR_WORDS in sealed_words.lower():
            problems.append(f"the encrypted message's row summary says “{CLEAR_WORDS}”: “{sealed_words[:160]}”")
        shield = shield_with(app, clear_row, CLEAR_SENTENCE)
        if shield is None:
            problems.append(f"no element of the unencrypted message's row (an image, a button or a text) carries the shield's "
                            f"sentence “{CLEAR_SENTENCE}” as its label or help")
        else:
            t.note(f"the unencrypted row's shield is an {shield} that says “{CLEAR_SENTENCE}”")
        if shield_with(app, b6.message_row(app, sealed), CLEAR_SENTENCE):
            problems.append(f"an element of the encrypted message's row says “{CLEAR_SENTENCE}”")
        try:
            cell = t.wait("the sidebar's row to say Not encrypted",
                          lambda: (lambda c: c if c and "Not encrypted" in owner.label(c) else None)(sidebar_cell(app, name)), 30)
            t.note(f"the sidebar's row reads “{owner.label(cell)[:160]}”")
        except Fail:
            problems.append(f"the sidebar's row of “{name}” does not say Not encrypted while the unencrypted message is the "
                            f"newest: “{owner.label(sidebar_cell(app, name) or {})[:160]}”")
        later = f"sealed again {tag}"
        nio.call("send_text", room=room, body=later)
        t.wait("the newer encrypted message's row", lambda: b6.message_row(app, later), 60)
        try:
            t.wait("the sidebar's row to stop saying Not encrypted",
                   lambda: (lambda c: c if c and "Not encrypted" not in owner.label(c) else None)(sidebar_cell(app, name)), 30)
        except Fail:
            problems.append("the sidebar's row still says Not encrypted after a newer encrypted message")
        t.note(f"the unencrypted row reads “{clear_words[:160]}”; the encrypted row “{sealed_words[:120]}”")
    finally:
        host.stop()
    if problems:
        raise Fail(" | ".join(problems))
