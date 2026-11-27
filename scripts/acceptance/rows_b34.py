"""B34: a reaction added and then taken back in an encrypted conversation leaves no row anywhere (the owner's report R19,
2026-11-17).

People: alice on the row's Fabric, carol on a second Fabric (her own copy, own data root and keychain run), and bob on
a matrix-nio device cross-signed by his identity (as row B28 sets him up). bob creates an encrypted conversation with
both and sends one message. carol's Fabric signs in first and is quit, so her device is in the room when alice reacts
and receives the room key like any member's device; no row keeps two copies open at once, so carol's Fabric reads the
conversation when it is opened again, as a person who comes back to it does.

alice reacts to bob's message from the message's React action (the picker's thumbs up) and takes the reaction back by
pressing her pill. Checked:
(a) alice's conversation has the same rows before the reaction, while it stands and after it is taken back: one more
    row, or a row that reads as a deleted or unreadable message, fails;
(b) carol's Fabric shows no row of alice's in the conversation at all (alice sent nothing but the reaction);
(c) bob's nio, reading the conversation's timeline, holds no message event of alice's and no deleted-message
    placeholder for the reaction: every event alice sent is a reaction or a redaction, and the reaction, once taken
    back, is a redacted `m.reaction` (a redacted encrypted event cannot be told from a deleted message: every other
    client shows it as one);
(d) bob's notification count for the conversation, as his sync reads it, did not rise when the reaction was added.

On develop (335752b4d) the expected failure is the report's: a row or a placeholder is left for the reaction.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import nio_peers
import rows_b12 as b12
import rows_b4_b5 as b5
import steps
from kit import Fail, Row, row

# Words a row of a deleted or unreadable message reads; a row reading one of them is the report's fault.
PLACEHOLDER_WORDS = ("deleted", "Asking your devices", "decrypt", "can't be read", "Waiting for this message")
# Seconds the conversation is left after the reaction is taken back, before its rows are read for good.
SETTLE = 5.0
REACTION_NAME = "thumbs up"


# MARK: Reads


def transcript_rows(tree: List[Dict[str, Any]]) -> List[str]:
    """The words of each row of the open conversation's transcript (the table named "Messages"), as an outside client
    reads them: the row's own name, else every text inside it. A day divider or an activity line names itself only
    through its texts, which on 2026-11-17 left every row reading '' and the row unable to tell one from another."""
    table = next((n for n in tree if n["role"] in ("AXTable", "AXOutline", "AXList") and kit.name_of(n) == "Messages"), None)
    if table is None:
        return []
    cells = [n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table["path"] + "/")]
    if not cells:
        return []
    top = min(c["path"].count("/") for c in cells)
    rows = []
    for cell in (c for c in cells if c["path"].count("/") == top):
        inside = [n for n in tree if n["path"].startswith(cell["path"] + "/")]
        rows.append(kit.name_of(cell) or " | ".join(dict.fromkeys(kit.tree_texts(inside))))
    return rows


def label(node: Dict[str, Any]) -> str:
    return kit.name_of(node)


def notification_count(user: matrix.User, room: str) -> int:
    """`user`'s notification count for `room`, as a sync reads it (the server's own count)."""
    answer = user.call("GET", "/_matrix/client/v3/sync?timeout=0")
    return int(answer.get("rooms", {}).get("join", {}).get(room, {}).get("unread_notifications", {})
               .get("notification_count", 0))


def events_after(user: matrix.User, room: str, mark: str) -> List[Dict[str, Any]]:
    """The room's events after the event `mark`, oldest first, as `user` reads them from the server."""
    found = list(reversed(b5.events(user, room, limit=100)))
    ids = [e.get("event_id") for e in found]
    return found[ids.index(mark) + 1:] if mark in ids else found


# MARK: Judgements


def window_problems(before: List[str], after: List[str], when: str) -> List[str]:
    """(a): the rows of alice's conversation `when` against those before the reaction."""
    problems: List[str] = []
    if len(after) != len(before):
        problems.append(f"{when} the conversation has {len(after)} row(s), not the {len(before)} it had before the "
                        f"reaction: {after}")
    placeholders = [x for x in after if any(w.lower() in x.lower() for w in PLACEHOLDER_WORDS)]
    if placeholders:
        problems.append(f"{when} a row reads as a deleted or unreadable message: {placeholders}")
    return problems


def second_fabric_problems(labels: List[str], reactor: str) -> List[str]:
    """(b): carol's rows; any row of the reactor's, or a deleted or unreadable message, is the fault."""
    problems: List[str] = []
    theirs = [x for x in labels if x.startswith(reactor + ",") or x.startswith(reactor + " ")]
    if theirs:
        problems.append(f"the second Fabric shows a row of {reactor}'s, who sent only the reaction: {theirs}")
    placeholders = [x for x in labels if any(w.lower() in x.lower() for w in PLACEHOLDER_WORDS)]
    if placeholders:
        problems.append(f"the second Fabric shows a deleted or unreadable message: {placeholders}")
    return problems


