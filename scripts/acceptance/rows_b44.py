"""B44: a person's picture the window has shown is drawn at once in their profile card, and opening the card again asks
the server for nothing (the owner's report R15, 2026-11-17: about two seconds for a picture in the profile card each
time, the generated picture shown first; fixed on `pictures-shown-at-once`).

bob and carol (each with a photo) write in a conversation alice's Fabric shows, so the window has drawn both pictures.
The app signs in through the row's recording proxy, which keeps every request. Checked:
(a) when bob's profile card opens (his message's Show Profile, found by its words just before), the first read of the
    card that finds its picture finds his photo, never a generated picture first (the in-app `pictures` read, polled
    from the moment of the action, while a fresh answer for bob's avatar is held);
(b) after carol's card has taken its place, opening bob's card again sends no request for bob's picture.
Nothing is clicked; nothing comes to the front.
"""

from __future__ import annotations

import json
import re
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_a16 as a16
import rows_b40 as b40
import rows_b7 as b7
import rows_c2 as c2
import steps
from kit import Fail, Row, row
from rows_i4_i5 import proxy_for


def pictures(app: kit.App) -> List[Dict[str, Any]]:
    """Every picture the copy draws now (`axdrive pictures`, an in-app read)."""
    result = app.ax("pictures", check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the app's read of its drawn pictures: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def card_picture(found: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The profile card's picture in one read, if the card shows."""
    return next((p for p in found if p.get("source") == "ProfileBodyView"), None)


def judge_first(reads: List[Tuple[float, Optional[Dict[str, Any]]]], person: str) -> List[str]:
    """(a): the first read that found the card's picture found the photo."""
    seen = [(at, p) for at, p in reads if p is not None]
    if not seen:
        return [f"{person}'s profile card never showed a picture in {len(reads)} read(s)"]
    at, first = seen[0]
    if first.get("kind") != "photo":
        return [f"{person}'s profile card first drew a {first.get('kind')} picture ({at:.2f} s after the action), not the "
                f"photo the window had already drawn"]
    return []


def judge_second(asked: List[str], media: str, person: str) -> List[str]:
    """(b): no request for the person's picture during the second opening."""
    mine = [line for line in asked if media in line]
    if mine:
        return [f"opening {person}'s profile card again asked the server for the picture again: {mine[:3]}"]
    return []


def show_profile(t: Row, app: kit.App, words: str) -> None:
    """Performs Show Profile on the message showing `words` in the transcript, found by those words at the act
    (`kit.act_on_message`, rowcheck's seventh rule)."""
    t.wait(f"the message “{words}”", lambda: a16.message_cell(app, words), 20)

    def act(query: str, element: Dict[str, Any]) -> Any:
        action = next((a for a in element.get("actions", []) if a.startswith("Name:Show Profile")), None)
        if action is None:
            raise Fail(f"the message “{words}” offers no Show Profile action ({element.get('actions')})")
        return app.ax("action", query, action)

    kit.act_on_message(app, f"Show Profile on “{words}”", lambda: a16.message_cell(app, words), act, read_back=True)


def watch_card(app: kit.App, seconds: float) -> List[Tuple[float, Optional[Dict[str, Any]]]]:
    """Reads the card's picture as fast as the in-app read allows for `seconds`, or until it shows a photo."""
    reads: List[Tuple[float, Optional[Dict[str, Any]]]] = []
    started = time.monotonic()
    while time.monotonic() - started < seconds:
        picture = card_picture(pictures(app))
        reads.append((time.monotonic() - started, picture))
        if picture is not None and picture.get("kind") == "photo":
            break
    return reads


@row("B44", "A person's picture the window has shown is in their profile card at once, and a second opening asks the "
            "server for nothing (the owner's R15)", unlocked=True)
def b44(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    tag = secrets.token_hex(2)
    media: Dict[str, str] = {}
    for user, shown in ((bob, "Bob Jarvis"), (carol, "Carol Wynn")):
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname", {"displayname": shown})
        mxc = c2.upload(user, c2.png(96, 96), "image/png", f"{shown.split()[0].lower()}-{tag}.png")
        user.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/avatar_url", {"avatar_url": mxc})
        media[user.user_id] = mxc.split("mxc://", 1)[-1]
    proxy = proxy_for(t, server)
    t.watches.append(proxy)
    app = t.launch(agent=False)
    steps.sign_in(t, app, b7.Through(proxy.url), alice)
    name = f"Pictures {tag}"
    room = steps.open_room(t, app, alice, bob, name)
    bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": carol.user_id})
    carol.join(room)
    bob_words, carol_words = f"bob's word {tag}", f"carol's word {tag}"
    bob_event = bob.send_text(room, bob_words)
    carol.send_text(room, carol_words)
    steps.wait_transcript_shows(t, app, name, carol_words, 30)

    def warmed_picture() -> bool:
        """Read the avatar inside Bob's own drawn conversation row."""
        avatars = [p for p in pictures(app) if p.get("source") == "AvatarView" and p.get("table") == "Messages"]
        message = [r for r in b40.drawn_rows(app) if r.get("room") == room and not r.get("thread")
                   and r.get("event") == bob_event and r.get("shown")]
        avatar = b40.picture_beside(avatars, message, bob_words)
        return bool(avatar and avatar.get("kind") == "photo")

    t.wait("bob's photo drawn beside his message", warmed_picture, 30)
    problems: List[str] = []

    hold = proxy.hold(r"/(?:thumbnail|download)/" + re.escape(media[bob.user_id]) + r"$", "answer")
    try:
        show_profile(t, app, bob_words)
        reads = watch_card(app, 5.0)
    finally:
        hold.released.set()
    held_answer = hold.exchange
    if held_answer is not None:
        t.wait("the held avatar answer to be delivered", lambda: held_answer.answered, 10)
    t.note(f"bob's avatar during the first picture read: {'fresh answer held' if held_answer else 'no fresh request'}")
    t.note(f"bob's card, first opening: {len(reads)} read(s); the first with a picture: "
           f"{next(((round(at, 2), p.get('kind')) for at, p in reads if p), 'none')}")
    problems += judge_first(reads, "bob")

    show_profile(t, app, carol_words)
    t.wait("carol's card in place of bob's", lambda: (lambda p: p if p and p.get("kind") == "photo" else None)(
        card_picture(pictures(app))), 15)
    mark = time.monotonic()
    show_profile(t, app, bob_words)
    again = watch_card(app, 5.0)
    settled = time.monotonic()
    t.wait("two seconds of requests after the second opening", lambda: time.monotonic() - settled >= 2.0, 5, interval=0.2)
    asked = [f"{item.method} {item.path}" for item in proxy.since(mark)]
    t.note(f"bob's card, second opening: first picture {next((p.get('kind') for _, p in again if p), 'none')}; the app "
           f"asked {len(asked)} request(s) meanwhile, {len([a for a in asked if '/media/' in a])} for media")
    problems += judge_first(again, "bob (again)")
    problems += judge_second(asked, media[bob.user_id], "bob")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("bob's profile card drew his photo in its first read with a picture, and opening it again asked the server "
           "for nothing")
