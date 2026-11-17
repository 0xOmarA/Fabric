"""B26 and B27: activity lines (DESIGN.md 3.8.8). WAITING FOR THE BUILDERS: on 2026-11-17 only the design is on develop
(branches `activity-lines-settings` and `activity-lines-filter` build it), so both rows fail at the first control the
design names until those land. They are written against 3.8.8's names; where a builder names a control otherwise, the
row follows the builder's name and says so.

B26: which activity shows is chosen per kind in Settings › Messages & media ("Activity in conversations", seven rows)
and per conversation (its details' Activity row and the sheet "Activity in this conversation"), kept in the account's
data on the server (`app.fabric.activity_lines`, global and room), and the choice follows the account to its other
device: the runner's own session of alice (another device of the account) writes the same document and the window
rebuilds.

B27: a hidden kind leaves no trace. With joins and leaves, name and picture changes, removals and bans and conversation
changes hidden, bob makes one of each in a conversation the window is not showing: its unread count, its place in the
list and the Dock badge do not change; opened, its transcript shows none of them and no New line; showing them again
brings every line back without a request to the server's history (`/messages`, `/context`, `/event`).
"""

from __future__ import annotations

import json
import secrets
import time
import urllib.parse
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_a10_b20 as b20
import rows_reach_others as ro
import steps
from kit import Fail, Row, row

TYPE = "app.fabric.activity_lines"
# 3.8.8.1: (key, Settings row, conversation row), in the order of every list.
KINDS = [
    ("joins_and_leaves", "Show when people join or leave", "People joining and leaving"),
    ("profile_changes", "Show when people change their name or picture", "Name and picture changes"),
    ("removals_and_bans", "Show when people are removed or banned", "Removals and bans"),
    ("conversation_changes", "Show changes to the conversation", "Conversation changes"),
    ("pins", "Show when messages are pinned or unpinned", "Pinned messages"),
    ("deleted_messages", "Show where messages were deleted", "Deleted messages"),
    ("unsupported", "Show messages Fabric can't display", "Messages Fabric can't display"),
]
SECTION = "Activity in conversations"
SHEET = "Activity in this conversation"
# The words of today's lines (FabricStrings: memberJoinedRoom, memberProfileChanged, stateTopicChanged, memberRemoved).
JOINED, PROFILE, TOPIC, REMOVED = " joined", " changed their profile", " changed the topic to ", " was removed"


def doc_path(user: matrix.User, room: Optional[str] = None) -> str:
    who = matrix.quote(user.user_id)
    return (f"/_matrix/client/v3/user/{who}/rooms/{matrix.quote(room)}/account_data/{TYPE}" if room
            else f"/_matrix/client/v3/user/{who}/account_data/{TYPE}")


def read_doc(user: matrix.User, room: Optional[str] = None) -> Optional[Dict[str, Any]]:
    """The account's activity-lines document as the server holds it (global, or `room`'s), None while there is none."""
    try:
        return user.call("GET", doc_path(user, room))
    except matrix.MatrixError:
        return None


def kinds_of(user: matrix.User, room: Optional[str] = None) -> Dict[str, str]:
    return dict(((read_doc(user, room) or {}).get("kinds") or {}))


def write_doc(user: matrix.User, kinds: Dict[str, str], room: Optional[str] = None) -> None:
    """The account's other device writes the document (3.8.8.6's shape)."""
    user.call("PUT", doc_path(user, room), {"v": 1, "kinds": kinds})


def transcript(app: kit.App) -> List[str]:
    return [steps.plain_name(x) for x in steps.conversation(app).texts]


def shows_line(app: kit.App, name: str, anchor: str, words: str) -> bool:
    """Whether the open conversation `name`'s transcript shows a line holding `words`, in a read that shows `anchor`."""
    return bool(steps.transcript_shown_of(app, name, [words], anchor))


def settings_boxes(app: kit.App) -> List[Dict[str, Any]]:
    """The seven checkboxes of Messages & media's activity section, in the tree's order (title or description)."""
    names = {k[1] for k in KINDS}
    return [n for n in app.tree() if n["role"] == "AXCheckBox" and kit.name_of(n) in names]


def checked(node: Dict[str, Any]) -> bool:
    return str(node.get("value")) == "1"


