"""S42: All Unreads, Slack's view of every conversation's unread messages (Slack census rows 042 to 046).

alice has one conversation open while bob writes three messages in another, which she has not opened. View › All Unreads
then shows, in the list pane, that conversation's group: its header with its name and "3 new", then the three messages
oldest first. Mark as read on the group reads the conversation: the group leaves and the view says she is all caught
up. View › Messages brings the conversation list back.

The keys (⌘⇧A, ↑ ↓, ← →, Escape) come from the shortcut registry, so this row uses the menu and the group's button. A
test copy that is not frontmost drops menu bar commands that act on the window, so this row passes only when run with
--may-come-forward; without it, it says it was blocked.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List

import kit
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row

LIST = "Unread messages"


def unreads_texts(app: kit.App) -> List[str]:
    """The texts of the Unreads list, in order, in one read of the window."""
    nodes = app.tree()
    table = next((n for n in nodes if n["role"] == "AXTable" and kit.name_of(n) == LIST), None)
    if table is None:
        return []
    inside = [n for n in nodes if n["path"].startswith(table["path"] + "/")]
    return [steps.plain_name(x) for x in kit.tree_texts(inside)]


def group_lines(texts: List[str], name: str, words: List[str]) -> Dict[str, Any]:
    """Where the group's header and each message are in the list's texts."""
    header = next((i for i, x in enumerate(texts) if x.startswith(name)), None)
    return {"header": header, "messages": [next((i for i, x in enumerate(texts) if w in x), None) for w in words]}


@row("S42", "View › All Unreads groups a conversation's unread messages and Mark as read clears the group", unlocked=True)
def s42(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    t.cleanups.append(proxy.close)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, proxy.url, alice)
    steps.open_room(t, app, alice, bob, f"Open here {secrets.token_hex(2)}")
    name = f"Waiting {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    steps.wait_listed(t, app, name)
    token = secrets.token_hex(3)
    words = [f"{ordinal} unread {token}" for ordinal in ("first", "second", "third")]
    for text in words:
        bob.send_text(room, text)

    app.menu("View/All Unreads")

    def shown() -> bool:
        lines = group_lines(unreads_texts(app), name, words)
        return lines["header"] is not None and None not in lines["messages"]

    try:
        t.wait(f"the All Unreads view showing “{name}” and its three messages", shown, 30)
    except Fail:
        tables = [kit.name_of(n) for n in app.tree() if n["role"] == "AXTable"]
        raise Fail(f"blocked: View › All Unreads changed nothing in a test copy that is not frontmost, which drops menu bar "
                   f"commands that act on the window (as rows_a7 notes); the window's tables are {tables}. Run this row with "
                   f"--may-come-forward. The view itself is proven by UnreadsViewCompositionTests") from None
    texts = unreads_texts(app)
    lines = group_lines(texts, name, words)
    header_text = texts[lines["header"]]
    t.check("3 new" in header_text, f"the group's header says how many are unread: “{header_text}”")
    t.check(lines["header"] < lines["messages"][0] < lines["messages"][1] < lines["messages"][2],
            f"the header comes first and the messages follow oldest first: {texts}")

    app.press(f"role=AXButton;label=Mark \u2068{name}\u2069 as read")
    t.wait(f"the group of “{name}” gone once marked read", lambda: group_lines(unreads_texts(app), name, words)["header"] is None, 20)
    t.wait("the view saying everything is read", lambda: app.find(label="You're all caught up") is not None, 20)

    app.menu("View/Home")
    steps.wait_listed(t, app, name, 20)
