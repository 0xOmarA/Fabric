"""B49. A Threads card shows Slack's ⋯ on its top edge while the pointer is over it, and it opens the card's menu
(threads-tab-card-more-button 4cb1cf58f4; Slack's Threads view, `threads/029`).

alice starts a thread in bob's room and bob replies. In the conversation's Threads tab (its header's tab, pressed
through Accessibility), the pointer is moved onto the card by mouse-moved events posted to the copy's own process
(`pointer.py`: the real pointer does not move, the copy never comes forward, nothing is clicked):

1. before the pointer comes, no "More Actions" button shows over the card;
2. with the pointer over the card, "More Actions" shows on the card's top edge, inside its trailing edge;
3. its menu holds the items the card's top offers to VoiceOver as actions, and "View thread" chosen in it opens the
   thread: the menu is built at the press and popped up, which a copy that is not frontmost cannot leave, so the item is
   chosen with the in-app step for such a menu (taken at AppKit's pop-up call, never shown); "Copy Link" is never chosen,
   it would write the general pasteboard;
4. with the pointer moved away, the button goes.

Not read: the button's look (its plate and glyph) and its place to the point; the frame is read as Accessibility gives it.
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Sequence

import kit
import matrix
import pointer
import rows_b6 as b6
import steps
from kit import Fail, Row, row

MORE = "More Actions"
VIEW = "View thread"


def frame(node: Optional[Dict[str, Any]]) -> Optional[List[float]]:
    found = (node or {}).get("frame")
    return list(found) if found and len(found) == 4 else None


def on_top_edge(button: Sequence[float], card: Sequence[float], slack: float = 4.0) -> List[str]:
    """What is wrong with the ⋯ `button`'s frame against its `card`'s ([x, y, width, height], top-left origin): its middle
    off the card's top edge, or not inside the card's leading and trailing edges."""
    problems = []
    middle = button[1] + button[3] / 2
    if abs(middle - card[1]) > slack + button[3] / 2:
        problems.append(f"its middle ({middle:.0f}) is not on the card's top edge ({card[1]:.0f})")
    if button[0] < card[0] - slack or button[0] + button[2] > card[0] + card[2] + slack:
        problems.append(f"it reaches past the card's sides (button x {button[0]:.0f}..{button[0] + button[2]:.0f}, "
                        f"card x {card[0]:.0f}..{card[0] + card[2]:.0f})")
    elif card[0] + card[2] - (button[0] + button[2]) > card[2] / 2:
        problems.append("it stands in the card's leading half, not near its trailing edge")
    return problems


def action_names(node: Dict[str, Any]) -> List[str]:
    """The names of an element's custom actions as the driver lists them ("Name:View thread\\nTarget:…")."""
    return [a.split("\n")[0][len("Name:"):] for a in node.get("actions") or [] if a.startswith("Name:")]


@row("B49", "A Threads card shows ⋯ on its top edge while the pointer is over it, and it opens the card's menu",
     unlocked=True)
def b49(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    name = f"Threads room {tag}"
    room = bob.create_room(name, invite=[alice.user_id])
    alice.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for(f"the conversation list to hold “{name}”", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    root_text = f"the plan for the week {tag}"
    root = alice.send_text(room, root_text)
    reply_text = f"a reply to the plan {tag}"
    bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
             {"msgtype": "m.text", "body": reply_text, "m.relates_to": {
                 "rel_type": "m.thread", "event_id": root, "is_falling_back": True, "m.in_reply_to": {"event_id": root}}})
    tab = t.wait("the conversation header's Threads tab", lambda: app.find(role="AXRadioButton", label="Threads"), 30)
    app.press(f"path={tab['path']}")

    def card() -> Optional[Dict[str, Any]]:
        """The card's top: the element whose label holds the thread's root, with a frame, in the Threads tab."""
        return next((n for n in app.tree() if root_text in (n.get("description") or n.get("title") or "")
                     and frame(n) and n["role"] not in ("AXStaticText", "AXTextArea")), None)

    def more_buttons() -> List[Dict[str, Any]]:
        return [n for n in app.tree() if n["role"] == "AXButton" and kit.named(n, MORE) and frame(n)]

    top = t.wait("the thread's card in the Threads tab", card, 30)
    box = frame(top) or [0, 0, 0, 0]
    problems: List[str] = []
    before = more_buttons()
    t.note(f"the card's top “{(top.get('description') or '')[:60]}” at {box}; its actions: {action_names(top)}")
    try:
        away = [max(box[0] - 220, 5), box[1] + box[3] / 2]
        pointer.move(app, away)
        time.sleep(0.5)
        before = more_buttons()
        pointer.hover(app, box, away)
        shown = t.wait(f"“{MORE}” over the card with the pointer on it",
                       lambda: [b for b in more_buttons() if b["path"] not in {x["path"] for x in before}] or None, 10)
    except Fail:
        (t.folder / "threads-tab-tree.jsonl").write_text("\n".join(json.dumps(n) for n in app.tree()))
        raise
    button = shown[0]
    t.note(f"with the pointer over the card “{MORE}” shows at {frame(button)}" + (f" ({len(before)} before)" if before else ""))
    problems += [f"“{MORE}”: {p}" for p in on_top_edge(frame(button) or [0, 0, 0, 0], box)]
    answer = app.in_app_built_menu(f"path={button['path']}", VIEW, f"the card's {MORE} menu")
    t.note(f"the card's menu holds {answer.get('items')}")
    voiced = action_names(top)
    missing = [item for item in answer.get("items") or [] if item not in voiced]
    if missing:
        problems.append(f"the card's menu holds {missing}, which the card's top does not offer VoiceOver as actions "
                        f"(it offers {voiced})")
    t.wait("the thread card to open after “View thread”", lambda: b6.thread_card(app), 15)
    t.note("“View thread” chosen in the card's menu opened the thread card")
    pointer.move(app, away, start=[box[0] + box[2] / 2, box[1] + box[3] / 2])
    time.sleep(1)
    left = [b for b in more_buttons() if b["path"] == button["path"]]
    if left:
        problems.append(f"“{MORE}” still shows over the card after the pointer moved away")
    if problems:
        raise Fail(" | ".join(problems))
