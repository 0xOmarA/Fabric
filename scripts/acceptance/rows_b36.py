"""B36: everyone who reacted can be reached, hovering a reaction shows who reacted, and hovering Add Reaction changes
its look (the owner's reports R5 and R3, 2026-11-17).

Eight people react with a thumbs up to bob's message; alice's Fabric shows the pill "Thumbs Up, 8". Checked:
(b) R3, always run: all eight names can be reached from the pill through Accessibility, with no pointer: an action the
    pill offers ("Show Reactions", "View All", and the like) and any control it then shows, pressed through
    Accessibility, bring up every name;
(a) R5: with the pointer over the pill, something new shows within HOVER_WAIT seconds that names who reacted (a hover
    card, a popover), read through Accessibility;
(c) R5: with the pointer over the pills' Add Reaction, its look changes (the in-app `look` read of a render of its own
    layers, resting and hovered), as Slack's add button does.

(a) and (c) need the pointer over the copy, and on develop 335752b4d the message row tracks it only in the key window
(`TimelineRowView.updateTrackingAreas`, `.activeInKeyWindow`; the pills and Add Reaction track it only for the pointing
hand, `PointerHand`). They run only when the copy may come forward (`notify.raise_app`: the runner's
--may-come-forward, which only the lead passes when the owner said the Mac is free); otherwise the row reads NOT RUN,
never a pass. The pointer is moved by mouse-moved events posted to the copy's own process naming its window, as a real
click's do (`App.hover`, axdrive hover): the person's own pointer does not move, no other app gets them, nothing is
clicked. Between moves it rests on the conversation list's row of the room, away from the transcript.
"""

from __future__ import annotations

import json
import re
import secrets
from typing import Any, Dict, List, Optional, Sequence, Tuple

import backends
import kit
import matrix
import notify
import steps
from kit import Fail, Row, row

HOVER_WAIT = 3.0
REACTION = "👍"
PILL_NAME = "thumbs up"
REACTORS = ("Ada Quill", "Ben Ortiz", "Cy Park", "Dee Moss", "Eli Vance", "Fay Lund", "Gus Hale")
# Words of a control or action that leads to everyone who reacted.
MORE_WORDS = re.compile(r"\bothers?\b|\ball\b|reactions|who reacted|\bview\b|\bsee\b", re.IGNORECASE)


def texts_of(nodes: List[Dict[str, Any]]) -> Dict[Tuple[str, str], str]:
    """Each element's role and path, and the words it carries."""
    return {(n["role"], n["path"]): " ".join(str(n.get(k) or "") for k in ("title", "description", "value")).strip()
            for n in nodes}


def new_words(before: Dict[Tuple[str, str], str], after: Dict[Tuple[str, str], str]) -> List[str]:
    """The words of elements that are new or say something new since `before`."""
    return [words for key, words in after.items() if words and before.get(key) != words]


def names_in(words: Sequence[str], names: Sequence[str]) -> List[str]:
    joined = " ".join(words)
    return [n for n in names if n in joined]


def judge_hover(shown: List[str], names: Sequence[str]) -> List[str]:
    """(a): what the hover added names someone who reacted."""
    if not names_in(shown, names):
        return [f"hovering the reaction showed nothing that names who reacted (new words: {shown[:6] or 'none'})"]
    return []


def judge_everyone(reached: List[str], names: Sequence[str]) -> List[str]:
    """(b): every name reached."""
    missing = [n for n in names if n not in names_in(reached, names)]
    if missing:
        return [f"{len(missing)} of the {len(names)} people who reacted cannot be reached from the reaction: {missing}"]
    return []


def judge_look(before: Optional[Dict[str, Any]], hovered: Optional[Dict[str, Any]]) -> List[str]:
    """(c): the add button's render changed under the pointer."""
    if before is None or hovered is None:
        return ["Add Reaction's look could not be read"]
    if before.get("digest") == hovered.get("digest"):
        return [f"hovering Add Reaction does not change how it looks (mean colour {before.get('mean')} both times)"]
    return []


