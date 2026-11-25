"""B39: the line about unverified devices is one line with the names first, can be closed, and stays closed in that
conversation until another unverified device appears (the owner's reports R1 and R2, 2026-11-17; fixed by
`trust-line-can-be-dismissed`, on develop since 21:08).

bob's nio device is cross-signed by his identity (as row B28 sets him up) in an encrypted conversation with alice; then
bob signs in on a second device his identity does not sign, and the line shows above alice's message box. Since
01ad71ae75 (11-19) message keys go to every device by default, so such a device reads what alice sends and the line says
nothing of it; alice first chooses "Devices Their Owners Verified" in Settings, as row B28 does. Checked:
(a) it is one line that starts with bob's name ("Bob Jarvis has a device they haven't verified"), and a Close sits
    beside it;
(b) Close (pressed through Accessibility, found again just before the press) takes the line away;
(c) it stays away when the conversation is opened again from another one, and after Fabric is quit and opened again;
(d) when bob signs in on a third device his identity does not sign, the line comes back.
Read only through Accessibility; nothing comes to the front.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional

import kit
import matrix
import nio_peers
import steps
from kit import Fail, Row, row
from rows_owner_1116 import choose_sharing

LINE_WORDS = "haven't verified"
BOB = "Bob Jarvis"


def line_node(tree: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The line about devices their owners have not verified, when it shows."""
    return next((n for n in tree if LINE_WORDS in kit.name_of(n) or LINE_WORDS in str(n.get("value") or "")), None)


def line_words(node: Dict[str, Any]) -> str:
    return (kit.name_of(node) or str(node.get("value") or "")).replace("⁨", "").replace("⁩", "")


def close_of(tree: List[Dict[str, Any]], line: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """The Close beside `line`: a button named Close whose middle lies within the line's height."""
    frame = line.get("frame") or [0, 0, 0, 0]
    top, bottom = frame[1] - 4, frame[1] + frame[3] + 4
    return next((n for n in tree if n["role"] == "AXButton" and kit.named(n, "Close")
                 and top <= (n.get("frame") or [0, -100, 0, 0])[1] + (n.get("frame") or [0, 0, 0, 0])[3] / 2 <= bottom),
                None)


def judge_line(words: str, close: Optional[Dict[str, Any]], name: str) -> List[str]:
    """(a): one line, the names first, a Close beside it."""
    problems: List[str] = []
    if not words.startswith(name):
        problems.append(f"the line does not start with the name: “{words}”")
    if "\n" in words or "so it can't read" in words or "Ask them" in words:
        problems.append(f"the line is not one line of names: “{words}”")
    if close is None:
        problems.append("no Close sits beside the line")
    return problems


def open_from_other(t: Row, app: kit.App, other: str, name: str) -> None:
    """Opens `other`, then `name` again, as a person comes back to a conversation."""
    app.select(f"role=AXCell;label={other}")
    steps.wait_open(t, app, other, 30)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


def absent_for(t: Row, app: kit.App, seconds: float, what: str) -> Optional[str]:
    """None when the line stays away for `seconds`; else what it says."""
    try:
        shown = t.wait(f"the line to come back ({what})", lambda: line_node(app.tree()), seconds, interval=1.0)
    except Fail:
        return None
    return line_words(shown)


@row("B39", "The line about unverified devices is one line with names first, can be closed, and stays closed until "
            "another unverified device appears (the owner's R1 and R2)", unlocked=True)
def b39(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/displayname", {"displayname": BOB})
    tag = secrets.token_hex(2)
    name, other = f"Plans with Bob {tag}", f"Other room {tag}"
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    t.wait("the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    choose_sharing(t, app, "Devices Their Owners Verified")
    room = bob.create_room(name, invite=[alice.user_id], encrypted=True)
    alice.join(room)
    other_room = bob.create_room(other, invite=[alice.user_id])
    alice.join(other_room)
    host = nio_peers.NioHost(t)
    problems: List[str] = []
    try:
        nio = host.open(bob)
        nio.call("ext_ei_verify_identity", password=bob.password)
        nio.sync()
        t.wait("bob's nio to know the Mac's device",
               lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
        nio.call("send_text", room=room, body=f"the plan {tag}")
        steps.wait_shows_anywhere(t, app, name, 60)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        stray = host.open(bob, device_name="unsigned nio device")
        t.note(f"bob signed in on a second device {stray.device_id} his identity does not sign")

        line = t.wait("the line about bob's device he has not verified", lambda: line_node(app.tree()), 90)
        tree = app.tree()
        line = line_node(tree) or line
        words = line_words(line)
        close = close_of(tree, line)
        t.note(f"the line reads “{words}”; Close beside it: {bool(close)}")
        problems += judge_line(words, close, BOB)

        if close is not None:
            # Found again just before the press: the composer lays out again as the line changes.
            tree = app.tree()
            again = close_of(tree, line_node(tree) or line)
            if again is None:
                raise Fail("the line's Close went away before it was pressed")
            app.press(f"path={again['path']};role=AXButton")
            try:
                t.wait("the line to go after Close", lambda: line_node(app.tree()) is None, 15)
                t.note("Close took the line away")
            except Fail:
                problems.append("the line stayed after its Close was pressed")
            open_from_other(t, app, other, name)
            back = absent_for(t, app, 10, "opened again from another conversation")
            if back:
                problems.append(f"the closed line came back when the conversation was opened again: “{back}”")
            took = app.quit()
            t.note(f"Fabric quit in {took:.1f} s")
            app = t.launch(agent=False)
            steps.wait_shows_anywhere(t, app, name, 60)
            app.select(f"role=AXCell;label={name}")
            steps.wait_open(t, app, name, 30)
            back = absent_for(t, app, 15, "after Fabric was opened again")
            if back:
                problems.append(f"the closed line came back after Fabric was opened again: “{back}”")
            third = host.open(bob, device_name="second unsigned nio device")
            t.note(f"bob signed in on a third device {third.device_id} his identity does not sign")
            try:
                shown = t.wait("the line to come back for the new device", lambda: line_node(app.tree()), 90)
                t.note(f"with another unverified device the line is back: “{line_words(shown)}”")
            except Fail:
                problems.append("the line did not come back when bob signed in on another device he has not verified")
    finally:
        host.stop()
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("the line was one line with bob's name first, Close took it away, it stayed away on return and after a "
           "relaunch, and it came back for a new unverified device")
