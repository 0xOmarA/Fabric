"""H27. The search panel, results and Advanced settings offer no earlier-search control."""

from __future__ import annotations

import kit
import rows_a10_b20 as b20
import rows_h as h
import search_rows
from kit import Row, row

EARLIER = ("use earlier search", "use new search", "search older messages", "search earlier messages", "search further back")


def offers(app: kit.App) -> list[str]:
    """The earlier-search actions actually exposed as controls, including disabled controls."""
    return [search_rows.label(node) for node in app.tree()
            if node["role"] in {"AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton"}
            and any(phrase in search_rows.label(node).casefold() for phrase in EARLIER)]


@row("H27", "The app offers no control for earlier search", unlocked=True)
def h27(t: Row) -> None:
    app, _, bob, room, tag, _ = search_rows.setup(t)
    text = f"currentsearch{tag}"
    bob.send_text(room, text)
    h.type_query(t, app, text)
    problems = {"suggestions": offers(app)}
    h.open_results(t, app, text)
    h.hits(t, app, text, 30)
    problems["results with a match"] = offers(app)
    h.open_results(t, app, f"notfound{tag}")
    app.wait_for("the empty search results", 30, label="Nothing turned up")
    problems["results with no matches"] = offers(app)

    b20.act(app, "menu", f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
    app.wait_for("the Advanced settings section", 20, role="AXCell", exact="Advanced")
    app.press("role=AXCell;exact=Advanced")
    app.wait_for("the Advanced pane's logs", 20, label="Logs")
    problems["Advanced settings"] = offers(app)
    t.check(not any(problems.values()), f"earlier-search controls by surface: {problems}")
