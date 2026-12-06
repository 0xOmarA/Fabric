"""The message box's formats as a person types them (the owner's reports of 2026-11-18: a numbered list showed no
numbers, lists and blocks could not be left by keyboard, Slack's format keys did nothing, an emptied box kept its list,
and autocorrect could not be turned off; composer-owner-1118, DESIGN.md 3.11.8, 3.11.12 and 3.24.7).

Keys reach the box only through the in-app driver's `keys` (`SuiteKeys`): key-downs handed to the copy's own window in
process, key equivalents to its views and then its own menu bar item; nothing is posted to the session, and the copy
never comes forward. What the box shows is read as VoiceOver reads it (the outside driver's `lines`: each line's list
prefix, index and level, its quote level and its fonts, which the box takes from the same values it draws its marks
from, DESIGN.md 3.11.8). What was sent is read at the server: the message's `body` and `formatted_body`.

C10: numbered and bulleted lists drawn and continued by the new-line key (Shift-Return) and ended by it on an empty
item; a quote and a code block left by keyboard (the new-line key on an empty quote line, Return on an empty code
line, Down at the end of a block); a box emptied by Select All and Backspace is one plain line again.
C11: Slack's format keys (⌘B, ⌘I, ⌘U, ⇧⌘X, ⇧⌘C) format what is typed after them and turn off again.
C12: Settings › Messages & media › Typing › Correct spelling automatically starts off, turns on, and stays on after a relaunch.

What they cannot see: the marks' pixels (the box's own tests read those, ComposerDrawnAsSentTests); whether the text
system would correct a word, which needs the person's spell checker and a key window.
"""

from __future__ import annotations

import html
import json
import re
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_a10_b20 as b20
import steps
from kit import Fail, Row, row

BOX = "role=AXTextArea;label=Message"
STEP = "keys pressed in the copy's own window in process"