def nio_problems(timeline: List[Dict[str, Any]], reactor: str, reaction: Optional[str], start: str) -> List[str]:
    """(c): what bob's nio holds of the reactor's events (each {event_id, sender, type, source}) after the event `start`
    (bob's message, sent before the reaction): only what the reactor sent from then on is the reaction's doing; her
    join, earlier, is not (the row's real-window run of 2026-11-17 took it for one)."""
    problems: List[str] = []
    ids = [e.get("event_id") for e in timeline]
    if start not in ids:
        return [f"bob's nio timeline holds no event {start} (the message the reaction was added to) to count from"]
    theirs = [e for e in timeline[ids.index(start) + 1:] if e.get("sender") == reactor]
    if reaction is not None and not any(e.get("event_id") == reaction for e in theirs):
        problems.append(f"bob's nio holds no event {reaction} (the reaction) in its timeline")
    for e in theirs:
        kind = e.get("type") or (e.get("source") or {}).get("type")
        redacted = bool(((e.get("source") or {}).get("unsigned") or {}).get("redacted_because"))
        if kind == "m.room.message":
            problems.append(f"bob's nio holds a message event {e.get('event_id')} of {reactor}'s")
        elif kind not in ("m.reaction", "m.room.redaction") and redacted:
            problems.append(f"bob's nio holds {e.get('event_id')}, a deleted {kind} of {reactor}'s, which every client "
                            f"shows as a deleted message")
        elif kind not in ("m.reaction", "m.room.redaction"):
            problems.append(f"bob's nio holds {e.get('event_id')} of type {kind} from {reactor}, which is no reaction")
    return problems


def count_problems(before: int, during: int, after: int) -> List[str]:
    """(d): bob's count neither rose when the reaction was added (`during`) nor stands above where it was once the
    reaction was taken back (`after`)."""
    problems: List[str] = []
    if during > before:
        problems.append(f"bob's notification count for the conversation rose from {before} to {during} when the "
                        f"reaction was added")
    if after > before:
        problems.append(f"bob's notification count for the conversation is {after} after the reaction was taken back, "
                        f"above the {before} it was before")
    return problems


# MARK: The row


def reaction_pill(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The thumbs-up pill under the message showing `text`: a button Accessibility can press, named "<name>, <count>",
    found inside that message's own cell in one read of the tree, at the moment it is asked for (the transcript recycles
    its row views: a pill found anywhere, or a path read earlier, may be another message's)."""
    return pill_in(app.tree(), text)


def pill_in(tree: List[Dict[str, Any]], text: str) -> Optional[Dict[str, Any]]:
    """`reaction_pill` over one tree read. The message's cell is looked for in the transcript's table (named
    "Messages") and nowhere else: the conversation list previews a conversation's last message, so its row names the
    same words and comes first in the tree (2026-11-18, build 13's gate: the lookup took the list's row for the message
    and found no pill under it, while the window drew the pill under the message)."""
    table = next((n for n in tree if n["role"] in ("AXTable", "AXOutline", "AXList") and kit.name_of(n) == "Messages"), None)
    if table is None:
        return None
    cell = next((n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table["path"] + "/")
                 and text in label(n)), None)
    if cell is None:
        return None
    return next((n for n in tree if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXButton"
                 and "AXPress" in n.get("actions", [])
                 and label(n).replace("⁨", "").replace("⁩", "").lower().startswith(REACTION_NAME)), None)


def react(t: Row, app: kit.App, text: str) -> str:
    """Reacts to the message showing `text` with a thumbs up from its React action's picker; returns what was pressed."""
    b5.perform(t, app, text, "React")
    t.wait("the emoji picker", lambda: app.find(label="Search all emoji"), 15)
    app.set("role=AXTextField;label=Search all emoji", REACTION_NAME)
    def thumbs_up() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if "AXPress" in n.get("actions", []) and
                     ("👍" in label(n) or REACTION_NAME in label(n).lower())), None)
    t.wait("a thumbs-up in the picker that Accessibility can press", thumbs_up, 15)
    # Found again at the press: the picker's window may be listed anew between a read and the press (gate 87).
    choice = app.press_found("the picker's thumbs-up", thumbs_up)
    return label(choice)


def cells_settled(t: Row, app: kit.App, what: str) -> List[str]:
    """The conversation's row labels once two reads SETTLE seconds apart agree."""
    previous: List[str] = []

    def same() -> Optional[List[str]]:
        nonlocal previous
        now = transcript_rows(app.tree())
        if now and now == previous:
            return now
        previous = now
        return None

    return t.wait(what, same, 60, interval=SETTLE)


@row("B34", "A reaction added and taken back in an encrypted conversation leaves no row, for anyone (the owner's R19)",
     unlocked=True)
