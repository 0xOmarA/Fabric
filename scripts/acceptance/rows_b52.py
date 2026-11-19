"""B52. The transcript names a silent room member and a same-server nonmember.

The original fixture only covered the nonmember: Carol was registered on Alice's server and never joined the room.
Both checks use link text that differs from the expected name.
"""

from __future__ import annotations

import secrets
from typing import List, Tuple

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


def mention_room(t: Row) -> Tuple[kit.Server, matrix.User, matrix.User, str, str, Tuple[matrix.User, matrix.User]]:
    """Both row fixtures, from a new account and a room where Carol has never spoken."""
    server = t.server()
    alice, bob, carol, dave = (server.register(name) for name in ("alice", "bob", "carol", "dave"))
    tag = secrets.token_hex(2)
    room_name = f"Mentions room {tag}"
    for user, name in zip((carol, dave), mention_names(tag)):
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": name})
    room = bob.create_room(room_name, invite=[alice.user_id, carol.user_id])
    alice.join(room)
    carol.join(room)
    t.check(alice.membership(room, carol.user_id) == "join", "Carol joined the room and sent no messages")
    t.check(alice.membership(room, dave.user_id) is None, "Dave is on Alice's server and has no membership in the room")
    return server, alice, bob, room, tag, (carol, dave)


def mention_names(tag: str) -> Tuple[str, str]:
    return f"Carol {tag}", f"Dave {tag}"


def send_mentions(bob: matrix.User, room: str, people: Tuple[matrix.User, matrix.User], words: str, url: str = "") -> None:
    carol, dave = people
    html = f'<a href="https://matrix.to/#/{carol.user_id}">First person</a> and ' \
           f'<a href="https://matrix.to/#/{dave.user_id}">Second person</a>: {words}'
    body = f"First person and Second person: {words}"
    if url:
        body += f" {url}"
        html += f' <a href="{url}">{url}</a>'
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
             {"msgtype": "m.text", "body": body, "format": "org.matrix.custom.html", "formatted_body": html,
              "m.mentions": {"user_ids": [person.user_id for person in people]}})


@row("B52", "The conversation names a silent member and a same-server nonmember", unlocked=True)
def b52(t: Row) -> None:
    server, alice, bob, room, tag, people = mention_room(t)
    room_name = f"Mentions room {tag}"
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{room_name}”", 60, role="AXCell", label=room_name)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    words = f"please ask about the launch {tag}"
    send_mentions(bob, room, people, words)

    problems = ["no message with both mentions appeared"]

    def named_message() -> bool:
        nonlocal problems
        tree = app.tree()
        cell = next((n for n in tree if n["role"] == "AXCell" and words in (n.get("description") or "")
                     and not (n.get("description") or "").startswith(room_name)), None)
        if cell is None:
            return False
        links = [n.get("description") or n.get("title") or "" for n in tree
                 if n["role"] == "AXLink" and n["path"].startswith(cell["path"] + "/")]
        text = cell.get("description") or ""
        problems = [problem for person, name in zip(people, mention_names(tag))
                    for problem in mention_problems(text, links, name, person.user_id)]
        if not problems:
            t.note(f"the message reads “{plain(text)[-100:]}”; its links: {[plain(link) for link in links]}")
        return not problems

    try:
        t.wait("Bob's message with both mentions named", named_message, 30)
    except Fail:
        raise Fail(" | ".join(problems)) from None