def look(app: kit.App, node: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """How the element looks now (`axdrive look`, an in-app render of its own layers)."""
    result = app.ax("look", f"path={node['path']}", check=False, backend=backends.IN_APP)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")] if result.returncode == 0 else []
    return json.loads(lines[0]) if lines else None


def message_in(tree: List[Dict[str, Any]], words: str) -> Optional[Dict[str, Any]]:
    """The message of the open conversation's transcript (the table named "Messages", never the conversation list,
    whose preview may quote the same words) whose label holds `words`, in one read of the tree."""
    table = next((n for n in tree if n["role"] == "AXTable" and kit.name_of(n) == "Messages"), None)
    if table is None:
        return None
    return next((n for n in tree if n["role"] == "AXCell" and n["path"].startswith(table["path"] + "/")
                 and words in kit.name_of(n)), None)


def pill_inside(tree: List[Dict[str, Any]], message: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """The thumbs-up pill inside `message`, in the same read of the tree."""
    return next((n for n in tree if n["path"].startswith(message["path"] + "/") and n["role"] == "AXButton"
                 and "AXPress" in n.get("actions", [])
                 and kit.name_of(n).replace("⁨", "").replace("⁩", "").lower().startswith(PILL_NAME)), None)


def pill_of(app: kit.App, words: str) -> Optional[Dict[str, Any]]:
    """The thumbs-up pill of the message showing `words`, found in one read of the tree at the moment it is asked for:
    the transcript recycles its row views, so a path or frame read earlier may name another message's (the review of
    2026-11-17, rows that act by a stale path)."""
    tree = app.tree()
    message = message_in(tree, words)
    return pill_inside(tree, message) if message else None


def middle_y(node: Dict[str, Any]) -> float:
    frame = node.get("frame") or [0, 0, 0, 0]
    return frame[1] + frame[3] / 2


@row("B36", "Hovering a reaction shows who reacted, everyone who reacted can be reached, Add Reaction has a hover look "
            "(the owner's R5 and R3)", unlocked=True)
def b36(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, f"Reactions {tag}")
    people = [bob]
    for i, name in enumerate(REACTORS):
        person = server.register(f"reactor{i}")
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": name})
        bob.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/invite", {"user_id": person.user_id})
        person.join(room)
        people.append(person)
    words = f"the launch plan {tag}"
    target = bob.send_text(room, words)
    for person in people:
        person.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.reaction/{secrets.token_hex(8)}",
                    {"m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": REACTION}})
    names = ["bob"] + list(REACTORS)
    pill = t.wait("the thumbs-up pill with eight reactions", lambda: (lambda p: p if p and "8" in kit.name_of(p) else None)(
        pill_of(app, words)), 60)
    t.note(f"the pill reads “{kit.name_of(pill)}”")
    away = f"role=AXCell;label=Reactions {tag}"  # the conversation list's row of the room: away from the transcript
    problems: List[str] = []

    not_run: List[str] = []

    # (b) R3, always: everyone who reacted reached through Accessibility from the pill (an action of the pill's, and any
    # control that opens), with no pointer at all.
    before = texts_of(app.tree())
    reached = reach_everyone(t, app, words, before, names)
    problems += judge_everyone(reached, names)

    # (a) and (c) need the pointer over the copy, and the copy tracks it only in its key window (on develop the message
    # row's tracking area is `.activeInKeyWindow`): they run only when the copy may come forward.
    refusal = notify.forward_refusal()
    if refusal:
        not_run.append(f"the hover parts (who reacted on hover, Add Reaction's hover look): {refusal}")
    else:
        previous = notify.raise_app(app.pid)
        try:
            problems += hover_parts(t, app, words, names, away)
        finally:
            app.hover(away)
            notify.give_back(previous)
    if problems:
        raise Fail(f"{len(problems)} problem(s): " + " | ".join(problems))
    if not_run:
        raise kit.Skip("; ".join(not_run) + " (everyone who reacted was reached through Accessibility)")
    t.note("everyone who reacted was reached, hovering the reaction named who reacted, and Add Reaction changed its look")


