"""B27: activity lines in the transcript (DESIGN.md 3.8.8.7). WAITING FOR THE LIST PART: the choices are kept and set on
branch `activity-lines-settings` (b2b9224ac, whose own row B26 checks the Settings section "Activity in conversations",
the conversation's Activity row and its sheet's three states), and the message list honouring them is
`activity-lines-filter`, not written yet. Until it lands this row fails at its first transcript check.

The choices are set here as the account's other device sets them (the runner's own session of alice writes
`app.fabric.activity_lines`, `{"v": 1, "kinds": {...}}`: "hide" or "show" globally, "always_show" or "always_hide" in a
conversation), so the row is about what the transcript and the list do with them, which B26 does not read.

B27: a hidden kind leaves no trace. With joins and leaves, name and picture changes, removals and bans and conversation
changes hidden, bob makes one of each in a conversation the window is not showing: its unread count, its place in the
list and the Dock badge do not change; opened, its transcript shows none of them and no New line; showing them again
brings every line back without a request to the server's history (`/messages`, `/context`, `/event`); and a
conversation's own choice wins over Settings: with joins hidden in Settings, the conversation's "always_show" brings
its join lines back in that conversation only, and taking it away hides them again.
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
import steps
from kit import Fail, Row, row

TYPE = "app.fabric.activity_lines"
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


def shown_plain(app: kit.App, room: str, texts: List[str], anchor: str) -> List[str]:
    """`steps.transcript_shown_of` read on the transcript's words without their direction marks: a line such as "Bob
    changed the topic to ⁨a new topic⁩" isolates the topic, so its raw text never holds " changed the topic to a new
    topic" (the lander's probe on develop 836bfe35f6, 1128-014733-4115: the four lines were back, the topic counted
    missing)."""
    seen = steps.conversation(app)
    if not seen.is_of(room) or not any(anchor in steps.plain_name(found) for found in seen.texts):
        raise Fail(f"a read of the open conversation did not show “{anchor}” in the transcript of “{room}”, so it "
                   f"proves nothing absent: {seen.describe()}")
    plain = [steps.plain_name(found) for found in seen.texts]
    return [x for x in texts if any(x in found for found in plain)]


def shows_line(app: kit.App, name: str, anchor: str, words: str) -> bool:
    """Whether the open conversation `name`'s transcript shows a line holding `words`, in a read that shows `anchor`."""
    return bool(steps.transcript_shown_of(app, name, [words], anchor))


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
    shown = shown_plain(app, watched, words, anchor)
    new_line = [x for x in transcript(app) if x == "New"]
    t.check(not shown and not new_line, f"opened, “{watched}” shows none of the hidden lines ({shown or 'none'}) and no "
                                        f"New line ({new_line or 'none'}) after “{anchor}”")

    since = time.monotonic()
    write_doc(alice, {})
    t.wait("every hidden line back in the transcript", lambda: not set(words) - set(
        shown_plain(app, watched, words, anchor)), 60)
    asked = [r["path"] for r in proxy.seen(since) if room in urllib.parse.unquote(r["path"])
             and any(p in r["path"] for p in ("/messages", "/context/", "/event/"))]
    t.check(not asked, f"showing the kinds again brought every line back without asking the server's history "
                       f"({asked or 'no /messages, /context or /event request for the room'})")

    # The conversation's own choice wins over Settings (3.8.8.3): joins hidden in Settings, always shown here.
    write_doc(alice, {"joins_and_leaves": "hide"})
    t.wait("the join lines hidden again under Settings' choice",
           lambda: not steps.transcript_shown_of(app, watched, [JOINED], anchor), 60)
    write_doc(alice, {"joins_and_leaves": "always_show"}, room)
    t.wait("the join lines back in this conversation under its own Always Show",
           lambda: steps.transcript_shown_of(app, watched, [JOINED], anchor), 60)
    write_doc(alice, {}, room)
    t.wait("the join lines hidden again once the conversation follows Settings",
           lambda: not steps.transcript_shown_of(app, watched, [JOINED], anchor), 60)
    t.note("with joins hidden in Settings, the conversation's always_show showed its join lines and following Settings "
           "hid them again")


def dock_badge(t: Row) -> Optional[str]:
    """The copy's Dock badge as the Dock's own Accessibility tree reads it ('' for none)."""
    result = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    if result.returncode != 0 or not lines:
        return None
    return json.loads(lines[-1]).get("badge") or ""