def b34(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    tag = secrets.token_hex(2)
    name = f"Reactions room {tag}"

    # carol's Fabric first: her device and keys are on the server before anyone sends.
    carol_app = t.launch(agent=False)
    carol_device = steps.sign_in(t, carol_app, server, carol)
    t.wait("carol's Mac device keys on the server", lambda: steps.keys_uploaded(carol, carol_device), 60)
    carol_app.quit()
    carol_home: Tuple[Any, str] = (t.root, t.keychain_run)

    t.new_root()
    app = t.launch(agent=False, attention="attended")
    device = steps.sign_in(t, app, server, alice)
    t.wait("alice's Mac device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)

    room = bob.create_room(name, invite=[alice.user_id, carol.user_id], encrypted=True)
    alice.join(room)
    carol.join(room)
    host = nio_peers.NioHost(t)
    problems: List[str] = []
    try:
        nio = host.open(bob)
        master = nio.call("ext_ei_verify_identity", password=bob.password)["master"]
        t.note(f"bob's nio device {nio.device_id} is cross-signed by his identity (master {master[:8]}…)")
        nio.call("sync_once", timeout_ms=0)
        for user, mac_device in ((alice, device), (carol, carol_device)):
            t.wait(f"bob's nio to know {user.user_id}'s Mac device",
                   lambda u=user, d=mac_device: d in nio.call("ext_ei_nio_track", user=u.user_id)["devices"], 60)
        words = f"the plan for spring {tag}"
        bob_event = nio.call("send_text", room=room, body=words)["event_id"]
        b12.open_conversation(t, app, name)
        steps.wait_transcript_shows(t, app, name, words, timeout=60)
        before = cells_settled(t, app, "alice's conversation to settle before the reaction")
        count_before = notification_count(bob, room)
        t.note(f"before the reaction alice's conversation has {len(before)} row(s) {before}; bob's notification count "
               f"for it is {count_before}")

        pressed = react(t, app, words)
        reaction = t.wait("alice's reaction on the server", lambda: next(
            (e["event_id"] for e in events_after(bob, room, bob_event) if e.get("sender") == alice.user_id
             and e.get("type") in ("m.reaction", "m.room.encrypted")), None), 30)
        t.wait("alice's pill under bob's message", lambda: reaction_pill(app, words), 30)
        count_during = notification_count(bob, room)
        during = cells_settled(t, app, "alice's conversation to settle with the reaction")
        kinds = [e.get("type") for e in events_after(bob, room, bob_event) if e.get("sender") == alice.user_id]
        t.note(f"“{pressed}” sent {reaction} ({kinds}); bob's notification count is then {count_during}; alice's "
               f"conversation has {len(during)} row(s)")
        problems += window_problems(before, during, "with the reaction,")

        kit.act_on_message(app, "the press on alice's thumbs-up pill", lambda: reaction_pill(app, words),
                           lambda query, _: app.press(f"{query};role=AXButton"),
                           gone="alice's thumbs-up pill is gone before she took it back")
        t.wait(f"the server to redact the reaction {reaction}", lambda: b5.redacted(bob, room, reaction), 30)
        after = cells_settled(t, app, "alice's conversation to settle after the reaction was taken back")
        count_after = notification_count(bob, room)
        t.note(f"after the reaction was taken back alice's conversation has {len(after)} row(s) {after}; bob's "
               f"notification count is {count_after}")
        problems += count_problems(count_before, count_during, count_after)
        problems += window_problems(before, after, "after the reaction was taken back,")
        app.quit()

        nio.call("sync_once", timeout_ms=0)
        timeline = nio.history(room)
        theirs = [(e.get("event_id"), e.get("type"), bool(((e.get("source") or {}).get("unsigned") or {})
                                                           .get("redacted_because"))) for e in timeline
                  if e.get("sender") == alice.user_id]
        t.note(f"bob's nio timeline holds of alice's (her join comes before bob's message {bob_event}, which the "
               f"judgement counts from): {theirs}")
        problems += nio_problems(timeline, alice.user_id, reaction, bob_event)

        t.root, t.keychain_run = carol_home
        second = t.launch(agent=False)
        b12.open_conversation(t, second, name)
        steps.wait_transcript_shows(t, second, name, words, timeout=60)
        shown = cells_settled(t, second, "carol's conversation to settle")
        t.note(f"carol's Fabric shows {len(shown)} row(s): {shown} (alice's showed {len(before)}: {before}; a row "
               f"carol's has besides is named here, and fails below if it is alice's or reads as a deleted or "
               f"unreadable message)")
        problems += second_fabric_problems(shown, "alice")
        second.quit()
    finally:
        host.stop()
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("the reaction left no row in alice's or carol's Fabric, bob's nio holds only a reaction and its redaction, "
           "and bob's notification count did not rise")
