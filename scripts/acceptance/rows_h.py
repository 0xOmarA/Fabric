"""H. Search: messages from the local index (plain and encrypted rooms), people and rooms, and an old word found on the
device once history has synced from sign-in (the server is never searched, OWNER-7). The independent sides are the
homeserver's own search and directories (as the signed-in user, over the client-server API) and a matrix-nio peer that
encrypts."""

from __future__ import annotations

import json
import secrets
import subprocess
import threading
import time
from typing import Any, Dict, List, Optional

import kit
import nio_peers
import matrix
import steps
from kit import Fail, Row, row

SEARCH_FIELD = "id=fabric.toolbar.search"
RESULTS_LIST = "fabric.part.search-results-list"
# The results page's header ("Results for: <words>", the search results source of 2026-11-19), which the page holds with
# its "Sorted by", its count, its kind chooser and one cell a result; the page carries no identifier of its own.
RESULTS_HEADER = "Results for:"
SUGGESTIONS = "Search suggestions"
ENCRYPTED_NOTE = "Encrypted conversations are searched on this Mac."
SERVER_BUTTON = "Search Older Messages on the Server"
DEFECTS = str(kit.REPO / ".build/acceptance-defects/search-native.md")


# MARK: matrix-nio, the peer that encrypts


class NioHost:
    """`peer(user)` signs `user` in on a nio device of its own (`nio_peers`, the rows' one other client); `call(peer,
    cmd, args)` drives it."""

    def __init__(self, t: Row):
        self.host = nio_peers.NioHost(t, extensions=())
        self.peers: Dict[str, nio_peers.NioPeer] = {}

    def call(self, peer: str, cmd: str, args: Optional[Dict[str, Any]] = None, timeout: float = 90) -> Dict[str, Any]:
        return self.peers[peer].call(cmd, timeout, **(args or {}))

    def peer(self, user: matrix.User) -> str:
        device = self.host.open(user)
        self.peers[device.name] = device
        return device.name

    def close(self) -> None:
        self.host.stop()




# MARK: The search surfaces, read and driven through Accessibility


def labels(node: Dict[str, Any]) -> str:
    return " ".join(node.get(k, "") for k in ("title", "description", "value") if node.get(k))


def named_selector(node: Dict[str, Any]) -> str:
    """Finds a named control again when acting on it, using the exact AX title or description, including bidi isolates."""
    name = node.get("title") or node.get("description")
    if not name or ";" in name:
        raise Fail(f"the {node['role']} has no name usable in an exact Accessibility selector")
    return f"role={node['role']};exact={name}"


def under(tree: List[Dict[str, Any]], parent: Optional[Dict[str, Any]], role: str) -> List[Dict[str, Any]]:
    if parent is None:
        return []
    prefix = parent["path"] + "/"
    return [n for n in tree if n["path"].startswith(prefix) and n["role"] == role]


def suggestion_rows(app: kit.App) -> List[Dict[str, Any]]:
    tree = app.tree()
    panel = next((n for n in tree if n["role"] == "AXList" and SUGGESTIONS in labels(n)), None)
    return under(tree, panel, "AXRow")


