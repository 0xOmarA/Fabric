"""R11T: a theme brought in as a file (DESIGN.md 2.7.6, 3.24.9), in the real window.

With a conversation open, Settings › Appearance › Import Theme… brings in the made-up example theme Harbour
(`Tests/FabricDesignTests/Fixtures/harbour.json`, answered by the row's chooser folder, so no panel shows). Then, without a
relaunch: Appearance shows the Harbour card and its Remove button; the main window is the same window at the same frame, still showing
the conversation; and the rail's chosen tab tile draws Harbour's `railTileSelected` (read in the app from its layer,
never from the screen), where it drew Aubergine's white before. After a quit and a relaunch, before anything is
touched, the tile draws Harbour's colour again and the Harbour card and Remove button remain available. Remove takes the theme out and the
tile draws Aubergine's white again, at once.

What it cannot see, which the design suite's `aChosenThemeRedrawsEveryOpenWindowInPlace` does: every other pixel, and
Increase Contrast (the row does not change the Mac's accessibility settings).
"""

from __future__ import annotations

import secrets
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

import kit
from rows_d7 import close_settings
import rows_owner_1116 as owner
import steps
from kit import Fail, Row, row

HARBOUR = Path(__file__).resolve().parents[2] / "Tests/FabricDesignTests/Fixtures/harbour.json"
# Harbour's `railTileSelected`: #9ECBEA at 30 % in light and 25 % in dark.
HARBOUR_FILL = (0x9E / 255, 0xCB / 255, 0xEA / 255)
HARBOUR_ALPHAS = (0x4D / 255, 0x40 / 255)


def is_harbour_fill(colour: Any) -> bool:
    """Whether a colour read from a layer is Harbour's chosen tile fill, in light or dark."""
    return (isinstance(colour, list) and len(colour) == 4 and all(abs(c - h) < 0.01 for c, h in zip(colour[:3], HARBOUR_FILL))
            and any(abs(colour[3] - a) < 0.01 for a in HARBOUR_ALPHAS))


def home_fill(app: kit.App) -> Any:
    """The fill the rail's Home tile draws, from its layer."""
    tiles = owner.rail_tiles(app, [])
    if "Home" not in tiles:
        raise Fail("the rail shows no Home tile")
    return app.drawn(f"path={tiles['Home']['path']}", "the Home tile").get("background")


def main_window(app: kit.App) -> Optional[Dict[str, Any]]:
    """The main window: the widest window the app lists."""
    windows = [n for n in app.tree() if n["role"] == "AXWindow" and owner.frame(n)]
    return max(windows, key=lambda n: owner.frame(n)[2], default=None)  # type: ignore[index]


def open_appearance(t: Row, app: kit.App) -> None:
    """Opens Settings from the app menu and presses Appearance in its sidebar."""
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    steps.select_settings_row(t, app, "Appearance")
    tools = app.wait_for("the Theme Tools disclosure", 20, role="AXDisclosureTriangle", exact="Theme Tools")
    if not app.find(role="AXButton", exact="Import Theme…"):
        app.press(f"path={tools['path']}")
        app.wait_for("Import Theme in the expanded tools", 15, role="AXButton", exact="Import Theme…")


def harbour_chosen(app: kit.App) -> bool:
    """Only imported themes offer Remove. The Home tile verifies the active palette."""
    tree = app.tree()
    return bool(kit.find_named(tree, "AXButton", "Harbour") and kit.find_named(tree, "AXButton", "Remove"))


def close_appearance(t: Row, app: kit.App) -> None:
    """Preferences makes the rail inaccessible until its sheet has closed."""
    close_settings(t, app)
    t.wait("the rail is accessible after Preferences closes", lambda: "Home" in owner.rail_tiles(app, []), 10)


@row("R11T", "A theme brought in through Appearance redraws the open window in place and is drawn again after a relaunch",
     unlocked=True)
def r11t(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    env = t.choose_files(HARBOUR)
    app = t.launch(agent=False, extra_env=env)
    steps.sign_in(t, app, server, alice)
    name = f"Harbour room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    text = "The theme comparison keeps this wrapped message and its reading position in the same place. " * 7
    bob.send_text(room, text.strip())
    row_frame = lambda: owner.frame(app.find(role="AXCell", label="The theme comparison keeps this wrapped message"))
    row_before = t.wait("the wrapped message is visible", row_frame, 20)

    before = home_fill(app)
    window = main_window(app)
    t.check(owner.is_selected_fill(before), f"before: the Home tile draws Aubergine's chosen white ({before})")
    t.check(window is not None, "the main window is listed")
    frame_before: Optional[Tuple[float, ...]] = owner.frame(window)

    open_appearance(t, app)
    t.check(bool(app.find(role="AXButton", exact="Aubergine")) and not harbour_chosen(app), "Appearance starts on Aubergine")
    app.press("role=AXButton;label=Import Theme…")
    t.wait("the Harbour card and Remove action", lambda: harbour_chosen(app), 20)
    close_appearance(t, app)
    after = t.wait("the Home tile to draw Harbour's chosen fill", lambda: (lambda f: f if is_harbour_fill(f) else None)(home_fill(app)), 10)
    window_after = main_window(app)
    t.check(owner.frame(window_after) == frame_before, f"the main window kept its frame ({frame_before} → {owner.frame(window_after)})")
    t.check(row_frame() == row_before, "the wrapped message kept its width, height and reading position")
    steps.wait_open(t, app, name)
    t.note(f"after the import, without a relaunch: the Home tile draws {after}; the conversation “{name}” is still open")

    app.quit()
    app = t.launch(agent=False, extra_env=env)
    relaunched = t.wait("after the relaunch, the Home tile drawn", lambda: (lambda f: f if f is not None else None)(home_fill(app)), 60)
    t.check(is_harbour_fill(relaunched), f"after the relaunch the Home tile draws Harbour's fill before anything is touched ({relaunched})")
    open_appearance(t, app)
    t.wait("the Harbour card and Remove action after relaunch", lambda: harbour_chosen(app), 20)
    app.press("role=AXButton;label=Remove")
    t.wait("the Harbour card to disappear", lambda: not app.find(role="AXButton", exact="Harbour"), 20)
    close_appearance(t, app)
    back = t.wait("the Home tile to draw Aubergine's white again", lambda: (lambda f: f if owner.is_selected_fill(f) else None)(home_fill(app)), 10)
    t.note(f"after Remove the Home tile draws {back}")
