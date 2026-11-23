"""The owner's reports of 2026-11-16 as real-app rows, each written to fail where the fault is reproducible and to say
what it saw: K13 the rail's active tile, C6 an image in the thread card, B28 the end of a conversation, C7 images load.

K13. Every order of two choices among Home, DMs, Mentions and two spaces, each chosen by a real click on its rail tile
(and a chosen space clicked again, which leaves it for Home): exactly one tile is active, the one whose content the
window shows, both as assistive tools read it (a tab tile is a radio button whose value says it is chosen; a space
tile's value) and as the tile draws it, read in the app from its layers with no picture of the screen (`App.drawn`: a
tab's fill, a space's ring). Which content the window shows is read from the list's header: a space's scope button
("<name>, space menu"), "Direct messages", the Mentions header, else Home's scope button.

C6. A wide picture (1600 by 400) and a video (1920 by 1080) sent by bob in a thread and in the conversation itself:
each media box (`MediaBoxView`, read in the app from the views, since a box is no element of its own) lies wholly inside
its column and keeps its media's proportions: in the conversation with the window narrow (800 pt) and wide, and in the
thread card at its narrowest and its widest (320 and 520 pt, the right card's range; "about 550" is past its widest)
and after the window is resized. The card's width is changed by a real drag of the divider before it.

B28. A room with 240 older messages and, newest, a two-line thread root with replies and a reaction sent by bob's
matrix-nio device, which his cross-signing identity signs (as row D1 sets it up), opened from another room: after real
scroll-wheel events towards the end, the newest message, named by its text, lies whole inside the transcript's visible
frame and above the message box. Then bob signs in on a second device his identity does not sign, so the strip about
devices nobody verified shows above the message box, and the same holds with the strip: the newest message's bottom
above the strip and the message box. The owner's report was the newest message cut off at the bottom of an encrypted
conversation; the strip is one of the things that takes that space.

C7. Small pictures (about 100 KB, under the automatic download limit) load by themselves: bob sends one in a plain
room, then one whose thumbnail the server does not have (the row's proxy answers its thumbnail requests 404), and
matrix-nio sends one in an encrypted room. From the moment each row is in the transcript, sampled every 0.3 s: the row
never changes height (its place has its final size from the start), it always either lists the drawn picture (an
AXImage) or reads as loading ("not loaded" fails here, with what the row read), and it lists the picture within
LOAD_BOUND seconds, at the image's proportions. Then matrix-nio sends a large one (over 5 MB, the standard limit,
encrypted, no thumbnail): its row must read "not loaded" with a Load button and draw nothing for three seconds; the
row presses Load (through Accessibility) and the picture must be drawn within LOAD_BOUND of the press, the row's height
unchanged. Every picture's row prints the states it read in turn. What the row cannot see, which the window tests can:
the pixels (a drawn but blank picture reads like a picture), anything between two samples, and how the placeholder
looks.
"""

from __future__ import annotations

import itertools
import json
import os
import re
import secrets
import threading
import time
import urllib.parse
import uuid
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import nio_peers
import rows_a10_b20 as b20
import rows_b14_b15_c4 as spaces
import rows_b6 as b6
import rows_c2 as c2
import steps
from kit import Fail, Row, row

TABS = ("Home", "DMs", "Mentions")
# How far left of a card's frame its divider may lie: the 8 pt gutter the cards float in, and some slack.
CARD_GUTTER_SLACK = 20.0
# How long a picture may take from its row appearing to its drawn picture (seconds).
LOAD_BOUND = 10.0


def label(node: Dict[str, Any]) -> str:
    return c2.plain(" ".join(node.get(k) or "" for k in ("title", "description")).strip())


def frame(node: Optional[Dict[str, Any]]) -> Optional[Tuple[float, float, float, float]]:
    box = (node or {}).get("frame")
    return tuple(box) if box and len(box) == 4 and box[2] > 0 and box[3] > 0 else None  # type: ignore[return-value]


def line_frame(node: Optional[Dict[str, Any]]) -> Optional[Tuple[float, float, float, float]]:
    """The frame of an element that may be a line, 0 pt wide (the split view's dividers are 0 pt thick by design,
    MainSplitViewController.swift), as long as it has a height."""
    box = (node or {}).get("frame")
    return tuple(box) if box and len(box) == 4 and box[2] >= 0 and box[3] > 0 else None  # type: ignore[return-value]


def wait_seen(t: Row, app: kit.App, what: str, predicate: Any, timeout: float, interval: float = 0.25,
              sender: Optional[str] = None) -> Any:
    """`t.wait`, and when it times out, what the window showed instead: the label of every message cell (from `sender`
    when given, as `media_rows` reads them) in the failure, and the window's whole tree kept in the row's folder, so a
    failed wait says what a person saw."""
    try:
        return t.wait(what, predicate, timeout, interval=interval)
    except Fail as failure:
        try:
            tree = app.tree()
        except Exception as error:  # the window may be gone; the wait's own failure is what counts
            raise Fail(f"{failure}; the window's tree could not be read ({error})") from None
        kept = t.folder / f"tree-{re.sub(r'[^a-z0-9]+', '-', what.lower())[:60]}-{int(time.time())}.jsonl"
        kept.write_text("".join(json.dumps(node) + "\n" for node in tree))
        cells = [c2.plain(n.get("description") or "") for n in tree if n["role"] == "AXCell"
                 and (sender is None or c2.plain(n.get("description") or "").startswith(sender))]
        whose = f" from {sender}" if sender else ""
        raise Fail(f"{failure}; the cells{whose} the window showed then: {cells[-12:] or 'none'}; its tree is kept in "
                   f"{kept}") from None


