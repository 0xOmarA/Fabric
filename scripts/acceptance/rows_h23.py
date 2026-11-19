"""H23. The search panel's Mentions Me chip writes a query whose results follow Matrix mention metadata.

The room holds a message that mentions the account, one that mentions somebody else, and one that only says the
account's name. All are visible in the transcript first. The window is driven through its Accessibility controls
and the exact search has no older-results note.
"""

from __future__ import annotations

import secrets
from urllib.parse import quote

import kit
import matrix
import rows_h as h
import steps
from kit import Row, row

CHIP = "role=AXButton;exact=Mentions Me"
OLDER_NOTE = "Older results are matched by your name."


def send_mention(author: matrix.User, room: str, text: str, person: matrix.User) -> None:
    """Sends a message with a structured user mention, with no person pill or ID in the body."""
    txn = secrets.token_hex(12)
    author.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/send/m.room.message/{txn}",
                {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [person.user_id]}})


@row("H23", "Mentions Me searches only messages that mention the signed-in user", unlocked=True)
def h23(t: Row) -> None:
    server = t.server()
    alice, bob, carol = (server.register(name) for name in ("alice", "bob", "carol"))
    suffix = secrets.token_hex(3)
    name = f"Mention check {suffix}"
    room = bob.create_room(name, invite=[alice.user_id, carol.user_id])
    alice.join(room)
    carol.join(room)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    app.wait_for(f"the conversation {name}", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)

    mine, other, plain = ("Please check the launch plan", "Please check the release notes", "Alice was here last week")
    send_mention(bob, room, mine, alice)
    send_mention(bob, room, other, carol)
    bob.send_text(room, plain)
    for text in (mine, other, plain):
        steps.wait_transcript_shows(t, app, name, text, 30)

    app.ax("focus", h.SEARCH_FIELD)
    app.set(h.SEARCH_FIELD, "")
    app.wait_for("the Mentions Me quick filter in the search panel", 30, role="AXButton", label="Mentions Me")
    app.press(CHIP)
    field = app.find(role="AXTextField", label="fabric.toolbar.search") or {}
    t.check(str(field.get("value") or "").strip() == "mentions:me",
            f"the chip writes mentions:me into the search field (observed {field.get('value')!r})")

    query = t.wait("the search's query row", lambda: next(
        (item for item in h.suggestion_rows(app) if kit.named(item, "Search for mentions:me")), None), 30)
    app.press(h.named_selector(query))
    h.hits(t, app, mine, 30)
    tree = app.tree()
    page = h.results_page(tree)
    assert page is not None
    hits = [h.labels(item) for item in h.result_rows(tree, page)]
    t.check(len(hits) == 1 and mine in hits[0], f"exactly the signed-in user's structured mention is listed: {hits}")
    note = h.under(tree, page, "AXStaticText")
    t.check(not any(OLDER_NOTE in h.labels(item) for item in note), "an exact search has no older-results note")
