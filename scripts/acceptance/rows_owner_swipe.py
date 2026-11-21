"""B54 checks the sidebar swipe in a background suite app with native buttons and server notification rules."""

from __future__ import annotations

import json
import secrets
from typing import Any

import backends
import kit
import rows_owner_1117
import steps
from kit import Fail, Row, row


def row_input(app: kit.App, query: str, operation: str, *args: str) -> dict[str, Any]:
    result = app.ax("row-input", query, operation, *args, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the background row did not {operation}: {result.stderr.strip()}")
    return json.loads(result.stdout)


def overlap(a: list[float], b: list[float]) -> bool:
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


@row("B54", "Swipe actions slide the sidebar title aside and change the room's alert rule", unlocked=True)
def sidebar_swipe(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Swipe room {secrets.token_hex(2)} with a title that reaches the trailing column"
    room = steps.open_room(t, app, alice, bob, name)
    cell = t.wait("the test room in the Home list", lambda: rows_owner_1117.sidebar_cell(app, name), 30)
    query = f"path={cell['path']}"
    closed = row_input(app, query, "inspect")
    shown = row_input(app, query, "swipe", "-240")
    t.check(not closed["key"] and not shown["key"], "the real suite window stayed in the background")
    t.check(not closed["buttons"], "closed rows have no exposed buttons")
    buttons = shown["buttons"]
    t.check([button["title"] for button in buttons] == ["Hide Alerts", "Leave"], "the available trailing commands are exposed")
    t.check(shown["title"][0] < closed["title"][0], "the actual title frame moved left")
    t.check(all(not overlap(shown["title"], button["frame"]) for button in buttons), "no title frame overlaps an action")
    t.check(all(abs(button["frame"][3] - shown["row"][3]) < 0.5 for button in buttons), "the buttons take the row's full height")
    t.note(f"Title frame {shown['title']}. Action frames {[(button['title'], button['frame']) for button in buttons]}.")

    row_input(app, query, "click", "Hide Alerts")
    t.in_app_steps.append("sidebar swipe and native button release in the copy's own window")

    def muted() -> bool:
        rules = alice.call("GET", "/_matrix/client/v3/pushrules/global/")
        return any(rule.get("rule_id") == room for group in ("override", "room") for rule in rules.get(group, [])
                   if rule.get("enabled") and rule.get("actions") in ([], ["dont_notify"]))

    t.wait("the server's muted room rule", muted, 30)

    def updated() -> bool:
        state = row_input(app, query, "inspect")
        if state["buttons"]:
            row_input(app, query, "swipe", "240")
        state = row_input(app, query, "swipe", "-240")
        return any(button["title"] == "Show Alerts" for button in state["buttons"])

    t.wait("the renamed Show Alerts button in the real window", updated, 30)
