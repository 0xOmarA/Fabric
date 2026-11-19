"""B43: reading a conversation clears its count in the sidebar (the owner's report R18, 2026-11-17; the cause, proven on
two servers, was replies in threads: the count added up replies in every thread of the room, which reading the
conversation cannot clear; fixed on `thread-replies-off-the-row`).

While alice's Fabric shows another conversation, bob writes in "the counted room": a thread alice never took part in
(REPLIES replies), a thread alice replied in before (so she follows it; FOLLOWED replies arrive after hers), and one
ordinary message. Checked, through Accessibility only:
(a) the sidebar's count for the room does not count the replies of the thread alice does not follow: it stays below
    REPLIES (the report's count added them up);
(b) opening the conversation clears the count, and it stays cleared when alice goes back to the other conversation;
(c) the followed thread's bar under its first message says "N new replies"; opening its thread card clears the word
    "new" from that bar.
Nothing comes to the front; the sidebar and the thread are opened through Accessibility, each found again just before.
"""

from __future__ import annotations

import re
import secrets
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_b6 as b6
import rows_b8 as b8
import steps
from kit import Fail, Row, row

REPLIES = 12
FOLLOWED = 3


def count_of(labels: List[str]) -> Optional[int]:
    """The unread count a sidebar row's label says ("name, 3 unread, …"), None when it says none."""
    for label in labels:
        found = re.search(r"(\d+) unread", label)
        if found:
            return int(found.group(1))
    return None


def judge_count(count: Optional[int]) -> List[str]:
    """(a)."""
    if count is None:
        return ["the sidebar shows no count for the room before it is read"]
    if count >= REPLIES:
        return [f"the sidebar counts {count}: the replies of a thread alice does not follow are counted ({REPLIES} of them)"]
    return []


def judge_bar(label: str) -> List[str]:
    """(c), before the thread is opened: its bar says how many replies are new."""
    if f"{FOLLOWED} new replies" not in label:
        return [f"the followed thread's bar does not say “{FOLLOWED} new replies”: “{label[:120]}”"]
    return []


def in_thread(root: str, words: str) -> Dict[str, Any]:
    return {"msgtype": "m.text", "body": words,
            "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}}


@row("B43", "Reading a conversation clears its count, and replies in a thread nobody follows are not counted (the owner's "
            "R18)", unlocked=True)
def b43(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    # Reading moves the count only for a person in front of the copy (`ReceiptGate`): a stand-in is (kit.py).
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    other, name = f"Other room {tag}", f"The counted room {tag}"
    steps.open_room(t, app, alice, bob, other)
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    followed_root = bob.send_text(room, f"the thread alice follows {tag}")
    alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
               in_thread(followed_root, f"alice's reply {tag}"))
    lone_root = bob.send_text(room, f"the thread nobody follows {tag}")
    for i in range(REPLIES):
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                 in_thread(lone_root, f"a reply alice never asked for {i} {tag}"))
    for i in range(FOLLOWED):
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
                 in_thread(followed_root, f"a new reply in alice's thread {i} {tag}"))
    newest = f"the one new message {tag}"
    bob.send_text(room, newest)
    problems: List[str] = []

    labels = t.wait("the sidebar to show the room with its count", lambda: (
        lambda found: found if count_of(found) is not None and newest[:12] in " ".join(found) else None)(
        b8.sidebar_labels(app, name)), 60)
    count = count_of(labels)
    t.note(f"before it is read the sidebar reads “{labels[0][:140]}”")
    problems += judge_count(count)

    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    try:
        t.wait("the count to clear once the conversation is open", lambda: count_of(b8.sidebar_labels(app, name)) is None, 20)
    except Fail:
        problems.append(f"the count stays after the conversation was opened: “{b8.sidebar_labels(app, name)[:1]}”")
    root_label = kit.name_of(t.wait("the followed thread's first message", lambda: b6.message_row(app, f"the thread alice follows {tag}"), 30))
    t.note(f"the followed thread's first message reads “{root_label[:160]}”")
    problems += judge_bar(root_label)

    app.select(f"role=AXCell;label={other}")
    steps.wait_open(t, app, other, 30)
    back = count_of(b8.sidebar_labels(app, name))
    if back is not None:
        problems.append(f"after alice left the read conversation its count came back: {back}")
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    way = b6.reply_in_thread(t, app, f"the thread alice follows {tag}")
    t.wait("the thread card to show the new replies", lambda: b6.card_shows(app, f"a new reply in alice's thread {FOLLOWED - 1} {tag}"), 30)
    try:
        t.wait("the bar to stop saying the replies are new", lambda: "new repl" not in kit.name_of(
            b6.message_row(app, f"the thread alice follows {tag}") or {}), 20)
        t.note(f"opening the thread ({way}) cleared “new” from its bar")
    except Fail:
        problems.append(f"after the thread was opened its bar still says the replies are new: "
                        f"“{kit.name_of(b6.message_row(app, f'the thread alice follows {tag}') or {})[:120]}”")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note(f"the count was {count} with {REPLIES} replies in a thread nobody follows; reading cleared it for good; the "
           f"followed thread said {FOLLOWED} new replies until it was opened")
