"""B6. Threads: reply in a thread, the thread list, a thread's unread state.

Both directions. Alice uses the app: she starts a thread on bob's message from the row's Reply in Thread action, writes
in the thread card's composer twice, and the server shows each reply's thread relation (rel_type m.thread to the root,
the reply fallback to the newest event of the thread) and lists the thread as one alice took part in. Bob uses the
server's API: he replies in a thread under a root alice wrote from her other device (a thread she follows, by Fabric's
rule: she wrote its root), and the app shows the reply count under that root, shows the reply in the thread card,
lists the thread under View › Threads, and marks the thread unread until it is opened. Then bob replies in a thread
under his own root, which alice does not follow (she neither wrote in it nor was mentioned): the thread list does not
mark it unread and the conversation's row counts nothing for it (the owner's report R18).

The copy runs with a stand-in person looking at its window (`attention="attended"`, `FABRIC_SUITE_ATTENTION`), so the
receipt gate is open as for someone reading: the thread's read receipt is the app's to send once the thread is opened,
and none before.
"""

from __future__ import annotations

import json
import re
import secrets

import uuid
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_b8 as b8
import steps
from kit import Row, row


# MARK: The server's side


def send_in_thread(user: matrix.User, room: str, root: str, latest: str, text: str) -> str:
    """`user` replies in the thread of `root` as the spec's threading module says a client does: rel_type m.thread to
    the root, and the reply fallback to `latest`, the thread's newest event, marked as a fallback."""
    content = {"msgtype": "m.text", "body": text,
               "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                "m.in_reply_to": {"event_id": latest}}}
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                     content)["event_id"]


def event(user: matrix.User, room: str, event_id: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(event_id)}")


def thread_relations(user: matrix.User, room: str, root: str) -> List[Dict[str, Any]]:
    """The events the server relates to `root` as thread replies, newest first."""
    return user.call("GET", f"/_matrix/client/v1/rooms/{matrix.quote(room)}/relations/{matrix.quote(root)}/m.thread"
                            f"?dir=b&limit=50").get("chunk", [])


def threads(user: matrix.User, room: str, include: str = "all") -> List[str]:
    """The roots of the room's threads as the server lists them to `user` (`include=participated`: only threads the
    user took part in)."""
    chunk = user.call("GET", f"/_matrix/client/v1/rooms/{matrix.quote(room)}/threads?include={include}").get("chunk", [])
    return [e["event_id"] for e in chunk]


def in_thread(relates: Dict[str, Any], root: str) -> bool:
    """Whether an event's m.relates_to puts it in the thread of `root` (spec threading: rel_type m.thread)."""
    return relates.get("rel_type") == "m.thread" and relates.get("event_id") == root


def falls_back_to(relates: Dict[str, Any], latest: str) -> bool:
    """Whether a thread event's reply fallback points at `latest`, marked as a fallback (is_falling_back)."""
    return relates.get("is_falling_back") is True and relates.get("m.in_reply_to", {}).get("event_id") == latest


def text_replies(user: matrix.User, room: str, sender: str, body: str) -> List[Dict[str, Any]]:
    return [e for e in user.messages(room, 100)
            if e.get("type") == "m.room.message" and e.get("sender") == sender and e.get("content", {}).get("body") == body]


class Receipts:
    """Read receipts in `room` as another user's /sync shows them: {(user, event): [thread_id or None, ...]}."""

    def __init__(self, user: matrix.User, room: str):
        self.user = user
        self.room = room
        flt = {"room": {"rooms": [room], "timeline": {"limit": 1}, "state": {"lazy_load_members": True},
                        "ephemeral": {"types": ["m.receipt"]}},
               "presence": {"types": []}, "account_data": {"types": []}}
        self.filter = matrix.quote(json.dumps(flt, separators=(",", ":")))
        self.since: Optional[str] = None
        self.seen: Dict[tuple, List[Optional[str]]] = {}

    def poll(self) -> Dict[tuple, List[Optional[str]]]:
        path = f"/_matrix/client/v3/sync?timeout=0&filter={self.filter}" + (f"&since={self.since}" if self.since else "")
        answer = self.user.call("GET", path)
        self.since = answer.get("next_batch", self.since)
        room = answer.get("rooms", {}).get("join", {}).get(self.room, {})
        for item in room.get("ephemeral", {}).get("events", []):
            if item.get("type") != "m.receipt":
                continue
            for event_id, kinds in item.get("content", {}).items():
                for kind in ("m.read", "m.read.private"):
                    for reader, receipt in kinds.get(kind, {}).items():
                        self.seen.setdefault((reader, event_id), []).append(receipt.get("thread_id"))
        return self.seen

    def threads_of(self, reader: str, event_id: str) -> List[Optional[str]]:
        return self.poll().get((reader, event_id), [])

    def reads_thread(self, reader: str, event_id: str, root: str) -> bool:
        """Whether `reader` sent a read receipt for `event_id` that covers the thread of `root`: one with that thread's
        id, or an unthreaded one (spec: it covers every thread)."""
        return any(thread in (root, None) for thread in self.threads_of(reader, event_id))