@row("B26", "Activity lines are chosen per kind in Settings and per conversation, and follow the account", unlocked=True)
def b26(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Activity {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    anchor = f"before the activity {secrets.token_hex(3)}"
    bob.send_text(room, anchor)
    steps.wait_transcript_shows(t, app, name, anchor, 30)
    bob.invite(room, carol.user_id)
    carol.join(room)
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/displayname",
             {"displayname": f"Bob renamed {secrets.token_hex(2)}"})
    t.wait("carol's join and bob's profile change in the transcript", lambda: shows_line(app, name, anchor, JOINED)
           and shows_line(app, name, anchor, PROFILE), 30)
    t.check(read_doc(alice) is None, "before any choice the account holds no activity-lines document (absent is shown)")

    # Settings › Messages & media: the section's seven rows in 3.8.8.1's order, all shown.
    ro.open_settings_pane(t, app, "Messages & media")
    t.wait(f"the section “{SECTION}”", lambda: steps.shows_anywhere(app, SECTION), 20)
    boxes = t.wait("its seven checkboxes", lambda: (lambda b: b if len(b) == len(KINDS) else None)(settings_boxes(app)), 20)
    order = [kit.name_of(b) for b in boxes]
    t.check(order == [k[1] for k in KINDS] and all(checked(b) for b in boxes),
            f"Messages & media lists {order}, each checked (shown), in DESIGN 3.8.8.1's order")

    # Unchecking People joining and leaving writes "hide" to the account's data and hides carol's join at once.
    joins = kit.find_named(app.tree(), "AXCheckBox", KINDS[0][1])
    app.press(f"path={joins['path']};role=AXCheckBox")
    t.wait("the server to hold joins_and_leaves: hide", lambda: kinds_of(alice).get("joins_and_leaves") == "hide", 30)
    t.wait("carol's join gone from the transcript, bob's profile change still shown",
           lambda: not shows_line(app, name, anchor, JOINED) and shows_line(app, name, anchor, PROFILE), 30)
    t.note(f"Settings: unchecked “{KINDS[0][1]}”; the server holds {read_doc(alice)} and the transcript hides joins only")
    joins = kit.find_named(app.tree(), "AXCheckBox", KINDS[0][1])
    app.press(f"path={joins['path']};role=AXCheckBox")
    t.wait("the server to hold joins_and_leaves shown again", lambda: kinds_of(alice).get("joins_and_leaves") in (None, "show"),
           30)
    t.wait("carol's join back in the transcript", lambda: shows_line(app, name, anchor, JOINED), 30)

    # The conversation's own choice: Name and picture changes → Always Hide, saved as room account data.
    def activity_row() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXButton" and kit.name_of(n).startswith("Activity")
                     and "Same as Settings" in kit.name_of(n) + str(n.get("value") or "")), None)

    ro.open_details(t, app, name, activity_row, "the details' Activity row (“Activity, Same as Settings”)")
    app.press(f"path={activity_row()['path']};role=AXButton")
    t.wait(f"the sheet “{SHEET}”", lambda: steps.shows_anywhere(app, SHEET), 20)
    popup = t.wait(f"the pop-up “{KINDS[1][2]}”", lambda: kit.find_named(app.tree(), "AXPopUpButton", KINDS[1][2]), 20)
    app.in_app_menu(f"path={popup['path']}", "Always Hide", f"the “{KINDS[1][2]}” pop-up")
    save = t.wait("Save Changes, enabled", lambda: (lambda b: b if b and b.get("enabled") else None)(
        kit.find_named(app.tree(), "AXButton", "Save Changes")), 15)
    app.press(f"path={save['path']};role=AXButton")
    t.wait("the room's document to hold profile_changes: always_hide",
           lambda: kinds_of(alice, room).get("profile_changes") == "always_hide", 30)
    t.wait("bob's profile change gone from the transcript, carol's join still shown",
           lambda: not shows_line(app, name, anchor, PROFILE) and shows_line(app, name, anchor, JOINED), 30)
    t.note(f"the conversation's Activity sheet: “{KINDS[1][2]}” Always Hide; the server holds {read_doc(alice, room)}")

    # The account's other device: the runner's own session of alice writes the global document; the window follows.
    write_doc(alice, {"joins_and_leaves": "hide"})
    t.wait("carol's join hidden after the other device's choice arrived", lambda: not shows_line(app, name, anchor, JOINED),
           60)
    write_doc(alice, {}, room)
    t.wait("bob's profile change shown again after the other device reset the conversation's choice",
           lambda: shows_line(app, name, anchor, PROFILE), 60)
    t.note("another device of the account wrote the global and the room documents; the window followed both")


