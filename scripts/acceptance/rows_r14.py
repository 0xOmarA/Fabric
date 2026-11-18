"""The owner's report R14 of 2026-11-17 as a real-app row: some people with a name set showed as their Matrix ID, and
their pictures did not load in the conversation, though their profile cards showed both.

R14. bob sets a name and a picture, writes once in carol's room, and carol then writes sixty messages, so the Mac's
first sync (which loads members lazily) carries carol's member event and not bob's. The Mac signs in through a proxy
that lists every media request, opens the room, and scrolls back by real scroll-wheel events until bob's message is in
the transcript. His message reads his name as his profile gives it (the profile card asks the server for the same
profile), never his Matrix ID, and the app asks the server for his picture, the same media the profile names, which
it asks for only to draw it. Message rows expose no avatar through Accessibility, so the picture is proven by the
request, not by pixels: what the row cannot see is the drawn picture itself, which the window tests cover
(`LateSenderNameTests`, `SeenMemberNamesTests`).
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional

import kit
import matrix
import rows_a10_b20 as b20
import rows_b6 as b6
import rows_c2 as c2
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row

# Messages carol writes after bob's: more than a first sync's window holds, so bob's message is reached only by
# scrolling back.
LATER = 60
# Scroll-wheel steps tried before giving up on reaching bob's message, each followed by a short wait for the page.
SCROLLS = 40


def label(node: Optional[Dict[str, Any]]) -> str:
    return (node or {}).get("description") or (node or {}).get("title") or ""


@row("R14", "A person seen only in older history shows with their name and picture once scrolled back to, as their "
            "profile card shows them", unlocked=True)
def r14(t: Row) -> None:
    server = t.server()
    proxy = owner.ThumbnailProxy(t, server.port, t.instance.port_base + 9)
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    tag = secrets.token_hex(2)
    name = f"Robert Ross {tag}"
    photo = c2.upload(bob, c2.png(96, 96), "image/png", f"bob-{tag}.png")
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/displayname", {"displayname": name})
    bob.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}/avatar_url", {"avatar_url": photo})
    profile = bob.call("GET", f"/_matrix/client/v3/profile/{matrix.quote(bob.user_id)}")
    t.note(f"bob's profile on the server, which his profile card shows: {profile}")
    room_name = f"Archive {tag}"
    room = carol.create_room(room_name, invite=[alice.user_id, bob.user_id])
    alice.join(room)
    bob.join(room)
    old = f"from long ago {tag}"
    bob.send_text(room, old)
    for i in range(LATER):
        carol.send_text(room, f"later message {i} {tag}")

    app = t.launch(agent=False)
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    steps.wait_shows_anywhere(t, app, room_name, 60)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    t.wait("the newest message in the transcript", lambda: b6.message_row(app, f"later message {LATER - 1} {tag}"), 60)
    media = photo.rsplit("/", 1)[-1]
    asked_before = [p for _, p, _ in proxy.seen if media in p]
    t.note(f"before scrolling back, the app asked for bob's picture {len(asked_before)} time(s): {asked_before}")

    table = owner.transcript(app)
    if table is None:
        raise Fail("the conversation shows no transcript labelled Messages")
    area = owner.scroll_area_of(app, table) or table
    found = None
    for _ in range(SCROLLS):
        found = b6.message_row(app, old)
        if found:
            break
        app.scroll(f"path={area['path']}", by=-600, times=5)
        time.sleep(0.5)
    if not found:
        raise Fail(f"bob's message “{old}” never came into the transcript after {SCROLLS} rounds of scrolling back")

    problems: List[str] = []
    try:
        shown = t.wait(f"bob's message to read his name “{name}”",
                       lambda: (lambda n: n if name in label(n) else None)(b6.message_row(app, old)), 30)
        t.note(f"bob's message reads “{label(shown)[:120]}”")
    except Fail:
        problems.append(f"bob's message reads “{label(b6.message_row(app, old))[:120]}”, not his name “{name}” "
                        f"(his Matrix ID is {bob.user_id})")
    try:
        t.wait("the app to ask the server for bob's picture",
               lambda: [p for _, p, _ in proxy.seen if media in p] or None, 30)
        t.note(f"the app asked for bob's picture: {[(p, s) for _, p, s in proxy.seen if media in p]}")
    except Fail:
        problems.append(f"the app never asked for bob's picture ({photo}), so his message shows the generated picture")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