def server_thread_unread(user: matrix.User, room: str) -> Optional[Dict[str, Any]]:
    """The server's own count of `user`'s unread thread notifications in `room` (spec `unread_thread_notifications`),
    from a /sync of the runner's own device of `user`; None when the server does not count per thread."""
    flt = {"room": {"rooms": [room], "timeline": {"limit": 1, "unread_thread_notifications": True}}}
    answer = user.call("GET", "/_matrix/client/v3/sync?timeout=0&filter=" + matrix.quote(json.dumps(flt)))
    joined = answer.get("rooms", {}).get("join", {}).get(room, {})
    return joined.get("unread_thread_notifications")


# MARK: The window's side


def node_with(app: kit.App, text: str, role: Optional[str] = None, under: str = "") -> Optional[Dict[str, Any]]:
    """The first element whose title, description or value holds `text` (and of `role`, and below the path `under`)."""
    for node in app.tree():
        if role and node["role"] != role:
            continue
        if under and not node["path"].startswith(under + "/"):
            continue
        if any(text in (node.get(k) or "") for k in ("title", "description", "value")):
            return node
    return None


def message_row(app: kit.App, text: str, table: str = "Messages") -> Optional[Dict[str, Any]]:
    """The message of the conversation's transcript (the table labelled Messages, outside the thread card) whose label
    holds `text`: the element inside a table row that carries the label and the row's actions."""
    tree = app.tree()
    card = thread_card_in(tree)
    # The transcript's table may carry its name as title or description; and while the thread card is open, an
    # element of it can hold the conversation's table too, so a table inside the card counts when it is the only one
    # (the lander's probe of 2026-11-28, 1128-011850-839d: the root read "…, 1 reply in thread" and the row found no
    # table outside the card).
    named = [n for n in tree if n["role"] == "AXTable" and table in (n.get("description"), n.get("title"))]
    outside = [n for n in named if not (card and n["path"].startswith(card["path"] + "/"))]
    tables = [n["path"] for n in (outside or named)]
    for node in tree:
        if not any(node["path"].startswith(p + "/") for p in tables) or node["role"] in ("AXRow", "AXTable"):
            continue
        if text in (node.get("description") or "") and node.get("actions"):
            return node
    return None


def thread_card(app: kit.App) -> Optional[Dict[str, Any]]:
    """The thread card's body, labelled “Thread” or “Thread, N replies”."""
    return thread_card_in(app.tree())


