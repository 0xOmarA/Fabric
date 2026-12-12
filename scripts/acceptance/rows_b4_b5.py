"""B4 and B5: formatted text, emotes, notices and mentions; edit, delete, reply, react and take a reaction back.

Every part of a row runs and leaves its evidence, and the row fails at the end with every part that did not hold, so
one run shows all of the app's defects in the area, not only the first. What the app sent is read from the server as
bob (`/messages`, `/event`); what the app shows is read from the window through Accessibility.
"""

from __future__ import annotations

import json
import secrets
import time
import uuid
from typing import Any, Callable, Dict, List, Optional

import backends
import kit
import matrix
import steps
from kit import App, Fail, Row, row
from rows_b52 import mention_problems

COMPOSER = "role=AXTextArea;id=composer"


# MARK: Helpers


class Parts:
    """The parts of a row: each runs, notes its evidence, and a failing one is kept until `finish`."""

    def __init__(self, t: Row):
        self.t = t
        self.failed: List[str] = []

    def run(self, name: str, body: Callable[[], str]) -> None:
        try:
            self.t.note(f"{name}: {body()}")
        except Fail as failure:
            self.failed.append(f"{name}: {failure}")
            self.t.note(f"{name} FAILED: {failure}")

    def finish(self) -> None:
        if self.failed:
            raise Fail(f"{len(self.failed)} part(s) failed: " + " | ".join(self.failed))


def tag() -> str:
    return secrets.token_hex(3)


def events(user: matrix.User, room: str, limit: int = 60) -> List[Dict[str, Any]]:
    """The room's newest `limit` events as `user` reads them, newest first."""
    return user.messages(room, limit)


def event(user: matrix.User, room: str, event_id: str) -> Dict[str, Any]:
    return user.call("GET", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/event/{matrix.quote(event_id)}")


def sent_by(user: matrix.User, room: str, sender: str, kind: str, match: Callable[[Dict[str, Any]], bool]) -> List[Dict[str, Any]]:
    return [e for e in events(user, room) if e.get("sender") == sender and e.get("type") == kind and match(e)]


def wait_sent(t: Row, reader: matrix.User, sender: str, kind: str, what: str, match: Callable[[Dict[str, Any]], bool],
              timeout: float = 30) -> Dict[str, Any]:
    return t.wait(f"{what} on the server", lambda: sent_by(reader, t.room, sender, kind, match), timeout)[0]


def send(user: matrix.User, room: str, kind: str, content: Dict[str, Any]) -> str:
    return user.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{kind}/{uuid.uuid4().hex}", content)["event_id"]


def compose(t: Row, app: App, text: str) -> None:
    """Writes `text` into the main composer through Accessibility (AXValue), as dictation or a paste would."""
    app.set(COMPOSER, text)


def composer_value(app: App) -> Optional[str]:
    node = next((n for n in app.tree() if n["role"] == "AXTextArea" and n.get("identifier") == "composer"), None)
    return node.get("value") if node else None


def press_send(t: Row, app: App) -> None:
    app.press("role=AXButton;exact=Send")


MESSAGE_ACTIONS = ("Reply", "Edit", "React", "Delete")


def timeline_rows(app: App, text: str) -> List[Dict[str, Any]]:
    """The window's elements whose label contains `text` and that offer a message's own actions (Reply, Edit, React,
    Delete). A sidebar row offers custom actions too (its right-click menu) and its label quotes the newest message,
    so any custom action would match the room's row before the message."""
    def offers_message_actions(node: Dict[str, Any]) -> bool:
        names = [a.split("\n")[0].removeprefix("Name:") for a in node.get("actions", [])]
        return any(name in MESSAGE_ACTIONS for name in names)
    return [n for n in app.tree() if text in (n.get("description", "") + n.get("title", "")) and offers_message_actions(n)]


def action_name(node: Dict[str, Any], title: str) -> Optional[str]:
    """The Accessibility name of the custom action titled `title` on `node` (AppKit lists a custom action as
    `Name:<title>` followed by its target and selector)."""
    for name in node.get("actions", []):
        if name == title or name.startswith(f"Name:{title}\n") or name == f"Name:{title}":
            return name
    return None


def perform(t: Row, app: App, text: str, title: str) -> None:
    """Performs the custom action `title` (Edit, Reply, React, Delete, Reply in Thread) on the timeline row showing
    `text`, as VoiceOver's Actions menu does."""
    def offering() -> Optional[Dict[str, Any]]:
        return next((n for n in timeline_rows(app, text) if action_name(n, title)), None)

    node = t.wait(f"a timeline row showing “{text}” offering {title}", offering, 30)
    kit.act_on_message(app, f"{title} on “{text}”", offering,
                       lambda query, found: app.ax("action", query, action_name(found, title) or title),
                       last_seen=node["path"])


def bare(key: str) -> str:
    """A reaction key without variation selectors: m.reaction's schema asks for U+FE0F after a code point that allows it
    ("👍" goes out as "👍\ufe0f"), and clients group keys that differ only in it as one reaction."""
    return key.replace("\ufe0f", "").replace("\ufe0e", "")


def own_reaction(reader: matrix.User, room: str, sender: str, target: str, key: str) -> List[Dict[str, Any]]:
    return sent_by(reader, room, sender, "m.reaction",
                   lambda e: e.get("content", {}).get("m.relates_to", {}).get("event_id") == target
                   and bare(e.get("content", {}).get("m.relates_to", {}).get("key", "")) == bare(key))


def redacted(reader: matrix.User, room: str, event_id: str) -> bool:
    found = event(reader, room, event_id)
    return bool(found.get("unsigned", {}).get("redacted_because")) or (found.get("content") == {} and "redacted_because" in found)


def setup(t: Row, name: str):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, attention="attended")
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"{name} {tag()}")
    return server, alice, bob, app


