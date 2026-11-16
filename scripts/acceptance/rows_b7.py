"""B7. Scroll back to the beginning of a room, jump to a date, open a permalink."""

from __future__ import annotations

import json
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
# The transcript's first row once the start of the room is loaded (L10n timelineRoomStart).
ROOM_START = "Beginning of the conversation"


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


def permalink(room: str, event: str) -> str:
    return (f"https://matrix.to/#/{urllib.parse.quote(room, safe='')}/{urllib.parse.quote(event, safe='')}"
            f"?via=localhost")


def send_link(sender: matrix.User, room: str, href: str, words: str) -> str:
    """Sends a message whose only link is `href`, shown as `words`."""
    content = {"msgtype": "m.text", "body": f"{words}: {href}", "format": "org.matrix.custom.html",
               "formatted_body": f'<a href="{href}">{words}</a>'}
    return sender.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                       content)["event_id"]


def transcript(tree: List[dict]) -> Optional[str]:
    """The path of the transcript's table (the one labelled Messages), or None."""
    return next((n["path"] for n in tree if n["role"] == "AXTable" and "Messages" in (n["title"], n["description"])),
                None)


def transcript_texts(app: kit.App) -> List[str]:
    """The labels of the transcript's rows the window exposes now, top to bottom."""
    tree = app.tree()
    table = transcript(tree)
    if table is None:
        return []
    return [n.get("description") or n.get("title") or n.get("value") for n in tree
            if n["path"].startswith(table + "/") and (n.get("description") or n.get("title") or n.get("value"))]


def numbers_in(texts: List[str], prefix: str) -> List[int]:
    """The numbers of the seeded messages among `texts`."""
    numbers = []
    for text in texts:
        at = text.find(prefix + " ")
        digits = text[at + len(prefix) + 1:at + len(prefix) + 4] if at >= 0 else ""
        if digits.isdigit():
            numbers.append(int(digits))
    return numbers


def span(numbers: List[int]) -> str:
    return f"{min(numbers)}..{max(numbers)}" if numbers else "none"


def page_up(app: kit.App, pages: int) -> None:
    """Scrolls the transcript up by `pages` screens: presses its scroll bar's page-up area (`AXDecrementPage`), as a
    click above the knob does. (The scroll area lists AXScrollUpByPage but answers it with -25205, unsupported.)"""
    tree = app.tree()
    table = transcript(tree)
    if table is None:
        return
    area = table.rsplit("/", 1)[0]
    part = next((n["path"] for n in tree if n["subrole"] == "AXDecrementPage" and n["path"].startswith(area + "/")),
                None)
    if part is None:
        return
    for _ in range(pages):
        # A busy app can answer "no windows" for a moment; a press that did not land is simply made on the next poll,
        # since only what the transcript then shows counts.
        if app.ax("press", f"path={part}", check=False).returncode != 0:
            return


def dump_tree(t: Row, app: kit.App, name: str) -> str:
    """Keeps what the window exposed, for the evidence of a failure (the row's folder is kept with --keep)."""
    path = t.folder / f"tree-{name}.jsonl"
    path.write_text("\n".join(json.dumps(node) for node in app.tree()) + "\n")
    return str(path)


def open_room(t: Row, app: kit.App, name: str) -> None:
    steps.wait_shows_anywhere(t, app, name, timeout=60)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the conversation header of “{name}”", 30, role="AXHeading", exact=name)


