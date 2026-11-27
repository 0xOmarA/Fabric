"""K27: one hover bar for every message (the owner's report of 2026-11-24: "Some messages get the correct hover thing.
Others get a smaller one, like a very, very, very small one to the left with just the three dots").

The row seeds a room with twenty-three messages from alice, bob and carol in three runs of one sender, long sentences that reach
under the bar's place, a reply, an edited message and one with a reaction. It signs alice in, makes the window 760 wide and as tall as the built-in display allows, marks the conversation read (no unread banner over the top messages), brings the
copy forward (its hover bar answers the pointer only in the key window), and rests the pointer, with mouse-moved events
the real pointer (the copy is in front; the window under the point is checked to be the copy's first) on each of the
twenty messages nearest the end in turn. For each it reads the bar
through Accessibility: the names of its cells in order and their frames. It fails when two messages differ in their
cells, in the bar's width or in its trailing edge, when a message shows no bar, or when the bar is not the whole set
(three emoji, Add Reaction, Reply in Thread, Forward…, Reply, More Actions). The front is given back at the end.
Without --may-come-forward (only the lead's runs) the row is not run and says so.

    scripts/acceptance.sh --only K27 --instance <n> --may-come-forward
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import notify
import rows_b30 as b30
import steps
from kit import Fail, Row, row

ROOM = "Bar room"
LONG = "the agenda for the spacing review covers the header, the sidebar rows, the composer and every card in the window"
TAIL = ("Add Reaction", "Reply in Thread", "Forward…", "Reply", "More Actions")
Frame = Tuple[float, float, float, float]


def frame_of(node: Dict[str, Any]) -> Frame:
    x, y, w, h = node["frame"]
    return float(x), float(y), float(w), float(h)


def hover_state(app: Any) -> str:
    """The transcript's hover as the app holds it (`TranscriptHoverProbe`, read in-app): the hovered row, the pointer's
    place, a waiting linger, a menu's row and whether the bar shows; why not, when it cannot be read."""
    try:
        probes = [entry for entry in b30.record_now(app) if entry.get("kind") == "hover"]
    except Fail as failure:
        return f"not read: {str(failure)[:80]}"
    return "; ".join(str(part.get("name")) for probe in probes for part in probe.get("parts", [])) or "no probe"


def bar_cells(tree: List[Dict[str, Any]], near: Frame) -> List[Dict[str, Any]]:
    """The bar's cells over the row at `near`: the buttons inside the bar (the toolbar lying from 60 pt above the row's
    top to its bottom), left to right; a message's own reaction pills and their Add Reaction lie outside it."""
    bars = [n for n in tree if n["role"] == "AXToolbar" and n.get("frame") and frame_of(n)[2] > 0
            and near[1] - 60 <= frame_of(n)[1] <= near[1] + near[3]]
    if not bars:
        return []
    bar = frame_of(bars[0])
    cells = [n for n in tree if n["role"] == "AXButton" and n.get("frame") and frame_of(n)[2] > 0
             and bar[0] - 0.5 <= frame_of(n)[0] and frame_of(n)[0] + frame_of(n)[2] <= bar[0] + bar[2] + 0.5
             and bar[1] - 0.5 <= frame_of(n)[1] and frame_of(n)[1] + frame_of(n)[3] <= bar[1] + bar[3] + 0.5]
    return sorted(cells, key=lambda n: frame_of(n)[0])


