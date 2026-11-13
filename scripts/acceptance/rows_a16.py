"""Row A16, the basic path, with a person's own clicks: sign in, open a conversation, click the message box, type and
send, click another conversation and send there, right-click a conversation and a message, quit.

Every click is a real one (`app.click`, `app.right_click`): mouse-down and mouse-up posted to the test copy's own process
at the middle of the element, so the app's own hit testing decides what is reached, as for the owner's mouse. A test copy
is never the active application, so each click is the first click on an inactive window, as the owner's first click is
after working in another app. Text goes in through Accessibility (`app.set`): keystrokes stay forbidden. Each failure
says what a person would have seen.
"""

from __future__ import annotations

import json
import time
from typing import Any, Dict, List, Optional

import kit
import steps
from kit import Fail, Row, row

BOX = "role=AXTextArea;label=Message"
FIRST = "Basic Path One"
SECOND = "Basic Path Two"


def keyboard(app: kit.App) -> Optional[Dict[str, Any]]:
    """The element that has the keyboard in the app (its focused element), or None."""
    result = app.ax("focused", check=False)
    lines = [line for line in result.stdout.splitlines() if line.startswith("{")]
    return json.loads(lines[0]) if result.returncode == 0 and lines else None


def box_has_keyboard(app: kit.App) -> Optional[str]:
    """Evidence that the message box's text area has the keyboard: it reports itself focused and it is the app's
    focused element (the window's first responder); None otherwise."""
    box = app.find(role="AXTextArea", label="Message")
    focused = keyboard(app)
    if box and box.get("focused") and focused and focused.get("role") == "AXTextArea" and focused.get("frame") == box.get("frame"):
        return f"the box “{box.get('description') or box.get('title') or box.get('placeholder')}” has the keyboard " \
               f"(focused, the app's focused element, selection {focused.get('selectedRange')})"
    return None


def keyboard_off_box(app: kit.App) -> Optional[str]:
    """Moves the keyboard off the message box through Accessibility, as when the person last used the conversation list,
    so that what gives the box the keyboard afterwards can only be the click; returns where it went, None if it could
    not be moved."""
    for query in ("role=AXOutline", "role=AXTable", "role=AXList", "role=AXTextField"):
        if app.ax("focus", query, check=False).returncode == 0 and not box_has_keyboard(app):
            return describe_keyboard(app)
    return None


def describe_keyboard(app: kit.App) -> str:
    focused = keyboard(app)
    if not focused:
        return "nothing in the window has the keyboard"
    return f"the keyboard is on {focused.get('role')} “{focused.get('description') or focused.get('title') or focused.get('value', '')[:40]}”"


def send(t: Row, app: kit.App, room: str, author: Any, text: str, where: str) -> str:
    """Text into the box (Accessibility), Send pressed with a real click; the message in the timeline and at the
    server."""
    app.set(BOX, text)
    app.press("role=AXButton;exact=Send", real_click=True)
    try:
        t.wait(f"“{text}” in {where}'s timeline", lambda: [n for n in app.tree() if n["role"] == "AXCell" and text in
                                                         (n.get("description", "") + n.get("title", "") + n.get("value", ""))], 30)
    except Fail:
        raise Fail(f"A person who clicked Send in {where} would not see the message “{text}” appear in the conversation") from None
    try:
        found = t.wait(f"“{text}” at the server", lambda: [m for m in author.texts(room) if m["body"] == text]
               or [e for e in author.messages(room) if e.get("type") == "m.room.encrypted" and e.get("sender") == author.user_id
                   and e.get("event_id") not in t.seen_events], 90)
    except Fail:
        raise Fail(f"The message “{text}” showed in {where} but never reached the server: the other person would never get it") from None
    t.seen_events.add(found[0]["event_id"])
    t.note(f"“{text}” sent from {where} with a real click on Send: in the timeline and at the server")
    return found[0]["event_id"]


