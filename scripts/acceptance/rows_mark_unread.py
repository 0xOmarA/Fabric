"""S60: Mark Unread from Here, Slack's Mark unread on a message (Slack census rows 041 and 060).

bob writes five messages in a conversation alice has open, and she marks it read. On the third-newest message, Mark
unread is chosen: the message's own "Mark Unread from Here" action, the one its menu's Mark unread performs, performed
as VoiceOver performs it (the copy's windows are hidden, and a real right-click needs a window on screen). Then:

1. the New line stands directly above that message in the transcript;
2. the conversation's sidebar row changes, and its accessible action changes from Mark as unread to Mark as read,
   so the row, the line and the counts agree;
3. the server holds alice's own `m.marked_unread` document with `unread: true` and the message as `fabric.unread_from`;
4. nothing another person sees changes: after the choice the app sends no receipt and no read marker (`/receipt/`,
   `/read_markers`), only its own room account data.

"""

from __future__ import annotations

import secrets
import time
import urllib.parse
from typing import Any, Dict, Optional

import kit
import matrix
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row
from rows_a16 import message_cell

# The same action's name as VoiceOver and the message's actions give it.
ACTION = "Mark Unread from Here"


def row_actions(app: kit.App, name: str) -> Dict[str, str]:
    """Keep the full accessibility action for dispatch, including any shortcut or description."""
    cell = app.find(role="AXCell", label=name) or {}
    return {action.partition("\n")[0].removeprefix("Name:"): action for action in cell.get("actions", [])}


def line_above(app: kit.App, text: str) -> Optional[bool]:
    """Whether the transcript's New line (spoken "New messages") stands directly above the message holding `text`; None
    while it shows no line."""
    texts = [steps.plain_name(x) for x in steps.conversation(app).texts]
    lines = [i for i, x in enumerate(texts) if x in ("New", "New messages")]
    if not lines:
        return None
    at = lines[0]
    return at + 1 < len(texts) and text in texts[at + 1]


@row("S60", "Mark unread on a message moves the New line above it and marks the conversation, privately", unlocked=True)
def s60(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    t.cleanups.append(proxy.close)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, proxy.url, alice)
    name = f"Unread from here {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    token = secrets.token_hex(3)
    words = [f"{ordinal} message {token}" for ordinal in ("first", "second", "third", "fourth", "fifth")]
    events = [bob.send_text(room, text) for text in words]
    steps.wait_transcript_shows(t, app, name, words[-1], 30)
    chosen, chosen_event = words[2], events[2]
    # The hidden copy does not automatically read these messages.
    if action := row_actions(app, name).get("Mark as read"):
        app.ax("action", f"role=AXCell;label={name}", action)
    t.wait(f"the sidebar row of “{name}” offering Mark as unread once it is read",
           lambda: "Mark as unread" in row_actions(app, name), 20)
    t.wait("the conversation read, with no New line", lambda: line_above(app, chosen) is None, 20)
    before_cell = kit.name_of(app.find(role="AXCell", label=name) or {})

    since = time.monotonic()
    # The message's own Mark Unread from Here, the action its menu's Mark unread performs, as VoiceOver performs it on
    # the message: the copy's windows are hidden, so no real right-click reaches them.
    def act(query: str, cell: Dict[str, Any]) -> None:
        named = [a for a in cell.get("actions", []) if ACTION in a]
        if not named:
            raise Fail(f"A person on the message “{chosen}” would find no {ACTION} among its actions ({cell.get('actions')})")
        app.ax("action", query, named[0])

    kit.act_on_message(app, f"{ACTION} on “{chosen}”", lambda: message_cell(app, chosen), act,
                       gone=f"the row could not find the message “{chosen}” in the transcript")

    path = (f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/rooms/{matrix.quote(room)}"
            "/account_data/m.marked_unread")

    def stored() -> Optional[Dict[str, Any]]:
        try:
            return alice.call("GET", path)
        except matrix.MatrixError:
            return None

    document = t.wait("alice's m.marked_unread at the server, from the chosen message",
                      lambda: (lambda d: d if d and d.get("unread") is True and d.get("fabric.unread_from") == chosen_event
                               else None)(stored()), 30)
    t.check(bool(document), f"the server holds {document}")

    try:
        t.wait(f"the New line directly above “{chosen}”", lambda: line_above(app, chosen) is True, 20)
    except Fail:
        shown = [steps.plain_name(x) for x in steps.conversation(app).texts]
        raise Fail(f"A person would not see the New line above “{chosen}”; the transcript reads {shown}") from None
    t.wait(f"the sidebar row of “{name}” showing it unread",
           lambda: kit.name_of(app.find(role="AXCell", label=name) or {}) != before_cell, 20)
    actions = row_actions(app, name)
    t.check("Mark as read" in actions and "Mark as unread" not in actions,
            f"the sidebar offers Mark as read after marking from here: {list(actions)}")

    sent = [urllib.parse.unquote(r["path"]) for r in proxy.seen(since)]
    public = [p for p in sent if room in p and ("/receipt/" in p or "/read_markers" in p)]
    t.check(not public, f"after the choice the app sent no receipt and no read marker for the conversation: {public or 'none'}")
