"""H24K. Search shortcuts move focus, scope the query, and select a result in the app's own window."""

from __future__ import annotations

import secrets

import backends
import kit
import rows_h as search
import rows_h22 as find
import steps
from kit import Row, row


def keys(app: kit.App, target: str, *tokens: str) -> str:
    """Give the test window a responder and deliver keys inside its process."""
    return app.ax("keys", target, *tokens, backend=backends.IN_APP).stdout


@row("H24K", "Slack search keys reach the toolbar and the search results", unlocked=True)
def h24k(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    word = f"shortcutfind{tag}"
    name = f"Shortcut room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    said = {label: f"{word} {label}" for label in ("apple", "berry", "cherry")}
    for message in said.values():
        bob.send_text(room, message)
    app = t.launch(agent=False)
    search.ready(t, app, server, alice)
    app.wait_for("the shortcut room in the sidebar", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    steps.wait_transcript_shows(t, app, name, said["cherry"], 30)

    keys(app, find.BOX, "cmd+g", "text:opened")
    t.wait("Command-G to focus the field and accept an unscoped query", lambda: query(app) == "opened", 10)
    t.note("Command-G started account-wide search")

    keys(app, search.SEARCH_FIELD, "cmd+a", "backspace")
    t.wait("the unscoped query to be cleared", lambda: query(app) == "", 10)
    keys(app, find.BOX, "cmd+f", f"text:{word}")
    scoped = t.wait("Command-F to scope the query and accept text", lambda: scoped_query(app, word), 10)
    t.check(name in scoped, "Command-F adds the displayed room")
    keys(app, search.SEARCH_FIELD, "return")
    order = t.wait("all three matches to appear", lambda: ordered_results(app, said), 30)

    first, second, last = order
    for token, wanted in (("cmd+g", first), ("cmd+g", second), ("shift+cmd+g", first), ("shift+cmd+g", last)):
        keys(app, search.SEARCH_FIELD, token)
        t.wait(f"{token} to select {wanted}", lambda: selected_results(app, said) == [wanted], 10)
        t.note(f"{token} selected {wanted}")

    keys(app, search.SEARCH_FIELD, "escape", "escape")
    t.wait("Escape to close the results and restore the conversation", lambda: search.results(app) is None, 10)
    steps.wait_open(t, app, name, 10)
    t.note("Escape closed the search results")


def scoped_query(app: kit.App, word: str) -> str | None:
    """Read the query after Command-F, including its conversation filter."""
    value = query(app)
    return value if value.startswith("in:") and word in value else None


def query(app: kit.App) -> str:
    """The current value of the toolbar search field."""
    field = app.find(role="AXTextField", label="fabric.toolbar.search") or {}
    return field.get("value") or ""


def ordered_results(app: kit.App, messages: dict[str, str]) -> list[str] | None:
    """Read the three search results in their displayed order."""
    order = find.card_rooms(app.tree(), messages)
    return order if len(order) == len(messages) else None


def selected_results(app: kit.App, messages: dict[str, str]) -> list[str]:
    """Read the chosen result from selection in the in-app accessibility tree."""
    selected = [find.label(node) for node in app.tree() if node["role"] == "AXCell" and node.get("selected")]
    return [name for name, words in messages.items() if any(words in label for label in selected)]