@row("B27", "A hidden activity kind leaves no trace, and showing it again asks the server for nothing", unlocked=True)
def b27(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    t.cleanups.append(proxy.close)
    alice, bob = server.register("alice"), server.register("bob")
    carol, dave = server.register("carol"), server.register("dave")
    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    watched = f"Watched {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, watched)
    anchor = f"the last message before {secrets.token_hex(3)}"
    bob.send_text(room, anchor)
    steps.wait_transcript_shows(t, app, watched, anchor, 30)
    write_doc(alice, {"joins_and_leaves": "hide", "profile_changes": "hide", "removals_and_bans": "hide",
                      "conversation_changes": "hide"})
    other = f"Elsewhere {secrets.token_hex(2)}"
    elsewhere = steps.open_room(t, app, alice, bob, other)
    t.check(kinds_of(alice).get("joins_and_leaves") == "hide", f"the account's document hides four kinds: {read_doc(alice)}")

    def cell_of(name: str) -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXCell"
                     and steps.plain_name(kit.name_of(n)).startswith(name)), None)

    def list_order() -> List[str]:
        return [steps.plain_name(kit.name_of(n)).split(",")[0] for n in app.tree() if n["role"] == "AXCell"
                and steps.plain_name(kit.name_of(n)).split(",")[0] in (watched, other)]

    before = {"cell": kit.name_of(cell_of(watched) or {}), "order": list_order(), "dock": dock_badge(t)}
    topic = f"a new topic {secrets.token_hex(3)}"
    bob.invite(room, carol.user_id)
    carol.join(room)
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/displayname",
             {"displayname": f"Bob again {secrets.token_hex(2)}"})
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.topic/", {"topic": topic})
    bob.invite(room, dave.user_id)
    dave.join(room)
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/kick", {"user_id": dave.user_id, "reason": "B27"})
    # An anchor in the open conversation sent after them: once it shows, the app's sync has carried them too.
    after_them = f"after the hidden activity {secrets.token_hex(3)}"
    bob.send_text(elsewhere, after_them)
    steps.wait_transcript_shows(t, app, other, after_them, 30)
    now = {"cell": kit.name_of(cell_of(watched) or {}), "order": list_order(), "dock": dock_badge(t)}
    t.check(now["cell"] == before["cell"] and now["order"][:1] == before["order"][:1] and now["dock"] == before["dock"],
            f"with the kinds hidden, bob's join, profile change, topic change and removal in “{watched}” changed nothing "
            f"in the list: its row reads “{now['cell']}” (before “{before['cell']}”), the order {now['order']} (before "
            f"{before['order']}), the Dock badge {now['dock']!r} (before {before['dock']!r})")

    app.select(f"role=AXCell;label={watched}")
    steps.wait_open(t, app, watched, 30)
    words = [JOINED, PROFILE, TOPIC + topic, REMOVED]
    shown = steps.transcript_shown_of(app, watched, words, anchor)
    new_line = [x for x in transcript(app) if x == "New"]
    t.check(not shown and not new_line, f"opened, “{watched}” shows none of the hidden lines ({shown or 'none'}) and no "
                                        f"New line ({new_line or 'none'}) after “{anchor}”")

    since = time.monotonic()
    write_doc(alice, {})
    t.wait("every hidden line back in the transcript", lambda: not set(words) - set(
        steps.transcript_shown_of(app, watched, words, anchor)), 60)
    asked = [r["path"] for r in proxy.seen(since) if room in urllib.parse.unquote(r["path"])
             and any(p in r["path"] for p in ("/messages", "/context/", "/event/"))]
    t.check(not asked, f"showing the kinds again brought every line back without asking the server's history "
                       f"({asked or 'no /messages, /context or /event request for the room'})")


def dock_badge(t: Row) -> Optional[str]:
    """The copy's Dock badge as the Dock's own Accessibility tree reads it ('' for none)."""
    result = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    if result.returncode != 0 or not lines:
        return None
    return json.loads(lines[-1]).get("badge") or ""
