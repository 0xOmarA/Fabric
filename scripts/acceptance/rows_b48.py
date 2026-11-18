"""B48. A Threads card says its times as how long ago, again each minute, and its New line sits above the unread
replies (threads-tab-card-unread-times fefb083ef9; Slack's Threads view).

alice starts a thread in bob's room; bob replies twice, alice's thread receipt reaches the second reply, and bob replies
twice more. In the conversation's Threads tab (its header's tab, pressed through Accessibility; the copy never comes
forward), the thread's card must show:

1. its message times as how long ago: "now" for what was just sent, never a clock time;
2. again each minute: within 80 s of the last reply a time reads "1 minute ago";
3. the New line between the second reply and the third, once the card's folded replies are shown ("Show 3 more
   replies", pressed through Accessibility: the card shows its last reply and folds the others).

Not read: the pale blue under the New line. The card's table paints it behind its rows; no element carries it and the
in-app reads see layers and views, not a table's own drawing, and a row never takes a picture of the screen.
"""

from __future__ import annotations

import json
import re
import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, row

AGO = re.compile(r"\b(now|\d+ minutes? ago|\d+ hours? ago|\d+ days? ago)\b")
CLOCK = re.compile(r"\b\d{1,2}:\d{2}\s?[AP]M\b")
NEW_LINE = "New messages"  # the card's New line, as its cell is named (2026-11-18 17:05)
MORE_REPLIES = re.compile(r"^Show \d+ more repl(y|ies)$")


def label(node: Dict[str, Any]) -> str:
    return " ".join(str(node.get(k) or "") for k in ("title", "description", "value")).translate(kit.NAME_MARKS).strip()


def card_order(labels: List[str], replies: List[str]) -> Optional[int]:
    """Where the New line stands among the card's replies: the number of replies (in `replies`' order) whose text comes
    before the first label that is the New line alone; None when the card shows no New line."""
    seen = 0
    for words in labels:
        if words == NEW_LINE or words.startswith(NEW_LINE + ","):
            return seen
        while seen < len(replies) and replies[seen] in words:
            seen += 1
    return None


def times_in(labels: List[str]) -> List[str]:
    """Every "how long ago" time the labels say, in order."""
    return [m.group(1) for words in labels for m in AGO.finditer(words)]


@row("B48", "A Threads card says its times as how long ago, again each minute, and puts its New line above the "
            "unread replies", unlocked=True)
def b48(t: Row) -> None:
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
    root_text = f"the plan for the week {tag}"
    root = alice.send_text(room, root_text)
    replies = [f"reply {n} to the plan {tag}" for n in range(1, 5)]

    def reply(text: str) -> str:
        return bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                        {"msgtype": "m.text", "body": text, "m.relates_to": {
                            "rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                            "m.in_reply_to": {"event_id": root}}})["event_id"]

    sent = [reply(replies[0]), reply(replies[1])]
    alice.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(sent[1])}",
               {"thread_id": root})
    sent += [reply(replies[2]), reply(replies[3])]
    last_sent = time.monotonic()
    tab = t.wait("the conversation header's Threads tab", lambda: app.find(role="AXRadioButton", label="Threads"), 30)
    app.press(f"path={tab['path']}")

    def card_labels() -> List[str]:
        return [label(n) for n in app.tree() if label(n)]

    def shows_card() -> Optional[List[str]]:
        labels = card_labels()
        return labels if any(replies[3] in words for words in labels) and any(root_text in w for w in labels) else None

    try:
        labels = t.wait("the Threads tab to show the thread's card with its last reply", shows_card, 30)
    finally:
        (t.folder / "threads-tab-tree.jsonl").write_text("\n".join(json.dumps(n) for n in app.tree()))
        t.note(f"the window's tree is kept in {t.folder / 'threads-tab-tree.jsonl'}")
    problems: List[str] = []
    mine = [w for w in labels if any(text in w for text in [root_text] + replies)]
    t.note(f"the card's messages read: {[w[-90:] for w in mine]}")
    said = times_in(mine)
    clock = [w for w in mine if CLOCK.search(w)]
    if not said:
        problems.append(f"no message of the card says how long ago it was sent (it read {[w[-60:] for w in mine]})")
    if clock:
        problems.append(f"{len(clock)} message(s) of the card say a clock time, not how long ago: {[w[-60:] for w in clock]}")
    if said and "now" not in said:
        problems.append(f"the card's times read {said}; what was just sent should read “now”")
    fold = next((n for n in app.tree() if n["role"] == "AXButton" and MORE_REPLIES.match(
        (n.get("description") or n.get("title") or "").translate(kit.NAME_MARKS).strip())), None)
    if fold is not None:
        t.note(f"the card folds replies behind “{fold.get('description') or fold.get('title')}”; pressed")
        app.press(f"path={fold['path']}")
        labels = t.wait("the card to show all four replies", lambda: (lambda ls: ls if all(any(r in w for w in ls) for r in replies)
                                                                       else None)(card_labels()), 15)
    position = card_order(labels, replies)
    t.note(f"the New line stands after {position} of the 4 replies" if position is not None else "the card shows no New line")
    if position != 2:
        problems.append(f"the New line should stand between the second and the third reply (alice read up to the second); "
                        + (f"it stands after {position}" if position is not None else "the card shows none"))
    try:
        t.wait("a card time to read “1 minute ago” (the times are said again each minute)",
               lambda: "1 minute ago" in times_in(card_labels()), max(5.0, 80 - (time.monotonic() - last_sent)), interval=2)
        t.note(f"a time read “1 minute ago” {time.monotonic() - last_sent:.0f} s after the last reply")
    except Fail:
        problems.append(f"no card time read “1 minute ago” within 80 s of the last reply (they read "
                        f"{times_in(card_labels())})")
    if problems:
        raise Fail(" | ".join(problems))
