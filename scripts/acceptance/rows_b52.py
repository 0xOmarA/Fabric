"""B52. A mention of someone the Mac has not loaded shows the person's name, never the address (the owner's report,
2026-11-18 evening).

carol, whose display name is set on the server, shares no room with alice, so the Mac has loaded nothing of her. bob
mentions her in his room as the spec writes a mention (a link to her matrix.to address, with her name as its text). In
alice's conversation, read from outside as VoiceOver reads it (the copy never comes forward):

1. the mention is a link in the message, named with carol's name, never with her address (@carol:localhost);
2. the message's own words say her name and not her address.

On develop 7edf042769 (2026-11-18 18:18) the mention's link reads "@carol:localhost": the row fails there, as the owner
reported.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List

import kit
import matrix
import steps
from kit import Fail, Row, row


def plain(text: str) -> str:
    return (text or "").translate(kit.NAME_MARKS).strip()


def mention_problems(cell_words: str, links: List[str], name: str, address: str) -> List[str]:
    """What is wrong with how a message shows a mention of the person `name` (`address`): its links (their names) and
    the cell's own words."""
    problems = []
    if not any(plain(link) == name for link in links):
        shown = [plain(link) for link in links if plain(link) in (address, name) or "@" in plain(link)]
        problems.append(f"no link of the message is named “{name}”" + (f"; the mention reads {shown}" if shown else
                                                                         f"; its links read {[plain(l) for l in links]}"))
    if any(plain(link) == address for link in links):
        problems.append(f"the mention is named with the address “{address}”")
    if address in plain(cell_words):
        problems.append(f"the message's words show the address “{address}”")
    return problems


@row("B52", "A mention of someone the Mac has not loaded shows the person's name, never the address", unlocked=True)
def b52(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    tag = secrets.token_hex(2)
    name = f"Carol Example {tag}"
    carol.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(carol.user_id)}/displayname", {"displayname": name})
    room_name = f"Mentions room {tag}"
    room = bob.create_room(room_name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{room_name}”", 60, role="AXCell", label=room_name)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    words = f"please ask about the launch {tag}"
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
             {"msgtype": "m.text", "body": f"{name}: {words}", "format": "org.matrix.custom.html",
              "formatted_body": f'<a href="https://matrix.to/#/{carol.user_id}">{name}</a>: {words}',
              "m.mentions": {"user_ids": [carol.user_id]}})

    def message() -> Dict[str, Any]:
        return next((n for n in app.tree() if n["role"] == "AXCell" and words in (n.get("description") or "")
                     and not (n.get("description") or "").startswith(room_name)), None)

    cell = t.wait("bob's message with the mention in the transcript", message, 30)
    links = [n.get("description") or n.get("title") or "" for n in app.tree()
             if n["role"] == "AXLink" and n["path"].startswith(cell["path"] + "/")]
    t.note(f"the message reads “{plain(cell.get('description'))[-100:]}”; its links: {[plain(l) for l in links]}")
    problems = mention_problems(cell.get("description") or "", links, name, carol.user_id)
    if problems:
        raise Fail(" | ".join(problems))