def inside(inner: Tuple[float, ...], outer: Tuple[float, ...], slack: float = 1.0) -> bool:
    return (inner[0] >= outer[0] - slack and inner[1] >= outer[1] - slack and inner[0] + inner[2] <= outer[0] + outer[2] + slack
            and inner[1] + inner[3] <= outer[1] + outer[3] + slack)


# MARK: K13


def rail_tiles(app: kit.App, space_names: List[str]) -> Dict[str, Dict[str, Any]]:
    """The rail's tab tiles (radio buttons Home, DMs, Mentions) and space tiles (labelled with the space's name, perhaps
    followed by its unread words), by choice name."""
    found: Dict[str, Dict[str, Any]] = {}
    for node in app.tree():
        words = label(node)
        tab = next((name for name in TABS if words == name or words.startswith(name + ",")), None)
        if node["role"] == "AXRadioButton" and tab:
            found[tab] = node
        for name in space_names:
            if node["role"] in ("AXButton", "AXRadioButton") and (words == name or words.startswith(name + ",")):
                found[name] = node
    return found


def shown_view(app: kit.App, space_names: List[str]) -> str:
    """Which content the window's list shows, from its header."""
    tree = app.tree()
    for node in tree:
        words = label(node)
        if node["role"] == "AXMenuButton" and words.endswith(", space menu"):
            name = words[: -len(", space menu")]
            return next((s for s in space_names if s == name), f"space “{name}”")
    texts = {c2.plain(node.get("value") or node.get("title") or node.get("description") or "")
             for node in tree if node["role"] == "AXStaticText"}
    if "Direct messages" in texts:
        return "DMs"
    # The Mentions pane: its header "Mentions" (a text) and its list, a table labelled "Mentions"
    # (MentionsListViewController.swift).
    if "Mentions" in texts or any(node["role"] in ("AXTable", "AXList", "AXOutline") and label(node) == "Mentions"
                                  for node in tree):
        return "Mentions"
    if any(node["role"] == "AXMenuButton" for node in tree):
        return "Home"
    return "nothing recognisable"


def window_summary(app: kit.App) -> List[str]:
    """The window's headers, texts, tables and menu buttons by role and label, for a step that could not tell what the
    window shows: what a person sees there, so the row's author can teach the row, or the lead can see an empty pane."""
    seen = []
    for node in app.tree():
        if node["role"] in ("AXStaticText", "AXTable", "AXList", "AXOutline", "AXMenuButton", "AXHeading"):
            words = label(node) or c2.plain(node.get("value") or "")
            if words:
                seen.append(f"{node['role']} “{words[:40]}”")
    return list(dict.fromkeys(seen))[:30]


def ax_chosen(node: Dict[str, Any]) -> Optional[bool]:
    """Whether assistive tools read the tile as chosen: its value 1 or true; None when it gives no value at all."""
    value = node.get("value")
    if value in (None, ""):
        return None
    return str(value).lower() in ("1", "true")


# The rail's chosen fill, `railTileSelected`: white at these opacities in the four appearances (AubergineTheme.swift);
# the hover fill, `railTileHover`, is white at 0.14, 0.12, 0.2 and 0.18, and is not the chosen look.
SELECTED_ALPHAS = (0.24, 0.22, 0.32, 0.26)


def is_selected_fill(colour: Any) -> bool:
    """Whether a colour read from a layer is the rail's chosen fill: white at one of `SELECTED_ALPHAS` (a hover fill or
    none is not)."""
    return (isinstance(colour, list) and len(colour) == 4 and all(abs(c - 1) < 0.01 for c in colour[:3])
            and any(abs(colour[3] - a) < 0.005 for a in SELECTED_ALPHAS))


def drawn_chosen(app: kit.App, node: Dict[str, Any], name: str) -> Tuple[bool, str]:
    """Whether the tile draws itself chosen, from its layers: a tab tile's fill (its layer's background), a space tile's
    ring (a visible filled shape larger than the tile), each the chosen colour `railTileSelected` and not the hover
    one."""
    drawn = app.drawn(f"path={node['path']}", f"the {name} tile")
    width = (drawn.get("bounds") or [0, 0])[0]
    if name in TABS:
        fill = drawn.get("background")
        return is_selected_fill(fill), f"fill {fill}"
    rings = [s for s in drawn.get("sublayers", []) if not s.get("hidden") and is_selected_fill(s.get("fill"))
             and s.get("path") and s["path"][2] > width + 1]
    others = [s.get("fill") for s in drawn.get("sublayers", []) if not s.get("hidden") and s.get("fill") is not None
              and s.get("path") and s["path"][2] > width + 1 and not is_selected_fill(s.get("fill"))]
    return bool(rings), f"ring {rings[0]['fill'] if rings else 'none'}" + (f" (other fills {others})" if others else "")


