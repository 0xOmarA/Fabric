"""S60: Mark Unread from Here, Slack's Mark unread on a message (Slack census rows 041 and 060).

bob writes five messages in a conversation alice has open, so she has read them. A real right-click on the third-newest
opens the message's menu, and Mark unread is chosen in it. Then:

1. the New line stands directly above that message in the transcript;
2. the conversation's sidebar row changes, and its own menu offers Mark as Read where it offered Mark as Unread, so the
   row menu, the line and the counts agree;
3. the server holds alice's own `m.marked_unread` document with `unread: true` and the message as `fabric.unread_from`;
4. nothing another person sees changes: after the choice the app sends no receipt and no read marker (`/receipt/`,
   `/read_markers`), only its own room account data.

The U key and Option-click come from the shortcut registry, so this row uses the menu a person sees.
"""

from __future__ import annotations

import secrets
import time
import urllib.parse
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row
from rows_a16 import close_menu, message_cell, open_menu_items, open_menus, press_menu_item

MARK_UNREAD = "Mark unread"


def row_menu_titles(app: kit.App, name: str) -> List[str]:
    """The titles the conversation's sidebar row menu offers now, read in the app without showing it."""
    items = app.in_app_menu_items(f"role=AXCell;label={name}", f"the row menu of “{name}”")
    return [i["title"] for i in items if not i.get("separator") and not i.get("hidden") and i.get("title")]


def line_above(app: kit.App, text: str) -> Optional[bool]:
    """Whether the transcript's New line stands directly above the message holding `text`; None while it shows no line."""
    texts = [steps.plain_name(x) for x in steps.conversation(app).texts]
    if "New" not in texts:
        return None
    at = texts.index("New")
    return at + 1 < len(texts) and text in texts[at + 1]


@row("S60", "Mark unread on a message moves the New line above it and marks the conversation, privately", unlocked=True)
def s60(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    t.cleanups.append(proxy.close)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    name = f"Unread from here {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    token = secrets.token_hex(3)
    words = [f"{ordinal} message {token}" for ordinal in ("first", "second", "third", "fourth", "fifth")]
    events = [bob.send_text(room, text) for text in words]
    steps.wait_transcript_shows(t, app, name, words[-1], 30)
    chosen, chosen_event = words[2], events[2]
    t.wait("the conversation read, with no New line", lambda: line_above(app, chosen) is None, 20)
    before_cell = kit.name_of(app.find(role="AXCell", label=name) or {})
    before_menu = row_menu_titles(app, name)
    t.check("Mark as Unread" in before_menu, f"before the choice the row menu of “{name}” offers Mark as Unread: {before_menu}")

    if open_menus(app) and not close_menu(t, app):
        raise Fail("a menu of the app stayed open before the right-click on the message")
    kit.act_on_message(app, f"the right-click on “{chosen}”", lambda: message_cell(app, chosen),
                       lambda query, _: app.right_click(query),
                       gone=f"the row could not find the message “{chosen}” in the transcript to right-click it")
    try:
        t.wait("the message's menu after a right-click", lambda: open_menus(app), 10)
    except Fail:
        raise Fail(f"A person who right-clicked “{chosen}” would see no menu") from None
    items = open_menu_items(t, app, f"the message “{chosen}”")
    choice = next((n for n in items if n["title"] == MARK_UNREAD), None)
    if choice is None:
        close_menu(t, app)
        raise Fail(f"A person who right-clicked “{chosen}” would see a menu without {MARK_UNREAD} ({[n['title'] for n in items]})")
    since = time.monotonic()
    t.check(press_menu_item(t, app, choice), f"choosing {MARK_UNREAD} closed the message's menu")

    t.wait(f"the New line directly above “{chosen}”", lambda: line_above(app, chosen) is True, 20)
    t.wait(f"the sidebar row of “{name}” showing it unread",
           lambda: kit.name_of(app.find(role="AXCell", label=name) or {}) != before_cell, 20)
    after_menu = row_menu_titles(app, name)
    t.check("Mark as Read" in after_menu and "Mark as Unread" not in after_menu,
            f"after the choice the row menu of “{name}” offers Mark as Read, as the line and the counts say: {after_menu}")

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
    sent = [urllib.parse.unquote(r["path"]) for r in proxy.seen(since)]
    public = [p for p in sent if room in p and ("/receipt/" in p or "/read_markers" in p)]
    t.check(not public, f"after the choice the app sent no receipt and no read marker for the conversation: {public or 'none'}")
