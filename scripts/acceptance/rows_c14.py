"""A quote typed in the message box reaches the other side as a quote (the owner's report of 2026-11-23: a quote he sent
reached his colleague as plain text, Element and Fabric drew none, and opening the message for editing showed its `>`
gone).

C14, in light and then in dark appearance (the same account, the copy relaunched with `-AppleInterfaceStyle Dark`): two
messages are typed in the copy's own message box with the in-app driver's keys (nothing is posted to the session) and
sent with Return.
  1. "> " and a quoted line, the new-line key (Shift-Return) twice, which leaves the quote, then own text: a two-line
     message whose first line is a quote.
  2. "Hi,", an empty line, "> " and a quoted line, the new-line key twice, then own text: a quote after an empty line,
     as a reply to a colleague is written. Build 60 sent this one as plain text without the `>` (body
     "Hi,\n\nquoted …\nmine …", no `formatted_body`).
For each: the other member reads the event at the server and finds `<blockquote>` around the quoted words in
`formatted_body` and the quoted line starting with "> " in `body`; the copy's transcript reads the message with the
word "quote" before the quoted words (the row's VoiceOver description, built from the document the row draws); Up in
the empty box opens the message for editing and the editor's quoted line reads as a quote (its `AXBlockQuoteLevel`).
"""

from __future__ import annotations

import json
import re
import secrets
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_c10_c12 as formats
import steps
from kit import Fail, Row, row

EDITOR = "role=AXTextArea;label=Edit message"
APPEARANCES: List[Tuple[str, List[str]]] = [("light", ["-AppleInterfaceStyle", "Light"]),
                                            ("dark", ["-AppleInterfaceStyle", "Dark"])]


def open_room(t: Row, app: kit.App, name: str) -> None:
    """Opens the conversation `name` in `app`."""
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)


def received(bob: matrix.User, room: str, alice: matrix.User, seen: set) -> Optional[Dict[str, Any]]:
    """The newest message alice sent that bob reads at the server and that is not among `seen`."""
    for event in bob.messages(room, 20):
        if (event.get("type") == "m.room.message" and event.get("sender") == alice.user_id
                and event.get("event_id") not in seen and "m.relates_to" not in event.get("content", {})):
            return event
    return None


def editor_lines(app: kit.App) -> List[Dict[str, Any]]:
    """The inline editor's lines as VoiceOver reads them (`axdrive lines`, the outside driver)."""
    if app.row.driver == backends.IN_APP:
        raise kit.WindowsUnreachable()
    result = app.ax("lines", EDITOR, check=False, backend=backends.OUTSIDE)
    if result.returncode != 0:
        raise Fail(f"the editor's lines: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def transcript_reads_quote(app: kit.App, name: str, quoted: str) -> bool:
    """Whether the open conversation's transcript reads `quoted` as a quote: the word "quote" before it."""
    seen = steps.conversation(app)
    pattern = re.compile(r"(?i)\bquote\b\W+" + re.escape(quoted))
    return seen.is_of(name) and any(pattern.search(text) for text in seen.texts)


@row("C14", "A quote typed in the message box is sent, drawn and opened for editing as a quote", unlocked=True)
def c14(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    name = f"Quotes {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    seen = {e.get("event_id") for e in alice.messages(room, 50)}
    problems: List[str] = []
    for index, (appearance, arguments) in enumerate(APPEARANCES):
        app = t.launch(agent=False, arguments=arguments)
        if index == 0:
            steps.sign_in(t, app, server, alice)
        open_room(t, app, name)
        tag = secrets.token_hex(2)
        messages = [
            ("a quote, then own text", f"quoted {tag} one",
             ["text:> quoted " + tag + " one", "shift+return", "shift+return", "text:mine " + tag + " one", "return"],
             f"> quoted {tag} one\n\nmine {tag} one"),
            ("own text, an empty line, a quote, own text", f"quoted {tag} two",
             ["text:Hi,", "shift+return", "shift+return", "text:> quoted " + tag + " two", "shift+return",
              "shift+return", "text:mine " + tag + " two", "return"], f"Hi,\n\n> quoted {tag} two\n\nmine {tag} two"),
        ]
        for what, quoted, keys, body in messages:
            where = f"{appearance}, {what}"
            formats.keys(app, *keys)
            event = t.wait(f"{where}: the message at the server, as bob reads it",
                           lambda: received(bob, room, alice, seen), 30)
            seen.add(event["event_id"])
            content = event.get("content", {})
            html = content.get("formatted_body") or ""
            t.note(f"{where}: bob reads body {content.get('body')!r}, formatted_body {html!r}")
            if not re.search(r"<blockquote>\s*" + re.escape(quoted) + r"\s*</blockquote>", html):
                problems.append(f"{where}: bob received no <blockquote> around “{quoted}” (formatted_body {html!r})")
            if content.get("body") != body:
                problems.append(f"{where}: bob received body {content.get('body')!r}, not {body!r}")
            try:
                t.wait(f"{where}: the transcript to read “{quoted}” as a quote",
                       lambda: transcript_reads_quote(app, name, quoted), 20)
            except Fail:
                texts = [x for x in steps.conversation(app).texts if quoted in x]
                problems.append(f"{where}: the transcript does not read the message as a quote: {texts!r}")
            formats.keys(app, "up")
            try:
                t.wait(f"{where}: the message's editor", lambda: app.find(role="AXTextArea", label="Edit message"), 15)
                lines = editor_lines(app)
                t.note(f"{where}: the editor reads {formats.shown(lines)}")
                if not any(line.get("text") == quoted and int(line.get("quote", 0) or 0) == 1 for line in lines):
                    problems.append(f"{where}: the editor does not hold “{quoted}” as a quoted line: {formats.shown(lines)}")
            finally:
                app.press("role=AXButton;exact=Cancel")
                t.wait(f"{where}: the editor closed", lambda: app.find(role="AXTextArea", label="Edit message") is None, 15)
        app.quit()
    if problems:
        raise Fail(" | ".join(problems))
