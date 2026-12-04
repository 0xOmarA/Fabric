"""A quote typed in the message box reaches the other side as a quote (the owner's report of 2026-11-23: a quote he sent
reached his colleague as plain text, Element and Fabric drew none, and opening the message for editing showed its `>`
gone).

C15 compares the plain body and HTML the other account receives before and after a one-word edit.
It also opens an external replacement, saves and reopens it, and edits a spoiler beside a table.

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
             f"> quoted {tag} one\nmine {tag} one"),
            ("own text, an empty line, a quote, own text", f"quoted {tag} two",
             ["text:Hi,", "shift+return", "shift+return", "text:> quoted " + tag + " two", "shift+return",
              "shift+return", "text:mine " + tag + " two", "return"], f"Hi,\n\n> quoted {tag} two\nmine {tag} two"),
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


@row("C15", "Paragraph gaps survive sending a mixed-format message and editing another client's replacement", unlocked=True)
def paragraph_spacing(t: Row) -> None:
    from rows_activity_inbox import capture, send

    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = alice.create_room("Paragraph spacing", invite=[bob.user_id])
    bob.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    open_room(t, app, "Paragraph spacing")
    seen = {e.get("event_id") for e in alice.messages(room, 50)}
    formats.keys(app, "text:Hello team", "shift+return", "shift+return",
                 "text:Two routes", "shift+return", "shift+return", "text:1. First route",
                 "shift+return", "text:Second route", "shift+return", "shift+return", "shift+return",
                 "text:After the list", "shift+return", "shift+return", "text:Last paragraph")
    before = [line["text"] for line in formats.lines(app)]
    capture(app, "spacing-composer")
    formats.keys(app, "return")
    event = t.wait("Bob receives the formatted message", lambda: received(bob, room, alice, seen), 30)
    sent = event["content"]
    expected = "Hello team\n\nTwo routes\n\n1. First route\n2. Second route\n\nAfter the list\n\nLast paragraph"
    t.note(f"Composer lines {before!r}; received {sent['body']!r}, {sent.get('formatted_body')!r}")
    problems = []
    if sent["body"] != expected or "</ol><p><br>" in sent.get("formatted_body", ""):
        problems.append("the plain or formatted message adds a break after its list")
    if "<ol>" not in sent.get("formatted_body", ""):
        problems.append("the numbered list lost its formatting")
    target = event["event_id"]
    def save_word(lines, old, new):
        preceding, found, _ = "\n".join(lines).partition(old)
        t.check(bool(found), "the requested word is present in the editor")
        offset = len(preceding.encode("utf-16-le")) // 2
        length = len(found.encode("utf-16-le")) // 2
        app.ax("text-input", EDITOR, "select", str(offset), str(length), backend=backends.IN_APP)
        app.ax("keys", EDITOR, "text:" + new, backend=backends.IN_APP)
        app.press("role=AXButton;exact=Save")
        def received_edit():
            for entry in bob.messages(room, 30):
                content = entry["content"]
                edit = content.get("m.new_content", {})
                if content.get("m.relates_to", {}).get("event_id") == target and (new in edit.get("body", "") or new in edit.get("formatted_body", "")):
                    return edit
            return None
        return t.wait("Bob receives the saved replacement", received_edit, 20)

    formats.keys(app, "up")
    app.wait_for("the original reopens for editing", 15, role="AXTextArea", label="Edit message")
    if [line["text"] for line in editor_lines(app)] != before:
        problems.append("Fabric reopened its own formatted message with different lines")
    own_edit = save_word(before, "After", "Following")
    if any(own_edit[key] != sent[key].replace("After", "Following") for key in ("body", "formatted_body")):
        problems.append("changing one word altered other parts of the received message")
    replacement = {
        "msgtype": "m.text",
        "body": expected.replace("Two routes", "Two **updated** routes"),
        "format": "org.matrix.custom.html",
        "formatted_body": "<p>Hello team</p>\n<p>Two <strong>updated</strong> routes</p>\n"
                          "<ol><li>First route</li><li>Second route</li></ol>\n"
                          "<p>After the list</p>\n<p>Last paragraph</p>",
    }
    alice.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/spacing-edit", {**replacement, "m.new_content": replacement,
                      "m.relates_to": {"rel_type": "m.replace", "event_id": target}})
    t.wait("the transcript displays the replacement", lambda: any("updated" in s for s in steps.conversation(app).texts), 20)
    capture(app, "spacing-transcript")
    formats.keys(app, "up")
    app.wait_for("the inline editor", 15, role="AXTextArea", label="Edit message")
    lines = editor_lines(app)
    capture(app, "spacing-editor")
    wanted = ["Hello team", "", "Two updated routes", "", "First route", "Second route", "", "After the list", "", "Last paragraph"]
    t.note(f"Reopened replacement: {formats.shown(lines)}")
    if [line["text"] for line in lines] != wanted:
        problems.append("opening another client's edit changes its paragraph breaks")
    # A second round trip must keep both the gaps and the HTML after the edit is confirmed.
    saved = save_word(wanted, "Last", "Final")
    if saved["body"] != replacement["body"].replace("Last paragraph", "Final paragraph"):
        problems.append("saving the edited replacement changes its paragraph breaks")
    if saved["formatted_body"] != replacement["formatted_body"].replace(">\n<", "><").replace("Last paragraph", "Final paragraph"):
        problems.append("saving changes the replacement's paragraphs, list or emphasis")
    formats.keys(app, "up")
    app.wait_for("the saved edit reopens", 10, role="AXTextArea", label="Edit message")
    if [line["text"] for line in editor_lines(app)] != wanted[:-1] + ["Final paragraph"]:
        problems.append("paragraphs drift on the second edit")
    app.press("role=AXButton;exact=Cancel")

    # Import markup the native editor flattens for display. The replacement must retain the
    # original tree and must never copy the concealed text into its plain fallback.
    secret = '<span data-mx-spoiler="ending">old secret</span>'
    table = "<table><tbody><tr><td>first</td><td>second</td></tr></tbody></table>"
    markup = "<p>Public old; " + secret + "</p>" + table
    target = send(alice, room, {"msgtype": "m.text", "body": "Public old; [Spoiler for ending]\nfirst\tsecond",
                                "format": "org.matrix.custom.html", "formatted_body": markup})
    t.wait("the imported table appears in the transcript", lambda: any("Public old" in s for s in steps.conversation(app).texts), 20)
    formats.keys(app, "up")
    app.wait_for("the imported message opens", 10, role="AXTextArea", label="Edit message")
    secret_lines = [line["text"] for line in editor_lines(app)]
    saved = save_word(secret_lines, "old secret", "revised secret")
    if saved.get("formatted_body") != markup.replace("old secret", "revised secret"):
        problems.append("editing a spoiler changes its wrapper or the adjacent table")
    if "secret" in saved["body"] or "[Spoiler for ending]" not in saved["body"]:
        problems.append("the spoiler's plain fallback no longer conceals its contents")
    if problems:
        raise Fail(" | ".join(problems))


@row("C16", "A long inline edit opens at the beginning and keeps its caret and footer visible through resizing", unlocked=True)
def long_edit_viewport(t: Row) -> None:
    import rows_b6
    from rows_activity_inbox import capture, send
    from rows_polish_conversation import editor, message_cell, open_garden

    app, alice, room, (sam,) = open_garden(t, people=("Sam",))
    body = "\n\n".join(f"Paragraph {i}. This message wraps across several lines when the window is narrow."
                       for i in range(1, 25))
    alice.send_text(room, body)
    sam.send_text(room, "The row immediately below the editor")
    t.wait("the next row arrived", lambda: message_cell(app, "The row immediately below the editor"), 15)
    formats.keys(app, "up")
    app.wait_for("the long message editor", 15, role="AXTextArea", label="Edit message")
    first = editor(app, EDITOR, "state")
    t.check(first["selection"] == [0, 0] and first["firstVisible"] == 0, "the caret and viewport start on the opening paragraph")
    capture(app, "long-edit-opening")

    def check_geometry(location):
        state = editor(app, EDITOR, "state")
        # Sample the row and its buttons on the same AppKit turn, even while resizing.
        nodes = app.walk(30, backends.IN_APP)
        group = next(n for n in nodes if n.get("identifier") == "fabric.part.inline-editor")
        cell = max((n for n in nodes if n["role"] == "AXCell" and group["path"].startswith(n["path"] + "/")),
                   key=lambda n: len(n["path"]))
        buttons = [n["frame"] for n in nodes if n["path"].startswith(group["path"] + "/")
                   and n.get("role") == "AXButton" and n.get("title") in ("Save", "Cancel")]
        field = json.loads(app.ax("drawn", EDITOR, backend=backends.IN_APP).stdout)
        caret, clip = field["insertionFrame"], field["viewportFrame"]
        row_top, row_height = cell["frame"][1], cell["frame"][3]
        t.check(state["focused"] and state["selection"] == [location, 0], "the field retains focus and the chosen insertion point")
        t.check(clip[1] - 1 <= caret[1] and caret[1] + caret[3] <= clip[1] + clip[3] + 1,
                f"the entire caret {caret} fits in the editor viewport {clip}")
        t.check(abs(field["bounds"][0] - clip[2]) <= 1, "TextKit wraps at the actual scroll viewport width")
        t.check(len(buttons) == 2 and all(row_top <= b[1] and b[1] + b[3] <= row_top + row_height for b in buttons),
                f"both complete buttons {buttons} fit within the edited row {cell['frame']}")

    edit_at = body.index("Paragraph 12")
    editor(app, EDITOR, "select", str(edit_at), "0")
    app.ax("keys", EDITOR, "text:Updated ", backend=backends.IN_APP)
    position = edit_at + len("Updated ")
    check_geometry(position)
    for height in (530, 800):
        app.resize(1020, height)
        t.wait("the window finished resizing", lambda: any(n["role"] == "AXWindow" and n["frame"][2:] == [1020, height]
               for n in app.tree(1)), 5)
        t.wait("AppKit finished rewrapping the focused editor", lambda: not json.loads(
            app.ax("drawn", EDITOR, backend=backends.IN_APP).stdout)["inLiveResize"], 5)
        check_geometry(position)
    sam.send_text(room, "Another message while the edit stays open")
    t.wait("the incoming message appeared", lambda: message_cell(app, "Another message while the edit stays open"), 15)
    check_geometry(position)
    capture(app, "long-edit-middle")
    end = len(body) + len("Updated ")
    editor(app, EDITOR, "select", str(end), "0")
    check_geometry(end)
    capture(app, "long-edit-end")
    app.press("role=AXButton;exact=Cancel")

    root_text = "Review the draft in a thread"
    root = sam.send_text(room, root_text)
    reply = send(alice, room, {"msgtype": "m.text", "body": body,
                              "m.relates_to": {"rel_type": "m.thread", "event_id": root, "m.in_reply_to": {"event_id": root}}})
    rows_b6.reply_in_thread(t, app, root_text)
    box = t.wait("the thread composer", lambda: rows_b6.thread_composer(app), 15)
    query = "role=AXTextArea;exact=" + (box.get("description") or box["title"])
    app.ax("keys", query, "up", backend=backends.IN_APP)
    app.wait_for("the thread reply editor", 10, role="AXTextArea", label="Edit message")
    check_geometry(0)
    editor(app, EDITOR, "select", str(edit_at), "0")
    app.ax("keys", EDITOR, "text:Updated ", backend=backends.IN_APP)
    check_geometry(position)
    capture(app, "long-thread-edit-middle")
    app.press("role=AXButton;exact=Save")
    expected_body = body[:edit_at] + "Updated " + body[edit_at:]
    t.wait("the other account receives the one-word thread edit", lambda: any(
        e["content"].get("m.relates_to", {}).get("event_id") == reply
        and e["content"].get("m.new_content", {}).get("body") == expected_body for e in sam.messages(room)), 20)
