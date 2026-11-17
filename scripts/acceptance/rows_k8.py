"""K8: THIS ROW JUDGES LAYOUT, NOT PIXELS. The assembled real window's frame, as Accessibility reports each part's
place and size, against DESIGN.md's numbers (principle 1, D1, D7, D38), at two window sizes. No picture of the screen is
taken (the owner's rule: no capture), so colour, type, glass and the likeness to Slack's pixels are the design renders'
(`Tests/FabricDesignTests/Scene/SlackReplicaRenders.swift`), not this row's.

The numbers, from DESIGN.md:
- the band (toolbar) is 40 pt: the rail starts 40 pt below the window's top;
- the rail is 72 pt wide on the window's leading edge;
- the list pane is 260 pt wide (D1) and meets the rail with no gap;
- the conversation card floats on 8 pt gutters (D38): 8 pt from the list pane, the band and the window's trailing
  and bottom edges; its header (title row and tab row) is 78 pt; the message box sits inside the card at its foot;
- a person's profile opens in the right card, 400 pt wide (D7), 8 pt from the conversation card and the window edge;
- below 980 pt the gutters go to zero and the cards meet the window's edges (D38); below 1100 pt, opening the right
  card collapses the list pane (D38).
Frames are compared within LAYOUT_SLACK points: Accessibility reports whole-point frames of views that may sit on
half points.
"""

from __future__ import annotations

import secrets
from typing import Any, Dict, List, Optional, Tuple

import kit
import rows_a16 as a16
import steps
from kit import Fail, Row, row

BAND, RAIL, LIST, HEADER, RIGHT_CARD, GUTTER = 40, 72, 260, 78, 400, 8
WIDE, NARROW = (1280, 800), (960, 700)  # above 1100 pt; below 980 pt
LAYOUT_SLACK = 2.0

Frame = Tuple[float, float, float, float]


def box(node: Optional[Dict[str, Any]]) -> Optional[Frame]:
    found = (node or {}).get("frame")
    return tuple(found) if found and len(found) == 4 and found[2] > 0 and found[3] > 0 else None  # type: ignore[return-value]


def parts(app: kit.App, name: str) -> Dict[str, Optional[Frame]]:
    """The frames of the window's parts in one read: the main window (titled for the open conversation), the rail
    ("Navigation"), the list pane (the table "Rooms"), the conversation header, the message box and the right card's
    profile ("Profile")."""
    tree = app.tree()
    window = next((n for n in tree if n["role"] == "AXWindow" and steps.plain_name(kit.name_of(n)) == name), None)
    inside = (window["path"] + "/") if window else ""
    mine = [n for n in tree if inside and n["path"].startswith(inside)]
    return {
        "window": box(window),
        "rail": box(next((n for n in mine if n["role"] == "AXGroup" and kit.named(n, "Navigation")), None)),
        "list": box(next((n for n in mine if n["role"] in ("AXTable", "AXOutline") and kit.named(n, "Rooms")), None)),
        "header": box(next((n for n in mine if n["role"] == "AXGroup" and kit.named(n, steps.HEADER)), None)),
        "box": box(next((n for n in mine if n["role"] == "AXTextArea"
                         and kit.name_of(n).startswith("Message")), None)),
        "profile": box(next((n for n in mine if n["role"] == "AXGroup" and kit.named(n, "Profile")), None)),
    }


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
    found = t.wait(f"the window's parts at {size}", lambda: (lambda p: p if p["window"] and p["rail"] and p["header"]
                                                             and (p["profile"] or not profile) else None)(parts(app, name)),
                   30)
    w, rail, listed, header, field, card = (found[k] for k in ("window", "rail", "list", "header", "box", "profile"))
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
    j.near("the conversation card's gutter to the list pane", header[0] - pane_right, gutter)
    j.near("the conversation card's gutter to the band", header[1] - (top + BAND), gutter)
    j.near("the conversation header's height", header[3], HEADER)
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
        j.near("the right card's width", None if card is None else card[2], RIGHT_CARD)
        j.near("the right card's gutter to the window's trailing edge", None if card is None else right - (card[0] + card[2]),
               gutter)
        j.near("the gutter between the conversation card and the right card", None if card is None else
               card[0] - (header[0] + header[2]), gutter)
    else:
        j.near("the conversation card's gutter to the window's trailing edge", right - (header[0] + header[2]), gutter)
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
    for size, gutter, label in ((WIDE, GUTTER, "1280 x 800"), (NARROW, 0, "960 x 700")):
        t.note(f"window resized to {label}: {app.resize(*size)}")
        problems += judge(t, app, name, label, gutter, profile=False)
    # The right card: bob's profile from his message's Show Profile, judged at both sizes.
    cell = t.wait(f"bob's message “{words}”", lambda: a16.message_cell(app, words), 20)
    show = next((a for a in cell.get("actions", []) if a.startswith("Name:Show Profile")), None)
    if show is None:
        problems.append(f"bob's message offers no Show Profile action ({cell.get('actions')}), so the right card was "
                        f"not judged")
    else:
        app.ax("action", f"path={cell['path']}", show)
        for size, gutter, label in ((WIDE, GUTTER, "1280 x 800 with the right card"),
                                    (NARROW, 0, "960 x 700 with the right card")):
            t.note(f"window resized to {label}: {app.resize(*size)}")
            problems += judge(t, app, name, label, gutter, profile=True)
    if problems:
        raise Fail(f"{len(problems)} layout distance(s) differ from DESIGN.md: " + " | ".join(problems))