def results_page(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The search results in `tree`: the results page (the element holding its "Results for:" header, the page of
    search-results-source), or the results card of before it (by its identifier); None while neither shows."""
    card = next((n for n in tree if n.get("identifier") == RESULTS_LIST), None)
    if card is not None:
        return card
    header = next((n for n in tree if n["role"] == "AXStaticText" and labels(n).startswith(RESULTS_HEADER)), None)
    if header is None or "/" not in header["path"]:
        return None
    holder = header["path"].rsplit("/", 1)[0]
    return next((n for n in tree if n["path"] == holder), None)


def result_rows(tree: List[Dict[str, Any]], page: Dict[str, Any]) -> List[Dict[str, Any]]:
    """The page's results, each read as its labelled cell's label. The card of before lists them as table rows whose
    labelled cell is the result (its group headers, coverage note and server row have no labelled cell); the page
    lists one pressable cell a result directly in it ("room, sender, time, text" for a message)."""
    prefix = page["path"] + "/"
    rows = [n for n in tree if n["path"].startswith(prefix) and n["role"] == "AXRow"]
    read = []
    for row in rows:
        cell = next((n for n in tree if n["path"].startswith(row["path"] + "/") and n["role"] == "AXCell" and labels(n)), None)
        if cell is not None:
            read.append(dict(row, description=labels(cell)))
    if rows:
        return read
    return [dict(n, description=labels(n)) for n in tree
            if n["role"] == "AXCell" and n["path"].startswith(prefix) and "/" not in n["path"][len(prefix):] and labels(n)]


def results(app: kit.App) -> Optional[List[Dict[str, Any]]]:
    """The search results' rows, or None while no results page shows: each result read as its cell's label
    (`results_page`, `result_rows`)."""
    tree = app.tree()
    page = results_page(tree)
    return None if page is None else result_rows(tree, page)


def type_query(t: Row, app: kit.App, text: str) -> List[Dict[str, Any]]:
    """Sets the toolbar search field's text through Accessibility and waits for the suggestions under it; returns
    their rows."""
    app.wait_for("the toolbar search field", 30, role="AXTextField", label="fabric.toolbar.search")
    app.ax("focus", SEARCH_FIELD, check=False)
    app.set(SEARCH_FIELD, text)
    return t.wait(f"suggestions under the search field for “{text}”",
                  lambda: [r for r in suggestion_rows(app) if text.lower() in labels(r).lower()], 30)


def open_results(t: Row, app: kit.App, text: str) -> None:
    """Searches `text` everywhere as Return on the field's query row does: types it, then presses the suggestion
    that searches it, and waits for the results card."""
    type_query(t, app, text)
    query = t.wait(f"the global search suggestion for “{text}”", lambda: next(
        (r for r in suggestion_rows(app) if kit.named(r, f"Show results for: {text}")), None), 30)
    if "AXPress" in query.get("actions", []):
        t.note(f"the query suggestion at {query['path']} is {query['role']} “{kit.name_of(query)}”")
        app.press(named_selector(query))
        t.wait(f"the search results for “{text}” after pressing “{labels(query)}”", lambda: results(app) is not None, 30)
        return
    field = app.find(role="AXTextField", label="fabric.toolbar.search") or {}
    if "AXConfirm" in field.get("actions", []):
        app.ax("action", SEARCH_FIELD, "AXConfirm")
        try:
            t.wait(f"the search results for “{text}” after AXConfirm on the field", lambda: results(app) is not None, 20)
            return
        except Fail:
            pass
    raise Fail(f"the search cannot be started through Accessibility: the query suggestion “{labels(query)}” is an "
               f"AXRow with the actions {query.get('actions')} and no AXPress, and AXConfirm on the search field "
               f"(actions {field.get('actions')}) opened no results card within 20 s; only the Return key submits "
               f"(see {DEFECTS}, entry 1)")


def hits(t: Row, app: kit.App, text: str, timeout: float = 60) -> List[str]:
    """Waits for result rows that contain `text` and returns every row's label."""
    found = t.wait(f"a search result containing “{text}”",
                   lambda: [labels(r) for r in (results(app) or []) if text in labels(r)], timeout)
    return found


def server_search(user: matrix.User, term: str) -> List[Dict[str, Any]]:
    """The homeserver's own answer to a message search for `term` as `user` (POST /search, room events)."""
    answer = user.call("POST", "/_matrix/client/v3/search",
                       {"search_categories": {"room_events": {"search_term": term, "keys": ["content.body"]}}})
    return answer.get("search_categories", {}).get("room_events", {}).get("results", [])


def ready(t: Row, app: kit.App, server: kit.Server, user: matrix.User) -> str:
    device = steps.sign_in(t, app, server, user)
    t.wait("the app's device keys on the server", lambda: steps.keys_uploaded(user, device), 60)
    return device


# MARK: Rows


@row("H1", "Messages in plain and encrypted rooms from the local index", unlocked=True)
def h1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    ready(t, app, server, alice)
    tag = secrets.token_hex(3)
    plain_word, secret_word = f"ferry{tag}", f"lantern{tag}"
    plain_name, secret_name = f"Plain harbour {tag}", f"Sealed harbour {tag}"
    plain_room = bob.create_room(plain_name, invite=[alice.user_id])
    alice.join(plain_room)
    plain_text = f"the {plain_word} leaves at noon"
    plain_event = bob.send_text(plain_room, plain_text)
    bob.send_text(plain_room, "nothing to find here")
    host = NioHost(t)
    try:
        peer = host.peer(bob)
        secret_room = host.call(peer, "create_room", {"name": secret_name, "invite": [alice.user_id],
                                                      "encrypted": True})["room_id"]
        alice.join(secret_room)
        host.call(peer, "sync_once", {"timeout_ms": 0})
        secret_text = f"bring the {secret_word} tonight"
        secret_event = host.call(peer, "send_text", {"room": secret_room, "body": secret_text})["event_id"]
    finally:
        host.close()
    stored = [e for e in alice.messages(secret_room, 20) if e.get("event_id") == secret_event]
    t.check(stored and stored[0]["type"] == "m.room.encrypted",
            f"nio's message in “{secret_name}” is on the server only as {stored[0]['type'] if stored else 'nothing'} "
            f"({stored[0]['content'].get('algorithm') if stored else '-'})")
    t.check(not server_search(alice, secret_word) and [r["result"]["event_id"] for r in server_search(alice, plain_word)]
            == [plain_event], f"the server's own search finds “{plain_word}” as {plain_event} and nothing for "
                              f"“{secret_word}”, so a hit for it can only come from the app's own index")
    steps.wait_shows_anywhere(t, app, plain_name, 30)
    steps.wait_shows_anywhere(t, app, secret_name, 30)
    open_results(t, app, plain_word)
    found = hits(t, app, plain_text)
    t.check(all(plain_word in f for f in found) and len(found) == 1,
            f"searching “{plain_word}”: {len(found)} result, “{found[0]}”")
    open_results(t, app, secret_word)
    found = hits(t, app, secret_text)
    note = steps.shows_anywhere(app, ENCRYPTED_NOTE)
    t.check(len(found) == 1 and secret_name in found[0],
            f"searching “{secret_word}”: the decrypted text of nio's Megolm message {secret_event}, “{found[0]}”; the "
            f"card {'says' if note else 'does not say'} “{ENCRYPTED_NOTE}”")
    alias = alice.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(secret_room)}/state")
    t.check(not any(e["type"] == "m.room.canonical_alias" for e in alias),
            "the encrypted room has no canonical address")
    app.ax("focus", SEARCH_FIELD, check=False)
    app.set(SEARCH_FIELD, f"{secret_word} in:{secret_room}")
    query = t.wait("the scoped search suggestion names the room", lambda: next(
        (r for r in suggestion_rows(app) if secret_word in labels(r) and secret_name in labels(r)
         and secret_room not in labels(r) and "AXPress" in r.get("actions", [])), None), 30)
    app.press(named_selector(query))
    hits(t, app, secret_text)
    t.wait("the scoped title, chip and search field name the room", lambda: (
        any(RESULTS_HEADER in labels(n) and secret_name in labels(n) and secret_room not in labels(n) for n in app.tree())
        and any(n["role"] == "AXPopUpButton" and secret_name in labels(n) and secret_room not in labels(n) for n in app.tree())
        and secret_name in labels(app.find(role="AXTextField", label="fabric.toolbar.search") or {})), 30)