@row("K27", "Every message shows the same hover bar, whole, at the same edge", unlocked=True)
def k27(t: Row) -> None:
    server = t.server()
    alice, bob, carol = server.register("alice"), server.register("bob"), server.register("carol")
    room = alice.create_room(ROOM, invite=[bob.user_id, carol.user_id])
    bob.join(room)
    carol.join(room)
    # Three runs of one sender (first messages and continuations), so the twenty newest fit one tall window.
    senders = [alice] * 7 + [bob] * 8 + [carol] * 8
    events: List[str] = []
    for index, person in enumerate(senders):
        body = f"bar message {index + 1:02d}: " + (LONG if index in (15, 19) else "short")
        if index == 9:
            answer = person.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/k27-reply", {
                "msgtype": "m.text", "body": body, "m.relates_to": {"m.in_reply_to": {"event_id": events[8]}}})
            events.append(str(answer.get("event_id", "")))
        else:
            events.append(person.send_text(room, body))
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/k27-edit", {
        "msgtype": "m.text", "body": "* edited", "m.new_content": {"msgtype": "m.text", "body": "bar message 13: edited"},
        "m.relates_to": {"rel_type": "m.replace", "event_id": events[12]}})
    carol.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.reaction/k27-react", {
        "m.relates_to": {"rel_type": "m.annotation", "event_id": events[15], "key": "👍"}})
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, ROOM, 60)
    app.select(f"role=AXCell;label={ROOM}")
    steps.wait_open(t, app, ROOM, 30)
    steps.wait_transcript_shows(t, app, ROOM, "bar message 23", 30)
    # As tall as the built-in display allows, so the twenty messages show with no scrolling, and the conversation read,
    # so no unread banner lies over the top messages (rows under the banner show no bar).
    t.note(app.resize(760, 1200))
    time.sleep(1.2)
    try:
        front = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        raise kit.Skip(f"the pointer over each message (the hover bar answers it only in the key window): {refusal}") from None
    seen: List[Tuple[str, List[str], Frame]] = []
    problems: List[str] = []
    read = next((n for n in app.tree() if n["role"] == "AXButton" and kit.name_of(n) == "Mark as Read" and n.get("frame")), None)
    if read is not None:
        # V2N-23: the pointer on Mark as Read, then on a message lower down, then on its row in the list pane: the bar follows the
        # pointer to that message within half a second, and is gone half a second after it leaves the messages (a
        # verifier saw it stay 2.5 s on the row under the banner).
        try:
            app.hover(f"path={read['path']}", real_pointer=True)  # not a message: the unread banner's button
            time.sleep(0.6)
            under = [kit.name_of(n)[:40] for n in app.tree() if n["role"] == "AXToolbar" and n.get("frame") and frame_of(n)[2] > 0]
            t.note(f"with the pointer on Mark as Read the window shows hover bars: {under or 'none'}")
            def lower() -> Optional[Dict[str, Any]]:
                cells = [n for n in app.tree() if n["role"] == "AXCell" and "bar message 21" in (n.get("description") or "") and n.get("frame")]
                return max(cells, key=lambda n: frame_of(n)[0]) if cells else None
            # Found again before each try: a tooltip window that comes or goes renumbers the windows (as K23's moves).
            for attempt in range(3):
                try:
                    kit.act_on_message(app, "rest the pointer on message 21", lower, lambda query, _: app.hover(query, real_pointer=True))
                    break
                except Fail as failure:
                    if "no element matches" not in str(failure) or attempt == 2:
                        raise
                    time.sleep(0.4)
            time.sleep(0.5)
            target = lower()
            followed = bool(target and bar_cells(app.tree(), frame_of(target)))
            # Away to the conversation's own row in the list pane, the cell furthest left naming it: a place away from
            # every message that is always found (the message box's element is not always in the tree, 1127-140027-ce7d).
            rows = [n for n in app.tree() if n["role"] == "AXCell" and ROOM in kit.name_of(n) and n.get("frame")]
            field = min(rows, key=lambda n: frame_of(n)[0]) if rows else None
            if field is None:
                raise kit.SetupError("the conversation's row in the list pane is not in the tree")
            moves = (app.received_clicks() or {}).get("moved")
            app.hover(f"path={field['path']}", real_pointer=True)  # not a message: the list pane's row
            time.sleep(0.5)
            counts = app.received_clicks() or {}
            # Whether the move reached the app (`SuiteClicks`: the moves it took off its queue and where the cursor was at
            # the last), against where the driver sent it: the row's middle, in screen points from the bottom.
            state = hover_state(app)
            height = next((int(part.split()[1]) for part in state.split("; ") if part.startswith("screen-height ")), 0)
            t.note(f"the moves the app counted: before {moves}, after {counts.get('moved')}")
            if moves is not None and "moved" in counts:
                box = frame_of(field)
                sent = (box[0] + box[2] / 2, height - (box[1] + box[3] / 2))
                last = (counts.get("moved-x", 0), counts.get("moved-y", 0))
                reached = counts["moved"] > moves and abs(last[0] - sent[0]) <= 3 and abs(last[1] - sent[1]) <= 3
                t.note(f"the move to the list pane's row: {counts['moved'] - moves} moves reached the app, the last at {last}, "
                       f"sent to {tuple(round(v) for v in sent)}: {'reached' if reached else 'NOT reached'}")
                if not reached:
                    raise kit.SetupError("the real pointer's move to the list pane's row did not reach the app as sent "
                                         f"({counts['moved'] - moves} moves, the last at {last}, sent to {sent})")
            left = [frame_of(n) for n in app.tree() if n["role"] == "AXToolbar" and n.get("frame") and frame_of(n)[2] > 0
                    and kit.name_of(n) == "Message Actions"]
            t.note(f"after Mark as Read: the bar on message 21 {followed}; bars left 0.5 s after the pointer went to the list pane: {left}; "
                   f"the app's hover: {hover_state(app)}")
            if not followed:
                problems.append("after the pointer rested on Mark as Read, message 21 under the pointer showed no bar within 0.5 s")
            if left:
                problems.append(f"0.5 s after the pointer left the messages for the list pane, a hover bar still shows at {left}")
        except kit.Fail as failure:
            problems.append(f"the pointer from Mark as Read to message 21 and away: {str(failure)[:200]}")
        # Found again: the moves above renumber the window's elements (the bar's cells come and go). Pressed with the front
        # given back and taken again after, as before this step: an Accessibility press with the copy in front left its
        # window no longer key, and no row heard the pointer after it (1127-124032-27c5).
        notify.give_back(front)
        time.sleep(0.5)
        read = next((n for n in app.tree() if n["role"] == "AXButton" and kit.name_of(n) == "Mark as Read" and n.get("frame")), read)
        app.press(f"path={read['path']}")  # not a message: the unread banner's button
        time.sleep(1.0)
        front = notify.raise_app(app.pid)
    def message_cell(tree: List[Dict[str, Any]], words: str) -> Optional[Dict[str, Any]]:
        """The transcript's cell of the message: of the cells naming it, the one furthest right (the list's row of the
        room previews its newest message too)."""
        found = [n for n in tree if n["role"] == "AXCell" and words in (n.get("description") or "") and n.get("frame")]
        return max(found, key=lambda n: frame_of(n)[0]) if found else None

    def on_screen(tree: List[Dict[str, Any]], node: Dict[str, Any]) -> bool:
        """Whether the message's row lies whole in the transcript's visible part: inside the nearest scroll area that holds
        it (the transcript's, below the header and the tabs, above the message box)."""
        areas = [n for n in tree if n["role"] == "AXScrollArea" and n.get("frame") and node["path"].startswith(n["path"] + "/")]
        if not areas:
            return False
        area = frame_of(max(areas, key=lambda n: len(n["path"])))
        box = frame_of(node)
        return box[1] >= area[1] - 0.5 and box[1] + box[3] <= area[1] + area[3] + 0.5

    def away() -> None:
        """The pointer onto the message box, away from every message (a "label=" query of the room's name also matches
        its messages, whose labels begin with it)."""
        field = next((n for n in app.tree() if str(n.get("placeholder") or "").startswith("Message") and n.get("frame")), None)
        if field is not None:
            try:
                app.hover(f"path={field['path']}", real_pointer=True)
            except kit.Fail as failure:  # the box's element comes and goes; this move only makes the next one an entry
                t.note(f"the pointer did not go to the message box first: {str(failure)[:120]}")
            time.sleep(0.4)

    try:
        # Newest first: the window opens at the newest messages, and the transcript is scrolled up, by wheel events over
        # the topmost message shown, until each older one shows whole.
        for number in range(23, 3, -1):
            words = f"bar message {number:02d}"
            tree = app.tree()
            cell = message_cell(tree, words)
            tries = 0
            if cell is not None and not on_screen(tree, cell):
                # As VoiceOver brings a message into view; the wheel below if the list does not answer it.
                kit.act_on_message(app, f"bring {words} into view", lambda: message_cell(app.tree(), words),
                                   lambda query, _: app.ax("action", query, "AXScrollToVisible", check=False))
                time.sleep(0.5)
                tree = app.tree()
                cell = message_cell(tree, words)
            while cell is not None and not on_screen(tree, cell) and tries < 12:
                shown = sorted((n for n in tree if n["role"] == "AXCell" and "bar message" in (n.get("description") or "")
                                and n.get("frame") and on_screen(tree, n)), key=lambda n: frame_of(n)[1])
                if not shown:
                    break
                top = kit.name_of(shown[0])
                kit.act_on_message(app, "scroll the transcript up", lambda: next((n for n in app.tree() if n["role"] == "AXCell"
                                   and kit.name_of(n) == top and n.get("frame")), None), lambda query, _: app.scroll(query, by=-120, real_pointer=True))
                time.sleep(0.4)
                tree = app.tree()
                cell = message_cell(tree, words)
                tries += 1
            if cell is None or not on_screen(tree, cell):
                window = next((frame_of(n) for n in tree if n["role"] == "AXWindow" and n.get("frame")), None)
                t.note(f"{words}: not on screen after {tries} scrolls; cell {frame_of(cell) if cell else None}, window {window}")
                problems.append(f"{words}: not brought on screen")
                continue
            away()
            kit.act_on_message(app, f"rest the pointer on {words}", lambda: message_cell(app.tree(), words),
                               lambda query, _: app.hover(query, real_pointer=True), read_back=True)
            cell = message_cell(app.tree(), words) or cell
            deadline = time.time() + 5
            cells: List[Dict[str, Any]] = []
            while time.time() < deadline:
                cells = bar_cells(app.tree(), frame_of(cell))
                if cells:
                    break
                time.sleep(0.3)
            if not cells:
                tree = app.tree()
                box = frame_of(cell)
                near = [(n["role"], kit.name_of(n), [round(v) for v in frame_of(n)]) for n in tree
                        if n["role"] in ("AXButton", "AXToolbar", "AXGroup") and n.get("frame") and box[1] - 60 <= frame_of(n)[1] <= box[1] + box[3]]
                hit = app.ax("hit", str(box[0] + box[2] / 2), str(box[1] + box[3] / 2), check=False)
                t.note(f"{words}: no bar; the row at {[round(v) for v in box]}; near it {near[:14]}; under the pointer "
                       f"{hit.stdout.strip()[:400]}; the app's hover: {hover_state(app)}")
                problems.append(f"{words}: no bar while the pointer rests on it")
                continue
            # An emoji cell's title is the emoji; its description says "React with" it.
            names = ["React with" if str(n.get("description") or "").startswith("React with ") else kit.name_of(n) for n in cells]
            left, right = frame_of(cells[0])[0], max(frame_of(n)[0] + frame_of(n)[2] for n in cells)
            seen.append((words, names, (left, frame_of(cells[0])[1], right - left, frame_of(cells[0])[3])))
            t.note(f"{words}: {names}, {left:.0f} to {right:.0f}")
            if len(names) != 8:
                box = frame_of(cell)
                band = [(n["role"], kit.name_of(n), n.get("description"), [round(v) for v in frame_of(n)]) for n in app.tree()
                        if n.get("frame") and frame_of(n)[2] > 0 and frame_of(n)[0] >= left - 200 and box[1] - 60 <= frame_of(n)[1] <= box[1] + 10
                        and n["role"] not in ("AXCell", "AXRow", "AXStaticText")]
                t.note(f"{words}: everything in the bar's band: {band[:16]}")
    finally:
        notify.give_back(front)
    for words, names, box in seen:
        if len(names) != 8 or tuple(names[3:]) != TAIL or names[:3] != ["React with"] * 3:
            problems.append(f"{words}: the bar holds {names}, not three emoji then {list(TAIL)}")
    if seen:
        first_words, first_names, first_box = seen[0]
        for words, names, box in seen[1:]:
            if names != first_names:
                problems.append(f"{words} shows {names}, {first_words} shows {first_names}")
            if abs(box[0] + box[2] - (first_box[0] + first_box[2])) > 1 or abs(box[2] - first_box[2]) > 1:
                problems.append(f"{words}'s bar spans {box[0]:.0f} to {box[0] + box[2]:.0f}, {first_words}'s "
                                f"{first_box[0]:.0f} to {first_box[0] + first_box[2]:.0f}")
    t.check(not problems, "every message shows the same whole bar at the same trailing edge"
            + ("" if not problems else ": " + "; ".join(problems)))