def thread_card_in(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The thread card in an existing tree, so its path and its children come from one read."""
    return next((n for n in tree if n["role"] == "AXGroup"
                 and (n.get("description") == "Thread" or (n.get("description") or "").startswith("Thread, "))), None)


def custom_action(node: Dict[str, Any], name: str) -> Optional[str]:
    """The AX action name under which `node` offers the custom action `name` ("Name:<name>\\nTarget:…")."""
    for action in node.get("actions", []):
        if action == name or action.startswith(f"Name:{name}\n") or action == f"Name:{name}":
            return action
    return None


def card_shows(app: kit.App, text: str) -> bool:
    return card_shows_in(app.tree(), text)


def card_shows_in(tree: List[Dict[str, Any]], text: str) -> bool:
    """Whether the thread card in this tree contains the fixture text."""
    card = thread_card_in(tree)
    return bool(card and any(n["path"].startswith(card["path"] + "/")
                             and any(text in (n.get(k) or "") for k in ("title", "description", "value")) for n in tree))


def card_words(app: kit.App) -> List[str]:
    card = thread_card(app)
    tree = app.tree()
    return [" ".join(n.get(k) or "" for k in ("title", "description", "value")).strip()[:100] for n in tree
            if card and n["path"].startswith(card["path"] + "/") and any(n.get(k) for k in ("title", "description", "value"))]


def thread_composer(app: kit.App) -> Optional[Dict[str, Any]]:
    card = thread_card(app)
    if not card:
        return None
    return next((n for n in app.tree() if n["role"] == "AXTextArea" and n["path"].startswith(card["path"] + "/")), None)


def thread_send(app: kit.App) -> Optional[Dict[str, Any]]:
    card = thread_card(app)
    if not card:
        return None
    return next((n for n in app.tree() if n["role"] == "AXButton" and kit.named(n, "Send")
                 and n["path"].startswith(card["path"] + "/")), None)


def reply_in_thread(t: Row, app: kit.App, text: str) -> str:
    """Opens the thread of the conversation's message holding `text` the ways the window offers one after the other:
    the message's own Reply in Thread action, then Conversation › Reply in Thread… with its row selected. Returns the
    way that opened the thread card; fails when neither did. What each way answered goes into the evidence."""
    node = t.wait(f"the message “{text}” in the conversation", lambda: message_row(app, text), 15)
    action = custom_action(node, "Reply in Thread")
    if action:
        performed = kit.act_on_message(app, f"Reply in Thread on “{text}”", lambda: message_row(app, text),
                                       lambda query, found: app.ax("action", query,
                                                                   custom_action(found, "Reply in Thread") or action,
                                                                   check=False),
                                       last_seen=node["path"])
        answer = "performed" if performed.returncode == 0 else performed.stderr.strip().splitlines()[-1]
        try:
            t.wait("the thread card after the message's Reply in Thread action", lambda: thread_card(app), 15)
            t.note(f"the message's Reply in Thread action answered “{answer}” and opened the thread card")
            return "the message's Reply in Thread action"
        except kit.Fail:
            t.note(f"the message's Reply in Thread action answered “{answer}” and no thread card opened in 15 s")
    # Read back: the menu acts on the selected row, whichever it is.
    kit.act_on_message(app, f"the selection of “{text}” for Conversation › Reply in Thread…", lambda: message_row(app, text),
                       lambda query, _: app.select(query), last_seen=node["path"], read_back=True)
    app.menu("Conversation/Reply in Thread…")
    try:
        t.wait("the thread card after Conversation › Reply in Thread…", lambda: thread_card(app), 15)
    except kit.Fail:
        raise kit.Fail("neither the message's Reply in Thread action nor Conversation › Reply in Thread… with its row "
                       "selected opened the thread card") from None
    return "Conversation › Reply in Thread…"


def write_in_thread(t: Row, app: kit.App, text: str) -> None:
    composer = t.wait("the thread card's composer", lambda: thread_composer(app), 15)
    app.set(f"path={composer['path']}", text)
    button = t.wait("the thread card's Send button", lambda: thread_send(app), 10)
    app.press(f"path={button['path']}")


def thread_list_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The rows of View › Threads: the table labelled Threads and the text of each row."""
    tree = app.tree()
    table = next((n for n in tree if n["role"] == "AXTable" and n.get("description") == "Threads"), None)
    if not table:
        return []
    rows = [n for n in tree if n["role"] == "AXRow" and n["path"].startswith(table["path"] + "/")]
    found = []
    for r in rows:
        words = [n.get(k) for n in tree if n["path"].startswith(r["path"] + "/") or n["path"] == r["path"]
                 for k in ("title", "description", "value") if n.get(k)]
        found.append({"path": r["path"], "text": " | ".join(words)})
    return found


def card_target(app: kit.App, row: Dict[str, Any], text: str) -> Optional[Dict[str, Any]]:
    """The element inside the thread list's row `row` that says `text` (a card top's press target); None when none does."""
    return next((n for n in app.tree() if n["path"].startswith(row["path"] + "/") and text in plain(n.get("description"))), None)


def one_reply(node: Optional[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """`node` when its label gives the thread one reply, none of it new ("1 reply", or the app's "1 replies in
    thread"): a thread the person does not follow, or one they have read (the owner's report R18, DESIGN.md "New
    replies")."""
    words = plain(node.get("description")) if node else ""
    return node if re.search(r"\b1 repl", words) and not re.search(r"\bnew repl", words) else None


def one_new_reply(node: Optional[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """`node` when its label says the thread has one reply the person has not read: "1 new reply", which a thread
    they follow shows until they open it (the owner's report R18, DESIGN.md "New replies")."""
    return node if node and re.search(r"\b1 new reply\b", plain(node.get("description"))) else None


def say_replies(t: Row, app: kit.App) -> None:
    """Notes every element whose words mention replies, for a failed wait on a replies bar."""
    for node in app.tree():
        words = " ".join(node.get(k) or "" for k in ("title", "description", "value"))
        if "repl" in words.lower():
            t.note(f"seen: {node['path']} {node['role']} “{words.strip()[:160]}”")


def room_row_label(app: kit.App, name: str) -> str:
    """The room list row's label ("name, N unread, …"), found through its cell."""
    return next((n.get("description", "") for n in app.tree() if n["role"] == "AXRow" and name in n.get("description", "")), "")


# MARK: The row


@row("B6", "Threads: reply in thread, thread list, thread unread", unlocked=True)
def b6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Thread room {tag}"
    steps.open_room(t, app, alice, bob, name)
    room = t.room

    # The app starts a thread on bob's message and replies in it twice.
    root_a_text = f"root for alice {secrets.token_hex(3)}"
    root_a = bob.send_text(room, root_a_text)
    steps.wait_transcript_shows(t, app, name, root_a_text)
    row_a = t.wait("the conversation's row of bob's root", lambda: message_row(app, root_a_text), 15)
    t.check(custom_action(row_a, "Reply in Thread") is not None,
            f"the row of “{root_a_text}” offers Reply in Thread to Accessibility "
            f"(actions: {[a.split(chr(10))[0] for a in row_a.get('actions', [])]})")
    how = reply_in_thread(t, app, root_a_text)
    t.note(f"{how} on bob's message opened the thread card")

    first_text = f"first thread reply {secrets.token_hex(3)}"
    write_in_thread(t, app, first_text)
    first = t.wait(f"alice's “{first_text}” on the server", lambda: text_replies(bob, room, alice.user_id, first_text), 20)[0]
    relates = event(bob, room, first["event_id"]).get("content", {}).get("m.relates_to", {})
    t.check(in_thread(relates, root_a),
            f"alice's first reply {first['event_id']} relates to the root as a thread: {json.dumps(relates)}")
    t.check(falls_back_to(relates, root_a),
            "its reply fallback points at the root, the thread's newest event then, marked is_falling_back")

    second_text = f"second thread reply {secrets.token_hex(3)}"
    write_in_thread(t, app, second_text)
    second = t.wait(f"alice's “{second_text}” on the server", lambda: text_replies(bob, room, alice.user_id, second_text), 20)[0]
    relates = event(bob, room, second["event_id"]).get("content", {}).get("m.relates_to", {})
    t.check(in_thread(relates, root_a) and falls_back_to(relates, first["event_id"]),
            f"alice's second reply {second['event_id']} is in the same thread with its fallback at her first reply: "
            f"{json.dumps(relates)}")
    replies = [e["event_id"] for e in thread_relations(bob, room, root_a)]
    t.check(replies[:2] == [second["event_id"], first["event_id"]],
            f"the server's thread relations of the root list exactly alice's two replies, newest first: {replies}")
    t.check(root_a in threads(alice, room, "participated"),
            "the server lists the thread among those alice took part in (/threads?include=participated)")
    t.wait("the thread card to show both of alice's replies",
           lambda: card_shows(app, first_text) and card_shows(app, second_text), 15)
    t.check(message_row(app, root_a_text) is not None and message_row(app, first_text) is None
            and message_row(app, second_text) is None,
            "the thread card shows both replies, and the conversation beside it shows the root and neither reply as a "
            "message")
    app.press("role=AXButton;exact=Close Thread")
    t.wait("the thread card to close", lambda: thread_card(app) is None, 10)

    # Bob replies over the API in a thread whose root alice wrote from her other device; the app shows it, lists it,
    # and marks it unread until it is opened.
    receipts = Receipts(bob, room)
    receipts.poll()
    root_b_text = f"root for bob {secrets.token_hex(3)}"
    root_b = alice.send_text(room, root_b_text)
    steps.wait_transcript_shows(t, app, name, root_b_text)
    reply_b_text = f"bob in the thread {secrets.token_hex(3)}"
    reply_b = send_in_thread(bob, room, root_b, root_b, reply_b_text)
    try:
        shown = t.wait("bob's root to read “1 new reply” in the conversation (alice follows the thread: she wrote its root)",
                       lambda: one_new_reply(message_row(app, root_b_text)), 30)
    except kit.Fail:
        say_replies(t, app)
        raise
    t.note(f"bob's thread reply {reply_b} gave his root the label “{shown.get('description')}”")
    bar = node_with(app, "1 new repl", role="AXButton")
    t.note(f"the replies bar as a button of its own: {'“' + bar.get('description', '') + '”' if bar else 'not exposed'}")
    t.check(message_row(app, root_b_text) is not None and message_row(app, reply_b_text) is None,
            "the conversation shows bob's root and not his thread reply as a message of its own")
    t.check(not receipts.reads_thread(alice.user_id, reply_b, root_b),
            "before the thread is opened the server holds no read receipt of alice's for bob's reply in that thread")
    unread_before = thread_count(server_thread_unread(alice, room), root_b)
    t.note(f"the server counts {unread_before} unread notification(s) for alice in bob's thread before it is opened")
    problems: List[str] = []

    listed = open_thread_list(t, app, root_b_text)
    if listed is None:
        problems.append("the room's thread list cannot be opened: View has no Threads item and the conversation "
                        "header's Threads tab opens nothing")
        marked_before = False
    else:
        if not re.search(r"\b1 (new )?repl", plain(listed["text"])):
            problems.append(f"the thread list's row for bob's thread gives no reply count of 1: “{listed['text']}”")
        if not any(root_a_text in r["text"] for r in thread_list_rows(app)):
            problems.append("the thread list does not list the thread alice started")
        marked_before = unread_mark(listed["text"])
        t.note(f"the thread list's row reads “{listed['text']}”; marked unread: {marked_before}")

    if listed is not None:
        # Selecting a card opens nothing (selecting is not reading: the thread's receipt goes when it opens); its top,
        # the first row holding the root's words, opens the thread on a press, as the card menu's View thread does. The
        # row is pressed through the element inside it that says the thread (a table's row is never the element).
        target = card_target(app, listed, root_b_text)
        app.press(f"path={target['path'] if target else listed['path']}")
        how = "pressing its card in the thread list" + ("" if target else " (no element inside the row says the thread)")
    else:
        how = reply_in_thread(t, app, root_b_text) + " on bob's root (the thread list being unreachable)"
    try:
        t.wait("the thread card to show bob's reply", lambda: card_shows(app, reply_b_text), 30)
    except kit.Fail:
        card = thread_card(app)
        t.note(f"opened by {how}; thread card: {card['description'] if card else 'none'}; its words: "
               f"{[w for w in (card_words(app) if card else [])][:12]}")
        raise
    t.note(f"opened bob's thread by {how}; the card shows his reply")

    try:
        t.wait("alice's read receipt for bob's reply in his thread on the server",
               lambda: receipts.reads_thread(alice.user_id, reply_b, root_b), 45)
        t.note(f"the server shows alice's read receipt for {reply_b} (thread ids "
               f"{receipts.threads_of(alice.user_id, reply_b)}; None is unthreaded)")
    except kit.Fail:
        seen = {k: v for k, v in receipts.poll().items() if k[0] == alice.user_id}
        problems.append(f"no read receipt of alice's covering bob's reply reached the server within 45 s of opening "
                        f"the thread (alice's receipts the server shows: {seen or 'none'}), with the copy's stand-in "
                        f"person attending its window")
    try:
        t.wait("bob's root to read “1 reply” again once alice has read his thread",
               lambda: one_reply(message_row(app, root_b_text)), 30)
    except kit.Fail:
        row_b = message_row(app, root_b_text)
        problems.append(f"bob's root still does not read “1 reply” after alice opened his thread: "
                        f"“{plain(row_b.get('description')) if row_b else 'no row'}”")
    unread_after = thread_count(server_thread_unread(alice, room), root_b)
    t.note(f"the server counts {unread_after} unread notification(s) for alice in bob's thread after it was opened")
    if not (unread_before and unread_after == 0):
        problems.append(f"the server's unread count of bob's thread went from {unread_before} to {unread_after}, "
                        f"not from 1 to 0, when alice opened it")

    if listed is not None:
        after = open_thread_list(t, app, root_b_text)
        if not (marked_before and after and not unread_mark(after["text"])):
            problems.append(f"the thread list does not mark bob's thread unread until it is opened (before: "
                            f"“{listed['text']}”, after: “{after['text'] if after else '-'}”)")
    else:
        problems.append("no thread is marked unread anywhere in the window: the only thread list is unreachable and "
                        "the conversation's label for the root says only its reply count")
    # Bob's own thread, which alice does not follow: no unread mark in the thread list, no count on the conversation's
    # row (R18: a reply in a thread the person does not follow counts nowhere).
    if listed is not None:
        messages = app.find(role="AXRadioButton", exact="Messages")
        if messages:
            app.press(f"path={messages['path']}")
        root_c_text = f"bob's own root {secrets.token_hex(3)}"
        root_c = bob.send_text(room, root_c_text)
        steps.wait_transcript_shows(t, app, name, root_c_text)
        reply_c = send_in_thread(bob, room, root_c, root_c, f"bob alone in his thread {secrets.token_hex(3)}")
        t.wait("bob's own root to read “1 reply” in the conversation", lambda: one_reply(message_row(app, root_c_text)), 30)

        def counted() -> List[str]:
            return [label for label in b8.sidebar_labels(app, name) if re.search(r"\d+ unread|unread messages", label)]
        try:
            t.wait("the conversation's row to count nothing once bob's root is read", lambda: not counted(), 30)
            t.note(f"the conversation's row with bob's reply in his own thread: {b8.sidebar_labels(app, name)}")
        except kit.Fail:
            problems.append(f"the conversation's row counts bob's reply in a thread alice does not follow: {counted()}")
        own = open_thread_list(t, app, root_c_text)
        t.note(f"bob's own thread ({reply_c}) in the thread list: “{own['text'] if own else '-'}”")
        if own is None or unread_mark(own["text"]):
            problems.append(f"the thread list marks bob's own thread unread, or does not list it, though alice does not "
                            f"follow it: “{own['text'] if own else '-'}”")
    for problem in problems:
        t.note("PROBLEM: " + problem)
    t.check(not problems, f"{len(problems)} of the thread list and unread checks failed (above)")


def thread_count(counts: Optional[Dict[str, Any]], root: str) -> int:
    """The notification count the server's unread_thread_notifications gives the thread of `root`."""
    return int(((counts or {}).get(root) or {}).get("notification_count", 0))


def open_thread_list(t: Row, app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """Opens the room's thread list by every way the window offers (View › Threads, then the conversation header's
    Threads tab) and returns its first row holding `text` (a thread's card top, which says the thread's root, reply
    count and unread state); None when no list holding it appears."""
    view = app.ax("menu", "View/Threads", check=False)
    if view.returncode != 0:
        t.note("View has no Threads item")
        tab = app.find(exact="Threads")
        if not tab or tab["role"] in ("AXMenuItem", "AXMenuBarItem"):
            t.note("the window shows no Threads tab")
            return None
        app.press(f"path={tab['path']}")
        t.note(f"pressed the header's Threads tab ({tab['role']} {tab['path']})")
    try:
        return t.wait("the thread list to list bob's thread",
                      lambda: next((r for r in thread_list_rows(app) if text in r["text"]), None), 20)
    except kit.Fail:
        t.note(f"no thread list appeared: tables seen {[n.get('description') for n in app.tree() if n['role'] == 'AXTable']}")
        messages = app.find(role="AXRadioButton", exact="Messages")
        if messages:
            app.press(f"path={messages['path']}")
            t.note("pressed the header's Messages tab to go back to the conversation")
        return None


def plain(text: Optional[str]) -> str:
    """`text` without the invisible direction marks the app wraps names and numbers in (U+2066 to U+2069)."""
    return re.sub("[\u2066-\u2069]", "", text or "")


def unread_mark(text: str) -> bool:
    """Whether a thread list row's words mark it unread."""
    return "unread" in plain(text).lower()