def reach_everyone(t: Row, app: kit.App, words: str, before: Dict[Tuple[str, str], str],
                   names: Sequence[str]) -> List[str]:
    """Performs every action of the pill's that leads to who reacted ("Show Reactions", "View All", …) and presses every
    control that then shows with such words, through Accessibility; returns every word that appeared."""
    reached: List[str] = []
    pill = pill_of(app, words)
    if pill is None:
        raise Fail(f"the message “{words}” shows no thumbs-up pill")
    actions = [a for a in pill.get("actions", []) if a.startswith("Name:") and MORE_WORDS.search(a.split("\n")[0])]
    for action in actions:
        title = action.split("\n")[0]
        # Found again at the act, under the message's own words in the transcript (rowcheck's seventh rule).
        kit.act_on_message(
            app, f"the pill's {title}", lambda: message_in(app.tree(), words),
            lambda query, element: app.ax("action", query, next(
                (a for a in element.get("actions", []) if a.split("\n")[0] == title), action), check=False),
            part=lambda message: pill_inside(app.tree(), message),
            gone=f"the message “{words}” or its pill is gone before its action “{title}”")
        try:
            t.wait("what the pill's action opens", lambda: names_in(new_words(before, texts_of(app.tree())), names) or None, 5)
        except Fail:
            pass
        reached += new_words(before, texts_of(app.tree()))
    tree = app.tree()
    now = texts_of(tree)
    controls = [n for n in tree if n["role"] in ("AXButton", "AXLink") and before.get((n["role"], n["path"])) != now.get(
        (n["role"], n["path"])) and MORE_WORDS.search(kit.name_of(n))]
    for control in controls:
        app.ax("press", f"path={control['path']};role={control['role']}", check=False)
        try:
            t.wait("the list it opens", lambda: names_in(new_words(before, texts_of(app.tree())), names) or None, 5)
        except Fail:
            pass
        reached += new_words(before, texts_of(app.tree()))
    t.note(f"the pill offers {[a.split(chr(10))[0] for a in pill.get('actions', [])]}; performed "
           f"{[a.split(chr(10))[0] for a in actions]}, pressed {[kit.name_of(c) for c in controls]}; reached "
           f"{names_in(reached, names)}")
    return reached


def hover_parts(t: Row, app: kit.App, words: str, names: Sequence[str], away: str) -> List[str]:
    """(a) and (c), the copy in front: the pointer over the pill, then over Add Reaction, each found again under the
    message's words just before the pointer moves."""
    problems: List[str] = []
    pill = pill_of(app, words)
    if pill is None:
        return [f"the message “{words}” shows no thumbs-up pill to hover"]
    frame = pill["frame"]
    app.hover(away)
    before = texts_of(app.tree())
    app.hover(f"path={pill['path']}")
    shown: List[str] = []

    def hovered() -> Optional[List[str]]:
        nonlocal shown
        shown = new_words(before, texts_of(app.tree()))
        return shown if names_in(shown, names) else None

    try:
        t.wait("something naming who reacted, after the hover", hovered, HOVER_WAIT, interval=0.3)
    except Fail:
        pass
    t.note(f"after the hover the window newly reads {shown[:8] or 'nothing'}")
    problems += judge_hover(shown, names)
    app.hover(away)
    tree = app.tree()
    adds = [n for n in tree if n["role"] == "AXButton" and kit.named(n, "Add Reaction")
            and (n.get("frame") or [0])[0] >= frame[0]]
    add = min(adds, key=lambda n: abs(middle_y(n) - middle_y(pill)), default=None)
    if add is None:
        return problems + ["the pills offer no Add Reaction beside them"]
    resting = look(app, add)
    app.hover(f"path={add['path']}")
    try:
        lit = t.wait("Add Reaction's look to change under the pointer", lambda: (lambda now: now if now and resting and
                     now.get("digest") != resting.get("digest") else None)(look(app, add)), HOVER_WAIT, interval=0.3)
    except Fail:
        lit = look(app, add)
    t.note(f"Add Reaction resting {resting}, hovered {lit}")
    return problems + judge_look(resting, lit)
