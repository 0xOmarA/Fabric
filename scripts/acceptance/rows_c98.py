"""Type into native room and thread editors while reading actual glyph and viewport coordinates."""
import json
import time

import backends
import rows_b6
import steps
from kit import Fail, Row, row
from rows_b4_b5 import COMPOSER, wait_sent
from rows_k21 import DARK, LIGHT


def inside(sample, offset):
    left, top, width, height = sample["viewport"]
    x, y, w, h = sample["glyphs"][str(offset)]
    return x >= left - 1 and x + w <= left + width + 1 and y >= top - 1 and y + h <= top + height + 1


def exercise(t, app, query, name):
    errors = []
    trace = []

    def keys(*tokens):
        app.ax("keys", query, *tokens, backend=backends.IN_APP)

    def state(label):
        value = json.loads(app.ax("text-viewport", query, backend=backends.OUTSIDE).stdout)
        trace.append(dict(value, step=label))
        return value

    def visible(sample, first=False):
        offsets = [sample["length"] - 1] + ([0] if first else [])
        if not all(inside(sample, offset) for offset in offsets):
            errors.append(f"{trace[-1]['step']}: glyphs outside the text area: {sample}")

    def check_caret(step):
        sample = state(step)
        drawn = json.loads(app.ax("drawn", query, backend=backends.IN_APP).stdout)
        rect = drawn.get("insertionFrame")
        trace[-1]["insertionFrame"] = rect
        left, top, width, height = sample["viewport"]
        if rect is None:
            errors.append(f"{step}: editor lost focus or has no insertion point")
        else:
            x, y, _, h = rect
            if h <= 0 or x - 1 < left or x + 1 > left + width or y < top or y + h > top + height:
                errors.append(f"{step}: native caret {rect} clipped by {sample['viewport']}")
        return sample

    def picture(label):
        app.in_app_picture(f"{name}-{label}", f"{name} composer after {label}")

    keys("text:Draft")
    prefix = "Draft"
    word = " review"
    for _ in range(48):
        keys("text:" + word)
        added = state("type word")
        if added["glyphs"][str(added["length"] - 1)][1] > added["glyphs"]["0"][1] + 5:
            break
        prefix += word
    else:
        raise Fail("did not reach a soft wrap")
    picture("wrap")
    for cycle in range(3):
        if cycle:
            keys("text:" + word)
        if cycle == 1:
            keys("opt+backspace", "backspace")
        else:
            for _ in word:
                keys("backspace")
                visible(state("backspace"), first=True)
        before = state("deleted word")
        visible(before, first=True)
        time.sleep(0.3)
        after = state("same text at rest")
        visible(after, first=True)
        if before != after or after["length"] != len(prefix):
            errors.append(f"the remaining line moved after deletion or lost text: {before} -> {after}")
    picture("deletion")
    keys("shift+return", "text:> ")
    quote = ("A quoted paragraph with enough words to wrap across the field several times, including "
             + "aLongUnbrokenWordWhichCrossesTheSoftWrapBoundarySeveralTimes" * 3
             + " and some more ordinary text and punctuation.")
    for index, char in enumerate(quote):
        # Each call dispatches a keyDown and returns control to AppKit for layout and drawing.
        keys("text:" + char)
        if index % 4 == 0:
            visible(state("typing in quote"))
    picture("quote")
    keys(*["opt+left"] * 9)
    editing = state("moved into the quote")
    if not len(prefix) < editing["caret"] < editing["length"] - 20:
        errors.append(f"expected a caret inside the quoted paragraph: {editing}")
    correction = "edited words that cross the existing line breaks "
    for token in ["text:" + c for c in correction] + ["backspace"] * len(correction):
        keys(token)
        sample = state("editing inside the wrapped quote")
        if not inside(sample, max(0, sample["caret"] - 1)):
            errors.append(f"the edited text left the viewport: {sample}")
    restored = state("middle edit removed")
    if (restored["caret"], restored["length"]) != (editing["caret"], editing["length"]):
        errors.append("editing in the middle failed to restore the original text and selection")
    keys(*["opt+right"] * 12)
    end = state("moved back to end")
    t.check(end["caret"] == end["length"], f"{name}: moved back to the end of the quote")
    for step in ("empty-quote", "left-quote"):
        keys("shift+return")
        sample = check_caret(step)
        if sample["caret"] != end["length"] + 1 or sample["length"] != sample["caret"]:
            errors.append(f"{step}: expected the selection on the empty last line")
        picture(step)
    keys("cmd+b", "text:Bold text", "cmd+b", "shift+return", "text:Closing paragraph")
    visible(state("mixed paragraphs"))
    styled = [json.loads(line) for line in app.ax("lines", query, backend=backends.OUTSIDE).stdout.splitlines()]
    if [(line["text"], line.get("quote", 0)) for line in styled] != [
        (prefix, 0), (quote, 1), ("Bold text", 0), ("Closing paragraph", 0)
    ] or not any("bold" in font.lower() for line in styled if line["text"] == "Bold text" for font in line.get("fonts", [])):
        errors.append("unexpected draft or formatting: " + str(styled))
    picture("mixed")
    keys("return")
    # Start fresh drafts and deliver each pair in one event-loop turn, including a literal marker without a space.
    preamble = "A long draft that wraps across many lines. " * 18
    for marker, ending in ((">", "\n>\n\n"), ("> ", "\n\n")):
        keys("text:" + preamble, "shift+return", "text:" + marker)
        keys("shift+return", "shift+return")
        empty = check_caret("two quick newlines after " + repr(marker))
        keys("text:x")
        typed = state("first letter after the blank line")
        if empty["caret"] != len(preamble + ending) or empty["length"] != empty["caret"] or typed["caret"] != empty["caret"] + 1:
            errors.append(f"unexpected selection after {marker!r}")
        visible(typed)
        keys("cmd+a", "backspace")
    (t.folder / (name + "-typing.json")).write_text(json.dumps(trace, indent=2))
    t.check(not errors, "; ".join(errors[:3]) or f"{name}: {len(trace)} measurements, including wrap/delete and double Shift-Return")
    return quote


