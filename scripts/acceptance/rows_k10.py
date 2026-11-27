"""K10. A first click from another app acts (batch B24, the lead's decision 4 of 2026-11-13).

A test copy is never the active application, so every real click the driver posts to it is a click from another app:
AppKit spends it on bringing the window forward unless the view under it takes the first click
(`acceptsFirstMouse(for:)`). So one real click on the conversation header's Threads tab must select the tab (AppKit's
buttons take the first click by themselves), and one real click on the list header's scope name must open its menu,
which only `FirstClick.swift` makes happen: run on an app without it, that click does nothing.

    scripts/acceptance.sh --only K10
"""

from __future__ import annotations

from typing import Any, Dict, List

import kit
import steps
from kit import Fail, Row, row

ROOM = "First click"


def tab_selected(app: kit.App, name: str) -> bool:
    node = app.find(role="AXRadioButton", label=name)
    return bool(node) and str(node.get("value")) in ("1", "True", "true")


def open_menus(app: kit.App) -> List[Dict[str, Any]]:
    """The menus open in the copy: an AppKit menu, or a menu card (`fabric.menu-card`) since the menus became cards."""
    return [n for n in app.tree() if n["role"] == "AXMenu" or n.get("identifier") == "fabric.menu-card"]


@row("K10", "A first click from another app selects a header tab and opens the scope menu", unlocked=True)
def k10(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, ROOM)
    bob.send_text(room, "a first message")
    steps.wait_transcript_shows(t, app, ROOM, "a first message", timeout=60)
    t.note(f"signed in; “{ROOM}” ({room}) is open with bob's message; a test copy is never the active app, so each "
           f"real click below is a first click from another app")
    failures: List[str] = []

    # The Threads tab: one real click selects it.
    before = tab_selected(app, "Threads")
    app.click("role=AXRadioButton;label=Threads")
    try:
        t.wait("the Threads tab to be selected after one real click on it", lambda: tab_selected(app, "Threads"), 10)
        t.note(f"one real click on the Threads tab selected it (selected before: {before})")
    except Fail:
        failures.append("a person coming from another app who clicks the Threads tab once sees nothing happen: the "
                        "tab is still not selected after one real click")
    app.click("role=AXRadioButton;label=Messages")
    try:
        t.wait("the Messages tab to be selected again", lambda: tab_selected(app, "Messages"), 10)
    except Fail:
        failures.append("one real click on the Messages tab did not select it")

    # The list header's scope name: one real click opens its menu. It is a plain view, which AppKit would spend the
    # first click on bringing the window forward for; FirstClick.swift makes it take the click.
    # The list header holds the window's one menu button (the scope's), named by its account or space.
    scopes = [n for n in app.tree() if n.get("role") == "AXMenuButton"]
    scope = scopes[0] if len(scopes) == 1 else None
    name = (scope.get("description") or scope.get("title") or scope.get("label") or "") if scope else ""
    if scope is None:
        failures.append(f"the window shows {len(scopes)} menu buttons, not the list header's scope name alone")
    else:
        app.click(f"path={scope['path']}")
        try:
            t.wait("the scope's menu to open after one real click on the scope name", lambda: open_menus(app), 10)
        except Fail:
            failures.append(f"a person coming from another app who clicks the list header's scope name "
                            f"“{name}” once sees nothing happen: no menu opened after one real click")
        else:
            # Since 11-27 (critique-1124-menus-as-cards) the menu is a card: its items name themselves by their
            # description, and it closes on a click outside it, not on AXCancel (which still closes an AppKit menu).
            items = [n.get("title") or n.get("description") for n in app.tree()
                     if n["role"] == "AXMenuItem" and (n.get("title") or n.get("description"))]
            t.note(f"one real click on the scope name “{name}” ({scope['path']}) opened its menu: {items[:8]}")
            app.ax("action", "role=AXMenu", "AXCancel", check=False)
            if open_menus(app):
                app.click("role=AXRadioButton;label=Messages")
            try:
                t.wait("the scope's menu to close", lambda: not open_menus(app), 10)
            except Fail:
                t.note("the scope's menu stayed open after AXCancel and a real click outside it (the row ends here)")

    # A link in the message is not clicked: its Accessibility element keeps the frame of its first layout (it stays at
    # the same place when a later message moves the link up) and says it is not enabled, so a click at its frame does
    # not land on the link. FirstClickTests checks the link in the real window instead.
    if failures:
        raise Fail("; ".join(failures))
