"""H23. The results page's Mentions Me filter matches Matrix mention metadata.

The room holds a message that mentions the account, one that mentions somebody else, and one that only says the
account's actual display name. All three must show in ordinary search before Mentions Me is tried, so an event
missing from the index cannot make the filter pass. The exact search has no older-results note.
"""

from __future__ import annotations

import secrets
from typing import Any
from urllib.parse import quote

import kit
import matrix
import rows_h as h
import search_switch
import steps
from kit import Row, row

FILTER = "Mentions Me"
OLDER_NOTE = "Older results are matched by your name."
DISPLAY_NAME_RULE = ".m.rule.contains_display_name"


def send_mention(author: matrix.User, room: str, text: str, person: matrix.User) -> None:
    """Sends a message with a structured user mention, with no person pill or ID in the body."""
    txn = secrets.token_hex(12)
    author.call("PUT", f"/_matrix/client/v3/rooms/{quote(room)}/send/m.room.message/{txn}",
                {"msgtype": "m.text", "body": text, "m.mentions": {"user_ids": [person.user_id]}})


def set_display_name_without_highlight(user: matrix.User, display_name: str) -> None:
    """Gives the user's room membership a name while disabling the server's legacy display-name highlight, if offered."""
    user.call("PUT", f"/_matrix/client/v3/profile/{quote(user.user_id)}/displayname", {"displayname": display_name})
    rules = user.call("GET", "/_matrix/client/v3/pushrules/").get("global", {})
    for kind, entries in rules.items():
        if any(rule.get("rule_id") == DISPLAY_NAME_RULE and rule.get("enabled") for rule in entries):
            user.call("PUT", f"/_matrix/client/v3/pushrules/global/{kind}/{DISPLAY_NAME_RULE}/enabled", {"enabled": False})


@row("H23", "Mentions Me searches only messages that mention the signed-in user", unlocked=True)
def h23(t: Row) -> None:
    server = t.server()
    alice, bob, carol = (server.register(name) for name in ("alice", "bob", "carol"))
    suffix = secrets.token_hex(3)
    name = f"Mention check {suffix}"
    display_name = f"Juniper Vale {suffix}"
    set_display_name_without_highlight(alice, display_name)
    room = bob.create_room(name, invite=[alice.user_id, carol.user_id])
    alice.join(room)
    carol.join(room)
    member = alice.call("GET", f"/_matrix/client/v3/rooms/{quote(room)}/state/m.room.member/{quote(alice.user_id)}")
    t.check(member.get("displayname") == display_name, f"the signed-in room member's name is “{display_name}”")
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    app.wait_for(f"the conversation {name}", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)

    word = f"mentioncase{suffix}"
    mine = f"Please check the launch plan {word}"
    other = f"Please check the release notes {word}"
    plain = f"{display_name} was here last week {word}"
    send_mention(bob, room, mine, alice)
    send_mention(bob, room, other, carol)
    bob.send_text(room, plain)
    for text in (mine, other, plain):
        steps.wait_transcript_shows(t, app, name, text, 30)

    search_switch.wait_until_the_file_answers(t, app, word)
    for text in (mine, other, plain):
        h.hits(t, app, text, 30)
    t.note("ordinary search lists the exact mention, the other person's mention and the name-only message")

    checkbox = app.wait_for("the Mentions Me filter on the results page", 30, role="AXCheckBox", exact=FILTER)
    t.check(str(checkbox.get("value")) in ("0", "False", "false"), "Mentions Me starts unchecked")
    app.press(h.named_selector(checkbox))
    checkbox = app.wait_for("the Mentions Me filter after pressing it", 30, role="AXCheckBox", exact=FILTER)
    t.check(str(checkbox.get("value")) in ("1", "True", "true"), "pressing Mentions Me checks the filter")
    field = app.find(role="AXTextField", label="fabric.toolbar.search") or {}
    t.check(str(field.get("value") or "").split() == [word, "mentions:me"],
            f"Mentions Me keeps the search word and adds mentions:me (observed {field.get('value')!r})")

    def matching_results() -> tuple[list[str], list[dict[str, Any]]] | None:
        tree = app.tree()
        page = h.results_page(tree)
        if page is None:
            return None
        hits = [h.labels(item) for item in h.result_rows(tree, page)]
        return (hits, h.under(tree, page, "AXStaticText")) if len(hits) == 1 and mine in hits[0] else None

    hits, note = t.wait("only the signed-in user's structured mention in the results", matching_results, 30)
    t.note(f"exactly the signed-in user's structured mention is listed: {hits}")
    t.check(not any(OLDER_NOTE in h.labels(item) for item in note), "an exact search has no older-results note")

    app.press(h.named_selector(checkbox))
    for text in (mine, other, plain):
        h.hits(t, app, text, 30)
    t.note("clearing Mentions Me restores all three matches")