@row("H2", "People and rooms", unlocked=True)
def h2(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    wanted = server.register(f"marisol{tag}")
    wanted.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(wanted.user_id)}/displayname",
                {"displayname": f"Marisol Quint {tag}"})
    other = server.register(f"bertrand{tag}")
    # The server's user directory lists someone who shares no room with alice only while they are in a public room.
    for person in (wanted, other):
        person.call("POST", "/_matrix/client/v3/createRoom",
                    {"preset": "public_chat", "visibility": "public", "name": f"Lobby of {person.localpart}"})
    app = t.launch(agent=False)
    ready(t, app, server, alice)
    # Rooms: two joined rooms, one matching; the toolbar's suggestions list the matching one and not the other.
    match_name, other_name = f"Orchard council {tag}", f"Quarry notes {tag}"
    for name in (match_name, other_name):
        room = server.register(f"host{secrets.token_hex(2)}").create_room(name, invite=[alice.user_id])
        alice.join(room)
        steps.wait_shows_anywhere(t, app, name, 30)
    rows = type_query(t, app, f"orchard council {tag}")
    shown = [labels(r) for r in suggestion_rows(app)]
    t.check(any(match_name in s for s in shown) and not any(other_name in s for s in shown),
            f"typing “orchard council {tag}” in the toolbar search lists the conversation “{match_name}” and not "
            f"“{other_name}”: {shown}")
    app.set(SEARCH_FIELD, "")
    # People: the server's user directory is the oracle for whom a search by name should find.
    directory = alice.call("POST", "/_matrix/client/v3/user_directory/search",
                           {"search_term": f"Marisol Quint {tag}", "limit": 10}).get("results", [])
    t.check([u["user_id"] for u in directory] == [wanted.user_id],
            f"the server's user directory finds {wanted.user_id} for “Marisol Quint {tag}”")
    new_message_sheet(t, app)
    # The people search is step 3 of New Group or Room…: a token field whose suggestions come from the people alice
    # knows and the server's user directory.
    app.menu("File/New Group or Room…")
    name = app.wait_for("the name field of New Group or Room…", 20, role="AXTextField", label="e.g. Design Review")
    app.set(f"path={name['path']}", f"People search {tag}")
    for step in (2, 3):
        app.press("role=AXButton;exact=Next")
        if step == 2:
            app.wait_for("step 2 of New Group or Room…", 20, label="2 of")
    field = app.wait_for("the people field of step 3", 20, label="Name or Matrix ID")
    t.note(f"step 3 of New Group or Room… shows the people field: {field['role']} ({field['path']}, "
           f"settable: {field.get('valueSettable')})")
    app.set(f"path={field['path']}", f"Marisol Quint {tag}")
    person = app.wait_for("a people suggestion for Marisol", 30, role="AXButton", label=f"Marisol Quint {tag}")
    steps.find_absent(app, dict(role="AXButton", label=f"Marisol Quint {tag}"), role="AXButton", label=f"bertrand{tag}")
    t.note(f"the people field suggests “{labels(person)}” (actions {person.get('actions')}) for “Marisol Quint {tag}”, "
           f"whom the server's directory lists and who shares no room with alice; it does not suggest {other.user_id}")