@row("C98", "Typing and deleting soft wraps keeps room and thread drafts visible", unlocked=True)
def c98(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, arguments=DARK)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, "Composer review")
    app.resize(810, 640)
    root = bob.send_text(room, "Review this layout in a thread")
    quote = exercise(t, app, COMPOSER, "room-dark")
    sent = wait_sent(t, bob, alice.user_id, "m.room.message", "the formatted room message",
                     lambda e: quote in e["content"].get("body", ""))
    t.check("<blockquote>" in sent["content"].get("formatted_body", ""), "the room message kept its quoted paragraph")
    app.quit()
    app = t.launch(agent=False, arguments=[*LIGHT, "-AppleShowScrollBars", "Always"])
    app.resize(1240, 720)
    if not rows_b6.message_row(app, "Review this layout in a thread"):
        app.wait_for("Composer review in the sidebar", 30, role="AXCell", label="Composer review")
        app.select("role=AXCell;label=Composer review")
    rows_b6.reply_in_thread(t, app, "Review this layout in a thread")
    box = t.wait("the thread editor", lambda: rows_b6.thread_composer(app), 15)
    query = "role=AXTextArea;exact=" + (box.get("description") or box["title"])
    quote = exercise(t, app, query, "thread-light")
    reply = wait_sent(t, bob, alice.user_id, "m.room.message", "the formatted thread reply",
                      lambda e: quote in e["content"].get("body", "") and e["content"].get("m.relates_to", {}).get("event_id") == root)
    t.check("<blockquote>" in reply["content"].get("formatted_body", ""), "the thread reply kept its quoted paragraph")
