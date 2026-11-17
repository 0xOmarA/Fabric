"""The owner's reports fixed on the night of 2026-11-16, as real-app rows: B29 the message list that swapped between two
sets of rows, K14 the message rows' lit look, D11 a message that arrived unencrypted in an encrypted conversation.

B29. A conversation whose newest stretch is 450 profile changes (bob renames himself 450 times after 20 messages), which
the list folds into one line, opened from another room through a recording proxy: once drawn, the transcript's rows read
the same in 30 reads over 15 s with nothing arriving, and no `/messages` request reaches the server after the first
read. On the owner's build the window counted stored events while the list judged by drawn rows, asked for older rows,
then newer ones, for ever: the reads alternate between two sets and `/messages` keeps coming.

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
API: the unencrypted row tells assistive tools "This message was sent without encryption." (the words of its "Not
encrypted" mark) and the encrypted one does not; the sidebar's row of the conversation reads "Not encrypted" while the
unencrypted message is the newest, and no longer once nio sends another encrypted one.
"""

from __future__ import annotations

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


# MARK: B29


@row("B29", "The message list stays as drawn: a conversation whose newest stretch folds into one line never swaps "
            "between two sets of rows", unlocked=True)
def b29(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    try:
        b29_body(t, server, proxy)
    finally:
        proxy.close()


def b29_body(t: Row, server: kit.Server, proxy: b20.TokenProxy) -> None:
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Busy profile room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    for i in range(20):
        bob.send_text(room, f"message {i} before the renames {tag}")
    me = matrix.quote(bob.user_id)
    for i in range(450):
        bob.call("PUT", f"/_matrix/client/v3/profile/{me}/displayname", {"displayname": f"Bob {tag} {i}"})
    t.note("bob sent 20 messages, then changed his display name 450 times: the newest 450 events of the room are "
           "profile changes")
    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    steps.open_room(t, app, alice, bob, f"Other room {tag}")
    steps.wait_shows_anywhere(t, app, name, 60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    t.wait("the conversation's rows drawn", lambda: message_rows(app), 30)
    time.sleep(3)
    first_read = time.monotonic()
    reads: List[Tuple[str, ...]] = []
    for _ in range(30):
        reads.append(tuple(row_words(app, n)[:80] for n in message_rows(app)))
        time.sleep(0.5)
    sets = list(dict.fromkeys(reads))
    pages = [r for r in proxy.seen(first_read) if "/messages" in r["path"]]
    t.note(f"30 reads over 15 s: {len(sets)} distinct set(s) of rows ({[len(s) for s in sets]} rows); "
           f"{len(pages)} `/messages` request(s) after the first read")
    problems = []
    if not reads[0]:
        problems.append("the conversation drew no rows")
    if len(sets) > 1:
        changed = next(i for i in range(1, len(reads)) if reads[i] != reads[i - 1])
        problems.append(f"the rows changed with nothing arriving: read {changed} differs from read {changed + 1} "
                        f"({len(reads[changed - 1])} rows, then {len(reads[changed])}; first rows "
                        f"{list(reads[changed - 1][:2])} then {list(reads[changed][:2])}); {len(sets)} sets in 30 reads")
    if pages:
        problems.append(f"the app kept asking for history with nothing arriving: {len(pages)} `/messages` request(s) "
                        f"after the rows were drawn ({[r['path'][-60:] for r in pages[:3]]})")
    if problems:
        raise Fail(" | ".join(problems))


# MARK: K14


def row_look(app: kit.App, node: Dict[str, Any]) -> Dict[str, bool]:
    """What a message row draws, from its views: a fill (its own layer's background), the accent bar (a visible view at
    most 3 pt wide with a background) and the ring (a visible view with a border)."""
    drawn = app.drawn(f"path={node['path']}", "a message row")
    views = [v for v in drawn.get("views", []) if not v.get("hidden") and v.get("frame")]
    bar = any(v["frame"][2] <= 3 and v["frame"][3] >= 10 and painted(v.get("background")) for v in views)
    ring = any((v.get("borderWidth") or 0) >= 1.5 and painted(v.get("border")) for v in views)
    return {"fill": painted(drawn.get("background")), "bar": bar, "ring": ring}


def painted(colour: Any) -> bool:
    """Whether a colour read from a layer paints anything: present and not fully transparent (a row at rest has a clear
    background, not none)."""
    return isinstance(colour, list) and len(colour) == 4 and colour[3] > 0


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
    for chosen in (texts[2], texts[4]):
        node = b6.message_row(app, chosen)
        app.select(f"path={node['path']}")
        time.sleep(0.5)
        now = looks()
        mine = now.get(chosen, {})
        others = [text for text, look in now.items() if text != chosen and any(look.values())]
        t.note(f"“{chosen}” chosen through Accessibility (the table focused: exit {focused.returncode}): it draws "
               f"{mine}; other rows lit: {others or 'none'}")
        if not (mine.get("bar") and mine.get("ring")):
            problems.append(f"the chosen row “{chosen}” draws {mine}, not its accent bar and ring")
        if others:
            problems.append(f"with “{chosen}” chosen, {others} are lit too")
    if problems:
        raise Fail(" | ".join(problems))


# MARK: D11


CLEAR_WORDS = "This message was sent without encryption."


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
        if CLEAR_WORDS not in clear_words:
            problems.append(f"the unencrypted message's row does not say it was sent without encryption: “{clear_words[:160]}”")
        if CLEAR_WORDS in sealed_words:
            problems.append(f"the encrypted message's row says it was sent without encryption: “{sealed_words[:160]}”")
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
