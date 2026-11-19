"""H20. A person alice has never written to is found by name (the owner's report, 2026-11-18 evening). On develop
7edf042769 (18:23) typing her name offers no person and Return says “Nothing turned up”."""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_h as h
import steps
from kit import Fail, Row, row
from search_rows import RESULTS, SORTS, label, message_cards, plain, results_table, setup

@row("H20", "A person alice has never written to is found by name", unlocked=True)
def h20(t: Row) -> None:
    """dana, with a display name and a public room of her own, shares no conversation with alice. Typing her name in
    the search field must offer her among the people, and Return must list her. On develop 7edf042769 the panel offers only “Search messages,
    conversations and files” and the results say “Nothing turned up”."""
    app, alice, bob, room, tag, extra = setup(t, ("dana",))
    dana = extra["dana"]
    name = f"Dana Faraday {tag}"
    dana.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(dana.user_id)}/displayname", {"displayname": name})
    # A server's user directory lists, to someone who shares no room with her, a person in a public room (tuwunel's, as
    # Synapse's by default); dana in no room at all is listed to nobody, and no client could offer her (the directory
    # answered alice nothing for "Dana" on 2026-11-19 02:35 until dana had a public room of her own).
    dana.call("POST", "/_matrix/client/v3/createRoom", {"name": f"Dana's lobby {tag}", "preset": "public_chat",
                                                       "visibility": "public"})
    listed = t.wait("the server's user directory to list dana to alice", lambda: alice.call(
        "POST", "/_matrix/client/v3/user_directory/search", {"search_term": "Dana", "limit": 10}).get("results"), 15)
    t.note(f"the server's user directory lists to alice {[r.get('display_name') for r in listed]}")
    problems = []
    h.type_query(t, app, "Dana")
    try:
        t.wait("the panel to offer Dana among the people", lambda: any(name in label(n) for n in app.tree()
                                                                       if n["role"] in ("AXRow", "AXCell")), 15)
        t.note(f"the panel offers {name}")
    except Fail:
        offered = [label(n) for n in app.tree() if n["role"] == "AXRow" and h.SUGGESTIONS not in label(n)]
        problems.append(f"typing “Dana” offers no person named {name} (the panel offers {offered})")
    h.open_results(t, app, "Dana")
    try:
        t.wait("the results to list Dana", lambda: any(name in label(n) for n in app.tree()
                                                       if n["role"] in ("AXCell", "AXRow", "AXStaticText")), 15)
        t.note(f"the results list {name}")
    except Fail:
        said = [label(n) for n in app.tree() if n["role"] == "AXStaticText" and "turned up" in label(n)]
        problems.append(f"Return lists no {name}" + (f" (the results say “{said[0]}”)" if said else ""))
    if problems:
        raise Fail(" | ".join(problems))
