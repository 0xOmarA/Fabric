"""B4 and B5: formatted text, emotes, notices and mentions; edit, delete, reply, react and take a reaction back.

Every part of a row runs and leaves its evidence, and the row fails at the end with every part that did not hold, so
one run shows all of the app's defects in the area, not only the first. What the app sent is read from the server as
bob (`/messages`, `/event`); what the app shows is read from the window through Accessibility.
"""

from __future__ import annotations

import secrets
import time
import uuid
from typing import Any, Callable, Dict, List, Optional

import matrix
import steps
from kit import App, Fail, Row, row

COMPOSER = "role=AXTextArea;label=Message"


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


def press_send(t: Row, app: App) -> None:
    app.press("role=AXButton;exact=Send")


def timeline_rows(app: App, text: str) -> List[Dict[str, Any]]:
    """The window's elements whose label contains `text` and that offer the timeline row's custom actions."""
    return [n for n in app.tree() if text in (n.get("description", "") + n.get("title", "")) and
            any(a.startswith("Name:") or a in ("Reply", "Edit", "React", "Delete") for a in n.get("actions", []))]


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
    node = t.wait(f"a timeline row showing “{text}” offering {title}",
                  lambda: next((n for n in timeline_rows(app, text) if action_name(n, title)), None), 30)
    app.ax("action", f"path={node['path']}", action_name(node, title) or title)


def own_reaction(reader: matrix.User, room: str, sender: str, target: str, key: str) -> List[Dict[str, Any]]:
    return sent_by(reader, room, sender, "m.reaction",
                   lambda e: e.get("content", {}).get("m.relates_to", {}).get("event_id") == target
                   and e.get("content", {}).get("m.relates_to", {}).get("key") == key)


def redacted(reader: matrix.User, room: str, event_id: str) -> bool:
    found = event(reader, room, event_id)
    return bool(found.get("unsigned", {}).get("redacted_because")) or (found.get("content") == {} and "redacted_because" in found)


def setup(t: Row, name: str):
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"{name} {tag()}")
    return server, alice, bob, app


# MARK: B4