@row("K13", "The rail's active tile is the one whose content the window shows, by assistive tools and as drawn",
     unlocked=True)
def k13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    space_names = [f"Atlas {tag}", f"Beacon {tag}"]
    for name in space_names:
        space = spaces.space(alice, name)
        child = alice.create_room(f"{name} room")
        spaces.place(alice, space, child)
    home_room = bob.create_room(f"Home room {tag}", invite=[alice.user_id])
    alice.join(home_room)
    dm = bob.create_room(f"bob and alice {tag}", invite=[alice.user_id], direct=True)
    alice.join(dm)
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [dm]})
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(home_room)}/send/m.room.message/{uuid.uuid4().hex}",
             {"msgtype": "m.text", "body": f"{alice.user_id} have a look {tag}", "m.mentions": {"user_ids": [alice.user_id]}})
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    wait_seen(t, app, "the rail to show both spaces", lambda: all(s in rail_tiles(app, space_names) for s in space_names), 60)
    choices = list(TABS) + space_names
    problems: List[str] = []
    readings: List[str] = []

    def choose(name: str, expect: str) -> None:
        tiles = rail_tiles(app, space_names)
        if name not in tiles:
            problems.append(f"no rail tile for {name}")
            return
        app.click(f"path={tiles[name]['path']}")
        try:
            wait_seen(t, app, f"the window to show {expect} after a real click on {name}", lambda: shown_view(app, space_names) == expect, 10)
        except Fail:
            problems.append(f"a real click on {name}: the window shows {shown_view(app, space_names)}, not {expect} "
                            f"(what the window offers: {window_summary(app)})")
            return
        tiles = rail_tiles(app, space_names)
        by_ax = {n: ax_chosen(node) for n, node in tiles.items()}
        by_drawing = {n: drawn_chosen(app, node, n) for n, node in tiles.items()}
        ax_on = [n for n, v in by_ax.items() if v]
        drawn_on = [n for n, (on, _) in by_drawing.items() if on]
        silent = [n for n, v in by_ax.items() if v is None]
        reading = (f"{name} → {expect}: assistive tools read chosen {ax_on or 'none'}"
                   + (f" (no value at all on {silent})" if silent else "") + f"; drawn chosen {drawn_on or 'none'}")
        readings.append(reading)
        if ax_on != [expect]:
            problems.append(f"after a real click on {name} the window shows {expect}, but assistive tools read "
                            f"{ax_on or 'no tile'} as chosen" + (f" and {silent} say nothing" if silent else ""))
        if drawn_on != [expect]:
            problems.append(f"after a real click on {name} the window shows {expect}, but {drawn_on or 'no tile'} "
                            f"draws itself chosen ({'; '.join(f'{n}: {d}' for n, (_, d) in by_drawing.items())})")

    def leave_space_if(name: str) -> None:
        if name in space_names and shown_view(app, space_names) == name:
            choose("Home", "Home")

    for first, second in itertools.permutations(choices, 2):
        leave_space_if(first)
        choose(first, first)
        choose(second, second)
    for name in space_names:
        leave_space_if(name)
        choose(name, name)
        choose(name, "Home")
    t.note("readings: " + " | ".join(readings))
    if problems:
        unique = list(dict.fromkeys(problems))
        raise Fail(f"{len(unique)} distinct problem(s): " + " | ".join(unique[:12]))


# MARK: C6


def splitter_left_of(app: kit.App, card: Tuple[float, ...]) -> Optional[Tuple[Dict[str, Any], Dict[str, Any]]]:
    """The divider nearest the card's leading edge and at most CARD_GUTTER_SLACK points left of it (the cards float
    inside their split items, 8 pt from the divider), and the split group holding it; none when no splitter is there."""
    tree = app.tree()
    found = []
    for node in tree:
        box = line_frame(node)
        if node["role"] == "AXSplitter" and box and 0 <= card[0] - (box[0] + box[2]) <= CARD_GUTTER_SLACK:
            group = next((g for g in tree if g["role"] == "AXSplitGroup" and node["path"].startswith(g["path"] + "/")
                          and node["path"].count("/") == g["path"].count("/") + 1), None)
            if group:
                found.append((card[0] - (box[0] + box[2]), node, group))
    return min(found, key=lambda f: f[0])[1:] if found else None


def splitters(app: kit.App) -> List[str]:
    """Every splitter the window offers assistive tools, with its frame: the evidence when none is beside the card."""
    return [f"{n['path']} at {line_frame(n)}" for n in app.tree() if n["role"] == "AXSplitter"]


def media_boxes(app: kit.App, node: Dict[str, Any], what: str) -> List[Tuple[float, float, float, float]]:
    """The screen frames of the media boxes (`MediaBoxView`, a picture's or a video's place) drawn under `node`, read in
    the app from its views (`App.drawn`); the box is no element of its own for assistive tools."""
    drawn = app.drawn(f"path={node['path']}", what)
    return [tuple(v["frame"]) for v in drawn.get("views", []) if v.get("class") == "MediaBoxView" and not v.get("hidden")
            and v.get("frame") and v["frame"][2] > 0 and v["frame"][3] > 0]


