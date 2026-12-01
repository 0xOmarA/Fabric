"""K26. Switching what the rail shows happens in one frame (the owner's recording of 2026-11-24: "It's like we've got two
things moving, but they're not moving at the same rate"; DECISIONS.md, Motion).

alice has a room "Team" inside a space, and a direct chat with bob. The copy reads, in-app at every tick of a 60 Hz
timer (`axdrive rows-record start surfaces`, the rate of a test copy's frames), the rail's tiles and whether each draws
itself chosen, the list pane's background (its palette) and the list's header (the view it names), with any animation
running on their layers or a layer above them, from before each press until a second after it. Each step is a real
click on a rail tile (posted to the copy's own process; the copy never comes forward) or a menu key pressed in the
message box (in-app): DMs, Home, Mentions, DMs, the space, Home by click; ⇧⌘K, View › Home's ⌃⌘1, ⇧⌘M, ⌃⌘1, ⌘1, ⌃⌘1
by key. A press draws the tile's hover fill, never the chosen square, so a tick of a press counts no tile chosen twice.

At every tick of a step: exactly one tile is chosen and the list shows that tile's view (the DMs' header for DMs, the
space's name for the space, the Mentions list for Mentions), the background is the DMs' slate for DMs and the
workspace's for every other view, and nothing animates. The first tick that differs from the one before the press is
the final one: no tick after it, up to half a second after the press, differs from it. The row notes for each step how
many ticks passed between the press and the change.

On develop a40a0a385c (2026-11-24): a click on DMs marked DMs and turned the background slate while Home's rows still
showed, the rows came a read later, and the list pane's width eased for a quarter of a second; a space tile's ring
faded in. What it cannot see: anything between two ticks; a tick reads what the views hold for their next frame.
"""

from __future__ import annotations

import json
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import backends
import kit
import matrix
import rows_b14_b15_c4 as spaces
import rows_k22 as k22
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row

BOX = "role=AXTextArea;label=Message"
STEP = "the rail, the list pane's background and the list's header read in-app at every frame"
AFTER_S = 0.5
TAIL_S = 1.0


