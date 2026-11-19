"""H18. Search results draw a message's mention and link as the conversation does (the owner's report, 2026-11-18
evening). On develop 7edf042769 (18:23) the card is one plain text with carol's address and no link."""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_h as h
import steps
from kit import Fail, Row, row
from search_rows import RESULTS, SORTS, label, message_cards, plain, results_in, results_table, setup

@row("H18", "Search results draw a message's mention and link as the conversation does", unlocked=True)
def h18(t: Row) -> None:
    """bob's message mentions carol (a person the Mac has loaded nothing of) and links a page. Its search result card
    must hold the link and the mention as links, the mention named with carol's name, and its words must not show
    carol's address. On develop 7edf042769 the card is one plain text, "ask Carol Example @carol:localhost about the
    plan, see https://…", with no link. Not read: the sender's picture, which neither the card nor the conversation
    gives an element (the in-app picture read is not on develop)."""
    app, alice, bob, room, tag, extra = setup(t, ("carol",))
    carol = extra["carol"]
    name = f"Carol Example {tag}"
    carol.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(carol.user_id)}/displayname", {"displayname": name})
    url = f"https://example.org/plan-{tag}"
    words = f"launchplan{tag}"
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
             {"msgtype": "m.text", "body": f"ask {name} about the {words}, see {url}", "format": "org.matrix.custom.html",
              "formatted_body": f'ask <a href="https://matrix.to/#/{carol.user_id}">{name}</a> about the {words}, see '
                                f'<a href="{url}">{url}</a>'})
    steps.wait_shows_anywhere(t, app, words, 30)
    h.open_results(t, app, words)

    def card() -> Optional[Dict[str, Any]]:
        tree = app.tree()
        table = (results_in(tree) or {}).get("path")
        return next((n for n in tree if table and n["path"].startswith(table + "/") and n["role"] == "AXCell"
                     and words in label(n)), None)

    found = t.wait(f"the result card of bob's message for “{words}”", card, 30)
    # The table of before held each card in a row of its own; the results page holds each card directly.
    page = results_in(app.tree()) or {}
    row_path = found["path"].rsplit("/", 1)[0] if page.get("role") == "AXTable" else found["path"]
    tree = app.tree()
    links = [label(n) for n in tree if n["role"] == "AXLink" and n["path"].startswith(row_path + "/")]
    texts = [label(n) for n in tree if n["path"].startswith(row_path + "/") and label(n)]
    t.note(f"the card reads {texts}; its links: {links}")
    problems = []
    if url not in links:
        problems.append(f"the card holds no link to {url} (the conversation draws one)")
    if name not in links:
        problems.append(f"the card holds no mention of carol named “{name}” (the conversation draws a mention link)")
    if any(carol.user_id in text for text in texts):
        problems.append(f"the card's words show carol's address “{carol.user_id}”")
    if problems:
        raise Fail(" | ".join(problems))