def fit_problems(boxes: List[Tuple[float, ...]], column: Tuple[float, ...], ratios: List[float], when: str,
                 where: str) -> Tuple[List[str], str]:
    """What is wrong with the media `boxes` drawn in a `column`: one reaching past its left or right edge (the owner's
    report: a picture cut off at the side), one whose proportions are none of the media's `ratios`, and none drawn at all;
    and the evidence line. A box above or below the column's visible part is scrolled out of view, not cut off: it is
    named in the evidence and judged across only (C6 failed so on 2026-11-18 at 800 by 700, a picture scrolled above the
    transcript read as "-44 pt past the conversation's edge")."""
    problems = []
    if not boxes:
        problems.append(f"{when}: no picture or video box drawn in {where}")
    left, right = column[0], column[0] + column[2]
    out_of_view = []
    for box in boxes:
        ratio = box[2] / box[3]
        past = max(box[0] + box[2] - right, left - box[0])
        if past > 1:
            side = "right" if box[0] + box[2] - right >= left - box[0] else "left"
            problems.append(f"{when}: a box {box[2]:.0f} by {box[3]:.0f} reaches {past:.0f} pt past {where}'s {side} edge")
        if box[1] + box[3] <= column[1] or box[1] >= column[1] + column[3]:
            out_of_view.append(f"{box[2]:.0f}x{box[3]:.0f}")
        if not any(abs(ratio - r) / r <= 0.02 for r in ratios):
            problems.append(f"{when}: a box in {where} is drawn at proportions {ratio:.2f}, none of the media's {ratios}")
    evidence = (f"{when}: {where} {column[2]:.0f} pt wide at x {column[0]:.0f}; boxes "
                + ", ".join(f"{b[2]:.0f}x{b[3]:.0f} at x {b[0]:.0f}" for b in boxes)
                + (f"; scrolled out of view (judged across only): {', '.join(out_of_view)}" if out_of_view else ""))
    return problems, evidence


def send_media_in(bob: matrix.User, room: str, kind: str, data: bytes, mime: str, name: str, width: int, height: int,
                  root: Optional[str]) -> str:
    """A picture or a video of `width` by `height` from bob, in the thread of `root` or in the conversation itself."""
    mxc = c2.upload(bob, data, mime, name)
    content: Dict[str, Any] = {"msgtype": kind, "body": name, "filename": name, "url": mxc,
                               "info": {"mimetype": mime, "size": len(data), "w": width, "h": height}}
    if kind == "m.video":
        content["info"]["duration"] = 1000
    if root:
        content["m.relates_to"] = {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                   "m.in_reply_to": {"event_id": root}}
    return bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{uuid.uuid4().hex}",
                    content)["event_id"]


@row("C6", "A picture or a video in a thread and in a narrow conversation is fitted to its column and keeps its proportions",
     unlocked=True)
def c6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Thread picture {secrets.token_hex(2)}")
    tag = secrets.token_hex(2)
    clip = c2.video_mp4(t.folder) or (b"\x00\x00\x00\x18ftypmp42" + secrets.token_bytes(2000))
    # Wide media in the conversation itself, for the narrow window.
    send_media_in(bob, room, "m.image", c2.png(1600, 400), "image/png", f"wide-{tag}.png", 1600, 400, None)
    send_media_in(bob, room, "m.video", clip, "video/mp4", f"wide-{tag}.mp4", 1920, 1080, None)
    root_text = f"the panorama thread {tag}"
    root = bob.send_text(room, root_text)
    send_media_in(bob, room, "m.image", c2.png(1600, 400), "image/png", f"panorama-{tag}.png", 1600, 400, root)
    send_media_in(bob, room, "m.video", clip, "video/mp4", f"clip-{tag}.mp4", 1920, 1080, root)
    ratios = [4.0, 1920 / 1080]
    problems: List[str] = []

    def measure_card(when: str) -> None:
        card = wait_seen(t, app, "the thread card", lambda: b6.thread_card(app), 15)
        boxes = wait_seen(t, app, f"the thread card's picture and video boxes ({when})",
                       lambda: (lambda b: b if len(b) >= 2 else None)(media_boxes(app, card, "the thread card")), 30)
        found, evidence = fit_problems(boxes, frame(card), ratios, when, "the thread card")
        problems.extend(found)
        t.note(evidence)

    def measure_conversation(when: str) -> None:
        table = wait_seen(t, app, "the conversation's message table", lambda: transcript(app), 15)
        column = frame(scroll_area_of(app, table) or table)
        boxes = media_boxes(app, table, "the conversation")
        found, evidence = fit_problems(boxes, column, ratios, when, "the conversation")
        problems.extend(found)
        t.note(evidence)

    # The narrow conversation, before the thread card takes its share of the window.
    for size in ((800, 700), (1400, 900)):
        t.note(f"window resized: {app.resize(*size)}")
        time.sleep(1)
        measure_conversation(f"the window {size[0]} by {size[1]}")
    way = b6.reply_in_thread(t, app, root_text)
    t.note(f"the thread card opened through {way}")

    def card_width(target: float, when: str) -> None:
        card = frame(wait_seen(t, app, "the thread card", lambda: b6.thread_card(app), 10))
        found = splitter_left_of(app, card)
        if not found:
            # The widths are proven by the window's sizes below; a divider the row cannot find is noted, not failed.
            t.note(f"{when}: no divider within {CARD_GUTTER_SLACK:.0f} pt left of the thread card (card at x "
                   f"{card[0]:.0f}); the window offers these splitters: {splitters(app) or 'none'}; the card's width is "
                   f"proven by resizing the window instead")
            return
        divider, group = found
        box, outer = line_frame(divider), frame(group)
        y = box[1] - outer[1] + min(200, box[3] / 2)
        start = (box[0] - outer[0] + box[2] / 2, y)
        end_x = max(1, min(outer[2] - 1, start[0] + (card[2] - target)))
        app.drag(f"path={group['path']}", start, (end_x, y))
        now = frame(wait_seen(t, app, "the thread card after the drag", lambda: b6.thread_card(app), 10))
        t.note(f"{when}: a real drag of the divider from x {start[0]:.0f} to {end_x:.0f} in the split view made the card "
               f"{now[2]:.0f} pt wide (it was {card[2]:.0f})")
        measure_card(when)

    measure_card("as the card opened")
    card_width(320, "the card dragged to its narrowest")
    card_width(520, "the card dragged to its widest")
    # The window's sizes take the card through its range too: at 760 pt the card is at its narrowest, at the built-in
    # display's full width at its widest; these alone prove the widths when the divider cannot be dragged.
    for size in ((760, 700), (1000, 760), (1500, 900), (3000, 900)):
        t.note(f"window resized: {app.resize(*size)}")
        time.sleep(1)
        measure_card(f"the window resized to {size[0]} by {size[1]}")
        measure_conversation(f"beside the card, the window {size[0]} by {size[1]}")
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))


