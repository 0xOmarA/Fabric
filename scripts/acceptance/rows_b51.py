"""B51. In a Threads card, a message opens its thread and its time goes to the message (the owner's report, 2026-11-18
evening: a click on a message in a Threads card opened nothing, and a click on its time went nowhere).

bob starts a thread in alice's room and replies twice. In the conversation's Threads tab (its header's tab, pressed
through Accessibility):

The acceptance check runs through Accessibility while the copy stays in the background:
1. the reply's row in the card can be pressed, and the press opens its thread (the thread card);
2. the reply's time is an element of its own that can be pressed, and the press shows the reply in the conversation.

The window composition tests cover pointer clicks without activating the copy. A run with --may-come-forward can
also check real clicks on the reply and its time. The background run reports those clicks as NOT RUN.

On develop 7edf042769 (2026-11-18 18:18) the reply's row offers no press, only Show Menu and its message actions, and its
time is words inside the row's label, no element: the row fails there, as the owner reported.
"""

from __future__ import annotations

import re
import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import notify
import rows_b6 as b6
import steps
from kit import Fail, Row, row

TIME = re.compile(r"^(now|\d+ minutes? ago|\d{1,2}:\d{2}\s?[AP]M)$")


def plain(text: Optional[str]) -> str:
    return (text or "").translate(kit.NAME_MARKS).replace(" ", " ").strip()


def time_element(tree: List[Dict[str, Any]], row_path: str) -> Optional[Dict[str, Any]]:
    """The element inside a card's message row that is its time alone ("now", "8 minutes ago", "9:14 AM")."""
    return next((n for n in tree if n["path"].startswith(row_path + "/") and n["role"] == "AXLink"
                 and TIME.match(plain(n.get("description") or n.get("title") or n.get("value")))), None)


@row("B51", "In a Threads card a message opens its thread and its time goes to the message", unlocked=True)
def b51(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Threads room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    root_text = f"the plan for the launch {tag}"
    root = bob.send_text(room, root_text)
    replies = [f"reply {n} on the plan {tag}" for n in (1, 2)]
    for text in replies:
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                 {"msgtype": "m.text", "body": text, "m.relates_to": {
                     "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    reply = replies[-1]

    def show_threads() -> None:
        tab = t.wait("the conversation header's Threads tab", lambda: app.find(role="AXRadioButton", label="Threads"), 30)
        app.press(f"path={tab['path']}")

    def reply_row() -> Optional[Dict[str, Any]]:
        """The reply's row in the Threads tab's card (its table is “Threads”)."""
        tree = app.tree()
        table = next((n["path"] for n in tree if n["role"] == "AXTable" and plain(n.get("description")) == "Threads"), None)
        return next((n for n in tree if table and n["path"].startswith(table + "/") and n["role"] == "AXCell"
                     and reply in plain(n.get("description"))), None) if table else None

    def reply_in_conversation() -> bool:
        # Messages shows the conversation and the reply sits in its thread card beside it.
        return bool(app.find(role="AXTable", label="Messages") and b6.card_shows(app, reply))

    show_threads()
    cell = t.wait("the reply's row in the Threads card", reply_row, 30)
    actions = [a.split("\n")[0] for a in cell.get("actions") or []]
    t.note(f"the reply's row “{plain(cell.get('description'))}” offers {actions}")
    problems: List[str] = []

    # 1. The row pressed as VoiceOver presses it opens its thread.
    if "AXPress" not in actions:
        problems.append(f"the reply's row in the card offers no press (it offers {actions}): neither VoiceOver nor a "
                        f"click it stands for can open its thread from the card")
    else:
        kit.act_on_message(app, "press the reply in the card", reply_row, lambda query, _: app.press(query))
        try:
            t.wait("the thread card to show the pressed reply", lambda: b6.card_shows(app, reply), 15)
            t.note("pressing the reply in the card opened its thread at the reply")
        except Fail as failure:
            problems.append(f"pressing the reply in the card opened no thread: {failure}")
        show_threads()
        cell = t.wait("the reply's row in the Threads card again", reply_row, 30)

    # 2. The time pressed shows the reply in the conversation.
    stamp = time_element(app.tree(), cell["path"])
    if stamp is None:
        problems.append(f"the reply's time is no element of its own in the card (the row reads "
                        f"“{plain(cell.get('description'))}”): nothing can be pressed or clicked to go to the message")
    elif "AXPress" not in stamp.get("actions", []):
        problems.append(f"the reply's time link offers no press (it offers {stamp.get('actions')})")
    else:
        kit.act_on_message(app, "press the reply's time", reply_row, lambda query, _: app.press(query),
                           part=lambda message: time_element(app.tree(), message["path"]))
        try:
            t.wait("the reply to show in the conversation after its time was pressed",
                   reply_in_conversation, 15)
            t.note("pressing the reply's time showed it in the conversation")
        except Fail as failure:
            problems.append(f"pressing the reply's time did not show it in the conversation: {failure}")

    # 3 and 4. Real clicks, with the copy in front only.
    try:
        front = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        t.note(f"[real clicks] {refusal}")
        front = None
    if front is not None:
        try:
            t.wait("the copy to be the frontmost application", lambda: notify.int_frontmost() == app.pid, 10)
            show_threads()
            kit.act_on_message(app, "click the reply in the card", reply_row, lambda query, _: app.click(query))
            t.wait("the thread card to show the clicked reply", lambda: b6.card_shows(app, reply), 15)
            show_threads()
            kit.act_on_message(app, "click the reply's time", reply_row, lambda query, _: app.click(query),
                               part=lambda message: time_element(app.tree(), message["path"]))
            t.wait("the reply to show in the conversation after its time was clicked", reply_in_conversation, 15)
        finally:
            notify.give_back(front)
    if problems:
        raise Fail(" | ".join(problems))
