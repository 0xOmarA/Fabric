"""B6. Threads: reply in a thread, the thread list, a thread's unread state.

Both directions. Alice uses the app: she starts a thread on bob's message from the row's Reply in Thread action, writes
in the thread card's composer twice, and the server shows each reply's thread relation (rel_type m.thread to the root,
the reply fallback to the newest event of the thread) and lists the thread as one alice took part in. Bob uses the
server's API: he replies in a thread under another root, and the app shows the reply count under that root, shows the
reply in the thread card, lists the thread under View › Threads, and marks the thread unread until it is opened.
"""

from __future__ import annotations

import json
import secrets

import uuid
from typing import Any, Dict, List, Optional

import kit
import matrix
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


def message_row(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The conversation's row whose accessibility label holds `text`, outside the thread card."""
    card = thread_card(app)
    for node in app.tree():
        if node["role"] != "AXRow" or text not in (node.get("description", "") + node.get("title", "")):
            continue
        if card and node["path"].startswith(card["path"] + "/"):
            continue
        return node
    return None


def thread_card(app: kit.App) -> Optional[Dict[str, Any]]:
    """The thread card's body, labelled “Thread” or “Thread, N replies”."""
    return next((n for n in app.tree() if n["role"] == "AXGroup"
                 and (n.get("description") == "Thread" or n.get("description", "").startswith("Thread, "))), None)


def custom_action(node: Dict[str, Any], name: str) -> Optional[str]:
    """The AX action name under which `node` offers the custom action `name` ("Name:<name>\\nTarget:…")."""
    for action in node.get("actions", []):
        if action == name or action.startswith(f"Name:{name}\n") or action == f"Name:{name}":
            return action
    return None


def card_shows(app: kit.App, text: str) -> bool:
    card = thread_card(app)
    return bool(card and node_with(app, text, under=card["path"]))


def thread_composer(app: kit.App) -> Optional[Dict[str, Any]]:
    card = thread_card(app)
    if not card:
        return None
    return next((n for n in app.tree() if n["role"] == "AXTextArea" and n["path"].startswith(card["path"] + "/")), None)


def thread_send(app: kit.App) -> Optional[Dict[str, Any]]:
    card = thread_card(app)
    if not card:
        return None
    return next((n for n in app.tree() if n["role"] == "AXButton" and n.get("description") == "Send"
                 and n["path"].startswith(card["path"] + "/")), None)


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


def room_row_label(app: kit.App, name: str) -> str:
    """The room list row's label ("name, N unread, …"), found through its cell."""
    return next((n.get("description", "") for n in app.tree() if n["role"] == "AXRow" and name in n.get("description", "")), "")


# MARK: The row


@row("B6", "Threads: reply in thread, thread list, thread unread", unlocked=True)
def b6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Thread room {tag}"
    steps.open_room(t, app, alice, bob, name)
    room = t.room

    # The app starts a thread on bob's message and replies in it twice.
    root_a_text = f"root for alice {secrets.token_hex(3)}"
    root_a = bob.send_text(room, root_a_text)
    steps.wait_shows(t, app, root_a_text)
    row_a = t.wait("the conversation's row of bob's root", lambda: message_row(app, root_a_text), 15)
    action = custom_action(row_a, "Reply in Thread")
    t.check(action is not None, f"the row of “{root_a_text}” offers Reply in Thread to Accessibility "
                                f"(actions: {[a.split(chr(10))[0] for a in row_a.get('actions', [])]})")
    app.ax("action", f"path={row_a['path']}", action)
    t.wait("the thread card to open", lambda: thread_card(app), 15)
    t.note("Reply in Thread on bob's row opened the thread card")

    first_text = f"first thread reply {secrets.token_hex(3)}"
    write_in_thread(t, app, first_text)
    first = t.wait(f"alice's “{first_text}” on the server", lambda: text_replies(bob, room, alice.user_id, first_text), 20)[0]
    relates = event(bob, room, first["event_id"]).get("content", {}).get("m.relates_to", {})
    t.check(relates.get("rel_type") == "m.thread" and relates.get("event_id") == root_a,
            f"alice's first reply {first['event_id']} relates to the root as a thread: {json.dumps(relates)}")
    t.check(relates.get("is_falling_back") is True and relates.get("m.in_reply_to", {}).get("event_id") == root_a,
            "its reply fallback points at the root, the thread's newest event then, marked is_falling_back")

    second_text = f"second thread reply {secrets.token_hex(3)}"
    write_in_thread(t, app, second_text)
    second = t.wait(f"alice's “{second_text}” on the server", lambda: text_replies(bob, room, alice.user_id, second_text), 20)[0]
    relates = event(bob, room, second["event_id"]).get("content", {}).get("m.relates_to", {})
    t.check(relates.get("rel_type") == "m.thread" and relates.get("event_id") == root_a
            and relates.get("is_falling_back") is True
            and relates.get("m.in_reply_to", {}).get("event_id") == first["event_id"],
            f"alice's second reply {second['event_id']} is in the same thread with its fallback at her first reply: "
            f"{json.dumps(relates)}")
    replies = [e["event_id"] for e in thread_relations(bob, room, root_a)]
    t.check(replies[:2] == [second["event_id"], first["event_id"]],
            f"the server's thread relations of the root list exactly alice's two replies, newest first: {replies}")
    t.check(root_a in threads(alice, room, "participated"),
            "the server lists the thread among those alice took part in (/threads?include=participated)")
    t.wait("the thread card to show both of alice's replies",
           lambda: card_shows(app, first_text) and card_shows(app, second_text), 15)
    t.check(message_row(app, first_text) is None and message_row(app, second_text) is None,
            "the thread card shows both replies, and the conversation beside it shows neither as a message")
    app.press("role=AXButton;exact=Close Thread")
    t.wait("the thread card to close", lambda: thread_card(app) is None, 10)

    # Bob replies in a thread over the API; the app shows it, lists it, and marks it unread until it is opened.
    receipts = Receipts(bob, room)
    receipts.poll()
    root_b_text = f"root for bob {secrets.token_hex(3)}"
    root_b = bob.send_text(room, root_b_text)
    steps.wait_shows(t, app, root_b_text)
    reply_b_text = f"bob in the thread {secrets.token_hex(3)}"
    reply_b = send_in_thread(bob, room, root_b, root_b, reply_b_text)
    took = t.wait("the root's row to show “1 reply”", lambda: node_with(app, "1 reply", role="AXButton"), 20)
    t.note(f"bob's thread reply {reply_b} gave his root's row the replies bar “{took.get('description')}”")
    t.check(message_row(app, reply_b_text) is None,
            "the conversation does not show bob's thread reply as a message of its own")
    t.check(not [r for r in receipts.threads_of(alice.user_id, reply_b) if r == root_b],
            "before the thread is opened the server holds no read receipt of alice's for bob's reply in that thread")
    unread_before = server_thread_unread(alice, room)
    t.note(f"the server's unread_thread_notifications for alice before opening: {unread_before}")

    app.menu("View/Threads")
    listed = t.wait("View › Threads to list bob's thread",
                    lambda: [r for r in thread_list_rows(app) if root_b_text in r["text"]], 20)[0]
    t.check("1 reply" in listed["text"], f"the thread list's row reads “{listed['text']}”")
    t.check(any(root_a_text in r["text"] for r in thread_list_rows(app)),
            "the thread list also lists the thread alice started")
    marked_before = unread_mark(listed["text"])
    t.note(f"before opening, bob's thread in the list is marked unread: {marked_before}")

    app.select(f"path={listed['path']}")
    t.wait("the thread card to show bob's reply", lambda: card_shows(app, reply_b_text), 20)
    t.note("choosing the thread in the list opened the card, which shows bob's reply")
    t.wait("alice's threaded read receipt for bob's reply on the server",
           lambda: root_b in receipts.threads_of(alice.user_id, reply_b), 30)
    t.note(f"the server shows alice's read receipt for {reply_b} with thread_id {root_b}")
    app.menu("View/Threads")
    after = t.wait("the thread list again", lambda: [r for r in thread_list_rows(app) if root_b_text in r["text"]], 20)[0]
    t.check(marked_before and not unread_mark(after["text"]),
            f"the thread list marks bob's thread unread until it is opened (before: “{listed['text']}”; "
            f"after: “{after['text']}”)")


def unread_mark(text: str) -> bool:
    """Whether a thread list row's words mark it unread."""
    return "unread" in text.lower()
