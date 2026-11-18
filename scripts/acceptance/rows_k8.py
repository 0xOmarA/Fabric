"""K8: THIS ROW JUDGES LAYOUT, NOT PIXELS. The assembled real window's frame, as Accessibility reports each part's
place and size, against DESIGN.md's numbers (principle 1, D1, D7, D38), at two window sizes. No picture of the screen is
taken (the owner's rule: no capture), so colour, type, glass and the likeness to Slack's pixels are the design renders'
(`Tests/FabricDesignTests/Scene/SlackReplicaRenders.swift`), not this row's.

The numbers are DESIGN.md's metrics table (2.10), which the shell's code reads (`FabricMetric`); where principle 1
(line 172) and D38 (line 980) still say a 78 pt header and 8 pt gutters, the table is the newer statement and the one
built, and that contradiction is the document's to settle (reported 2026-11-17):
- the band (toolbar) is 40 pt: the rail starts 40 pt below the window's top;
- `railWidth` 72 (line 1563), on the window's leading edge;
- the list pane 260 pt wide (D1), meeting the rail with no gap; read from its scroll area, since its table reports a
  frame 1 pt wider on each side;
- `cardSharedInset` 0 (line 1353): the conversation card meets the list pane, the band and the right card;
- `cardGutter` 4 (line 1352): 4 pt from the trailing card to the window's trailing edge, 0 below `narrowWidth` 980
  (line 1555);
- `headerHeight` 87 (line 1591): title row 50, second row 36 and the 1 pt hairline;
- `rightCardWidth` 400 by default, 320 to 520 (line 1589); below `listCollapseWidth` 1100 (line 1556) opening the
  right card collapses the list pane. The right card is opened at the wide size, so the card's width is the default
  one, not a width it took when the window grew.
Each size's tree is kept in the row's folder (tree-<size>.jsonl). Frames are compared within LAYOUT_SLACK points:
Accessibility reports whole-point frames of views that may sit on half points.
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List, Optional, Tuple

import kit
import rows_a16 as a16
import steps
from kit import Fail, Row, row

BAND, RAIL, LIST, HEADER, RIGHT_CARD, GUTTER, SHARED = 40, 72, 260, 87, 400, 4, 0
WIDE, NARROW = (1280, 800), (960, 700)  # above 1100 pt; below 980 pt
LAYOUT_SLACK = 2.0

Frame = Tuple[float, float, float, float]


def box(node: Optional[Dict[str, Any]]) -> Optional[Frame]:
    found = (node or {}).get("frame")
    return tuple(found) if found and len(found) == 4 and found[2] > 0 and found[3] > 0 else None  # type: ignore[return-value]


def parts(app: kit.App, name: str) -> Dict[str, Optional[Frame]]:
    """The frames of the window's parts in one read: the main window (titled for the open conversation), the rail
    ("Navigation"), the list pane (the table "Rooms"), the conversation header, the message box and the right card
    (`right_card`)."""
    tree = app.tree()
    window = next((n for n in tree if n["role"] == "AXWindow" and steps.plain_name(kit.name_of(n)) == name), None)
    inside = (window["path"] + "/") if window else ""
    mine = [n for n in tree if inside and n["path"].startswith(inside)]
    return {
        "window": box(window),
        "rail": box(next((n for n in mine if n["role"] == "AXGroup" and kit.named(n, "Navigation")), None)),
        "list": box(pane(mine)),
        "header": box(next((n for n in mine if n["role"] == "AXGroup" and kit.named(n, steps.HEADER)), None)),
        "box": box(next((n for n in mine if n["role"] == "AXTextArea"
                         and kit.name_of(n).startswith("Message")), None)),
        "profile": box(right_card(mine)),
    }


def right_card(nodes: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The right card holding a profile: the group around the profile's body ("Profile"), which also holds the card's
    header (its title and Close, `panelHeader` 44 pt). The body starts below that header, so its top is not the card's:
    measured on the body, the card read 44 pt below the band at 960 pt on 2026-11-18, where the card itself met it. The
    body itself when it has no such group around it."""
    body = next((n for n in nodes if n["role"] == "AXGroup" and kit.named(n, "Profile")), None)
    if body is None:
        return None
    around = body["path"].rsplit("/", 1)[0]
    return next((n for n in nodes if n["path"] == around and n["role"] == "AXGroup"), body)


