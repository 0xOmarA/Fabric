"""B42: from the line about unverified devices to the people and their devices (the owner's report R2, 2026-11-17: the
line did not say who; on `trust-line-names-its-people`).

The conversation of row B39: bob's nio device is cross-signed by his identity, then bob signs in on a second device his
identity does not sign; carol is in the conversation with no such device. As in B39, alice first chooses "Devices Their
Owners Verified" in Settings: under the default, every device, such a device gets the room's keys and the composer says
nothing of it by design (`ConversationTrust`), so the line never came and the row read it as a fault (11-28). Checked,
through Accessibility:
(a) the line offers "Show Devices…" (found again just before the press);
(b) pressing it opens the conversation's Members tab filtered to the people the line is about: it says "People with
    devices they haven't verified", offers "Show Everyone", lists bob with the device he has not verified ("Not
    verified: <its name>"), and does not list carol.
Nothing comes to the front.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional

import kit
import matrix
import nio_peers
import rows_b39 as b39
from rows_owner_1116 import choose_sharing
import steps
from kit import Fail, Row, row

SHOW = "Show Devices…"
FILTER = "People with devices they haven't verified"
DEVICE_NAME = "unsigned nio device"
CAROL = "Carol Wynn"


def show_of(tree: List[Dict[str, Any]], line: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """The line's Show Devices…: a button or link of that name level with the line."""
    frame = line.get("frame") or [0, 0, 0, 0]
    top, bottom = frame[1] - 4, frame[1] + frame[3] + 4
    return next((n for n in tree if n["role"] in ("AXButton", "AXLink") and kit.named(n, SHOW)
                 and top <= (n.get("frame") or [0, -100, 0, 0])[1] + (n.get("frame") or [0, 0, 0, 0])[3] / 2 <= bottom), None)


def tab_texts(tree: List[Dict[str, Any]]) -> List[str]:
    """The texts of the details' Members tab: the subtree of the card that holds the filter line, the widest of its
    ancestors still narrower than three quarters of its window, so a name in the conversation behind the card (the
    timeline's "… and Carol Wynn joined.") is not read as listed. Since 11-27 the details open as a card over the
    conversation, so the earlier rule (everything right of the filter line's left edge) took the timeline in too."""
    filter_node = next((n for n in tree if FILTER in kit.name_of(n) or FILTER in str(n.get("value") or "")), None)
    if filter_node is None:
        return []
    by_path = {n["path"]: n for n in tree}
    window = by_path.get(filter_node["path"].split("/")[0]) or {}
    limit = 0.75 * (window.get("frame") or [0, 0, 0, 0])[2]
    card = filter_node["path"]
    path = card
    while path.count("/") > 0:
        path = path.rsplit("/", 1)[0]
        node = by_path.get(path)
        width = (node.get("frame") or [0, 0, 0, 0])[2] if node else 0
        if node is None or width >= limit:
            break
        card = path
    inside = [n for n in tree if n["path"] == card or n["path"].startswith(card + "/")]
    return kit.tree_texts(inside)


def judge_members(texts: List[str], bob: str, carol: str) -> List[str]:
    """(b) over the window's texts once the tab shows."""
    joined = " | ".join(texts)
    problems: List[str] = []
    if FILTER not in joined:
        problems.append(f"the Members tab does not say “{FILTER}”")
    if "Show Everyone" not in joined:
        problems.append("the filtered Members tab offers no “Show Everyone”")
    if bob not in joined:
        problems.append(f"{bob} is not listed among the people with devices they haven't verified")
    if f"Not verified: {DEVICE_NAME}" not in joined and "Has a device they haven't verified" not in joined:
        problems.append(f"{bob}'s device he has not verified (“{DEVICE_NAME}”) is not named")
    if carol in joined:
        problems.append(f"{carol}, who has no such device, is listed")
    return problems


@row("B42", "From the line about unverified devices, Show Devices… lists only the people it is about with their "
            "devices (the owner's R2)", unlocked=True)
def b42(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    for user, shown in ((bob, b39.BOB), (carol, CAROL)):
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": shown})
    tag = secrets.token_hex(2)
    name = f"Plans with Bob {tag}"
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    choose_sharing(t, app, "Devices Their Owners Verified")
    room = bob.create_room(name, invite=[alice.user_id, carol.user_id], encrypted=True)
    alice.join(room)
    carol.join(room)
    host = nio_peers.NioHost(t)
    problems: List[str] = []
    try:
        nio = host.open(bob)
        nio.call("ext_ei_verify_identity", password=bob.password)
        nio.sync()
        nio.call("send_text", room=room, body=f"the plan {tag}")
        steps.wait_shows_anywhere(t, app, name, 60)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        host.open(bob, device_name=DEVICE_NAME)
        t.wait("the line about bob's device he has not verified", lambda: b39.line_node(app.tree()), 90)
        tree = app.tree()
        line = b39.line_node(tree)
        show = show_of(tree, line) if line else None
        if show is None:
            raise Fail(f"the line “{b39.line_words(line or {})}” offers no “{SHOW}”")
        app.press(f"path={show['path']};role={show['role']}")
        t.wait(f"the Members tab saying “{FILTER}”", lambda: steps.shows_anywhere(app, FILTER), 20)
        texts = tab_texts(app.tree())
        t.note(f"after {SHOW} the window reads {[x for x in texts if 'verif' in x or b39.BOB in x or CAROL in x][:8]}")
        problems += judge_members(texts, b39.BOB, CAROL)
    finally:
        host.stop()
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note(f"{SHOW} opened the Members tab filtered to bob and his device he has not verified, without carol")