def start_edit(t: Row, app: kit.App, text: str) -> Optional[str]:
    """Starts an edit of the message showing `text` by a route a person has, in this order: an Edit button in its cell
    (a real click); Edit in what a real right-click on it opens (the app's card at the pointer, or a menu); the menu
    bar's Conversation › Edit Last Message; an Edit action of the cell. Returns the route taken, None when there is
    none."""
    cell = app.find(role="AXCell", label=text)
    if cell is None:
        return None
    buttons = [n for n in app.tree() if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXButton"
               and "edit" in (n.get("title", "") + n.get("description", "")).lower()]
    if buttons:
        app.click(f"path={buttons[0]['path']}")
        return f"a real click on the message's {buttons[0].get('title') or buttons[0].get('description')} button"
    before = {n["path"] for n in app.tree()}
    app.right_click(f"role=AXCell;label={text}")
    try:
        offered = t.wait("Edit in what the right-click opened", lambda: [
            n for n in app.tree() if n["role"] in ("AXButton", "AXMenuItem") and n["path"] not in before
            and (n.get("title") or n.get("description") or "").lower().startswith("edit")], 5)
        app.ax("press", f"path={offered[0]['path']}")
        return f"{offered[0].get('title') or offered[0].get('description')} in what a real right-click on the message opened"
    except Fail:
        app.ax("action", "role=AXMenu", "AXCancel", check=False)
    if app.ax("menu", "Conversation/Edit Last Message", check=False).returncode == 0:
        return "the menu bar's Conversation › Edit Last Message"
    actions = [a for a in cell.get("actions", []) if "edit" in a.lower()]
    if actions:
        app.ax("action", f"role=AXCell;label={text}", actions[0])
        return f"the message's action {actions[0]!r}"
    return None


EDITOR_OPENED = "Edit opened the message's editor"


def opened_notice(t: Row, watch: Any) -> Optional[str]:
    """The app's own notice that Edit opened the message's editor in its row (category ui), from a log stream started
    before the edit, waiting up to 10 s more for it (the stream delivers entries a little late on a busy Mac)."""
    deadline = time.monotonic() + 10
    while True:
        found = watch.matching(lambda e: EDITOR_OPENED in e.get("eventMessage", ""))
        if found or time.monotonic() > deadline:
            return found[0]["eventMessage"] if found else None
        time.sleep(0.5)


def edit(t: Row, app: kit.App, room: str, author: Any, original: str, event: str, text: str) -> None:
    """Edits the message `original` (event `event`) into `text` as a person would; requires the edit at the server
    and the new text in the timeline."""
    watch = t.watch_log(f'processID == {app.pid} AND eventMessage CONTAINS "{EDITOR_OPENED}"')
    route = start_edit(t, app, original)
    if route is None:
        raise Fail(f"A person could not start editing the message “{original}”: no Edit on its bar, in what a right-click "
                   "opens, in the menu bar (Conversation › Edit Last Message) or among its actions")
    try:
        editor = t.wait("the message's editor", lambda: [n for n in app.tree() if n["role"] == "AXTextArea"
                                                         and n.get("value") == original], 10)[0]
    except Fail:
        notice = opened_notice(t, watch)
        if notice:
            raise Fail(f"The editor of “{original}” opened ({route}; the app's log: “{notice}”) but cannot be reached "
                       "through Accessibility, so the row could not edit; a person with a mouse probably can") from None
        raise Fail(f"A person who chose Edit on “{original}” ({route}) would see no editor holding its text (and the "
                   "app's log does not say it opened one)") from None
    app.set(f"path={editor['path']}", text)
    save = app.find(role="AXButton", exact="Save")
    if save is None:
        raise Fail(f"A person editing “{original}” would find no Save button to finish the edit")
    app.click("role=AXButton;exact=Save")

    def replaced() -> bool:
        for e in author.messages(room):
            relation = e.get("content", {}).get("m.relates_to", {})
            if relation.get("rel_type") == "m.replace" and relation.get("event_id") == event and e.get("sender") == author.user_id:
                new = e.get("content", {}).get("m.new_content", {}).get("body")
                return e.get("type") == "m.room.encrypted" or new == text
        return False

    try:
        t.wait(f"the edit of “{original}” at the server", replaced, 60)
    except Fail:
        raise Fail(f"The edit of “{original}” never reached the server: the other person would still read the old text") from None
    try:
        t.wait(f"“{text}” in the timeline", lambda: app.find(role="AXCell", label=text), 20)
    except Fail:
        raise Fail(f"A person who saved the edit would still see “{original}” in the conversation") from None
    t.note(f"“{original}” edited into “{text}” through {route} and a real click on Save: at the server (m.replace) and in "
           "the timeline")


