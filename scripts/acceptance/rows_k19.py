"""K19. The label under each of the three rail icons belongs to the same button as its icon."""

from __future__ import annotations

import json

import backends
import kit
import steps
from kit import Row, row
from rows_k10 import tab_selected

TABS = ("DMs", "Mentions", "Home")
# DESIGN.md C31: a 36 pt tile, then 3 pt to the 11 pt label. These points lie in the icon and label respectively.
ICON_Y, LABEL_Y = 18, 45


def hit(app: kit.App, query: str, point: tuple[float, float]) -> dict:
    """The window's own hit test where the rows driver will click or hover."""
    result = app.ax("first-click", query, app.point(point), backend=backends.IN_APP)
    return json.loads(result.stdout.splitlines()[0])


@row("K19", "The Home, DMs and Mentions labels share their icons' click and hover target", unlocked=True)
def k19(t: Row) -> None:
    server = t.server()
    user = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, user)
    app.wait_for("Home selected", 30, role="AXRadioButton", label="Home")

    for name in TABS:
        tree = app.tree()
        tab = kit.find_named(tree, "AXRadioButton", name)
        t.check(bool(tab and tab.get("frame")), f"the rail exposes the {name} tab and its frame")
        window = next(n for n in tree if n["role"] == "AXWindow" and n["path"] == tab["path"].split("/")[0])
        wx, wy, _, _ = window["frame"]
        x, y, w, _ = tab["frame"]
        icon = (x + w / 2 - wx, y + ICON_Y - wy)
        label = (icon[0], y + LABEL_Y - wy)
        query = "role=AXWindow;subrole=AXStandardWindow"
        icon_hit, label_hit = hit(app, query, icon), hit(app, query, label)
        t.note(f"{name} icon at {icon} hits {icon_hit.get('hit')}; its label at {label} hits {label_hit.get('hit')}")
        app.click(query, at=label)
        t.wait(f"{name} selected by a click on its label below the icon", lambda: tab_selected(app, name), 8)
        common = set(icon_hit["hoverOwners"]) & set(label_hit["hoverOwners"])
        t.check(icon_hit["window"] == label_hit["window"] and icon_hit["hitView"] == label_hit["hitView"] and len(common) == 1,
                f"the {name} icon and label share a hit target with one native hover owner (found {len(common)})")