def keys(app: kit.App, *tokens: str) -> str:
    """Presses `tokens` in the message box (`axdrive keys`, in-app); the driver's lines."""
    if app.socket is None:
        raise kit.SetupError("keys are pressed in-app: they need a process the row launched")
    result = app.ax("keys", BOX, *tokens, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the keys {list(tokens)} in the message box: {(result.stderr or result.stdout).strip()}")
    if STEP not in app.row.in_app_steps:
        app.row.in_app_steps.append(STEP)
    return result.stdout


def lines(app: kit.App) -> List[Dict[str, Any]]:
    """The box's lines as VoiceOver reads them (`axdrive lines`, the outside driver)."""
    if app.row.driver == backends.IN_APP:
        raise kit.WindowsUnreachable()
    result = app.ax("lines", BOX, check=False, backend=backends.OUTSIDE)
    if result.returncode != 0:
        raise Fail(f"the message box's lines: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def shown(found: List[Dict[str, Any]]) -> str:
    """The lines as a short account for a failure."""
    return "; ".join(f"{l.get('prefix', '')}{'>' * int(l.get('quote', 0))}“{l.get('text', '')}”"
                     + (f" {','.join(f.split('-')[-1] for f in l.get('fonts', []))}" if l.get("fonts") else "")
                     for l in found)


def judge_lines(found: List[Dict[str, Any]], expected: List[Tuple[str, Dict[str, Any]]]) -> List[str]:
    """Each expected line (its text, and the attributes it must have: prefix, level, quote, a font name part under
    "font"; None for an attribute it must not have) against the box's lines in order."""
    problems: List[str] = []
    if len(found) < len(expected):
        return [f"the box holds {len(found)} line(s), {len(expected)} expected: {shown(found)}"]
    for (text, wanted), line in zip(expected, found):
        if line.get("text") != text:
            problems.append(f"line “{line.get('text')}” where “{text}” was typed")
            continue
        for key, value in wanted.items():
            if key == "font":
                fonts = line.get("fonts", [])
                if not any(value.lower() in f.lower() for f in fonts):
                    problems.append(f"“{text}” is set in {fonts}, not {value}")
                continue
            if key == "nofont":
                if any(value.lower() in f.lower() for f in line.get("fonts", [])):
                    problems.append(f"“{text}” is still set in {line.get('fonts')}, out of the block")
                continue
            got = line.get(key)
            if isinstance(got, str):
                got = got.strip()
            if got != value:
                problems.append(f"“{text}” reads {key} {got!r}, not {value!r}")
    return problems


def sent(user: matrix.User, room: str, since: set) -> Optional[Dict[str, Any]]:
    """The newest message of the room's user not among `since`, its content."""
    for event in user.messages(room, 20):
        if event.get("type") == "m.room.message" and event.get("event_id") not in since:
            return event
    return None


def plain_html(value: str) -> str:
    return html.unescape(re.sub(r"\s+", " ", value or ""))


def send_and_read(t: Row, app: kit.App, alice: matrix.User, room: str, seen: set, *sending: str) -> Dict[str, Any]:
    """Sends the box with `sending` (Return by default) and returns the content the server holds."""
    keys(app, *(sending or ("return",)))
    event = t.wait("the message at the server", lambda: sent(alice, room, seen), 30)
    seen.add(event["event_id"])
    def emptied() -> bool:
        if app.row.driver == backends.IN_APP:
            box = app.find(role="AXTextArea", label="Message")
            return box is not None and not box.get("value")
        return all(not line.get("text") for line in lines(app))

    t.wait("the box to be empty after the send", emptied, 10)
    return event.get("content", {})


def open_room(t: Row, extra_env: Optional[Dict[str, str]] = None) -> Tuple[kit.App, matrix.User, str, set]:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    name = f"Formats {secrets.token_hex(2)}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False, extra_env=extra_env)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    return app, alice, room, {e.get("event_id") for e in alice.messages(room, 50)}


@row("C10", "The message box draws lists, quotes and code as sent, continues and leaves them by keyboard, and an emptied "
            "box is plain", unlocked=True)
def c10(t: Row) -> None:
    app, alice, room, seen = open_room(t)
    problems: List[str] = []

    def part(name: str, tokens: List[str], expected: List[Tuple[str, Dict[str, Any]]], judge_sent) -> None:
        keys(app, *tokens)
        found = lines(app)
        t.note(f"{name}: the box reads {shown(found)}")
        wrong = judge_lines(found, expected)
        content = send_and_read(t, app, alice, room, seen)
        t.note(f"{name}: sent body {content.get('body')!r}, formatted_body {content.get('formatted_body')!r}")
        wrong += judge_sent(content)
        problems.extend(f"{name}: {w}" for w in wrong)

    def tagged(content: Dict[str, Any], pattern: str, what: str) -> List[str]:
        body = plain_html(content.get("formatted_body", ""))
        return [] if re.search(pattern, body) else [f"the sent message holds no {what} (formatted_body {body!r})"]

    # Numbered: ⇧⌘7, two items by the new-line key, an empty third item ended by it, then a plain line.
    part("a numbered list", ["shift+cmd+7", "text:first", "shift+return", "text:second", "shift+return", "shift+return",
                             "text:after"],
         [("first", {"prefix": "1.", "level": 1}), ("second", {"prefix": "2.", "level": 1}), ("after", {"prefix": None})],
         lambda c: tagged(c, r"<ol[^>]*>\s*<li>first</li>\s*<li>second</li>\s*</ol>\s*(<p>)?after", "two-item numbered list then “after”"))
    # Bulleted, with a nested item by Tab.
    part("a bulleted list", ["shift+cmd+8", "text:apple", "shift+return", "tab", "text:pear", "shift+return",
                             "shift+return", "shift+return", "text:after"],
         [("apple", {"prefix": "•", "level": 1}), ("pear", {"level": 2}), ("after", {"prefix": None})],
         lambda c: tagged(c, r"<ul>\s*<li>(<p>)?apple(</p>)?\s*<ul>\s*<li>(<p>)?pear(</p>)?</li>\s*</ul>\s*</li>\s*</ul>", "bulleted list with pear nested under apple"))
    # A quote left by the new-line key on its empty last line.
    part("a quote", ["shift+cmd+9", "text:quoted", "shift+return", "text:more", "shift+return", "shift+return",
                     "text:after"],
         [("quoted", {"quote": 1}), ("more", {"quote": 1}), ("after", {"quote": None})],
         lambda c: tagged(c, r"<blockquote>.*quoted.*more.*</blockquote>\s*(<p>)?after", "quote of two lines then “after”"))
    # A code block: Return adds a code line, Return on the empty last line leaves it.
    part("a code block", ["opt+shift+cmd+c", "text:let a = 1", "return", "text:let b = 2", "return", "return",
                          "text:after"],
         [("let a = 1", {"font": "RobotoMono"}), ("let b = 2", {"font": "RobotoMono"}), ("after", {"nofont": "RobotoMono"})],
         lambda c: tagged(c, r"<pre><code[^>]*>let a = 1 let b = 2 ?</code></pre>\s*(<p>)?after",
                          "code block of two lines then “after”"))
    # Down at the end of a code block leaves it.
    part("Down out of a code block", ["opt+shift+cmd+c", "text:x = 3", "down", "text:after"],
         [("x = 3", {"font": "RobotoMono"}), ("after", {"nofont": "RobotoMono"})],
         lambda c: tagged(c, r"<pre><code[^>]*>x = 3\s*</code></pre>\s*(<p>)?after", "code block then “after”"))

    # An emptied box is plain: a list, Select All, Backspace, then words.
    keys(app, "shift+cmd+7", "text:item one", "cmd+a", "backspace")
    emptied = lines(app)
    t.note(f"after Select All and Backspace the box reads {shown(emptied) or 'nothing'}")
    if any(l.get("prefix") or l.get("text") for l in emptied):
        problems.append(f"an emptied box: it still reads {shown(emptied)}")
    keys(app, "text:plain words")
    after = lines(app)
    problems += [f"an emptied box: {w}" for w in judge_lines(after, [("plain words", {"prefix": None, "quote": None})])]
    content = send_and_read(t, app, alice, room, seen)
    t.note(f"an emptied box: sent body {content.get('body')!r}, formatted_body {content.get('formatted_body')!r}")
    if content.get("body") != "plain words" or re.search(r"<(ol|ul|li|blockquote|pre)", content.get("formatted_body") or ""):
        problems.append(f"an emptied box: the words typed after it were sent as {content.get('body')!r} / "
                        f"{content.get('formatted_body')!r}, not one plain line")
    if problems:
        raise Fail(" | ".join(problems))


@row("C11", "Slack's format keys format what is typed after them in the message box and turn off again", unlocked=True)
def c11(t: Row) -> None:
    attachment = t.folder / "shortcut-upload.txt"
    attachment.write_text("A file chosen through the Upload a File shortcut.\n", encoding="utf-8")
    app, alice, room, seen = open_room(t, t.choose_files(attachment))
    formats = [("cmd+b", "bold", r"<(strong|b)>bold</\1>", "Bold"), ("cmd+i", "slanted", r"<(em|i)>slanted</\1>", "Italic"),
               ("cmd+u", "under", r"<u>under</u>", None), ("shift+cmd+x", "struck", r"<(del|s|strike)>struck</\1>", None),
               ("shift+cmd+c", "coded", r"<code>coded</code>", "RobotoMono")]
    tokens: List[str] = []
    for key, word, _, _ in formats:
        tokens += [key, f"text:{word}", key, "space"]
    tokens.append("text:plain")
    taken = keys(app, *tokens)
    t.note("the keys: " + "; ".join(l for l in taken.splitlines() if any(l.startswith(k + ":") for k, *_ in formats)))
    problems: List[str] = []
    found = lines(app) if app.row.driver == backends.OUTSIDE else []
    if app.row.driver == backends.OUTSIDE:
        t.note(f"the box reads {shown(found)}; struck {found[0].get('struck') if found else None}, underlined "
               f"{found[0].get('underlined') if found else None}")
    else:
        box = app.find(role="AXTextArea", label="Message")
        expected = " ".join([word for _, word, _, _ in formats] + ["plain"])
        t.check(box is not None and box.get("value") == expected, "the composer holds the five formatted words and the plain word")
    if found:
        fonts = " ".join(found[0].get("fonts", []))
        for _, word, _, font in formats:
            if font and font.lower() not in fonts.lower():
                problems.append(f"“{word}” typed after its key is set in no {font} font (the line's fonts: {fonts})")
        if not found[0].get("struck"):
            problems.append("no run of the line is struck through after ⇧⌘X")
        if not found[0].get("underlined"):
            problems.append("no run of the line is underlined after ⌘U")
    content = send_and_read(t, app, alice, room, seen)
    body = plain_html(content.get("formatted_body", ""))
    t.note(f"sent body {content.get('body')!r}, formatted_body {body!r}")
    for key, word, pattern, _ in formats:
        if not re.search(pattern, body):
            problems.append(f"{key} then “{word}” then {key}: the sent message does not format exactly “{word}” "
                            f"(formatted_body {body!r})")
    if re.search(r"<(strong|b|em|i|u|del|s|strike|code)>[^<]*plain", body):
        problems.append(f"a format stayed on after its key was pressed again: “plain” is formatted ({body!r})")
    if problems:
        raise Fail(" | ".join(problems))

    t.note("the upload key: " + keys(app, "cmd+o").strip().replace("\n", " "))
    t.wait("Command-O to stage the chooser's file as an attachment chip",
           lambda: app.find(role="AXGroup", label=attachment.name), 15)
    t.note(f"Command-O staged {attachment.name} in the composer")


@row("C12", "Settings' Correct spelling automatically starts off, turns on and stays on after a relaunch", unlocked=True)
def c12(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    label = "Correct spelling automatically"

    def open_typing(app: kit.App) -> Dict[str, Any]:
        b20.act(app, "menu", f"{kit.plist_value(app.row.bundle, 'CFBundleName')}/Settings…")
        app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
        cell = t.wait("the Settings row “Messages & media”", lambda: app.find(role="AXCell", exact="Messages & media"), 20)
        app.press(f"path={cell['path']}")
        return t.wait(f"the checkbox “{label}”", lambda: app.find(role="AXCheckBox", label=label), 20)

    box = open_typing(app)
    t.note(f"“{label}” reads {box.get('value')} at first")
    if str(box.get("value")) != "0":
        raise Fail(f"“{label}” is not off at first (it reads {box.get('value')}); DESIGN.md 3.24.7 starts it off")
    app.press(f"path={box['path']}")
    t.wait(f"“{label}” on", lambda: (lambda b: b if b and str(b.get("value")) == "1" else None)(
        app.find(role="AXCheckBox", label=label)), 10)
    took = app.quit()
    t.note(f"turned on and the app quit in {took:.1f} s")
    again = t.launch(agent=False)
    again.wait_for("the main window after the relaunch", 60, role="AXRadioButton", label="Home")
    box = open_typing(again)
    t.note(f"after the relaunch “{label}” reads {box.get('value')}")
    if str(box.get("value")) != "1":
        raise Fail(f"“{label}” was turned on and reads {box.get('value')} after a relaunch: the choice was not kept")