POPUP_MENU_LAYER = 101


def open_menus(app: kit.App) -> List[Dict[str, Any]]:
    """The copy's windows at the pop-up menu level: an open context menu, as the window server shows it."""
    return [w for w in kit.windows() if w["pid"] == app.pid and w["layer"] == POPUP_MENU_LAYER]


def close_menu(t: Row, app: kit.App) -> bool:
    """Closes the copy's open context menu: AXCancel on its menus, then, if it is still open after 2 s, a real left
    click on the copy's own window's title bar, as a person dismisses a menu (never a key, never a click outside the
    copy). True when no menu window of the copy is left."""
    for node in [n for n in app.tree() if n["role"] == "AXMenu"]:
        app.ax("action", f"path={node['path']}", "AXCancel", check=False)
    try:
        t.wait("the menu to close after AXCancel", lambda: not open_menus(app), 2)
        return True
    except Fail:
        pass
    window = next((n for n in app.tree(1) if n["role"] == "AXWindow" and n.get("frame")), None)
    if window is not None:
        app.click(f"path={window['path']}", at=(window["frame"][2] / 2, 6))
    try:
        t.wait("the menu to close after a click on the window's title bar", lambda: not open_menus(app), 3)
        t.note("the menu ignored AXCancel and closed with a real click on the window's title bar")
        return True
    except Fail:
        return False


def menu_after_right_click(t: Row, app: kit.App, target: str, what: str) -> None:
    """A real right-click on `target`: a menu opens (a pop-up menu window of the copy); it holds at least the items the
    app says that element's menu holds when the in-app step can read them, and at least one item when the app builds the
    menu only as it opens; it closes again."""
    if open_menus(app) and not close_menu(t, app):
        raise Fail(f"a menu of the app stayed open before the right-click on {what}")
    app.right_click(target)
    try:
        t.wait(f"the menu of {what} after a right-click", lambda: open_menus(app), 10)
    except Fail:
        raise Fail(f"A person who right-clicked {what} would see no menu") from None
    shown = [n.get("title") for n in app.tree() if n["role"] == "AXMenuItem" and n.get("title")]
    if not close_menu(t, app):
        raise Fail(f"The menu of {what} stayed open: neither AXCancel nor a click on the window's title bar closed it, "
                   f"so a person would have to press Escape")
    try:
        claimed: Optional[List[str]] = [i["title"] for i in app.in_app_menu_items(target, what)
                                        if not i.get("separator") and not i.get("hidden") and i.get("title")]
    except Fail as failure:
        claimed = None
        t.note(f"the app's own list for {what} cannot be read without opening the menu ({str(failure)[:160]})")
    if claimed is None:
        t.check(bool(shown), f"a right-click on {what} opened its menu: {shown}" if shown else
                f"A person who right-clicked {what} would see a menu Accessibility shows no item of")
        return
    missing = [title for title in claimed if title not in shown]
    t.check(bool(claimed) and not missing, f"a right-click on {what} opened its menu with every item the app claims "
                                           f"({claimed}): {shown}" if claimed and not missing else
            f"A person who right-clicked {what} would see a menu without {missing} (it showed {shown}; the app claims {claimed})")


