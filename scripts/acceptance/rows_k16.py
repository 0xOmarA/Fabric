"""K16. The space rail rests on whole tiles (rail-rests-on-whole-tiles 93a75013e7): no tile is ever left cut by the rail's
edges once a scroll has ended, also after a mouse wheel notch that moves nothing up or down.

The rail shows its tiles on a fixed pitch in a region sized to whole pitches, so at rest every tile it shows lies wholly
inside the region. alice belongs to 24 spaces, more than the rail shows in a window 1000 by 560. Everything is driven
from outside, by events posted to the copy's own process (the copy never comes forward, the pointer never moves):

1. at rest after sign-in, no tile is cut;
2. a wheel notch of 0 lines over the rail (what a one-line notch reads as under some of the Mac's scroll settings; before
   the fix AppKit began a live scroll from it that never ended), then the last space chosen through Accessibility: the
   rail scrolls the chosen tile into view, and it shows whole, with no tile cut;
3. two wheel notches of one line each towards the rail's start: the rail moves whole pitches, no tile is cut;
4. a precise scroll of 70 points (a trackpad's): when it settles, no tile is cut.

Each step must move the rail; a step that leaves it where it was fails as proving nothing.

What the row cannot show: the fault itself. The fix's note says a one-line notch read as a delta of 0 on this Mac only
under its scroll settings of that afternoon; on 2026-11-18 at 16:52 a posted one-line notch moved the rail a pitch, and the
row passed against develop 4d7ede66f4's app, without the fix, too. So the notch of 0 lines here is posted as the closest
event a row can make, and the fix's own test (SideListsTests, which drives a notch through the rail's step) stays the
proof of it. Also not seen: how the rail moves between two reads, and the drawn ring of the chosen tile.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional, Sequence, Tuple

import kit
import rows_b14_b15_c4 as spaces
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row

SPACES = 24
SLACK = 1.0


def frame(node: Optional[Dict[str, Any]]) -> Optional[Tuple[float, float, float, float]]:
    found = (node or {}).get("frame")
    return tuple(found) if found and len(found) == 4 else None  # type: ignore[return-value]


def cut_tiles(tiles: Dict[str, Sequence[float]], region: Sequence[float], slack: float = SLACK) -> List[str]:
    """The tiles (name -> frame [x, y, width, height]) that the region's top or bottom edge cuts: a tile that reaches into
    the region but not wholly inside it. A tile wholly above or below the region is scrolled out of view, not cut."""
    top, bottom = region[1], region[1] + region[3]
    cut = []
    for name, box in tiles.items():
        above, below = box[1] + box[3] <= top + slack, box[1] >= bottom - slack
        if not (above or below) and (box[1] < top - slack or box[1] + box[3] > bottom + slack):
            cut.append(name)
    return cut


def region_of(tree: List[Dict[str, Any]], tiles: Dict[str, Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    """The rail's scrolling region: the innermost scroll area that holds every space tile."""
    paths = [t["path"] for t in tiles.values()]
    holders = [n for n in tree if n["role"] == "AXScrollArea" and paths and all(p.startswith(n["path"] + "/") for p in paths)]
    return max(holders, key=lambda n: n["path"].count("/"), default=None)


@row("K16", "The space rail rests on whole tiles: no tile is left cut by its edges after a scroll, also after a wheel "
            "notch that moves nothing", unlocked=True)
def k16(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    names = [f"Rail {i:02d} {tag}" for i in range(SPACES)]
    for name in names:
        spaces.space(alice, name)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    t.wait(f"the rail to show all {SPACES} spaces", lambda: len(owner.rail_tiles(app, names)) >= SPACES, 90)
    t.note(f"window resized: {app.resize(1000, 560)}")
    time.sleep(1)
    problems: List[str] = []

    def read(when: str) -> Dict[str, Tuple[float, float, float, float]]:
        tree = app.tree()
        nodes = {name: node for name, node in owner.rail_tiles(app, names).items() if name in names}
        region = region_of(tree, nodes)
        if region is None:
            raise Fail(f"{when}: no scroll area holds the rail's space tiles")
        box = frame(region)
        tiles = {name: frame(node) for name, node in nodes.items() if frame(node)}
        shown = [name for name, b in tiles.items() if box and b[1] + b[3] > box[1] and b[1] < box[1] + box[3]]
        cut = cut_tiles(tiles, box) if box else ["(the region has no frame)"]
        t.note(f"{when}: the rail's region {box}; {len(shown)} tiles show: "
               + ", ".join(f"{name} {tiles[name]}" for name in shown) + f"; cut: {cut or 'none'}")
        if cut:
            problems.append(f"{when}: the rail rests with {len(cut)} tile(s) cut by its edges: "
                            + ", ".join(f"{name} at {tiles[name]}" for name in cut if name in tiles))
        state["shown"] = shown
        return tiles

    def region_path() -> str:
        found = region_of(app.tree(), {n: v for n, v in owner.rail_tiles(app, names).items() if n in names})
        if found is None:
            raise Fail("no scroll area holds the rail's space tiles")
        return found["path"]

    state: Dict[str, List[str]] = {"shown": []}

    def moved(before: List[str], when: str) -> None:
        if state["shown"] == before:
            problems.append(f"{when}: the rail did not move (it shows {before}), so this step proves nothing")

    tiles = read("at rest after sign-in")
    if len(state["shown"]) >= SPACES:
        raise Fail(f"the rail shows all {SPACES} spaces at once, so it cannot be scrolled; the row needs a shorter window")
    app.scroll(f"path={region_path()}", by=0, lines=True)
    # The tile farthest from the region's view: the rail must scroll to bring it in when it is chosen.
    hidden = [name for name in names if name not in state["shown"] and name in tiles]
    far = max(hidden, key=lambda name: abs(tiles[name][1] - tiles[state["shown"][0]][1]) if state["shown"] else 0)
    before = list(state["shown"])
    tile = t.wait(f"the tile of “{far}”", lambda: owner.rail_tiles(app, names).get(far), 10)
    app.press(f"path={tile['path']}")
    steps.wait_shows_anywhere(t, app, far, 20)
    time.sleep(1.5)
    read(f"after a notch of 0 lines and “{far}”, out of view, chosen")
    if far not in state["shown"]:
        problems.append(f"the chosen space “{far}” is not in view after it was chosen (the rail shows {state['shown']})")
    moved(before, f"choosing “{far}”")
    # Back towards where the rail was: down (content up, `by` > 0) when the chosen tile lies above the earlier view.
    towards = 1 if before and tiles[far][1] < tiles[before[0]][1] else -1
    before = list(state["shown"])
    app.scroll(f"path={region_path()}", by=towards * 2, lines=True)
    time.sleep(1.5)
    read(f"after two notches of one line {'down' if towards > 0 else 'up'}")
    moved(before, "two line notches")
    before = list(state["shown"])
    app.scroll(f"path={region_path()}", by=towards * 70)
    time.sleep(2)
    read("after a precise scroll of 70 points settled")
    moved(before, "a precise scroll of 70 points")
    if problems:
        raise Fail(" | ".join(problems))
