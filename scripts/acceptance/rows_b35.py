"""B35: "This message was deleted." sits centred beside its tile, in the conversation and in the thread card (the owner's
report R16, 2026-11-17: the sentence sat at the top of its icon).

DESIGN's tombstone (Slack's `messages/020`): a 36 pt tile with the trash glyph where the avatar goes, and the sentence in
the body's size beside it. The owner's report is about where the sentence sits against the tile: its vertical centre
must be the tile's. Neither is an element of its own to an assistive tool (the row is one element), so the row reads
them where the app draws them: the in-app driver's `rows` read gives each row's drawn lines and marks with their frames
in the window (`SuiteRows`, send-row-b30 with bf00b2261), no picture of the screen.

bob sends a message and deletes it (the conversation's tombstone), then a thread with two replies; the thread card
opens, and bob deletes one reply (the card's tombstone). Checked for each tombstone: the sentence's vertical centre is
within HALF_POINT of the tile's, and the sentence stands beside the tile, not over it. A tombstone missing in the
conversation or in the card fails too.

Read only: nothing comes to the front, no hover, no click.
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_b6 as b6
import steps
from kit import Fail, Row, row

SENTENCE = "This message was deleted."
# How far the sentence's centre may sit from the tile's: rounding to a pixel on a 2x screen.
HALF_POINT = 0.5
# How much further right than the conversation's tombstone a row must start to be the thread card's.
CARD_OFFSET = 60.0


def drawn_rows(app: kit.App) -> List[Dict[str, Any]]:
    """The rows the app draws now, each with its drawn lines and marks (`axdrive rows`, an in-app read)."""
    result = app.ax("rows", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn rows: {result.stderr.strip()}")
    return [r for r in (json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")) if "view" in r]


def tombstone_parts(row_state: Dict[str, Any]) -> Optional[Tuple[List[float], Optional[List[float]]]]:
    """The sentence's frame and the tile's (the first rounded mark) of a removed message's row; None for another row."""
    sentence = next((p["frame"] for p in row_state.get("lines", []) if p.get("text") == SENTENCE), None)
    if sentence is None:
        return None
    tile = next((p["frame"] for p in row_state.get("marks", []) if str(p.get("shape", "")).startswith("rounded")), None)
    return sentence, tile


def redact(user: matrix.User, room: str, event_id: str) -> None:
    """`user` deletes `event_id`."""
    user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/redact/{matrix.quote(event_id)}/{secrets.token_hex(8)}", {})


def centre_y(frame: List[float]) -> float:
    return frame[1] + frame[3] / 2


def judge(where: str, parts: Optional[Tuple[List[float], Optional[List[float]]]]) -> List[str]:
    """The problems of one tombstone `where` (the conversation, the thread card)."""
    if parts is None:
        return [f"{where} shows no row drawing “{SENTENCE}”"]
    sentence, tile = parts
    if tile is None:
        return [f"{where}'s “{SENTENCE}” is drawn with no tile beside it"]
    problems: List[str] = []
    off = centre_y(sentence) - centre_y(tile)
    if abs(off) > HALF_POINT:
        problems.append(f"{where}: the sentence's vertical centre is {off:+.1f} pt from its tile's (sentence {sentence}, "
                        f"tile {tile}, in the window)")
    if sentence[0] < tile[0] + tile[2]:
        problems.append(f"{where}: the sentence {sentence} starts over its tile {tile}, not beside it")
    return problems


def tombstones(app: kit.App) -> List[Tuple[float, Tuple[List[float], Optional[List[float]]]]]:
    """Every removed message's row drawn now, as (its row's x in the window, its parts)."""
    found = []
    for state in drawn_rows(app):
        parts = tombstone_parts(state)
        if parts is not None:
            found.append((float((state.get("frame") or [0.0])[0]), parts))
    return found


@row("B35", "“This message was deleted.” sits centred beside its tile, in the conversation and the thread card (the "
            "owner's R16)", unlocked=True)
def b35(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    room = steps.open_room(t, app, alice, bob, f"Deleted lines {tag}")
    gone = f"a message bob takes back {tag}"
    gone_id = bob.send_text(room, gone)
    steps.wait_transcript_shows(t, app, t.room_name, gone, timeout=30)
    redact(bob, room, gone_id)
    conversation = t.wait("the conversation's removed message drawn", lambda: tombstones(app) or None, 30)
    left = min(x for x, _ in conversation)
    problems = judge("the conversation", conversation[0][1])
    t.note(f"the conversation's tombstone: sentence {conversation[0][1][0]}, tile {conversation[0][1][1]}")

    root_text = f"the thread about the move {tag}"
    root = bob.send_text(room, root_text)
    replies = []
    for words in (f"first reply {tag}", f"second reply {tag}"):
        replies.append(bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}", {
            "msgtype": "m.text", "body": words,
            "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                             "m.in_reply_to": {"event_id": root}}})["event_id"])
    steps.wait_transcript_shows(t, app, t.room_name, root_text, timeout=30)
    way = b6.reply_in_thread(t, app, root_text)
    t.wait("the thread card to show the first reply", lambda: b6.card_shows(app, f"first reply {tag}"), 30)
    redact(bob, room, replies[0])
    try:
        card = t.wait("the thread card's removed reply drawn", lambda: [
            parts for x, parts in tombstones(app) if x > left + CARD_OFFSET] or None, 30)
        card_parts: Optional[Tuple[List[float], Optional[List[float]]]] = card[0]
    except Fail:
        card_parts = None
    t.note(f"the thread card opened through {way}; its tombstone: "
           f"{f'sentence {card_parts[0]}, tile {card_parts[1]}' if card_parts else 'none drawn'}")
    problems += judge("the thread card", card_parts)
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note(f"“{SENTENCE}” is centred beside its tile in the conversation and in the thread card")
