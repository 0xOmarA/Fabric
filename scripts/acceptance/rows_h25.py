"""H25. The search results' filters fit the window the app opens at its default size."""

from __future__ import annotations

import secrets

import rows_h as h
import search_rows
from kit import Row, row

QUICK = {"From", "In", "Mentions Me", "Has a Link", "In a Thread", "Last 7 Days", "More"}
MORE = "role=AXPopUpButton;exact=More"
FILTER_ROLES = ("AXButton", "AXPopUpButton", "AXCheckBox")


@row("H25", "The full filter bar shows on search results at the default window size", unlocked=True)
def h25(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Index coverage", invite=[alice.user_id])
    alice.join(room)
    # Leave older history behind the first sync page. The search examines the account while it is still catching up.
    for i in range(120):
        bob.send_text(room, f"Previous dispatch {i}")
    text = f"filterbar{secrets.token_hex(3)}"
    bob.send_text(room, text)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    h.open_results(t, app, text)
    h.hits(t, app, text, 30)
    tree = app.tree()
    page = h.results_page(tree)
    assert page is not None
    controls = {search_rows.label(node): node for role in FILTER_ROLES
                for node in h.under(tree, page, role) if node.get("enabled")}
    missing = QUICK - controls.keys()
    t.check(not missing, f"the default-size results page shows {sorted(QUICK & controls.keys())}; missing {sorted(missing)}")
    window = next(node for node in tree if node["path"] == page["path"].split("/")[0])
    wx, wy, ww, wh = window["frame"]
    for name in sorted(QUICK):
        x, y, w, height = controls[name]["frame"]
        t.check(w > 0 and height > 0 and wx <= x and x + w <= wx + ww + 0.5 and wy <= y and y + height <= wy + wh + 0.5,
                f"the whole {name} control ({w:g} by {height:g}) fits the default {ww:g} by {wh:g} window")

    groups = app.in_app_built_menu(MORE, "Direct Messages Only", "More search filters")["items"]
    t.check(set(groups) >= {"Date", "Has", "With…", "Mentions…", "Direct Messages Only"}, f"More offers {groups}")
    dates = app.in_app_built_menu(MORE, "Date/Today", "date filters")["items"]
    t.check(set(dates) >= {"Any Time", "Today", "Yesterday", "Last 30 Days", "This Year"}, f"Date offers {dates}")
    holds = app.in_app_built_menu(MORE, "Has/File", "message content filters")["items"]
    t.check(set(holds) >= {"Link", "File", "Image", "Video", "Audio", "Poll", "Location", "Pinned", "Reaction"},
            f"Has offers {holds}")