def pane(nodes: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The list pane: the scroll area holding the table "Rooms" (the table itself reports a frame 1 pt wider on each
    side than the pane draws)."""
    table = next((n for n in nodes if n["role"] in ("AXTable", "AXOutline") and kit.named(n, "Rooms")), None)
    if table is None:
        return None
    parent = table["path"].rsplit("/", 1)[0]
    return next((n for n in nodes if n["path"] == parent and n["role"] == "AXScrollArea"), table)


def keep_tree(t: Row, app: kit.App, size: str) -> None:
    stem = size.replace(" ", "-").replace("x", "by")
    (t.folder / f"tree-{stem}.jsonl").write_text("\n".join(json.dumps(n, ensure_ascii=False) for n in app.tree()) + "\n")


class Judge:
    """Collects each measured distance against its number, so one run shows every part of the layout."""

    def __init__(self, t: Row, size: str):
        self.t, self.size = t, size
        self.failed: List[str] = []
        self.held: List[str] = []

    def near(self, what: str, measured: Optional[float], wanted: float) -> None:
        if measured is None:
            self.failed.append(f"{what}: not measured (the part is missing from the tree)")
        elif abs(measured - wanted) > LAYOUT_SLACK:
            self.failed.append(f"{what}: {measured:g} pt, DESIGN.md says {wanted:g}")
        else:
            self.held.append(f"{what} {measured:g}")

    def end(self) -> List[str]:
        self.t.note(f"{self.size}: held {'; '.join(self.held) or 'nothing'}")
        return [f"{self.size}: {f}" for f in self.failed]


def judge(t: Row, app: kit.App, name: str, size: str, gutter: float, profile: bool) -> List[str]:
    seen: Dict[str, Any] = {}

    def complete() -> Optional[Dict[str, Optional[Frame]]]:
        now = parts(app, name)
        seen.update(now)
        return now if now["window"] and now["rail"] and now["header"] and (now["profile"] or not profile) else None

    try:
        found = t.wait(f"the window's parts at {size}", complete, 30)
    except Fail as failure:
        keep_tree(t, app, size)
        missing = [k for k in ("window", "rail", "header") + (("profile",) if profile else ()) if not seen.get(k)]
        raise Fail(f"{failure}: missing {missing}; present {[k for k, v in seen.items() if v]} (the tree is kept as "
                   f"tree-{size.replace(' ', '-').replace('x', 'by')}.jsonl)") from None
    w, rail, listed, header, field, card = (found[k] for k in ("window", "rail", "list", "header", "box", "profile"))
    keep_tree(t, app, size)
    j = Judge(t, size)
    assert w is not None and rail is not None and header is not None
    left, top, right, bottom = w[0], w[1], w[0] + w[2], w[1] + w[3]
    j.near("the rail's leading edge from the window's", rail[0] - left, 0)
    j.near("the rail's width", rail[2], RAIL)
    j.near("the band (rail top below the window top)", rail[1] - top, BAND)
    collapsed = profile and w[2] < 1100
    if collapsed:
        if listed is not None:
            j.failed.append(f"the list pane shows ({listed[2]:g} pt wide) with the right card open below 1100 pt; "
                            f"DESIGN.md D38 collapses it")
        else:
            j.held.append("the list pane collapsed with the right card open below 1100 pt")
        pane_right = rail[0] + rail[2]
    else:
        j.near("the list pane's gap to the rail", None if listed is None else listed[0] - (rail[0] + rail[2]), 0)
        j.near("the list pane's width", None if listed is None else listed[2], LIST)
        pane_right = (listed[0] + listed[2]) if listed else rail[0] + rail[2]
    j.near("the conversation card's edge to the list pane (cardSharedInset)", header[0] - pane_right, SHARED)
    j.near("the conversation card's edge to the band (cardSharedInset)", header[1] - (top + BAND), SHARED)
    j.near("the conversation header's height (headerHeight)", header[3], HEADER)
    if field is not None:
        inside = field[0] >= header[0] - LAYOUT_SLACK and field[0] + field[2] <= header[0] + header[2] + LAYOUT_SLACK
        (j.held if inside else j.failed).append(f"the message box {'inside' if inside else 'OUTSIDE'} the card's width "
                                                f"({field[0]:g}..{field[0] + field[2]:g} in {header[0]:g}.."
                                                f"{header[0] + header[2]:g})")
        foot = field[1] + field[3]
        within = foot <= bottom - gutter + LAYOUT_SLACK and field[1] > header[1] + header[3] - LAYOUT_SLACK
        (j.held if within else j.failed).append(
            f"the message box {'at' if within else 'NOT at'} the card's foot: from {field[1]:g} to {foot:g}, below the "
            f"header's {header[1] + header[3]:g} and above the window's bottom less the gutter, {bottom - gutter:g}")
    else:
        j.failed.append("the message box: not measured (no text area named Message in the window)")
    if profile:
        j.near("the right card's width (rightCardWidth, by default)", None if card is None else card[2], RIGHT_CARD)
        j.near("the right card's gutter to the window's trailing edge (cardGutter)", None if card is None else
               right - (card[0] + card[2]), gutter)
        j.near("the edge between the conversation card and the right card (cardSharedInset)", None if card is None else
               card[0] - (header[0] + header[2]), SHARED)
    else:
        j.near("the conversation card's gutter to the window's trailing edge (cardGutter)", right - (header[0] + header[2]),
               gutter)
    return j.end()


def judge_in_place(t: Row, app: kit.App, name: str, size: str, gutter: float) -> List[str]:
    """The right card open while the window narrowed below what the list pane, the conversation card and the right card
    need at 200, 400 and 320 pt (992 pt with the rail): DESIGN.md (3.3, the minimum window's paragraph) has the right card
    take the conversation card's place first, the list pane collapsing only when it and 400 pt no longer fit. So the
    window shows the rail, the list pane at its width and the right card filling the conversation card's area, and no
    conversation header. (The list pane collapses below 1100 pt only when the card is OPENED there.)"""
    seen: Dict[str, Any] = {}

    def complete() -> Optional[Dict[str, Optional[Frame]]]:
        now = parts(app, name)
        seen.update(now)
        return now if now["window"] and now["rail"] and now["profile"] and now["header"] is None else None

    try:
        found = t.wait(f"the window's parts at {size}", complete, 30)
    except Fail as failure:
        keep_tree(t, app, size)
        raise Fail(f"{failure}: present {[k for k, v in seen.items() if v]}; expected the rail, the list pane and the right "
                   f"card in the conversation card's place, without the conversation header (the tree is kept as "
                   f"tree-{size.replace(' ', '-').replace('x', 'by')}.jsonl)") from None
    w, rail, listed, card = (found[k] for k in ("window", "rail", "list", "profile"))
    keep_tree(t, app, size)
    j = Judge(t, size)
    assert w is not None and rail is not None and card is not None
    left, top, right = w[0], w[1], w[0] + w[2]
    j.near("the rail's leading edge from the window's", rail[0] - left, 0)
    j.near("the rail's width", rail[2], RAIL)
    j.near("the list pane's gap to the rail", None if listed is None else listed[0] - (rail[0] + rail[2]), 0)
    j.near("the list pane's width (it stays while it and 400 pt fit)", None if listed is None else listed[2], LIST)
    pane_right = (listed[0] + listed[2]) if listed else rail[0] + rail[2]
    j.near("the right card's edge to the list pane, in the conversation card's place (cardSharedInset)", card[0] - pane_right, SHARED)
    j.near("the right card's edge to the band (cardSharedInset)", card[1] - (top + BAND), SHARED)
    j.near("the right card's gutter to the window's trailing edge (cardGutter)", right - (card[0] + card[2]), gutter)
    j.held.append("the conversation card gave its place to the right card (no conversation header in the window)")
    return j.end()


@row("K8", "The assembled window's layout matches DESIGN.md's frame (judged from Accessibility frames, not pixels)",
     unlocked=True)
def k8(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    name = f"Layout {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, name)
    words = f"a message to open a profile from {secrets.token_hex(3)}"
    bob.send_text(t.room, words)
    steps.wait_transcript_shows(t, app, name, words, 30)
    problems: List[str] = []
    for size, gutter, label in ((WIDE, GUTTER, "1280 x 800"), (NARROW, 0, "960 x 700")):  # cardGutter, 0 below 980
        t.note(f"window resized to {label}: {app.resize(*size)}")
        problems += judge(t, app, name, label, gutter, profile=False)
    # The right card: bob's profile from his message's Show Profile, judged at both sizes.
    cell = t.wait(f"bob's message “{words}”", lambda: a16.message_cell(app, words), 20)
    show = next((a for a in cell.get("actions", []) if a.startswith("Name:Show Profile")), None)
    if show is None:
        problems.append(f"bob's message offers no Show Profile action ({cell.get('actions')}), so the right card was "
                        f"not judged")
    else:
        # Opened at the wide size, so the card has its default width and the list pane stays (1280 is above 1100).
        t.note(f"window resized to 1280 x 800 before the profile opens: {app.resize(*WIDE)}")
        cell = t.wait(f"bob's message “{words}”", lambda: a16.message_cell(app, words), 20)
        kit.act_on_message(app, f"Show Profile on bob's “{words}”", lambda: a16.message_cell(app, words),
                           lambda query, found: app.ax("action", query, next(
                               (a for a in found.get("actions", []) if a.startswith("Name:Show Profile")), show)),
                           last_seen=cell["path"], read_back=True)
        problems += judge(t, app, name, "1280 x 800 with the right card", GUTTER, profile=True)
        t.note(f"window resized to 960 x 700 with the right card: {app.resize(*NARROW)}")
        problems += judge_in_place(t, app, name, "960 x 700 with the right card", 0)
    if problems:
        raise Fail(f"{len(problems)} layout distance(s) differ from DESIGN.md: " + " | ".join(problems))