@row("B7", "Scroll back to the beginning, jump to a date, open a permalink", unlocked=True)
def b7(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    names = {key: f"{key.title()} {tag}" for key in ("history", "vault", "links")}
    history = seeded_room(t, bob, alice, names["history"], f"history {tag}")
    vault = seeded_room(t, bob, alice, names["vault"], f"vault {tag}")
    links = bob.create_room(names["links"], invite=[alice.user_id])
    alice.join(links)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    try:
        scroll_back(t, app, bob, tag, names, history)
        open_permalink(t, app, bob, tag, names, vault, links)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure} (the window's tree then: {dump_tree(t, app, 'failure')})") from None
    # The row's title promises a jump to a date, and the app has Conversation › Jump to Date… (FabricMenuActions,
    # PromptSheet's calendar); until a part drives it, the row cannot pass on the other two.
    raise kit.Fail("jump to a date: not automated (Conversation › Jump to Date… and its calendar exist in the app; "
                   "scrolling back and the permalink passed)")


def scroll_back(t: Row, app: kit.App, bob: matrix.User, tag: str, names: Dict[str, str],
                history: Dict[str, object]) -> None:
    """Scrolls back to the beginning of a room whose first sync held only its newest messages."""
    server_events = oldest_events(bob, history["room"])
    first = next(e for e in server_events if e.get("type") == "m.room.message")
    t.check(server_events[0].get("type") == "m.room.create"
            and first.get("content", {}).get("body") == history["bodies"][0],
            f"the server's oldest event of “{names['history']}” is m.room.create and its first message is "
            f"“{history['bodies'][0]}” ({len(server_events)} events in all)")
    open_room(t, app, names["history"])
    prefix = f"history {tag}"
    t.wait(f"the newest messages of “{names['history']}” in the transcript",
           lambda: numbers_in(transcript_texts(app), prefix), 60)
    opened = numbers_in(transcript_texts(app), prefix)
    t.check(min(opened) > 1, f"the room opened at its newest messages: the transcript shows history {span(opened)}")
    seen = {"oldest": min(opened), "pages": 0}
    started = time.monotonic()

    def reached_start() -> bool:
        texts = transcript_texts(app)
        numbers = numbers_in(texts, prefix)
        seen["oldest"] = min([seen["oldest"]] + numbers)
        if 1 in numbers and any(ROOM_START in text for text in texts):
            return True
        page_up(app, 3)
        seen["pages"] += 3
        return False

    try:
        t.wait(f"the transcript to scroll back to the start of “{names['history']}”", reached_start, 300, interval=1.0)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure}; after {seen['pages']} pages up the oldest history message the transcript exposed "
                       f"was number {seen['oldest']}") from None
    texts = transcript_texts(app)
    created = next((i for i, text in enumerate(texts) if "created the room" in text), None)
    first_row = next(i for i, text in enumerate(texts) if f"{prefix} 001" in text)
    t.check(created is not None and created < first_row,
            f"{seen['pages']} pages up reached “{ROOM_START}”, “{texts[created] if created is not None else '-'}” and "
            f"then “{history['bodies'][0]}”, the room's first message, {time.monotonic() - started:.1f} s after the "
            f"room opened at history {span(opened)}")


def open_permalink(t: Row, app: kit.App, bob: matrix.User, tag: str, names: Dict[str, str],
                   vault: Dict[str, object], links: str) -> None:
    """Presses a permalink posted in a message, to message 40 of another 300-message room the window never opened
    (260 newer messages lie between it and what the app's first sync of that room held)."""
    target = 40
    vault_body = vault["bodies"][target - 1]
    words = f"old vault message {tag}"
    send_link(bob, links, permalink(vault["room"], vault["events"][target - 1]), words)
    open_room(t, app, names["links"])
    t.wait(f"the message “{words}” in the transcript", lambda: any(words in x for x in transcript_texts(app)), 60)
    t.check(not steps.shown_of(app, [vault_body], words),
            f"before the link is pressed the window shows “{words}” and not “{vault_body}”")

    def link_element() -> Optional[dict]:
        # The message is the element inside the transcript's table ("Messages") whose label holds the words; the
        # sidebar's cell of the room quotes the same words as its preview and comes first in the tree.
        tree = app.tree()
        table = next((n for n in tree if n["role"] == "AXTable" and n.get("description") == "Messages"), None)
        if table is None:
            return None
        cell = next((n for n in tree if n["path"].startswith(table["path"] + "/") and words in n.get("description", "")
                     and n["role"] != "AXRow"), None)
        if cell is None:
            return None
        return next((n for n in tree if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXLink"), None)

    try:
        link = t.wait(f"a link element inside the message “{words}”", link_element, 30)
    except kit.Fail as failure:
        raise kit.Fail(f"{failure}: the message's row exposes no child for its link to the vault message, so the "
                       f"link cannot be pressed through Accessibility") from None
    app.press(f"path={link['path']}")
    started = time.monotonic()
    prefix = f"vault {tag}"
    t.wait(f"the window to show “{vault_body}”", lambda: target in numbers_in(transcript_texts(app), prefix), 60)
    shown = numbers_in(transcript_texts(app), prefix)
    t.check(max(shown) < HISTORY,
            f"pressing the link “{link.get('description') or link.get('title')}” showed “{vault_body}” "
            f"{time.monotonic() - started:.1f} s later, with vault messages {span(shown)} around it, not the newest")
