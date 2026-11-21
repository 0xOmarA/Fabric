"""B60. Message shortcuts in the test copy's own window."""

from __future__ import annotations

import backends
import kit
import rows_b4_b5 as messages
import rows_b6 as threads
import steps
from kit import Row, row

KEYS_STEP = "message keys pressed in the copy's window in process"


def keys(app: kit.App, query: str, *tokens: str) -> str:
    """Focus the queried control and give the test window the key-downs."""
    result = app.ax("keys", query, *tokens, backend=backends.IN_APP, check=False)
    if result.returncode != 0:
        raise kit.Fail(f"{tokens} in {query}: {(result.stderr or result.stdout).strip()}")
    if KEYS_STEP not in app.row.in_app_steps:
        app.row.in_app_steps.append(KEYS_STEP)
    return result.stdout


def editor(app: kit.App, words: str) -> bool:
    """The inline editor holds the text of the message being edited."""
    return any(n["role"] == "AXTextArea" and n.get("value") == words for n in app.tree())


@row("B60", "Message keyboard shortcuts reach the focused message", unlocked=True)
def b60(t: Row) -> None:
    """Select, edit and open a thread, then verify Delete asks before removing a message."""
    _, alice, bob, app = messages.setup(t, "Message keys")
    words = "A message for the keyboard"
    messages.compose(t, app, words)
    messages.press_send(t, app)
    event = messages.wait_sent(t, bob, alice.user_id, "m.room.message", words,
                               lambda candidate: candidate.get("content", {}).get("body") == words)["event_id"]
    steps.wait_transcript_shows(t, app, t.room_name, words)
    t.wait("Edit on the delivered message",
           lambda: any(messages.action_name(node, "Edit") for node in messages.timeline_rows(app, words)), 30)

    transcript = f"role=AXTable;exact={steps.TRANSCRIPT}"
    keys(app, transcript, "end", "e")
    t.wait("the focused message's inline editor", lambda: editor(app, words), 15)
    app.press("role=AXButton;exact=Cancel")
    t.check(steps.transcript_shows(app, t.room_name, words), "E opened the selected message for editing")

    keys(app, messages.COMPOSER, "up")
    t.wait("the last own message's editor", lambda: editor(app, words), 15)
    app.press("role=AXButton;exact=Cancel")
    t.check(steps.transcript_shows(app, t.room_name, words), "Up in the empty composer opened the last sent message")

    keys(app, transcript, "end", "t")
    t.wait("the selected message in its thread card", lambda: threads.card_shows(app, words), 15)
    t.check(steps.conversation(app).is_of(t.room_name), "T opened the selected message's thread in the same conversation")

    def thread_transcript() -> int | None:
        tree = app.tree()
        card = threads.thread_card_in(tree)
        if card is None:
            return None
        tables = [node for node in tree if node["role"] == "AXTable"
                  and steps.TRANSCRIPT in (node.get("title"), node.get("description"))]
        return next((ordinal for ordinal, node in enumerate(tables, start=1)
                     if node["path"].startswith(card["path"] + "/")), None)

    thread_table = t.wait("the thread's message list", thread_transcript, 15)
    keys(app, f"{transcript};nth={thread_table}", "escape")
    t.wait("Escape to close the thread", lambda: threads.thread_card(app) is None, 15)

    keys(app, transcript, "end", "backspace")
    t.wait("the message deletion confirmation", lambda: app.find(role="AXButton", exact="Delete"), 15)
    t.check(not messages.redacted(bob, t.room, event), "Delete opened the confirmation before redacting the message")
    app.press("role=AXButton;exact=Cancel")
    t.check(steps.transcript_shows(app, t.room_name, words) and not messages.redacted(bob, t.room, event),
            "Cancel kept the message in the transcript and on the server")