def format_button(app: App, title: str) -> str:
    """Presses the composer's formatting button `title` (showing the formatting row first if it is hidden); returns
    how it was reached."""
    if not app.find(role="AXButton", label=title):
        if app.find(role="AXButton", exact="Show Formatting"):
            app.press("role=AXButton;exact=Show Formatting")
    app.row.wait(f"the composer's {title} button", lambda: app.find(role="AXButton", label=title), 10)
    app.press(f"role=AXButton;label={title}")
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
        words = f"link words {tag()}"
        url = f"https://example.org/{tag()}"
        compose(t, app, words)
        format_button(app, "Add Link")
        sheet = t.wait("the Add a link form", lambda: app.find(role="AXButton", exact="Add Link"), 15)
        fields = [n for n in app.tree() if n["role"] == "AXTextField" and n.get("valueSettable")]
        url_field = next((n for n in fields if "url" in (n.get("placeholder", "") + n.get("description", "")).lower()
                          or "link" in (n.get("placeholder", "") + n.get("description", "")).lower()), None)
        if url_field is None:
            raise Fail(f"the Add a link form ({sheet['path']}) has no field for the address; fields: "
                       f"{[(n['description'], n['placeholder']) for n in fields]}")
        app.set(f"path={url_field['path']}", url)
        app.press("role=AXButton;exact=Add Link")
        press_send(t, app)
        found = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{words}”",
                          lambda e: "link words" in e.get("content", {}).get("body", ""))
        html = html_of(found)
        if f'href="{url}"' not in html:
            raise Fail(f"the server holds formatted_body “{html}” and body “{found['content'].get('body')}”, no link to {url}")
        return f"Add Link with {url}: the server holds formatted_body “{html}”"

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
            took = steps.wait_shows(t, app, expect, timeout=30)
            return f"bob's {what} {event_id} showed as “{expect}” {took:.1f} s after the server accepted it"
        return body

    notice = f"server notice {tag()}"
    parts.run("notice shown", shown("m.notice", {"msgtype": "m.notice", "body": notice}, notice))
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

    def mention(target: str, display: str, check: Callable[[Dict[str, Any]], bool], expected: str) -> Callable[[], str]:
        def body() -> str:
            words = tag()
            compose(t, app, f"{target[:3]}")
            popup = t.wait(f"the suggestion “{display}”", lambda: next(
                (n for n in app.tree() if display.lower() in (n.get("description", "") + n.get("title", "") + n.get("value", "")).lower()
                 and n["role"] in ("AXStaticText", "AXButton", "AXRow", "AXCell") and n["path"] != ""), None), 15)
            pressed = app.ax("press", f"path={popup['path']}", check=False)
            chose = pressed.returncode == 0
            if not chose:
                t.note(f"the suggestion {popup['role']} “{popup.get('description') or popup.get('title')}” offers "
                       f"{popup.get('actions')}; AXPress answered {pressed.stderr.strip()}; typing the identifier instead")
                compose(t, app, f"{target} hello {words}")
            else:
                composer = app.find(role="AXTextArea", label="Message") or {}
                compose_value = composer.get("value", "")
                app.set(COMPOSER, compose_value + f" hello {words}")
            press_send(t, app)
            found = wait_sent(t, bob, alice.user_id, "m.room.message", f"the mention message {words}",
                              lambda e: words in e.get("content", {}).get("body", ""))
            mentions = found["content"].get("m.mentions")
            if not check(found["content"]):
                raise Fail(f"{'choosing the suggestion' if chose else 'the typed identifier'} sent m.mentions {mentions}, "
                           f"body “{found['content'].get('body')}”; expected {expected}")
            return f"m.mentions {mentions}"
        return body

    parts.run("mention of a person", mention(
        "@bob", "bob", lambda c: bob.user_id in (c.get("m.mentions") or {}).get("user_ids", []),
        f"user_ids [{bob.user_id}]"))
    parts.run("mention of the room", mention(
        "@room", "room", lambda c: (c.get("m.mentions") or {}).get("room") is True, "room: true"))

    def mentioned() -> str:
        other = bob.create_room(f"Mention room {tag()}", invite=[alice.user_id])
        alice.join(other)
        steps.wait_shows(t, app, "Mention room")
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
    steps.wait_shows(t, app, theirs, timeout=30)
    mine = f"alice wrote {tag()}"
    compose(t, app, mine)
    press_send(t, app)
    my_event = wait_sent(t, bob, alice.user_id, "m.room.message", f"“{mine}”",
                         lambda e: e.get("content", {}).get("body") == mine)["event_id"]
    t.note(f"alice's “{mine}” is {my_event}, bob's “{theirs}” is {bob_event}")
    steps.wait_shows(t, app, mine, timeout=30)

    def edit() -> str:
        changed = f"alice changed it {tag()}"
        perform(t, app, mine, "Edit")
        editor = t.wait("the inline editor", lambda: next(
            (n for n in app.tree() if n["role"] == "AXTextArea" and n.get("value") == mine), None), 15)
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
        t.wait("the composer to show it replies to bob", lambda: steps.shows(app, "Replying to"), 15)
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
        choice = t.wait("a thumbs-up in the picker", lambda: next(
            (n for n in app.tree() if n["role"] == "AXButton" and ("👍" in (n.get("description", "") + n.get("title", ""))
                                                                    or "thumbs up" in n.get("description", "").lower())), None), 15)
        app.press(f"path={choice['path']}")
        found = t.wait("alice's 👍 on bob's message on the server",
                       lambda: own_reaction(bob, t.room, alice.user_id, bob_event, "👍"), 30)[0]
        reaction["id"] = found["event_id"]
        return f"React, then “{choice.get('description') or choice.get('title')}”: the server holds {found['event_id']}, " \
               f"m.annotation 👍 on {bob_event}"

    parts.run("react", react)

    def take_back() -> str:
        if "id" not in reaction:
            raise Fail("no reaction to take back (the react part failed)")
        pill = t.wait("alice's 👍 pill", lambda: next(
            (n for n in app.tree() if n["role"] == "AXButton" and n.get("description", "").startswith("👍")), None), 20)
        app.press(f"path={pill['path']}")
        t.wait(f"the server to redact the reaction {reaction['id']}", lambda: redacted(bob, t.room, reaction["id"]), 30)
        return f"pressing the pill “{pill['description']}” redacted {reaction['id']} on the server"

    parts.run("remove the reaction", take_back)

    def delete() -> str:
        perform(t, app, "alice changed it", "Delete")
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
        steps.wait_shows(t, app, edited, timeout=30)
        rows = timeline_rows(app, edited)
        label = rows[0].get("description", "") if rows else ""
        if "edited" not in label.replace(edited, ""):
            raise Fail(f"bob's edit shows, but its row reads “{label}”, without “edited”")
        return f"bob's edit shows: “{label}”"

    parts.run("an edit from bob shown", theirs_shown)
    parts.finish()