@row("A16", "The basic path: click the box, send, switch conversations, right-click, quit", unlocked=True)
def a16(t: Row) -> None:
    t.seen_events = set()
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    first = steps.open_room(t, app, alice, bob, FIRST)
    second = bob.create_room(SECOND, invite=[alice.user_id])
    alice.join(second)
    steps.wait_shows(t, app, SECOND, timeout=30)
    t.note(f"signed in; “{FIRST}” is open and “{SECOND}” is in the sidebar")

    failures: List[str] = []

    # 2. The first click on the message box gives it the keyboard. Before it, the keyboard is moved off the box, so the
    # click alone can give it back.
    elsewhere = keyboard_off_box(app)
    if elsewhere is None:
        raise Fail("the row could not move the keyboard off the message box before clicking it, so a click could prove "
                   f"nothing ({describe_keyboard(app)})")
    t.note(f"before the click on the message box, {elsewhere}")
    app.click(BOX)
    try:
        evidence = t.wait("the message box to have the keyboard after a click on it", lambda: box_has_keyboard(app), 5)
        t.note(f"a real click on the message box: {evidence}")
    except Fail:
        failures.append(f"step 2: A person who clicked the message box would have no cursor in it and their typing "
                        f"would go elsewhere: after a real click on the box, {describe_keyboard(app)}")

    # 3. Text in, Send with a real click: in the timeline and at the server.
    original = f"basic path one {int(time.time())}"
    event = send(t, app, first, alice, original, f"“{FIRST}”")

    # 3b. Edit that message as a person would; the edit at the server and in the timeline.
    try:
        edit(t, app, first, alice, original, event, f"basic path one edited {int(time.time())}")
    except Fail as failure:
        failures.append(f"step 3b: {failure}")

    # 4. A real click on another conversation: it opens, and the box takes the keyboard without another click, as in
    # Slack, where switching channels leaves the cursor in the message box.
    app.click(f"role=AXCell;label={SECOND}")
    try:
        app.wait_for(f"“{SECOND}” to open after a click on its row", 15, role="AXTextArea", label=SECOND)
        opened = True
    except Fail:
        failures.append(f"step 4: A person who clicked “{SECOND}” in the sidebar would still see “{FIRST}”: the click "
                        "did not open it")
        opened = False
        # The rest of the path still runs: the conversation is opened through Accessibility, and the keyboard check of
        # this step, which needs the click to have opened it, is not made.
        app.select(f"role=AXCell;label={SECOND}")
        app.wait_for(f"“{SECOND}” to open", 15, role="AXTextArea", label=SECOND)
        t.note(f"step 4: “{SECOND}” opened through Accessibility after the click failed; whether its box takes the "
               "keyboard after a click on the row is not checked")
    if opened:
        try:
            evidence = t.wait(f"the message box of “{SECOND}” to have the keyboard", lambda: box_has_keyboard(app), 5)
            t.note(f"a real click on “{SECOND}” in the sidebar opened it and {evidence}")
        except Fail:
            failures.append(f"step 4: A person who switched to “{SECOND}” would have to click the message box before "
                            f"typing, unlike Slack: after the click on its row, {describe_keyboard(app)}")
    send(t, app, second, alice, f"basic path two {int(time.time())}", f"“{SECOND}”")

    # 5. Right-clicks: a conversation's row and a message each open their menu with what the app claims.
    for target, what in ((f"role=AXCell;label={FIRST}", f"the sidebar row “{FIRST}”"),
                         ("role=AXCell;label=basic path two", "the message just sent")):
        try:
            menu_after_right_click(t, app, target, what)
        except Fail as failure:
            failures.append(f"step 5: {failure}")

    # 6. Quit from the menu: the process ends, nothing of the copy runs but the background agent, and the Dock shows the
    # app as not running (read for up to 10 s: the Dock catches up with an app's end a little after it).
    agent = t.agent_pid()
    try:
        took = app.quit()
        others = lambda: [p for p in kit.processes_under(t.app_folder) if p != agent]  # noqa: E731
        try:
            t.wait("nothing of the copy to run but its agent after Quit", lambda: not others(), 15)
            t.note(f"Quit from the menu ended the app in {took:.1f} s and nothing of the copy runs but its agent (pid {agent})")
        except Fail:
            failures.append(f"step 6: After Quit from the menu, parts of the app kept running in the background besides "
                            f"its agent: {[(p, kit.executable(p).rsplit('/', 1)[-1]) for p in others()]}")
    except Fail:
        failures.append("step 6: A person who chose Quit from the menu would still see the app running 20 s later")

    def tile() -> Optional[Dict[str, Any]]:
        dock = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False).stdout.strip()
        return json.loads(dock) if dock.startswith("{") else None

    try:
        t.wait("the Dock to show the app as not running after Quit", lambda: (lambda d: d is None or not d.get("running"))(tile()), 10)
        t.note("the Dock shows the app as not running after Quit")
    except Fail:
        failures.append(f"step 6: A person would still see the app as running in the Dock 10 s after Quit: {tile()}")
    if failures:
        raise Fail(f"{len(failures)} step(s) of the basic path failed: " + " | ".join(failures))
