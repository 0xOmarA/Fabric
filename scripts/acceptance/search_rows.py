"""What the owner's search rows of 2026-11-18 evening (H17 to H20, one file each) read alike: the search results (the
results page of 2026-11-19, or the table of before), their message cards in order, and one setup (alice and bob in
bob's room, the app signed in on it)."""
from __future__ import annotations

import re
import secrets
import time
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_h as h
import search_switch
import steps
from kit import Row

RESULTS = "Search results"
SORTS = ("Most relevant", "Newest", "Oldest")


def plain(text: Optional[str]) -> str:
    return (text or "").translate(kit.NAME_MARKS).replace(" ", " ").replace("￼", "").strip()


def label(node: Dict[str, Any]) -> str:
    return plain(node.get("description") or node.get("title") or node.get("value"))


def results_in(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The search results in `tree`: the table "Search results" of before, or the results page (`rows_h.results_page`,
    the element holding its "Results for:" header); None while neither shows."""
    return next((n for n in tree if n["role"] == "AXTable" and label(n) == RESULTS), None) or h.results_page(tree)


def results_table(app: kit.App) -> Optional[Dict[str, Any]]:
    return results_in(app.tree())


def message_cards(tree: List[Dict[str, Any]], words: List[str]) -> List[str]:
    """The results' message cards that hold one of `words`, in the list's order, each read as the words it holds."""
    table = (results_in(tree) or {}).get("path")
    found = []
    for n in tree:
        if table and n["path"].startswith(table + "/") and n["role"] == "AXCell":
            hit = next((w for w in words if w in label(n)), None)
            if hit and hit not in found:
                found.append(hit)
    return found


def setup(t: Row, others: Tuple[str, ...] = ()) -> Tuple[kit.App, matrix.User, matrix.User, str, str, Dict[str, matrix.User]]:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    extra = {name: server.register(name) for name in others}
    tag = secrets.token_hex(2)
    room_name = f"Planning {tag}"
    room = bob.create_room(room_name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{room_name}”", 60, role="AXCell", label=room_name)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    if search_switch.uses_search_file():
        # Search for a marker until the file answers the account, then return to the conversation.
        marker = f"switchcheck{tag}"
        bob.send_text(room, marker)
        steps.wait_transcript_shows(t, app, room_name, marker, 30)
        search_switch.wait_until_the_file_answers(t, app, marker)
        app.press("role=AXButton;id=fabric.toolbar.back")
        t.wait("the search results to give way after Back", lambda: results_table(app) is None, 10)
        steps.wait_open(t, app, room_name, 30)
    return app, alice, bob, room, tag, extra


