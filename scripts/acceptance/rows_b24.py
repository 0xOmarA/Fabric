"""B24. From a message to the sender's profile and on to the direct chat, with real clicks (the owner's report of
2026-11-13: "no way to go from a message in a channel to some kind of profile viewer and then eventually to a DM").

Bob writes in a room Alice shares with him; Alice already has a direct chat with him. The row clicks Bob's picture in
the message with a real click: a mouse-down and mouse-up posted to the test copy's own process at the picture's place,
so the app's own hit testing decides what the click reaches (`App.click`, branch driver-real-clicks). A test copy is
never the active app, and AppKit drops a first click on a view that does not take one, so when a click on the
picture opens nothing the row clicks a control that does take a first click (the header's members button, which
opens the Conversation Details sheet): the failure then says whether the click reached the app at all. The card must
name Bob; its Message must show the chat Alice has, and the server must show nothing new (Alice's joined rooms, her
`m.direct`, Bob's invitations).
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import steps
from kit import Fail, Row, SetupError, row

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


def card(app: kit.App, bob: matrix.User) -> Optional[Dict[str, Any]]:
    """The profile card naming Bob, as its Message button: the card is a popover of its own."""
    shown = app.find(role="AXStaticText", label=bob.user_id)
    return app.find(role="AXButton", exact="Message") if shown else None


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

    # The picture: a real click opens the card where it was clicked.
    app.click(message, at=PICTURE)
    try:
        t.wait("Bob's profile card after a real click on his picture", lambda: card(app, bob), 20)
    except Fail as failure:
        # What the window shows when the click opened nothing (brought over from branch message-to-profile-to-dm):
        # every element naming Bob or a Message button, and the message's cell with its row and cells.
        nodes = app.tree()
        seen = [f"{n['role']} “{kit.name_of(n) or n.get('value')}”" for n in nodes
                if "bob" in " ".join(str(n.get(k) or "") for k in ("title", "description", "value")).lower()
                or (n["role"] == "AXButton" and kit.named(n, "Message"))]
        t.note(f"after the click on the picture the windows show, of Bob or a Message button: {seen[:12]}")
        parents = [n for n in nodes if cell["path"].startswith(n["path"] + "/") and n["role"] in ("AXRow", "AXCell")]
        t.note(f"the message's element {cell['path']} at {cell.get('frame')}; its row and cells "
               f"{[(n['role'], n['path'], n.get('frame')) for n in parents]}")
        app.click("role=AXButton;label=members")
        reached = t.wait("the Conversation Details a real click on the members button opens",
                         lambda: app.find(role="AXGroup", exact="Conversation Details"), 20) is not None
        raise Fail(f"{failure}; a real click on the header's members button "
                   f"{'did open the details, so the click reached the app' if reached else 'opened nothing either'}") from None
    t.note("a real click on Bob's picture opened his profile card, naming him, with Message")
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

    def bob_in_profile_panel():
        profile = app.find(role="AXGroup", exact="Profile")
        return profile and app.find(role="AXStaticText", label=bob.user_id, within=profile["path"])

    t.wait("Bob's profile panel after a real click on his name", bob_in_profile_panel, 20)
    t.note("a real click on Bob's name opened his profile beside the conversation")