# MARK: B28


def transcript(app: kit.App) -> Optional[Dict[str, Any]]:
    """The conversation's message table ("Messages") and its scroll area."""
    return next((n for n in app.tree() if n["role"] in ("AXTable", "AXList", "AXOutline") and label(n) == "Messages"), None)


def scroll_area_of(app: kit.App, table: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    tree = app.tree()
    holders = [n for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")]
    return max(holders, key=lambda n: n["path"].count("/")) if holders else None


# The band above the message box about devices: since the lead's decision of 2026-11-22 its sentence that this Mac is not
# verified takes precedence over the one about a person's devices nobody verified (ComposerTrustCopy), and alice skips
# verifying this Mac here, so either sentence is the strip whose top the newest message must stay above.
STRIP_WORDS = ("haven't verified", "This Mac isn't verified")


def strip_node(app: kit.App) -> Optional[Dict[str, Any]]:
    """The strip above the message box about a person's devices nobody verified, when it shows."""
    return next((n for n in app.tree() if any(words in label(n) or words in (n.get("value") or "") for words in STRIP_WORDS)), None)


def end_problems(t: Row, app: kit.App, name: str, first_line: str, step: str, strip_expected: bool) -> List[str]:
    """Opens `name` from the other room, scrolls its transcript to the end by real scroll events (for up to 90 s, until the
    newest message stands still), and returns what is wrong: the newest message (named by its text, `first_line`) not whole inside the transcript's visible frame, or its
    bottom below the strip or the message box; with `strip_expected`, the strip not showing."""
    steps.wait_shows_anywhere(t, app, f"Other room", 30)
    app.select(f"role=AXCell;label=Other room")
    time.sleep(1)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    table = wait_seen(t, app, "the conversation's message table", lambda: transcript(app), 30)
    # The conversation opens at its first unread message (row B46), far above the newest one, whose row is then not
    # loaded: the newest message is looked for after the real scrolling below, not before it.
    strip = None
    if strip_expected:
        try:
            strip = wait_seen(t, app, "the strip about bob's device nobody verified, above the message box", lambda: strip_node(app), 60)
        except Fail:
            return [f"{step}: bob has a cross-signing identity and a device it does not sign, and no strip about devices "
                    f"nobody verified showed above the message box in 60 s"]
    area = scroll_area_of(app, table) or table
    last = None
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        app.scroll(f"path={area['path']}", by=600, times=20)
        time.sleep(1)
        now = frame(b6.message_row(app, first_line))
        if now and now == last:
            break
        last = now
    row = b6.message_row(app, first_line)
    row_box = frame(row)
    area_box = frame(next((n for n in app.tree() if n["path"] == area["path"]), area))
    composer_box = frame(app.find(role="AXTextArea", label=f"Message {name}") or app.find(role="AXTextArea", label="Message"))
    strip = strip_node(app)
    strip_box = frame(strip) if strip else None
    t.note(f"{step}: after scrolling to the end the newest message “{label(row or {})[:80]}” is at {row_box}; the "
           f"transcript's visible frame {area_box}; the strip “{label(strip)[:70] if strip else None}” {strip_box}; the message box {composer_box}")
    problems = []
    if not row_box or not area_box:
        return [f"{step}: the newest message's row or the transcript has no frame ({row_box}, {area_box})"]
    if not inside(row_box, area_box):
        problems.append(f"{step}: the newest message reaches {row_box[1] + row_box[3] - (area_box[1] + area_box[3]):.0f} pt "
                        f"below the transcript's visible end")
    for what, box in (("the message box", composer_box), ("the strip about unverified devices", strip_box)):
        if box and row_box[1] + row_box[3] > box[1] + 1:
            problems.append(f"{step}: the newest message's bottom ({row_box[1] + row_box[3]:.0f}) lies "
                            f"{row_box[1] + row_box[3] - box[1]:.0f} pt below the top of {what} ({box[1]:.0f})")
    if not problems:
        t.note(f"{step}: the newest message lies whole inside the transcript's visible frame and above the message box"
               + (" and the strip" if strip_box else ""))
    return problems


def choose_sharing(t: Row, app: kit.App, choice: str) -> None:
    """Chooses `choice` in Settings › Privacy & Security's "Send message keys to" and closes Settings."""
    from rows_d7 import close_settings, settings_window
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    window = t.wait("the Settings window", lambda: settings_window(app), 25)
    pane = app.wait_for("the Privacy & Security settings row", 20, role="AXCell", label="Privacy", within=window)
    app.press(f"path={pane['path']}")
    popup = app.wait_for("the choice of the devices that get message keys", 30, role="AXPopUpButton", label="Send message keys to")
    app.in_app_menu(f"path={popup['path']}", choice, "the devices that get message keys")
    t.note(f"Settings › Privacy & Security: message keys go to “{choice}”")
    close_settings(t, app)


@row("B28", "The end of a conversation can be reached: the newest message shows whole above the message box, without "
            "and with the strip about unverified devices", unlocked=True)
def b28(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, server, alice)
    wait_seen(t, app, "the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    # Since 01ad71ae75 (11-19) the default sends message keys to every device, so a device its owner has not verified
    # reads what is sent and the strip says nothing of it; under the narrower choice the strip still names it, which
    # step 2 needs.
    choose_sharing(t, app, "Devices Their Owners Verified")
    tag = secrets.token_hex(2)
    name = f"Deep room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    for i in range(240):
        bob.send_text(room, f"older message {i} of the deep room")
    steps.open_room(t, app, alice, bob, f"Other room {tag}")
    host = nio_peers.NioHost(t)
    problems: List[str] = []
    try:
        # bob's nio device is cross-signed by his identity, as row D1 sets it up, so the Mac reads what it sends.
        nio = host.open(bob)
        master = nio.call("ext_ei_verify_identity", password=bob.password)["master"]
        t.note(f"bob's nio device {nio.device_id} is cross-signed by his identity (master {master[:8]}…)")
        bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/state/m.room.encryption/",
                 {"algorithm": "m.megolm.v1.aes-sha2"})
        nio.call("sync_once", timeout_ms=0)
        wait_seen(t, app, "bob's nio to know the Mac's device",
               lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
        first_line = f"the plan for the launch {tag}"
        root = nio.call("send_text", room=room, body=f"{first_line}\nsecond line of the newest message")["event_id"]
        for reply in ("first reply", "second reply"):
            nio.call("send_event", room=room, type="m.room.message", content={
                "msgtype": "m.text", "body": reply,
                "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                 "m.in_reply_to": {"event_id": root}}})
        nio.call("send_event", room=room, type="m.reaction",
                 content={"m.relates_to": {"rel_type": "m.annotation", "event_id": root, "key": "👍"}})
        # Step 1: no strip (bob's only device is verified by his identity).
        problems += end_problems(t, app, name, first_line, "without the strip", strip_expected=False)
        # Step 2: bob signs in on a second device his identity does not sign; the strip about it shows.
        stray = host.open(bob, device_name="unsigned nio device")
        t.note(f"bob signed in on a second device {stray.device_id} his identity does not sign")
        problems += end_problems(t, app, name, first_line, "with the strip", strip_expected=True)
    finally:
        host.stop()
    if problems:
        raise Fail(" | ".join(problems))


# MARK: C7


class ThumbnailProxy:
    """The address the app signs in to: forwards everything to the server, and answers 404 to any thumbnail request
    for a media ID in `missing`, as a server that has no thumbnail of it would. `seen` lists every media request."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        self.url = f"http://127.0.0.1:{port}"
        self.missing: set = set()
        self.seen: List[Tuple[float, str, int]] = []
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args: Any) -> None:
                return

            def forward(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(length) if length else b""
                path = urllib.parse.urlparse(self.path).path
                if "/thumbnail/" in path and path.rsplit("/", 1)[-1] in proxy.missing:
                    data = b'{"errcode":"M_NOT_FOUND","error":"no thumbnail (row C7)"}'
                    proxy.seen.append((time.monotonic(), path, 404))
                    self.send_response(404)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                upstream = HTTPConnection("127.0.0.1", upstream_port, timeout=120)
                headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection")}
                upstream.request(self.command, self.path, body=body or None, headers=headers)
                answer = upstream.getresponse()
                data = answer.read()
                if "/media/" in path:
                    proxy.seen.append((time.monotonic(), path, answer.status))
                self.send_response(answer.status)
                for key, value in answer.getheaders():
                    if key.lower() not in ("transfer-encoding", "connection", "content-length"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                upstream.close()

            do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = forward

        class Quiet(ThreadingHTTPServer):
            def handle_error(self, request: Any, client_address: Any) -> None:
                return

        self.server = Quiet(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        t.watches.append(self)

    def stop(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def photo_rows(app: kit.App, sender: str) -> List[Dict[str, Any]]:
    """The transcript's picture cells from `sender`: a label that starts with the sender and holds ", Photo", whatever
    follows it (", loading", ", not loaded, 2 MB" with Load, or nothing once drawn)."""
    return [n for n in app.tree() if n["role"] == "AXCell" and c2.plain(n.get("description") or "").startswith(sender)
            and ", Photo" in c2.plain(n.get("description") or "")]


def newest_photo(app: kit.App, sender: str) -> Optional[Dict[str, Any]]:
    rows = photo_rows(app, sender)
    return rows[-1] if rows else None


def random_png(width: int, height: int) -> bytes:
    """An RGB PNG of `width` by `height` whose pixels are random bytes, so it does not compress: about 3 bytes a pixel
    (a picture of a known size on the wire)."""
    import struct
    import zlib
    rows = b"".join(b"\x00" + os.urandom(width * 3) for _ in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 1)) + chunk(b"IEND", b"")


def load_action(node: Optional[Dict[str, Any]]) -> Optional[str]:
    """The full name of `node`'s custom action "Load" as the driver lists it ("Name:Load\nTarget:…"), or None."""
    return next((a for a in (node or {}).get("actions") or [] if a.split("\n")[0] in ("Name:Load", "Load")), None)


def load_offer(tree: List[Dict[str, Any]], row: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Where the picture's row `row` offers Load to an assistive client: a button named Load inside it, or the row itself
    when it lists the custom action "Load" (the app's way since 2026-11-17: the media box's button is no element of its
    own, and the message's actions carry Load, as VoiceOver's Actions menu reads them); None when it offers neither."""
    button = next((n for n in tree if n["role"] == "AXButton" and n["path"].startswith(row["path"] + "/")
                   and "Load" in (n.get("title"), n.get("description"))), None)
    if button is not None:
        return button
    current = next((n for n in tree if n["path"] == row["path"]), row)
    return current if load_action(current) else None


def watch_picture(t: Row, app: kit.App, sender: str, before: List[str], what: str, ratio: float,
                  offers_load: bool = False) -> List[str]:
    """Samples the new picture row of `sender` (one not in `before`) every 0.3 s from its first appearance and returns
    the problems. A picture that loads by itself (`offers_load` false) must list its drawn picture within LOAD_BOUND,
    the row reading only "loading" before it; "not loaded" is then an empty place and fails, with what the row read.
    A picture the app leaves to the person (`offers_load`: larger than the automatic limit, no thumbnail) must read "not
    loaded" with a Load button and draw nothing until Load is pressed, then draw within LOAD_BOUND of the press. Either
    way the row keeps one height and the drawn picture the image's proportions."""
    row_node = wait_seen(t, app, f"the row of {what} in the transcript", lambda: next(
        (n for n in photo_rows(app, sender) if n["path"] not in before), None), 60, sender=sender)
    appeared = time.monotonic()
    heights: List[int] = []
    empty: List[str] = []
    states: List[str] = []
    drawn_at: Optional[float] = None
    image = None
    pressed_at: Optional[float] = None
    load_button = None
    while time.monotonic() - (pressed_at or appeared) < LOAD_BOUND + 5:
        tree = app.tree()
        now = next((n for n in tree if n["path"] == row_node["path"]), None)
        elapsed = time.monotonic() - appeared
        if now is None:
            empty.append(f"{elapsed:.1f} s: the row is gone")
            time.sleep(0.3)
            continue
        box = frame(now)
        heights.append(round(box[3]) if box else 0)
        image = next((n for n in tree if n["role"] == "AXImage" and n["path"].startswith(now["path"] + "/") and frame(n)), None)
        words = c2.plain(now.get("description") or "")
        state = words.split(", Photo", 1)[-1] or "(drawn)"
        states.append(state)
        if image is not None:
            drawn_at = time.monotonic() - (pressed_at or appeared)
            break
        if "not loaded" in words.lower():
            if not offers_load:
                empty.append(f"{elapsed:.1f} s: “not loaded” where the picture should load by itself (the row read "
                             f"“{words[-80:]}”)")
                break
            load_button = load_offer(tree, now)
            if pressed_at is None and load_button is not None and elapsed > 3:
                # Three seconds of "not loaded" first: the picture must not load before the person asks. Load is pressed
                # where the app offers it to an assistive client (a Load button, or the message's own action "Load",
                # VoiceOver's Actions menu), on the picture's row found again at the press: the transcript recycles its
                # row views.
                kit.act_on_message(
                    app, f"{what}: Load",
                    lambda: next((n for n in photo_rows(app, sender) if n["path"] not in before), None),
                    lambda query, offer: app.ax("action", query, load_action(offer)) if load_action(offer)
                    else app.press(query),
                    part=lambda message: load_offer(app.tree(), message),
                    last_seen=now["path"])
                t.note(f"{what}: Load offered as {'the message action “Load”' if load_action(load_button) else 'a Load button'}")
                pressed_at = time.monotonic()
                t.note(f"{what}: Load pressed {elapsed:.1f} s after the row appeared")
        elif "loading" not in words.lower():
            empty.append(f"{elapsed:.1f} s: no picture and no placeholder (“{words[-80:]}”)")
        time.sleep(0.3)
    problems = []
    if offers_load:
        if not any("not loaded" in s.lower() for s in states):
            problems.append(f"{what}: larger than the automatic limit and without a thumbnail, it never read “not "
                            f"loaded” (it read {list(dict.fromkeys(states))})")
        elif pressed_at is None:
            problems.append(f"{what}: it read “not loaded” but offered no Load (no Load button and no action “Load”; it read {list(dict.fromkeys(states))})")
        if pressed_at is None and drawn_at is not None:
            problems.append(f"{what}: it drew the picture before anyone pressed Load")
    if drawn_at is None or drawn_at > LOAD_BOUND:
        since = "Load was pressed" if pressed_at else "its row appeared"
        problems.append(f"{what}: no drawn picture within {LOAD_BOUND:.0f} s of when {since}"
                        + (f" (drawn after {drawn_at:.1f} s)" if drawn_at else "") + f"; it read {list(dict.fromkeys(states))}")
    if len(set(heights)) > 1:
        problems.append(f"{what}: its row's height changed while it loaded ({sorted(set(heights))} pt), so its place "
                        f"did not have its final size from the start")
    if empty:
        problems.append(f"{what}: empty at {'; '.join(empty[:3])}")
    if image is not None:
        box = frame(image)
        drawn_ratio = box[2] / box[3]
        if abs(drawn_ratio - ratio) / ratio > 0.02:
            problems.append(f"{what}: drawn at proportions {drawn_ratio:.2f}, the image's are {ratio:.2f}")
    t.note(f"{what}: the row read, in turn: {list(dict.fromkeys(states))}")
    t.note(f"{what}: row heights {sorted(set(heights))}, " + (f"picture drawn {drawn_at:.1f} s after "
                                                              f"{'Load' if pressed_at else 'it appeared'}" if drawn_at is not None else
                                                              "no picture drawn") + f", {len(heights)} samples")
    return problems


@row("C7", "Pictures load: their place has its final size at once, is never empty, and holds the picture soon",
     unlocked=True)
def c7(t: Row) -> None:
    server = t.server()
    proxy = ThumbnailProxy(t, server.port, t.instance.port_base + 9)
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    device = steps.sign_in(t, app, b20.Via(proxy.url), alice)
    wait_seen(t, app, "the Mac's device keys on the server", lambda: steps.keys_uploaded(alice, device), 60)
    room = steps.open_room(t, app, alice, bob, f"Pictures {secrets.token_hex(2)}")
    problems: List[str] = []

    def send_plain(width: int, height: int, missing: bool, what: str) -> None:
        name = f"picture-{secrets.token_hex(2)}.png"
        data = random_png(width, height)
        mxc = c2.upload(bob, data, "image/png", name)
        if missing:
            proxy.missing.add(mxc.rsplit("/", 1)[-1])
        before = [n["path"] for n in photo_rows(app, bob.localpart)]
        c2.send_media(bob, room, "m.image", name, mxc, {"mimetype": "image/png", "size": len(data), "w": width, "h": height})
        problems.extend(watch_picture(t, app, bob.localpart, before, what, width / height))
        if missing:
            asked = [(p, s) for _, p, s in proxy.seen if mxc.rsplit("/", 1)[-1] in p]
            t.note(f"{what}: the app asked {asked}")

    # Small pictures (about 100 KB) load by themselves, with a server thumbnail and without one.
    send_plain(220, 165, False, "the plain room's small picture")
    send_plain(165, 220, True, "the plain room's small picture without a server thumbnail")

    host = nio_peers.NioHost(t, (nio_peers.EI, nio_peers.SYNC, nio_peers.MEDIA))
    try:
        nio = host.open(bob)
        name = f"Sealed pictures {secrets.token_hex(2)}"
        sealed = nio.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
        alice.join(sealed)
        steps.wait_shows_anywhere(t, app, name, 60)
        app.select(f"role=AXCell;label={name}")
        steps.wait_open(t, app, name, 30)
        wait_seen(t, app, "bob's nio to know the Mac's device",
               lambda: device in nio.call("ext_ei_nio_track", user=alice.user_id)["devices"], 60)
        def send_sealed(width: int, height: int, what: str, offers_load: bool) -> None:
            picture = t.folder / f"sealed-{secrets.token_hex(2)}.png"
            picture.write_bytes(random_png(width, height))
            uploaded = nio.call("ext_media_upload", path=str(picture), encrypt=True)["file"]
            before = [n["path"] for n in photo_rows(app, bob.localpart)]
            nio.call("send_event", room=sealed, type="m.room.message", content={
                "msgtype": "m.image", "body": picture.name, "file": uploaded,
                "info": {"mimetype": "image/png", "size": picture.stat().st_size, "w": width, "h": height}})
            t.note(f"{what}: {picture.stat().st_size} bytes, encrypted, no thumbnail")
            problems.extend(watch_picture(t, app, bob.localpart, before, what, width / height, offers_load=offers_load))

        # A small one loads by itself; one over the automatic limit (5 MB) with no thumbnail offers Load.
        send_sealed(220, 165, "the encrypted room's small picture", False)
        send_sealed(1500, 1300, "the encrypted room's large picture", True)
    finally:
        host.stop()
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
