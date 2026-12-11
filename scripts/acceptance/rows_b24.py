"""B24. From a message to the sender's profile and on to the direct chat, with real clicks (the owner's report of
2026-11-13: "no way to go from a message in a channel to some kind of profile viewer and then eventually to a DM").

Bob writes in a room Alice shares with him and already has a direct chat with him. Clicking his picture opens
his profile beside the conversation, where Message opens their existing chat.
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Row, SetupError, row

# Where the run's picture and name sit in a message's first row, in points from the row's top-left
# (TimelineRowMetrics: the picture 36 pt at x 20, y 8; the name from x 64 on the first line).
PICTURE = (38, 26)
NAME = (70, 14)
# What the header of the direct chat may read: the room's name, or Bob's.
DIRECT_NAMES = ("Alice and Bob", "bob")
# Seconds after Message before the server is read for a chat or invitation it made.
DIRECT_QUIET_S = 10


def joined(user: matrix.User) -> List[str]:
    return sorted(user.call("GET", "/_matrix/client/v3/joined_rooms")["joined_rooms"])


def direct(user: matrix.User) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/user/{matrix.quote(user.user_id)}/account_data/m.direct")


def message_cell(app: kit.App, said: str, room_name: str) -> Optional[Dict[str, Any]]:
    """The transcript's cell of the message reading `said`. The sidebar's cell of the room quotes the newest message as
    its preview ("Profile path, bob: Lunch at noon?") and comes first in the window's tree, so a query by the words
    alone found the sidebar row, and a click at the picture's offset met a table row that does not take the first click
    of an inactive window."""
    return next((n for n in app.tree() if n["role"] == "AXCell" and said in n.get("description", "")
                 and not n.get("description", "").startswith(room_name)), None)


@row("B24", "From a message's sender to their profile and their direct chat, with real clicks", unlocked=True)
def b24(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    chat = alice.create_room("Alice and Bob", invite=[bob.user_id], direct=True)
    bob.join(chat)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [chat]})
    app = t.launch(agent=False)
    if not hasattr(app, "click"):
        raise SetupError("this runner has no real click (App.click, branch driver-real-clicks): B24 needs it")
    steps.sign_in(t, app, server, alice)
    name = "Profile path"
    room = steps.open_room(t, app, alice, bob, name)
    said = "Lunch at noon?"
    bob.send_text(room, said)
    cell = t.wait("Bob's message in the transcript", lambda: message_cell(app, said, name), 30)
    message = f"path={cell['path']}"
    t.note(f"Bob's message is the transcript cell “{cell.get('description')}” at {cell.get('frame')}")
    joined_before, direct_before = joined(alice), direct(alice)

    app.click(message, at=PICTURE)

    def bob_in_profile_panel():
        profile = app.find(role="AXGroup", exact="Profile")
        return profile and app.find(role="AXStaticText", label=bob.user_id, within=profile["path"])

    t.wait("Bob's profile panel after a real click on his picture", bob_in_profile_panel, 20)
    app.click("role=AXButton;exact=Message")
    # The composer of "Profile path" already answers to "Message", so the chat shown is read from the header: it must
    # name the direct chat, never the room the click started in. Then the server is read after DIRECT_QUIET_S seconds,
    # so a chat or invitation the click made has had time to land.
    shown = t.wait("the header to name the chat Alice has with Bob",
                   lambda: (lambda seen: seen if not seen.is_of(name) and any(seen.is_of(x) for x in DIRECT_NAMES)
                            else None)(steps.conversation(app)), 20)
    t.note(f"Message showed the chat named “{shown.name or shown.heading}” in the header")
    quiet = time.monotonic()
    while time.monotonic() - quiet < DIRECT_QUIET_S:
        time.sleep(1)
    t.check(joined(alice) == joined_before and direct(alice) == direct_before,
            "Message showed the existing chat and created nothing at the server (joined rooms and m.direct unchanged)")
    t.check(not bob.call("GET", "/_matrix/client/v3/sync?timeout=0").get("rooms", {}).get("invite"),
            "Bob has no new invitation")

    # Clicking Bob's name opens his profile beside the conversation.
    app.select(f"role=AXCell;label={name}")
    cell = t.wait("Bob's message in the transcript again", lambda: message_cell(app, said, name), 30)
    kit.act_on_message(app, "the real click on Bob's name", lambda: message_cell(app, said, name),
                       lambda query, _: app.click(query, at=NAME), last_seen=cell["path"])

    t.wait("Bob's profile panel after a real click on his name", bob_in_profile_panel, 20)
    t.note("a real click on Bob's name opened his profile beside the conversation")