# MARK: B4


def format_button(app: App, title: str) -> str:
    """Presses the composer's formatting button `title` (showing the formatting row first if it is hidden); returns
    how it was reached."""
    if not app.find(role="AXButton", exact=title) and app.find(role="AXButton", exact="Show formatting"):
        app.press("role=AXButton;exact=Show formatting")
    app.row.wait(f"the composer's {title} button", lambda: app.find(role="AXButton", exact=title), 10)
    app.press(f"role=AXButton;exact={title}")
    return f"the composer's {title} button"


@row("B4", "Formatted text, emotes, notices, mentions of people and of the room", unlocked=True)
def b4(t: Row) -> None:
    server, alice, bob, app = setup(t, "Format room")
    parts = Parts(t)

    def html_of(e: Dict[str, Any]) -> str:
        content = e.get("content", {})
        return content.get("formatted_body", "") if content.get("format") == "org.matrix.custom.html" else ""

    def inline(title: str, tags: List[str]) -> Callable[[], str]:
        def body() -> str:
            words = f"{title.split()[0].lower()} words {tag()}"
            how = format_button(app, title)
            compose(t, app, words)
            press_send(t, app)
            found = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{words}”",
                              lambda e: words in e.get("content", {}).get("body", ""))
            html = html_of(found)
            if not any(f"<{x}>{words}</{x}>" in html or f"<{x}>" in html and words in html for x in tags):
                raise Fail(f"after {how} then “{words}”, the server holds body “{found['content'].get('body')}” and "
                           f"formatted_body “{html}” (format {found['content'].get('format')}), no <{'|'.join(tags)}>")
            return f"{how}, then the text: the server holds formatted_body “{html}”"
        return body

    def block(title: str, tags: List[str]) -> Callable[[], str]:
        def body() -> str:
            words = f"{title.split()[0].lower()} item {tag()}"
            compose(t, app, words)
            how = format_button(app, title)
            press_send(t, app)
            found = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{words}”",
                              lambda e: words in e.get("content", {}).get("body", ""))
            html = html_of(found)
            if not all(f"<{x}" in html for x in tags):
                raise Fail(f"after the text then {how}, the server holds body “{found['content'].get('body')}” and "
                           f"formatted_body “{html}”, without {' and '.join('<' + x + '>' for x in tags)}")
            return f"the text, then {how}: the server holds formatted_body “{html}”"
        return body

    parts.run("bold", inline("Bold", ["strong", "b"]))
    parts.run("italic", inline("Italic", ["em", "i"]))
    parts.run("inline code", inline("Inline Code", ["code"]))
    parts.run("bulleted list", block("Bulleted List", ["ul", "li"]))
    parts.run("numbered list", block("Numbered List", ["ol", "li"]))

    def link() -> str:
        # Slack's Add link with nothing selected: the words go in its Text field, the address in its Link field, each
        # found by the label VoiceOver reads; the link goes in at the caret of the empty message box.
        words = f"link words {tag()}"
        url = f"https://example.org/{tag()}"
        format_button(app, "Add Link…")
        sheet = t.wait("the Add a link form (a sheet with an Add Link button)", lambda: next(
            (n for n in app.tree() if n["role"] == "AXSheet" or (n["role"] == "AXButton" and kit.named(n, "Add Link"))), None), 15)
        inside = sheet["path"].rsplit("/", 1)[0]

        def field(label: str) -> Dict[str, Any]:
            found = next((n for n in app.tree() if n["path"].startswith(inside) and n["role"] == "AXTextField" and n.get("valueSettable")
                          and label in (n.get("description", ""), n.get("title", ""))), None)
            if found is None:
                raise Fail(f"the Add a link form ({sheet['path']}) has no field labelled “{label}”")
            return found

        app.set(f"path={field('Text')['path']}", words)
        app.set(f"path={field('Link')['path']}", url)
        app.press("role=AXButton;exact=Add Link")
        t.wait("the Add a link form closed", lambda: not app.find(role="AXButton", exact="Add Link"), 10)
        press_send(t, app)
        found = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{words}”",
                          lambda e: "link words" in e.get("content", {}).get("body", ""))
        html = html_of(found)
        if f'href="{url}"' not in html:
            raise Fail(f"the server holds formatted_body “{html}” and body “{found['content'].get('body')}”, no link to {url}")
        return f"Add Link with {url}: the server holds formatted_body “{html}”"

    t.note("the link part is a known defect with its own owner (Add Link sends no link: an empty formatted_body); "
           "the rest of the row stands on its own")
    parts.run("link", link)

    def emote() -> str:
        words = f"waves {tag()}"
        compose(t, app, f"/me {words}")
        press_send(t, app)
        found = wait_sent(t, bob, alice.user_id, "m.room.message", f"the emote “{words}”",
                          lambda e: words in e.get("content", {}).get("body", ""))
        msgtype = found["content"].get("msgtype")
        if msgtype != "m.emote" or found["content"].get("body") != words:
            raise Fail(f"“/me {words}” reached the server as msgtype {msgtype}, body “{found['content'].get('body')}”")
        return f"“/me {words}” reached the server as m.emote with body “{words}”"

    parts.run("emote sent", emote)

    def shown(what: str, content: Dict[str, Any], expect: str) -> Callable[[], str]:
        def body() -> str:
            event_id = send(bob, t.room, "m.room.message", content)
            took = steps.wait_transcript_shows(t, app, t.room_name, expect, timeout=30)
            return f"bob's {what} {event_id} showed as “{expect}” {took:.1f} s after the server accepted it"
        return body

    notice = f"server notice {tag()}"
    parts.run("notice shown", shown("m.notice", {"msgtype": "m.notice", "body": notice}, notice))

    def notice_ink() -> str:
        """Compare the ink pixels of two bodies with the same glyphs, one text and one notice."""
        words = f"Build finished successfully {tag()}"
        normal_event, notice_event = [send(bob, t.room, "m.room.message", {"msgtype": kind, "body": words})
                                      for kind in ("m.text", "m.notice")]

        def read(kind: str, event_id: str) -> List[float]:
            """Wait for this event's body view to paint and return its three sRGB channels."""
            def ink() -> Optional[List[float]]:
                result = app.ax("body-ink", event_id, check=False, backend=backends.IN_APP)
                if result.returncode != 0:
                    return None
                return json.loads(result.stdout)[:3]
            return t.wait(f"{kind} event {event_id} to draw its body ink", ink, 15)

        t.note("notice ink is read from a raster of each event's body view (in-app, by Matrix event ID)")
        normal = read("m.text", normal_event)
        notice = read("m.notice", notice_event)
        distance = max(abs(a - b) for a, b in zip(normal, notice))
        if distance < 0.04:
            raise Fail(f"the notice is drawn in the ordinary body colour: normal {normal}, notice {notice}")
        return f"the notice body draws in a different ink from the same ordinary text ({notice}, {normal})"

    parts.run("notice ink", notice_ink)
    emoted = f"dances {tag()}"
    parts.run("emote shown", shown("m.emote", {"msgtype": "m.emote", "body": emoted}, emoted))
    rich = tag()
    parts.run("formatted shown", shown(
        "HTML message", {"msgtype": "m.text", "body": f"strong {rich} * one * two",
                         "format": "org.matrix.custom.html",
                         "formatted_body": f"<strong>strong {rich}</strong><ul><li>first {rich}</li><li>second</li></ul>"
                                           f"<code>code {rich}</code> <a href=\"https://example.org/{rich}\">site {rich}</a>"},
        f"first {rich}"))

    def rich_structure() -> str:
        rows = timeline_rows(app, f"first {rich}")
        label = rows[0].get("description", "") if rows else ""
        links = [n for n in app.tree() if n["role"] == "AXLink" and f"site {rich}" in (n.get("title", "") + n.get("description", "") + n.get("value", ""))]
        if "list item" not in label or not links:
            raise Fail(f"the row reads “{label}” (list items announced: {'list item' in label}); "
                       f"links named “site {rich}”: {len(links)}")
        return f"the row reads “{label}” and exposes the link “site {rich}”"

    parts.run("formatted structure", rich_structure)

    def mention(display: str, check: Callable[[Dict[str, Any]], bool], expected: str) -> Callable[[], str]:
        def body() -> str:
            compose(t, app, "")
            app.press("role=AXButton;exact=Mention someone")
            t.wait("the composer to read “@”", lambda: composer_value(app) == "@", 10)
            # The suggestion list is a panel of its own, the one window with no title (the main window is titled by the
            # room, and the panel may be listed before it while it shows): the element in it that names `display` and
            # can be pressed.
            def offered() -> Optional[Dict[str, Any]]:
                nodes = app.tree()
                panels = {n["path"] for n in nodes if "/" not in n["path"] and not n.get("title")}
                return next((n for n in nodes if n["path"].split("/")[0] in panels and n["path"] not in panels
                             and "AXPress" in (n.get("actions") or [])
                             and display.lower() in (n.get("description", "") + n.get("title", "")).lower()), None)
            t.wait(f"the suggestion list to offer “{display}”", offered, 15)
            # Found again at the press: the windows may be listed anew between a read and the press (gate 87).
            suggestion = app.press_found(f"the suggestion “{display}”", offered)
            t.wait("a pill in the composer", lambda: composer_value(app) not in ("@", None), 10)
            press_send(t, app)
            found = wait_sent(t, bob, alice.user_id, "m.room.message", f"the message mentioning {display}",
                              lambda e: "m.mentions" in e.get("content", {}) and display in e["content"].get("body", "").lower())
            if not check(found["content"]):
                raise Fail(f"choosing “{display}” sent m.mentions {found['content'].get('m.mentions')}, body "
                           f"“{found['content'].get('body')}”; expected {expected}")
            return f"Mention someone, then “{suggestion.get('description')}”: m.mentions {found['content'].get('m.mentions')}"
        return body

    def drawn_person_mention() -> str:
        """Find the incoming pill in its own conversation row and read its name."""
        carol = server.register("carol")
        name = f"Carol {tag()}"
        carol.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(carol.user_id)}/displayname", {"displayname": name})
        bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(t.room)}/invite", {"user_id": carol.user_id})
        carol.join(t.room)
        words = f"asked to join the call {tag()}"
        send(bob, t.room, "m.room.message", {
            "msgtype": "m.text", "body": f"Third person {words}", "format": "org.matrix.custom.html",
            "formatted_body": f'<a href="https://matrix.to/#/{carol.user_id}">Third person</a> {words}'})
        problems = ["no row drew the incoming person mention"]

        def named() -> bool:
            nonlocal problems
            tree = app.tree()
            conversation = steps.conversation(app, tree)
            if not conversation.is_of(t.room_name) or conversation.table is None:
                return False
            cell = next((n for n in tree if n["role"] == "AXCell" and n["path"].startswith(conversation.table + "/")
                         and words in (n.get("description") or "")), None)
            if cell is None:
                return False
            links = [n.get("description") or n.get("title") or "" for n in tree
                     if n["role"] == "AXLink" and n["path"].startswith(cell["path"] + "/")]
            problems = mention_problems(cell.get("description") or "", links, name, carol.user_id)
            return not problems

        try:
            t.wait("the incoming person mention to show the member's name", named, 30)
        except Fail:
            raise Fail(" | ".join(problems)) from None
        return f"the conversation row exposes a link named “@{name}”"

    parts.run("mention of a person drawn", drawn_person_mention)
    parts.run("mention of a person", mention(
        "bob", lambda c: bob.user_id in (c.get("m.mentions") or {}).get("user_ids", []), f"user_ids [{bob.user_id}]"))
    # Fabric offers @room only to someone whose mention would notify the room (`notifications.room`, 50 unless the room
    # says otherwise), and Alice joined Bob's room at 0: Bob, its creator, gives her that power first.
    levels_path = f"/_matrix/client/v3/rooms/{matrix.quote(t.room)}/state/m.room.power_levels/"
    levels = bob.call("GET", levels_path)
    needed = int((levels.get("notifications") or {}).get("room", 50))
    users = levels.setdefault("users", {})
    users[alice.user_id] = max(needed, int(users.get(alice.user_id, 0)))
    bob.call("PUT", levels_path, levels)
    t.note(f"Bob gave Alice power {users[alice.user_id]} in the room, which notifications.room ({needed}) asks for @room")
    parts.run("mention of the room", mention(
        "room", lambda c: (c.get("m.mentions") or {}).get("room") is True, "room: true"))

    def mentioned() -> str:
        other = bob.create_room(f"Mention room {tag()}", invite=[alice.user_id])
        alice.join(other)
        steps.wait_shows_anywhere(t, app, "Mention room")
        send(bob, other, "m.room.message", {"msgtype": "m.text", "body": f"alice: look {tag()}",
                                            "m.mentions": {"user_ids": [alice.user_id]}})
        cell = t.wait("the room's row to count a mention", lambda: next(
            (n for n in app.tree() if n["role"] in ("AXCell", "AXRow") and "Mention room" in n.get("description", "")
             and "mention" in n.get("description", "").replace("Mention room", "")), None), 30)
        return f"bob mentioned alice in another room; its row reads “{cell['description']}”"

    parts.run("mention received", mentioned)
    parts.finish()