def record(app: kit.App, action: str) -> List[Dict[str, Any]]:
    """Starts the copy's per-frame read of its drawn surfaces, or stops it and returns its ticks."""
    if app.socket is None:
        raise kit.SetupError("the per-frame read of the surfaces is in-app: it needs a process the row launched")
    arguments = ("rows-record", "start", "surfaces") if action == "start" else ("rows-record", "stop")
    result = app.ax(*arguments, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the copy's per-frame read of its surfaces ({action}): {result.stderr.strip()}")
    if STEP not in app.row.in_app_steps:
        app.row.in_app_steps.append(STEP)
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def view_of_tile(label: str, space: str) -> str:
    """The view a chosen tile's label names."""
    for name in owner.TABS:
        if label == name or label.startswith(name + ","):
            return name
    return "space" if label == space or label.startswith(space + ",") else f"tile “{label}”"


def view_of_list(state: str, space: str) -> str:
    """The view the list's state names: the Mentions list, or its header's title."""
    if state == "mentions":
        return "Mentions"
    title = state[len("header "):] if state.startswith("header ") else state
    if title in ("Direct messages", "DMs"):
        return "DMs"
    return "space" if title == space else "Home"


def read(tick: Dict[str, Any], space: str) -> Tuple[str, List[str]]:
    """A tick as one line (the chosen tiles' views, the background, the list's view) and what is wrong in it."""
    if "surfaces" not in tick:
        raise Fail(f"tick {tick.get('tick')} carries no surfaces: the copy's driver does not read them per tick")
    surfaces = tick["surfaces"]
    chosen = sorted(view_of_tile(s["state"][: -len(" chosen")], space) for s in surfaces
                    if s["kind"] == "tile" and s["state"].endswith(" chosen"))
    washes = sorted({s["state"] for s in surfaces if s["kind"] == "wash"})
    lists = sorted({view_of_list(s["state"], space) for s in surfaces if s["kind"] == "list"})
    moving = sorted({key for s in surfaces for key in s.get("moving", [])})
    line = f"tile {'+'.join(chosen) or 'none'} | wash {'+'.join(washes) or 'none'} | list {'+'.join(lists) or 'none'}"
    wrong: List[str] = []
    if len(chosen) != 1:
        wrong.append(f"{len(chosen)} tiles chosen")
    elif lists != chosen:
        wrong.append(f"the {chosen[0]} tile with the list of {'+'.join(lists) or 'nothing'}")
    if chosen and washes != (["dms"] if chosen == ["DMs"] else ["workspace"]):
        wrong.append(f"the background {'+'.join(washes)} under {chosen[0]}")
    if moving:
        wrong.append(f"animating {moving}")
    return line, wrong


def judge(ticks: List[Dict[str, Any]], pressed_at: float, target: str, space: str) -> Tuple[List[str], str]:
    """The ticks of one step: every tick whole, one change after the press to `target`, nothing after it."""
    problems: List[str] = []
    lines = [(tick, *read(tick, space)) for tick in ticks]
    before = [entry for entry in lines if entry[0]["at"] < pressed_at]
    after = [entry for entry in lines if entry[0]["at"] >= pressed_at]
    if not before or not after:
        return [f"{len(before)} ticks before the press and {len(after)} after it"], ""
    start = before[-1][1]
    changed = next((entry for entry in after if entry[1] != start), None)
    for tick, line, wrong in lines:
        if wrong and len(problems) < 4:
            problems.append(f"tick {tick['tick']} ({tick['at']:.3f} s): {line}: {', '.join(wrong)}")
    if changed is None:
        problems.append(f"no tick in {TAIL_S} s after the press changed from “{start}”")
        return problems, f"{len(ticks)} ticks, nothing changed"
    final = changed[1]
    if not final.startswith(f"tile {target} |"):
        problems.append(f"the first change shows “{final}”, not {target}")
    window = [entry for entry in after if entry[0]["at"] <= changed[0]["at"] + AFTER_S]
    later = [entry for entry in window if entry[0]["tick"] > changed[0]["tick"] and entry[1] != final]
    if later:
        tick, line, _ = later[0]
        problems.append(f"tick {tick['tick']} ({tick['at']:.3f} s) differs again after the change: “{line}”")
    waited = sum(1 for entry in after if entry[0]["tick"] < changed[0]["tick"])
    summary = (f"{waited} ticks from the press to the change ({changed[0]['at'] - pressed_at:.3f} s), then "
               f"{len(window) - 1} ticks unchanged: “{start}” → “{final}”")
    return problems, summary


def step(t: Row, app: kit.App, what: str, target: str, space: str, act: Any) -> List[str]:
    """Records one step from before its press to a second after it, and judges it."""
    record(app, "start")
    started = time.monotonic()
    time.sleep(0.25)
    pressed_at = time.monotonic() - started
    act()
    time.sleep(TAIL_S)
    ticks = record(app, "stop")
    problems, summary = judge(ticks, pressed_at, target, space)
    t.note(f"{what}: {summary}" + (f"; WRONG: {problems}" if problems else ""))
    return [f"{what}: {p}" for p in problems]


def keys(app: kit.App, *tokens: str) -> None:
    """Presses `tokens` in the message box, in the copy's own process."""
    result = app.ax("keys", BOX, *tokens, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the keys {list(tokens)} in the message box: {(result.stderr or result.stdout).strip()}")


@row("K26", "Switching Home, DMs, Mentions or a space changes the tile, the list and its background in one frame",
     unlocked=True)
def k26(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    tag = secrets.token_hex(2)
    space_name = f"Studio {tag}"
    team = bob.create_room(f"Team {tag}", invite=[alice.user_id])
    alice.join(team)
    bob.send_text(team, "hello team")
    home = spaces.space(bob, space_name, invite=[alice.user_id])
    alice.join(home)
    spaces.place(bob, home, team)
    chat = k22.direct_chat(bob, [alice.user_id])
    alice.join(chat)
    bob.send_text(chat, "hi alice")
    alice.call("PUT", f"/_matrix/client/v3/user/{matrix.quote(alice.user_id)}/account_data/m.direct", {bob.user_id: [chat]})
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_listed(t, app, f"Team {tag}", 60)
    app.select(f"role=AXCell;label=Team {tag}")
    steps.wait_open(t, app, f"Team {tag}", 20)
    tiles = t.wait("the rail's tiles and the space", lambda: (lambda found: found if len(found) == 4 else None)(
        owner.rail_tiles(app, [space_name])), 60)

    def click(name: str) -> Any:
        return lambda: app.click(f"path={tiles[name]['path']}")

    problems: List[str] = []
    for what, target, act in (
            ("click DMs", "DMs", click("DMs")), ("click Home", "Home", click("Home")),
            ("click Mentions", "Mentions", click("Mentions")), ("click DMs from Mentions", "DMs", click("DMs")),
            ("click the space", "space", click(space_name)), ("click Home from the space", "Home", click("Home")),
            ("⇧⌘K", "DMs", lambda: keys(app, "shift+cmd+k")), ("⌃⌘1", "Home", lambda: keys(app, "ctrl+cmd+1")),
            ("⇧⌘M", "Mentions", lambda: keys(app, "shift+cmd+m")), ("⌃⌘1 from Mentions", "Home", lambda: keys(app, "ctrl+cmd+1")),
            ("⌘1", "space", lambda: keys(app, "cmd+1")), ("⌃⌘1 from the space", "Home", lambda: keys(app, "ctrl+cmd+1"))):
        problems += step(t, app, what, target, space_name, act)
        tiles = owner.rail_tiles(app, [space_name]) or tiles
    if problems:
        raise Fail(" | ".join(problems[:8]))
