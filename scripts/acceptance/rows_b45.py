"""B45: opening or closing a message's thread keeps that message where it was in the conversation (the owner's report
R13, 2026-11-17: the conversation scrolled strangely as the thread panel opened, and again when it closed; Slack keeps the
message in place; fixed on `thread-panel-keeps-the-message-in-view`).

bob writes long messages that rewrap when the conversation narrows, then a message with a thread reply, then more long
messages; alice's Fabric scrolls back (real scroll events posted to the copy's own process; the pointer does not move)
until the thread's message stands on screen. The app's per-frame read of its rows records (B30's `rows-record`) while
the thread opens (the message's Reply in Thread action, found by its words just before) and while it closes (the thread
card's Close, found again just before). Checked over every recorded frame: the thread's message is drawn and its top
stays within ONE_POINT of where it was before the press.
Nothing is clicked; nothing comes to the front.
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_b30 as b30
import rows_b6 as b6
import steps
from kit import Fail, Row, row

ONE_POINT = 1.0
LONG = ("a long message that runs over several lines and rewraps when the conversation narrows, as the owner's long "
        "paragraphs do when the thread panel takes its width; ")


def top_of(tick: Dict[str, Any], words: str, tag: str) -> Optional[float]:
    """The root's top in the conversation column, or None if clipped or absent. The card repeats the root's text."""
    rows = tick.get("rows", [])
    columns = {(r.get("window"), r["frame"][0]) for r in rows if r.get("frame")
               and any(f"{side} {tag}" in str(r.get("label") or "") for side in ("before", "after"))}
    for entry in rows:
        frame = entry.get("frame")
        if frame and (entry.get("window"), frame[0]) in columns and entry.get("shown", True) and words in str(entry.get("label") or ""):
            return frame[1] + frame[3]
    return None


def judge(ticks: List[Dict[str, Any]], words: str, tag: str, before: float, what: str) -> Tuple[List[str], str]:
    """Over `ticks`: the message is drawn in every frame and its top never moves from `before` by more than ONE_POINT."""
    tops = [(tick.get("tick"), top_of(tick, words, tag)) for tick in ticks]
    missing = [n for n, top in tops if top is None]
    moved = [(n, round(top - before, 1)) for n, top in tops if top is not None and abs(top - before) > ONE_POINT]
    problems: List[str] = []
    if missing:
        problems.append(f"{what}: the thread's message was not drawn in {len(missing)} of {len(tops)} frames {missing[:6]}")
    if moved:
        problems.append(f"{what}: the thread's message moved in {len(moved)} of {len(tops)} frames (frame, points) {moved[:6]}")
    drawn = [top for _, top in tops if top is not None]
    account = (f"{what}: {len(tops)} frame(s); its top from {min(drawn) - before:+.1f} to {max(drawn) - before:+.1f} pt"
               if drawn else f"{what}: {len(tops)} frame(s), never drawn")
    return problems, account


# The thread card's close button, as the card names it (L10n "Close Thread"); B45 looked for "Close" until
# 2026-11-18 and failed before its check on develop c352f0dd71.
CLOSE = "Close Thread"


def card_close(app: kit.App, tree: Optional[List[Dict[str, Any]]] = None) -> Optional[Dict[str, Any]]:
    """The enabled Close Thread button, read in the same tree as the card it belongs to."""
    if tree is None:
        tree = app.tree()
    card = b6.thread_card_in(tree)
    if card is None:
        return None
    close = kit.find_named(tree, "AXButton", CLOSE, within=card["path"].rsplit("/", 1)[0])
    return close if close and close.get("enabled") else None


def press_close(t: Row, app: kit.App) -> bool:
    """Waits for one Close press to answer or dismiss the card. Returns whether any answer required another read."""
    selector = f"role=AXButton;exact={CLOSE}"
    may_have_pressed = False
    last_error = ""

    def try_close() -> bool:
        """Checks the current card, then has the driver resolve and press the named button in its own read."""
        nonlocal may_have_pressed, last_error
        tree = app.tree()
        if may_have_pressed and b6.thread_card_in(tree) is None:
            return True
        if card_close(app, tree) is None:
            return False
        app.compare_query("press", selector)
        result = app.ax("press", selector, check=False, quick=True)
        if result.returncode == 0:
            return True
        detail = result.stderr.strip()
        ambiguous = result.returncode == 4 and detail in {
            "press failed: AXError -25204",  # kAXErrorCannotComplete
            "press failed: AXError -25205",  # kAXErrorAttributeUnsupported, observed on build 51
        }
        if not ambiguous and result.returncode not in (2, 3, 5, 6):
            raise Fail(f"{CLOSE}: {detail}")
        may_have_pressed |= ambiguous
        if detail != last_error:
            t.note(f"{CLOSE}: {detail}. Reading the card again.")
            last_error = detail
        return False

    t.wait(f"an enabled {CLOSE} press to answer or close the card", try_close, 15)
    return bool(last_error)


def frames_for(t: Row, seconds: float) -> None:
    started = time.monotonic()
    t.wait(f"{seconds:.0f} s of frames", lambda: time.monotonic() - started >= seconds, seconds + 5, interval=0.2)


@row("B45", "Opening or closing a message's thread keeps that message where it was (the owner's R13)", unlocked=True)
def b45(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    tag = secrets.token_hex(2)
    name = f"Long thread {tag}"
    room = steps.open_room(t, app, alice, bob, name)
    for i in range(14):
        bob.send_text(room, f"{LONG * 2}{i} before {tag}")
    words = f"the message with a thread {tag}"
    root = bob.send_text(room, words)
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}", {
        "msgtype": "m.text", "body": f"the reply {tag}",
        "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    for i in range(6):
        bob.send_text(room, f"{LONG * 2}{i} after {tag}")
    steps.wait_transcript_shows(t, app, name, f"5 after {tag}", 30)

    def on_screen() -> Optional[bool]:
        if b6.message_row(app, words):
            return True
        tree = app.tree()
        table = next((n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Messages"), None)
        holders = [n for n in tree if table and n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")]
        area = max(holders, key=lambda n: n["path"].count("/")) if holders else table
        if area:
            app.scroll(f"path={area['path']}", by=-200, times=3)
        return None

    t.wait("the thread's message on screen, scrolling back", on_screen, 60, interval=1.0)
    frames_for(t, 1.0)
    problems: List[str] = []

    b30.record(app, "start")
    try:
        frames_for(t, 0.5)
        way = b6.reply_in_thread(t, app, words)
        t.wait("the thread card", lambda: b6.thread_card(app), 15)
        frames_for(t, 1.5)
    finally:
        opening = b30.record(app, "stop")
    before = top_of(opening[0], words, tag) if opening else None
    if before is None:
        (t.folder / "opening-ticks.json").write_text(json.dumps(opening))
        raise Fail("the thread's message was not drawn in the conversation at the start of the recording")
    found, account = judge(opening, words, tag, before, f"opening the thread ({way})")
    if found:
        (t.folder / "opening-ticks.json").write_text(json.dumps(opening))
    t.note(account)
    problems += found

    b30.record(app, "start")
    finished = retried = False
    try:
        retried = press_close(t, app)
        t.wait("the thread card to close", lambda: b6.thread_card(app) is None, 15)
        frames_for(t, 1.5)
        finished = True
    finally:
        closing = b30.record(app, "stop")
        if not finished or retried:
            (t.folder / "opening-ticks.json").write_text(json.dumps(opening))
            (t.folder / "closing-ticks.json").write_text(json.dumps(closing))
            for stage, ticks in (("opening", opening), ("closing", closing)):
                times = [tick["at"] for tick in ticks]
                longest = max((end - start for start, end in zip(times, times[1:])), default=0)
                t.note(f"{stage}: {len(times)} recorded ticks, longest gap {longest:.3f} s")
    found, account = judge(closing, words, tag, before, "closing the thread")
    if found:
        (t.folder / "closing-ticks.json").write_text(json.dumps(closing))
    t.note(account)
    problems += found
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    t.note("the thread's message kept its place within a point in every frame of opening and closing its thread")
