"""B7. Scroll back to the beginning of a room, jump to a date, open a permalink."""

from __future__ import annotations

import secrets
import time
import urllib.parse
import uuid
from typing import Dict, List, Optional

import kit
import matrix
import steps
from kit import Row, row

# Enough messages that the app must page several times: its pages aim at 30 visible items (TimelineModel.pageTarget).
HISTORY = 300


def seeded_room(t: Row, owner: matrix.User, member: matrix.User, name: str, prefix: str) -> Dict[str, object]:
    """`owner` creates a room, fills it with HISTORY numbered messages, and only then lets `member` in, so the member's
    first sync of the room holds a limited timeline and everything older must come from `/messages`. Returns the room,
    the bodies oldest first and their event ids."""
    room = owner.create_room(name, invite=[])
    bodies = [f"{prefix} {index:03d}" for index in range(1, HISTORY + 1)]
    events = [owner.send_text(room, body) for body in bodies]
    owner.invite(room, member.user_id)
    member.join(room)
    t.note(f"“{name}”: {HISTORY} messages sent by {owner.user_id} before {member.user_id} joined")
    return {"room": room, "bodies": bodies, "events": events}


def oldest_events(user: matrix.User, room: str) -> List[dict]:
    """Every event of `room` as `user` reads it from the server, paging `/messages` backwards until the server gives
    no further token; oldest first."""
    found: List[dict] = []
    token: Optional[str] = None
    for _ in range(100):
        query = "dir=b&limit=100" + (f"&from={matrix.quote(token)}" if token else "")
        page = user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/messages?{query}")
        found.extend(page.get("chunk", []))
        token = page.get("end")
        if not token or not page.get("chunk"):
            break
    return list(reversed(found))


def timeline_scroll_bar(app: kit.App, marker: str) -> Optional[dict]:
    """The vertical scroll bar of the scroll area holding the row whose label contains `marker` (the transcript's)."""
    tree = app.tree()
    rows = [n for n in tree if marker in (n.get("description", "") + n.get("title", ""))]
    if not rows:
        return None
    areas = [n["path"] for n in tree if n["role"] == "AXScrollArea" and rows[0]["path"].startswith(n["path"] + "/")]
    if not areas:
        return None
    area = max(areas, key=len)
    bars = [n for n in tree if n["role"] == "AXScrollBar" and n["path"].rsplit("/", 1)[0] == area]
    return bars[0] if bars else None


def shown_numbers(app: kit.App, prefix: str) -> List[int]:
    """The numbers of the seeded messages whose rows the window exposes now."""
    numbers = []
    for text in app.texts():
        at = text.find(prefix + " ")
        if at >= 0:
            digits = text[at + len(prefix) + 1:at + len(prefix) + 4]
            if digits.isdigit():
                numbers.append(int(digits))
    return numbers


def scroll_to_top(app: kit.App, prefix: str) -> str:
    """Moves the transcript's viewport to its top once, through Accessibility only: sets the scroll bar's value to 0,
    or, where the bar takes no value, asks the oldest exposed row to scroll itself into view. Returns how."""
    bar = timeline_scroll_bar(app, prefix)
    if bar is not None and bar.get("valueSettable"):
        result = app.ax("set", f"path={bar['path']}", "0", check=False)
        if result.returncode == 0:
            return "scroll bar set to 0"
    rows = [n for n in app.tree() if n["role"] != "AXScrollBar" and f"{prefix} " in n.get("description", "")]
    if rows:
        app.ax("action", f"path={rows[0]['path']}", "AXScrollToVisible", check=False)
        return "AXScrollToVisible on the oldest exposed row"
    return "nothing to scroll"


def send_link(sender: matrix.User, room: str, href: str, words: str) -> str:
    """Sends a message whose only link is `href`, shown as `words`."""
    content = {"msgtype": "m.text", "body": f"{words}: {href}", "format": "org.matrix.custom.html",
               "formatted_body": f'<a href="{href}">{words}</a>'}
    return sender.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                       content)["event_id"]


@row("B7", "Scroll back to the beginning, jump to a date, open a permalink", unlocked=True)
def b7(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    history_name, archive_name, links_name = f"History {tag}", f"Archive {tag}", f"Links {tag}"
    history = seeded_room(t, bob, alice, history_name, f"history {tag}")
    archive = seeded_room(t, bob, alice, archive_name, f"archive {tag}")
    links = bob.create_room(links_name, invite=[alice.user_id])
    alice.join(links)

    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)

    # Open a permalink to a message the app has not loaded: the 40th of 300 in a room the window never opened.
    target = 40
    target_body, target_event = archive["bodies"][target - 1], archive["events"][target - 1]
    href = (f"https://matrix.to/#/{urllib.parse.quote(archive['room'], safe='')}/"
            f"{urllib.parse.quote(target_event, safe='')}?via=localhost")
    words = f"old archive message {tag}"
    send_link(bob, links, href, words)
    steps.wait_shows(t, app, links_name, timeout=60)
    app.select(f"role=AXCell;label={links_name}")
    app.wait_for(f"the link “{words}” in “{links_name}”", 30, role="AXLink", label=words)
    t.check(not steps.shows(app, target_body),
            f"before the link is opened the window does not show “{target_body}” ({HISTORY - target} newer messages "
            f"in “{archive_name}”, a room the window has not opened)")
    app.press(f"role=AXLink;label={words}")
    took = steps.wait_shows(t, app, target_body, timeout=60)
    numbers = shown_numbers(app, f"archive {tag}")
    t.check(target in numbers,
            f"pressing the link to event {target_event} showed its message “{target_body}” {took:.1f} s later; the "
            f"window exposes archive messages {min(numbers)}..{max(numbers)} around it")

    # Scroll back to the beginning of a room whose first sync held only its newest messages.
    server_events = oldest_events(bob, history["room"])
    first_message = next(e for e in server_events if e.get("type") == "m.room.message")
    t.check(server_events[0].get("type") == "m.room.create"
            and first_message.get("content", {}).get("body") == history["bodies"][0],
            f"the server's oldest event of “{history_name}” is m.room.create and its first message is "
            f"“{history['bodies'][0]}” ({len(server_events)} events in all)")
    app.select(f"role=AXCell;label={history_name}")
    prefix = f"history {tag}"
    t.wait(f"the newest messages of “{history_name}” in the window", lambda: shown_numbers(app, prefix), 60)
    t.note(f"opened “{history_name}”: the window exposes history messages {min(shown_numbers(app, prefix))}.."
           f"{max(shown_numbers(app, prefix))}")
    intro = f"This is the very beginning of {history_name}."
    seen = {"oldest": HISTORY, "how": ""}
    started = time.monotonic()

    def reached_start() -> bool:
        numbers = shown_numbers(app, prefix)
        if numbers:
            seen["oldest"] = min(seen["oldest"], min(numbers))
        if steps.shows(app, intro) and 1 in numbers:
            return True
        seen["how"] = scroll_to_top(app, prefix)
        return False

    try:
        t.wait(f"the window to scroll back to the start of “{history_name}”", reached_start, 300, interval=1.0)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure}; the oldest history message the window exposed was number {seen['oldest']} "
                       f"(scrolled by {seen['how'] or 'nothing'})") from None
    t.check(steps.shows(app, history["bodies"][0]) and steps.shows(app, intro),
            f"scrolling back ({seen['how']}) reached “{history['bodies'][0]}”, the room's first message, and the "
            f"intro “{intro}” {time.monotonic() - started:.1f} s after the room opened at its newest messages")
