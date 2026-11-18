"""B49. A Threads card offers its menu to VoiceOver on its top, and shows Slack's ⋯ on its top edge while the pointer is
over it (threads-tab-card-more-button 4cb1cf58f4; Slack's Threads view, `threads/029`).

alice starts a thread in bob's room and bob replies. In the conversation's Threads tab (its header's tab, pressed
through Accessibility):

Parts that need no front (always run):
1. the card's top offers VoiceOver the card menu's items as its actions, View thread and Copy Link among them;
2. its action View thread, performed through Accessibility, opens the thread card. Copy Link is never performed: it
   would write the general pasteboard.

Parts that need the copy in front (the card's hover tracking answers only in the key window, `.activeInKeyWindow`, and a
test copy's window is key only in front): only in a run with --may-come-forward on a Mac left without input
(`notify.raise_app`); otherwise NOT RUN, and the row counts as not run, never as passed:
3. with the pointer over the card (mouse-moved events posted to the copy's own process, naming its window, `App.hover`;
   the real pointer does not move), "More Actions" shows on the card's top edge inside its trailing edge;
4. View thread chosen in its menu, which is built at the press and popped up, through the in-app step for such a menu
   (taken at AppKit's pop-up call, never shown);
5. with the pointer moved away, the button goes.

Not read: the button's look (its plate and glyph).
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional, Sequence

import kit
import matrix
import notify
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


def card_top(words: str, root: str) -> bool:
    """Whether `words` are a Threads card top's label: the root's text first, then its replies count."""
    plain = words.translate(kit.NAME_MARKS).strip()
    return plain.startswith(root) and "repl" in plain[len(root):]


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
        """The card's top in the Threads tab: the cell whose label is the thread's root followed by its replies count
        ("the plan…\n1 reply · Unread replies"); never the conversation list's cell, which quotes the root as its
        preview after the conversation's name."""
        return next((n for n in app.tree() if n["role"] == "AXCell" and frame(n) and card_top(n.get("description") or "", root_text)), None)

    top = t.wait("the thread's card in the Threads tab", card, 30)
    box = frame(top) or [0, 0, 0, 0]
    problems: List[str] = []
    voiced = action_names(top)
    t.note(f"the card's top “{(top.get('description') or '')[:60]}” at {box}; its VoiceOver actions: {voiced}")
    for wanted in (VIEW, "Copy Link"):
        if wanted not in voiced:
            problems.append(f"the card's top does not offer VoiceOver “{wanted}” (it offers {voiced})")
    if VIEW in voiced:
        def perform(query: str, node: Dict[str, Any]) -> Any:
            name_ = next(a for a in node["actions"] if a.startswith(f"Name:{VIEW}"))
            outside = app.ax("action", query, name_, check=False)
            if outside.returncode == 0:
                return outside
            # What VoiceOver would meet: the action asked from outside fails. Asked in the app, its handler tells whether
            # the action itself works and only its delivery to an assistive client fails.
            inside = app.ax("action", query, name_, check=False, backend=kit.backends.IN_APP)
            raise Fail(f"the card's VoiceOver action {VIEW}, asked from outside as VoiceOver asks, fails "
                       f"({outside.stderr.strip()[-90:]}); asked in the app it "
                       + ("succeeds, so the action works and only its delivery to an assistive client fails"
                          if inside.returncode == 0 else f"fails too ({inside.stderr.strip()[-90:]})"))

        kit.act_on_message(app, f"the card's action {VIEW}", card, perform)
        t.wait("the thread card to open after the card's action View thread", lambda: b6.thread_card(app), 15)
        t.note("the card's VoiceOver action View thread opened the thread card")
        app.press(f"path={t.wait('the Threads tab again', lambda: app.find(role='AXRadioButton', label='Threads'), 15)['path']}")
        top = t.wait("the thread's card in the Threads tab again", card, 30)
        box = frame(top) or box
    not_run: List[str] = []
    try:
        front = notify.raise_app(app.pid)
    except kit.MayNotComeForward as refusal:
        not_run.append(f"the ⋯ while the pointer is over the card (its hover tracking answers only in the key window): {refusal}")
        t.note(f"[the ⋯ over the card] {refusal}")
        front = None
    if front is not None:
        try:
            hover_parts(t, app, top, box, name, problems)
        finally:
            notify.give_back(front)
    if problems:
        raise Fail(" | ".join(problems))
    if not_run:
        raise kit.Skip(f"{'; '.join(not_run)}; the parts that ran passed (the card's VoiceOver actions, View thread)")


def hover_parts(t: Row, app: kit.App, top: Dict[str, Any], box: List[float], name: str, problems: List[str]) -> None:
    """The ⋯'s parts, with the copy in front: it shows with the pointer over the card, its menu opens the thread, it
    goes when the pointer leaves."""
    def more_buttons() -> List[Dict[str, Any]]:
        return [n for n in app.tree() if n["role"] == "AXButton" and kit.named(n, MORE) and frame(n)]

    away = f"role=AXCell;label={name}"  # the conversation list's row of the room: away from the Threads tab
    app.hover(away)
    time.sleep(0.5)
    before = {n["path"] for n in more_buttons()}
    app.hover(f"path={top['path']}")
    shown = t.wait(f"“{MORE}” over the card with the pointer on it",
                   lambda: [b for b in more_buttons() if b["path"] not in before] or None, 10)
    button = shown[0]
    t.note(f"with the pointer over the card “{MORE}” shows at {frame(button)}")
    problems += [f"“{MORE}”: {p}" for p in on_top_edge(frame(button) or [0, 0, 0, 0], box)]
    answer = app.in_app_built_menu(f"path={button['path']}", VIEW, f"the card's {MORE} menu")
    t.note(f"the card's menu holds {answer.get('items')}")
    t.wait("the thread card to open after “View thread” in the menu", lambda: b6.thread_card(app), 15)
    app.hover(away)
    time.sleep(1)
    if any(b["path"] == button["path"] for b in more_buttons()):
        problems.append(f"“{MORE}” still shows over the card after the pointer moved away")
