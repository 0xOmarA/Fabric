"""B40: a sender known only from older history, and a person who left, show their name and picture in the
conversation (the owner's reports R9 and R14, 2026-11-17; fixed by `names-and-pictures-of-every-sender`, on develop since
21:08).

Before alice's Fabric first opens the conversation: erin (a name and a photo) speaks, then bob sends enough messages
that erin's message and her member event lie beyond the first page the app is given; dave (a name and a photo) speaks
and then leaves. Alice opens the conversation and scrolls up with real scroll events (posted to the copy's own process;
the pointer does not move) until erin's and dave's messages show. Checked for each of the two, on the message's own row:
(a) the row names them by their display name, never by their Matrix ID;
(b) the picture drawn beside it is their photo, not a generated picture (the in-app `pictures` read of what each
    picture view draws, matched to the message's row by the `rows` read's frame, both in the window's coordinates).
Nothing is clicked; nothing comes to the front.
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List, Optional

import backends
import kit
import matrix
import rows_b6 as b6
import rows_c2 as c2
import steps
from kit import Fail, Row, row

FILLER = 90
PEOPLE = {"erin": "Erin Vale", "dave": "Dave Fern"}


def pictures(app: kit.App) -> List[Dict[str, Any]]:
    """Every picture the copy draws now (`axdrive pictures`, an in-app read)."""
    result = app.ax("pictures", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn pictures (row-b36-who-reacted's `pictures`): {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def drawn_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The message rows the copy draws now, each with its label and frame in its window (`axdrive rows`, in-app)."""
    result = app.ax("rows", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn rows: {result.stderr.strip()}")
    return [r for r in (json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")) if "view" in r]


def picture_beside(found: List[Dict[str, Any]], rows: List[Dict[str, Any]], words: str) -> Optional[Dict[str, Any]]:
    """The picture drawn in the message row whose label holds `words`: the one in the same window whose middle lies
    within that row's frame (both read in the window's coordinates, in the same moment)."""
    message = next((r for r in rows if words in str(r.get("label") or "")), None)
    if message is None:
        return None
    x, y, width, height = message.get("frame") or [0, 0, 0, 0]
    for picture in found:
        px, py, pw, ph = picture.get("frame") or [0, 0, 0, 0]
        if picture.get("window") == message.get("window") and x <= px + pw / 2 <= x + width and y <= py + ph / 2 <= y + height:
            return picture
    return None


def drawn(rows: List[Dict[str, Any]], texts: List[str]) -> bool:
    """Whether the copy draws a message row holding each of `texts` now (`axdrive rows`, read in-app): the window's
    Accessibility tree lists rows the transcript has not scrolled to, so it cannot say what is drawn."""
    labels = [str(r.get("label") or "") for r in rows if r.get("shown", True)]
    return all(any(text in label for label in labels) for text in texts)


def judge_sender(name: str, user_id: str, label: str, picture: Optional[Dict[str, Any]]) -> List[str]:
    """(a) and (b) for one sender's message row."""
    problems: List[str] = []
    shown = label.replace("⁨", "").replace("⁩", "")
    if user_id in shown or not shown.startswith(name):
        problems.append(f"{name}'s message reads “{shown[:90]}”, not under the name {name}")
    if picture is None:
        problems.append(f"no picture is drawn beside {name}'s message")
    elif picture.get("kind") != "photo":
        problems.append(f"beside {name}'s message Fabric draws a {picture.get('kind')} picture of {picture.get('owner')}, "
                        f"not their photo")
    return problems


@row("B40", "A sender known only from older history, and a person who left, show their name and picture (the owner's "
            "R9 and R14)", unlocked=True)
def b40(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Long history {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    words: Dict[str, str] = {}
    users: Dict[str, matrix.User] = {}
    for local, shown in PEOPLE.items():
        person = server.register(local)
        users[local] = person
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": shown})
        mxc = c2.upload(person, c2.png(64, 64), "image/png", f"{local}-{tag}.png")
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/avatar_url", {"avatar_url": mxc})
        bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": person.user_id})
        person.join(room)
        words[local] = f"{local} said this long ago {tag}"
        person.send_text(room, words[local])
    users["dave"].call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/leave", {})
    for i in range(FILLER):
        bob.send_text(room, f"a later message {i} of the long history")
    newest = f"the newest message {tag}"
    bob.send_text(room, newest)

    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, name, 60)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    t.wait("the newest message", lambda: b6.message_row(app, newest), 30)

    def scroll_up() -> None:
        tree = app.tree()
        table = next((n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Messages"), None)
        if table is None:
            raise Fail("the conversation's message table is not there")
        holders = [n for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")]
        area = max(holders, key=lambda n: n["path"].count("/")) if holders else table
        app.scroll(f"path={area['path']}", by=-600, times=20)

    def both_shown() -> Optional[bool]:
        if drawn(drawn_rows(app), [words[p] for p in PEOPLE]):
            return True
        scroll_up()
        return None

    t.wait("erin's and dave's older messages drawn, scrolling up", both_shown, 120, interval=1.0)
    problems: List[str] = []
    found, rows = pictures(app), drawn_rows(app)
    for local, shown in PEOPLE.items():
        message = b6.message_row(app, words[local]) or {}
        picture = picture_beside(found, rows, words[local])
        t.note(f"{shown}'s message reads “{kit.name_of(message)[:90]}”; the picture beside it: "
               f"{(picture or {}).get('kind')} of {(picture or {}).get('owner') or '-'}")
        problems += judge_sender(shown, users[local].user_id, kit.name_of(message), picture)
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("erin, known only from older history, and dave, who left, show under their names with their photos")