# MARK: B5


@row("B5", "Edit, delete, reply, react and remove a reaction", unlocked=True)
def b5(t: Row) -> None:
    server, alice, bob, app = setup(t, "Actions room")
    parts = Parts(t)
    theirs = f"bob says {tag()}"
    bob_event = send(bob, t.room, "m.room.message", {"msgtype": "m.text", "body": theirs})
    steps.wait_transcript_shows(t, app, t.room_name, theirs, timeout=30)
    mine = f"alice wrote {tag()}"
    compose(t, app, mine)
    press_send(t, app)
    my_event = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{mine}”",
                         lambda e: e.get("content", {}).get("body") == mine)["event_id"]
    t.note(f"alice's “{mine}” is {my_event}, bob's “{theirs}” is {bob_event}")
    steps.wait_transcript_shows(t, app, t.room_name, mine, timeout=30)

    def edit() -> str:
        changed = f"alice changed it {tag()}"
        try:
            perform(t, app, mine, "Edit")
        except Fail as failure:
            t.note(f"the row's Edit action: {str(failure).splitlines()[-1]}; trying Conversation › Edit Last Message")
            app.menu("Conversation/Edit Last Message")
        editor = t.wait("the inline editor (a text area holding the message, as Edit or Edit Last Message opens it)",
                        lambda: next((n for n in app.tree() if n["role"] == "AXTextArea" and n.get("value") == mine), None), 15)
        app.set(f"path={editor['path']}", changed)
        app.press("role=AXButton;exact=Save")
        found = wait_sent(t, bob, alice.user_id, "m.room.message", "the edit", lambda e: (
            e.get("content", {}).get("m.relates_to", {}).get("rel_type") == "m.replace"
            and e["content"]["m.relates_to"].get("event_id") == my_event))
        new = found["content"].get("m.new_content", {}).get("body")
        if new != changed:
            raise Fail(f"the edit {found['event_id']} replaces {my_event} with “{new}”, not “{changed}”")
        return f"Edit, then Save: the server holds {found['event_id']}, m.replace of {my_event} with “{changed}”"

    parts.run("edit", edit)

    def reply() -> str:
        words = f"replying {tag()}"
        perform(t, app, theirs, "Reply")
        t.wait("the composer to show it replies", lambda: (app.find(role="AXTextArea", label="Reply…") is not None)
               or steps.shows_anywhere(app, "Replying to"), 15)
        compose(t, app, words)
        press_send(t, app)
        found = wait_sent(t, bob, alice.user_id, "m.room.message", f"the reply “{words}”",
                          lambda e: e.get("content", {}).get("body") == words)
        target = found["content"].get("m.relates_to", {}).get("m.in_reply_to", {}).get("event_id")
        if target != bob_event:
            raise Fail(f"the reply {found['event_id']} answers {target}, not bob's {bob_event}")
        return f"Reply then Send: {found['event_id']} has m.in_reply_to {bob_event}"

    parts.run("reply", reply)

    reaction: Dict[str, str] = {}

    def react() -> str:
        perform(t, app, theirs, "React")
        t.wait("the emoji picker", lambda: app.find(label="Search all emoji"), 15)
        app.set("role=AXTextField;label=Search all emoji", "thumbs up")
        def thumbs_up() -> Optional[Dict[str, Any]]:
            return next((n for n in app.tree() if "AXPress" in n.get("actions", []) and
                         ("👍" in (n.get("description", "") + n.get("title", "")) or "thumbs up" in n.get("description", "").lower())), None)
        try:
            t.wait("a thumbs-up in the picker that Accessibility can press", thumbs_up, 15)
        except Fail:
            cells = [n for n in app.tree() if n["path"].startswith(
                (app.find(label="Emoji picker") or {"path": "-"})["path"] + "/") and n["role"] in ("", "AXButton")]
            raise Fail(f"the picker's search for “thumbs up” leaves {len(cells)} element(s), roles {sorted({c['role'] for c in cells})}, "
                       f"labels {sorted({c.get('description', '') for c in cells})[:3]}: no emoji to press") from None
        choice = app.press_found("the picker's thumbs-up", thumbs_up)
        found = t.wait("alice's 👍 on bob's message on the server",
                       lambda: own_reaction(bob, t.room, alice.user_id, bob_event, "👍"), 30)[0]
        return f"React, then “{choice.get('description') or choice.get('title')}”: the server holds {found['event_id']}, " \
               f"m.annotation 👍 on {bob_event}"

    parts.run("react from the picker", react)

    def pill(name: str) -> Optional[Dict[str, Any]]:
        # A pill reads "<reaction's name>, <count>" (DESIGN.md C49, "Party Popper, 3") with the name in Unicode isolation
        # marks (U+2068, U+2069), which VoiceOver does not speak.
        return next((n for n in app.tree() if n["role"] == "AXButton"
                     and n.get("description", "").replace("\u2068", "").replace("\u2069", "").startswith(name + ",")
                     and "AXPress" in n.get("actions", [])), None)

    def press_pill(name: str, what: str) -> Dict[str, Any]:
        """Presses the pill `name`, found again by its name for each try: the row's children change as pills arrive (on
        2026-11-17 a path read before bob's pill was drawn met no element). Returns the pill pressed."""
        pressed: Dict[str, Any] = {}
        errors: List[str] = []

        def once() -> bool:
            button = pill(name)
            if button is None:
                return False
            try:
                result = kit.act_on_message(app, f"the press on the pill “{name}”", lambda: pill(name),
                                            lambda query, found: button.update(found) or app.ax(
                                                "press", f"{query};role=AXButton", check=False))
            except Fail:
                return False  # the pill went between the two reads: nothing was pressed, it is looked for again
            if result.returncode != 0:
                error = (result.stderr or "").strip()
                errors.append(error[:100])
                if "no element matches" not in error:
                    # Only a press that met no element is tried again; any other refusal may have acted, and a second
                    # press would take the reaction back.
                    raise Fail(f"the press on the pill “{button.get('description')}” was refused: {error[:160]}")
                return False
            pressed.update(button)
            return True
        try:
            t.wait(what, once, 15, interval=0.5)
        except Fail as failure:
            raise Fail(f"{failure}; the presses answered {errors[-2:] or 'nothing'}") from None
        return pressed

    def react_by_pill() -> str:
        send(bob, t.room, "m.reaction", {"m.relates_to": {"rel_type": "m.annotation", "event_id": bob_event, "key": "🎉"}})
        t.wait("bob's 🎉 on his message in the window",
               lambda: any("Party Popper" in n.get("description", "").replace("\u2068", "").replace("\u2069", "") for n in app.tree()), 30)
        button = press_pill("Party Popper", "a press on the 🎉 pill, a button Accessibility can press")
        found = t.wait("alice's 🎉 on bob's message on the server",
                       lambda: own_reaction(bob, t.room, alice.user_id, bob_event, "🎉"), 30)[0]
        reaction["id"] = found["event_id"]
        return f"pressing bob's pill “{button['description']}” sent alice's {found['event_id']}, m.annotation 🎉 on {bob_event}"

    def react_by_pill_guarded() -> str:
        try:
            return react_by_pill()
        except Fail as failure:
            row_node = next(iter(timeline_rows(app, theirs)), {})
            raise Fail(f"{failure}; bob's row reads “{row_node.get('description', '')}” with {row_node.get('children')} "
                       f"child element(s)") from None

    parts.run("react with a pill", react_by_pill_guarded)

    def take_back() -> str:
        if "id" not in reaction:
            raise Fail("no reaction of alice's to take back (both react parts failed)")
        button = press_pill("Party Popper", "a press on alice's 🎉 pill")
        t.wait(f"the server to redact the reaction {reaction['id']}", lambda: redacted(bob, t.room, reaction["id"]), 30)
        return f"pressing the pill “{button['description']}” again redacted {reaction['id']} on the server"

    parts.run("remove the reaction", take_back)

    def delete() -> str:
        perform(t, app, mine if not sent_by(bob, t.room, alice.user_id, "m.room.message", lambda e: e.get("content", {}).get("m.relates_to", {}).get("event_id") == my_event) else "alice changed it", "Delete")
        t.wait("the delete confirmation", lambda: app.find(role="AXButton", exact="Delete"), 15)
        app.press("role=AXButton;exact=Delete")
        t.wait(f"the server to redact {my_event}", lambda: redacted(bob, t.room, my_event), 30)
        redaction = sent_by(bob, t.room, alice.user_id, "m.room.redaction", lambda e: e.get("redacts") == my_event
                            or e.get("content", {}).get("redacts") == my_event)
        return f"Delete, then Delete in the confirmation: {my_event} is redacted on the server" + \
               (f" by {redaction[0]['event_id']}" if redaction else "")

    parts.run("delete", delete)

    def theirs_shown() -> str:
        edited = f"bob edited {tag()}"
        send(bob, t.room, "m.room.message", {"msgtype": "m.text", "body": f"* {edited}",
                                             "m.new_content": {"msgtype": "m.text", "body": edited},
                                             "m.relates_to": {"rel_type": "m.replace", "event_id": bob_event}})
        steps.wait_transcript_shows(t, app, t.room_name, edited, timeout=30)
        rows = timeline_rows(app, edited)
        label = rows[0].get("description", "") if rows else ""
        if "edited" not in label.replace(edited, ""):
            raise Fail(f"bob's edit shows, but its row reads “{label}”, without “edited”")
        return f"bob's edit shows: “{label}”"

    parts.run("an edit from bob shown", theirs_shown)
    parts.finish()