def new_message_sheet(t: Row, app: kit.App) -> None:
    """What File > New Message shows, as evidence: a sheet that asks for an exact Matrix ID (no people search)."""
    before = t.onscreen_windows(app.pid)
    app.menu("File/New Message")
    try:
        sheet = t.wait("the New Message sheet", lambda: app.find(role="AXSheet") or app.find(label="@name:server"), 15)
        t.note(f"File > New Message shows a sheet for an exact Matrix ID ({sheet['role']} “{labels(sheet)}”); it has no "
               f"people search")
        app.press("role=AXButton;exact=Cancel")
    except Fail:
        after = t.onscreen_windows(app.pid)
        t.note(f"File > New Message: nothing reached the Accessibility tree within 15 s; the app's on-screen windows "
               f"went from {before} to {after}")


@row("H3", "A word deep in a conversation's history is found on the device, and the server is never searched (OWNER-7)",
     unlocked=True)
def h3(t: Row) -> None:
    """The owner's order of 2026-11-22 (ledger OWNER-7): searching further back on the server is removed from the app
    completely; every conversation's history syncs in the background from sign-in, newest first, so search finds an old
    word on the device. The copy runs with that sync on, as every build does (FABRIC_SUITE_HISTORY_FETCH=on). A word 40
    messages back, past the newest page sync brings first, must be listed from the device, and nothing in the window may
    offer a server search."""
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(3)
    word, name = f"walrus{tag}", f"Archive room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    old_text = f"the {word} minutes from last spring"
    old_event = bob.send_text(room, old_text)
    for n in range(40):
        bob.send_text(room, f"later chatter {n}")
    oracle = [r["result"]["event_id"] for r in server_search(alice, word)]
    t.check(oracle == [old_event], f"the server's own search finds “{word}” as {old_event}, under 40 newer "
                                   f"messages (the app's sync asks for the newest 20 of a room first)")
    app = t.launch(agent=False, extra_env={"FABRIC_SUITE_HISTORY_FETCH": "on"})
    ready(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, name, 30)
    found: List[str] = []
    deadline = time.monotonic() + 120
    searches = 0
    while not found:
        searches += 1
        open_results(t, app, word)
        try:
            found = hits(t, app, old_text, 20)
        except Fail:
            if time.monotonic() > deadline:
                raise Fail(f"“{word}”, 40 messages back in “{name}”, was not found on the device in {searches} searches "
                           f"over 120 s with history sync on; the results listed "
                           f"{[labels(r) for r in (results(app) or [])][:5]}")
    t.check(len(found) == 1 and "on server" not in found[0],
            f"search {searches} lists one result, “{found[0]}”, the message 40 back, from the device")
    offers = [labels(n) for n in app.tree() if n.get("role") in ("AXButton", "AXLink", "AXMenuItem")
              and ("on the server" in labels(n).lower() or labels(n) == SERVER_BUTTON)]
    t.check(not offers, f"nothing in the window offers a server search (OWNER-7): {offers or 'no such control'}")
