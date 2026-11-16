"""Row A16, the basic path, with a person's own clicks: sign in, open a conversation, click the message box, type and
send, click another conversation and send there, edit and react to that message (reported), right-click a conversation
and a message, click Try Again on a message the server refused and Save Changes in Room Settings (reported: each click
from another app sends and saves nothing, the press after it does), quit and read the Dock at 2, 10 and 60 s. The app
reaches its server through a proxy of the row's (row D8's), which refuses one message for step 7.

Every click is a real one (`app.click`, `app.right_click`): mouse-down and mouse-up posted to the test copy's own process
at the middle of the element, so the app's own hit testing decides what is reached, as for the owner's mouse. A test copy
is never the active application, so each click is the first click on an inactive window, as the owner's first click is
after working in another app. Text goes in through Accessibility (`app.set`): keystrokes stay forbidden. Each failure
says what a person would have seen.

A failed click is explained by the in-app driver (`first-click`: the view the window's hit test finds and whether it takes
a first click). The first in-app request turns on, for the rest of the run, what VoiceOver turns on in the app
(`AXEnhancedUserInterface`), so no in-app request comes before the must-pass clicks of steps 2 and 4: step 2's
explanation is read after step 4, and the edit and the reaction come after it.
"""

from __future__ import annotations

import json
import time
from http.server import BaseHTTPRequestHandler
from types import SimpleNamespace
from typing import Any, Dict, List, Optional

import kit
import rows_b11 as b11
import steps
from kit import Fail, Row, row
from rows_d8 import Proxy

BOX = "role=AXTextArea;label=Message"
FIRST = "Basic Path One"
DOCK_READINGS = (2, 10, 60)
DOCK_STAYS = 10
FIRST_CLICKS = ("every click in this row is a first click on a window that is not in front; clicks made while Fabric is "
                "in front are not tested here")
FIRST_CLICK_MEANING = ("this was a first click on a window that is not in front, so a person coming from another app would "
                       "have to click twice (the first click only brings Fabric to the front); a person already working in "
                       "Fabric is not tested here")
SECOND = "Basic Path Two"


def what_the_click_met(app: kit.App, query: str, control: bool = False) -> str:
    """Why a real click at the middle of `query`'s element did what it did, read in the app (`axdrive first-click`, in-app):
    the view the window's own hit test finds there and whether it takes a first click. A view that does not is the code
    that swallowed the click: the click only brings Fabric to the front, as for a person coming from another app."""
    result = app.ax("first-click", query, check=False, backend=kit.backends.IN_APP)
    lines = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    if result.returncode != 0 or not lines:
        return f"what the click met could not be read in the app ({(result.stderr.strip() or 'no answer')[:160]})"
    summary, chain = lines[0], lines[1:]
    app.row.note(f"first-click {query}: " + " ".join(json.dumps(line, sort_keys=True) for line in lines))
    views = " in ".join(f"{c['class']}{' (takes a first click)' if c.get('acceptsFirstMouse') else ''}" for c in chain)
    if control and not any("Button" in c["class"] or "Control" in c["class"] for c in chain):
        return (f"the click at the middle of what Accessibility calls that control lands on {summary.get('hit')} ({views}), "
                "not on a control: the control is drawn somewhere other than where Accessibility says, or another view "
                "lies over it, so a person's click there would miss it too")
    if summary.get("delivered"):
        return (f"the window's hit test finds {summary.get('hit')}, which takes a first click, so the mouse-down reached it "
                f"({views}); what it then did with the click is the fault, not the window being behind")
    return (f"the window's hit test finds {summary.get('hit')}, which does not take a first click, so AppKit drops the "
            f"mouse-down ({views}); {FIRST_CLICK_MEANING}")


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


def messages_table(app: kit.App) -> Optional[str]:
    """The path of the open conversation's transcript (the AXTable "Messages"). Only there is a message's element: the
    sidebar's rows hold a conversation's name and its last message too, and come first in the tree."""
    return next((n["path"] for n in app.tree() if n["role"] == "AXTable" and "Messages" in (n.get("title"), n.get("description"))),
                None)


def message_query(app: kit.App, text: str) -> Optional[str]:
    """The query of the message showing `text` in the transcript, never a sidebar row; None when the transcript shows
    none."""
    deadline = time.monotonic() + 10
    while True:
        table = messages_table(app)
        if table is not None and app.find(role="AXCell", label=text, within=table) is not None:
            return f"role=AXCell;text={text};within={table}"
        if time.monotonic() > deadline:
            return None
        time.sleep(0.5)


def message_cell(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    table = messages_table(app)
    return app.find(role="AXCell", label=text, within=table) if table else None


def send(t: Row, app: kit.App, room: str, author: Any, text: str, where: str) -> str:
    """Text into the box (Accessibility). A real click on Send, made from another app as every click of this row is,
    sends nothing: it only brings the window forward (a first click from another app never does what other people
    see, the lead's rule of 2026-11-13). Then Send pressed through Accessibility, as the person's next click presses
    it; the message in the timeline and at the server."""
    app.set(BOX, text)
    app.press("role=AXButton;exact=Send", real_click=True)
    refused_until = time.monotonic() + 3
    while time.monotonic() < refused_until:
        if message_cell(app, text):
            raise Fail(f"A click on Send in {where}, made from another app, sent “{text}”: that click may only bring "
                       f"the window forward")
        time.sleep(0.25)
    t.note(f"a real click on Send from another app sent nothing in 3 s: “{text}” is in no transcript")
    app.press("role=AXButton;exact=Send")
    try:
        t.wait(f"“{text}” in {where}'s transcript", lambda: message_cell(app, text), 30)
    except Fail:
        raise Fail(f"A person who clicked Send in {where} would not see the message “{text}” appear in the conversation") from None
    try:
        found = t.wait(f"“{text}” at the server", lambda: [m for m in author.texts(room) if m["body"] == text]
               or [e for e in author.messages(room) if e.get("type") == "m.room.encrypted" and e.get("sender") == author.user_id
                   and e.get("event_id") not in t.seen_events], 90)
    except Fail:
        raise Fail(f"The message “{text}” showed in {where} but never reached the server: the other person would never get it") from None
    t.seen_events.add(found[0]["event_id"])
    t.note(f"“{text}” sent from {where} by a press of Send after the refused click: in the timeline and at the server")
    return found[0]["event_id"]


def start_edit(t: Row, app: kit.App, text: str) -> Optional[str]:
    """Starts an edit of the message showing `text` by a route a person has, in this order: an Edit button in its cell
    (a real click); Edit in what a real right-click on it opens (the app's card at the pointer, or a menu); the menu
    bar's Conversation › Edit Last Message; an Edit action of the cell. Returns the route taken, None when there is
    none."""
    cell = message_cell(app, text)
    if cell is None:
        return None
    buttons = [n for n in app.tree() if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXButton"
               and "edit" in (n.get("title", "") + n.get("description", "")).lower()]
    if buttons:
        app.click(f"path={buttons[0]['path']}")
        return f"a real click on the message's {buttons[0].get('title') or buttons[0].get('description')} button"
    before = {n["path"] for n in app.tree()}
    app.right_click(f"path={cell['path']}")
    try:
        offered = t.wait("Edit in what the right-click opened", lambda: [
            n for n in app.tree() if n["role"] in ("AXButton", "AXMenuItem") and n["path"] not in before
            and (n.get("title") or n.get("description") or "").lower().startswith("edit")]
            or [n for n in (menu_items(app) if open_menus(app) else []) if n["title"].lower().startswith("edit")], 5)
        if offered[0].get("popup") or offered[0]["role"] == "AXMenuItem":
            press_menu_item(t, app, offered[0])
        else:
            app.ax("press", f"path={offered[0]['path']}")
        return f"{offered[0].get('title') or offered[0].get('description')} in what a real right-click on the message opened"
    except Fail:
        if open_menus(app) and not close_menu(t, app):
            raise Fail("The menu a right-click on the message opened stayed open: neither AXCancel nor a click on the "
                       "window's title bar closed it") from None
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


def editor_open(app: kit.App, original: str) -> bool:
    """Whether a message's editor shows: its group "Edit message", or a text area holding `original`."""
    return any((n["role"] == "AXGroup" and (n.get("description") or n.get("title")) == "Edit message")
               or (n["role"] == "AXTextArea" and n.get("value") == original) for n in app.tree())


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

    def replaced() -> bool:
        for e in author.messages(room):
            relation = e.get("content", {}).get("m.relates_to", {})
            if relation.get("rel_type") == "m.replace" and relation.get("event_id") == event and e.get("sender") == author.user_id:
                new = e.get("content", {}).get("m.new_content", {}).get("body")
                return e.get("type") == "m.room.encrypted" or new == text
        return False

    # A real click on Save, made from another app as every click of this row is, saves nothing: it only brings the
    # window forward (a first click from another app never does what other people see, the lead's rule of
    # 2026-11-13). Then Save pressed through Accessibility, as the person's next click presses it.
    app.press("role=AXButton;exact=Save", real_click=True)
    refused_until = time.monotonic() + 3
    while time.monotonic() < refused_until:
        if not editor_open(app, original):
            raise Fail(f"A click on Save in the editor of “{original}”, made from another app, closed the editor: that "
                       "click may only bring the window forward")
        if replaced():
            raise Fail(f"A click on Save in the editor of “{original}”, made from another app, saved the edit: that "
                       "click may only bring the window forward")
        time.sleep(0.25)
    t.note(f"step 3b: a real click on Save from another app saved nothing in 3 s (no "
           f"m.replace of the message at the server) and the editor of “{original}” stayed open")
    app.press("role=AXButton;exact=Save")
    saved_by = "a press of Save after the refused click"
    try:
        t.wait("the editor to close after Save was pressed", lambda: not editor_open(app, original), 10)
    except Fail:
        if app.find(role="AXButton", exact="Cancel"):
            app.press("role=AXButton;exact=Cancel")
        raise Fail(f"A person who saved the edit of “{original}” would see the editor stay open: Save pressed after "
                   "the refused click did not close it") from None

    try:
        t.wait(f"the edit of “{original}” at the server", replaced, 60)
    except Fail:
        raise Fail(f"The edit of “{original}” ({saved_by}) never reached the server: the other person would still "
                   "read the old text") from None
    try:
        t.wait(f"“{text}” in the transcript", lambda: message_cell(app, text), 20)
    except Fail:
        raise Fail(f"A person who saved the edit would still see “{original}” in the conversation") from None
    t.note(f"“{original}” edited into “{text}” through {route} and {saved_by}: at the server (m.replace) and in "
           "the transcript")


POPUP_MENU_LAYER = 101


def open_menus(app: kit.App) -> List[Dict[str, Any]]:
    """The copy's windows at the pop-up menu level: an open context menu, as the window server shows it."""
    return [w for w in kit.windows() if w["pid"] == app.pid and w["layer"] == POPUP_MENU_LAYER]


def menu_items(app: kit.App) -> List[Dict[str, Any]]:
    """The items of the copy's open context menu: from the windows' tree when the menu belongs to an element there (a
    table's menu), otherwise from the driver's hit test inside the menu's own window (`axdrive popup-menu`), for a menu
    the app pops up for a view outside the tree; those are marked "popup"."""
    items = [n for n in app.tree() if n["role"] == "AXMenuItem" and n.get("title")]
    if items:
        return items
    result = app.ax("popup-menu", check=False)
    return [dict(json.loads(line), popup=True) for line in result.stdout.splitlines()
            if result.returncode == 0 and line.startswith("{") and json.loads(line).get("title")]


def menu_closed(t: Row, app: kit.App, how: str, timeout: float = 5) -> Optional[float]:
    """Waits for the copy's context menu to have closed after `how`, as far as anything outside the app can see its
    tracking end: the menu's window (pop-up menu level) gone from the app's window list and no AXMenu left in its
    Accessibility tree. Notes how it closed and how long after; returns the seconds, None if it is still open. A click
    posted while a menu still tracks is the click that dismisses it, which AppKit swallows, so every click after a menu
    waits for this."""
    started = time.monotonic()
    while True:
        if not open_menus(app) and not any(n["role"] == "AXMenu" for n in app.tree()):
            took = time.monotonic() - started
            t.note(f"the menu closed by {how}: its window left the app's window list and Accessibility lists no menu "
                   f"{took:.2f} s after")
            return took
        if time.monotonic() - started > timeout:
            return None
        time.sleep(0.05)


def press_menu_item(t: Row, app: kit.App, item: Dict[str, Any]) -> bool:
    """Chooses `item` of the open menu as a person's choice does (AXPress on the item), and waits for the menu's tracking
    to end (`menu_closed`). False, with the menu closed another way, when choosing it left the menu open."""
    if item.get("popup"):
        app.ax("popup-menu", "--press", item["title"])
    else:
        app.ax("press", f"path={item['path']}")
    if menu_closed(t, app, f"choosing {item.get('title')} through Accessibility") is not None:
        return True
    t.note(f"the menu stayed open 5 s after {item.get('title')} was chosen through Accessibility")
    close_menu(t, app)
    return False


def close_menu(t: Row, app: kit.App) -> bool:
    """Closes the copy's open context menu: AXCancel on its menus, then, if it is still open after 2 s, a real left
    click on the copy's own window's title bar, as a person dismisses a menu (never a key, never a click outside the
    copy). True when no menu window of the copy is left."""
    for node in [n for n in app.tree() if n["role"] == "AXMenu"]:
        app.ax("action", f"path={node['path']}", "AXCancel", check=False)
    app.ax("popup-menu", "--cancel", check=False)
    if menu_closed(t, app, "AXCancel on the open menu", 2) is not None:
        return True
    window = next((n for n in app.tree(1) if n["role"] == "AXWindow" and n.get("frame")), None)
    if window is not None:
        app.click(f"path={window['path']}", at=(window["frame"][2] / 2, 6))
    return menu_closed(t, app, "a real click on the window's title bar after AXCancel left it open", 3) is not None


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
    shown = [n.get("title") for n in menu_items(app)]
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


REACTION = "👍"
REACTION_NAME = "thumbs up"
PICKER = "Emoji picker"
PICKER_SEARCH = "Search all emoji"
ADD_REACTION = "add reaction"


def plain(text: str) -> str:
    """`text` without the Unicode isolation marks the app wraps an emoji in, and without emoji variation selectors."""
    return "".join(c for c in text if c not in "⁨⁩️")


def label_of(node: Dict[str, Any]) -> str:
    return plain(node.get("description") or node.get("title") or "")


def picker_showing(app: kit.App) -> List[Dict[str, Any]]:
    return [n for n in app.tree() if n["role"] == "AXGroup" and label_of(n) == PICKER]


def reopen_picker(t: Row, app: kit.App, text: str) -> None:
    """Opens the emoji picker again on the message showing `text`: a real right-click and Add reaction…."""
    cell = message_cell(app, text)
    if cell is None:
        raise Fail(f"the row could not find the message “{text}” in the transcript to open the picker again")
    app.right_click(f"path={cell['path']}")
    t.wait("the message's menu after a right-click", lambda: open_menus(app), 10)
    choice = next((n for n in menu_items(app) if n["title"].lower().startswith(ADD_REACTION)), None)
    if choice is None or not press_menu_item(t, app, choice):
        close_menu(t, app)
        raise Fail("the row could not open the emoji picker again for the click after a search")
    t.wait("the emoji picker", lambda: picker_showing(app), 10)


def emoji_buttons(app: kit.App) -> tuple:
    """The picker's buttons and, of them, the ones that are REACTION."""
    groups = picker_showing(app)
    inside = [n for n in app.tree() if n["role"] == "AXButton" and any(n["path"].startswith(g["path"] + "/") for g in groups)]
    return inside, [n for n in inside if REACTION_NAME in label_of(n).lower() or label_of(n).startswith(REACTION)]


def within_picker(app: kit.App, node: Dict[str, Any], outer: Optional[List[float]] = None) -> bool:
    """Whether the middle of `node`'s Accessibility frame lies inside the picker's (on screen, not scrolled away); `outer`
    is the picker's frame when the caller read it already (each read walks the whole tree, every emoji included)."""
    frame = node.get("frame")
    outer = outer or next((g.get("frame") for g in picker_showing(app) if g.get("frame")), None)
    if not frame or not outer:
        return False
    x, y = frame[0] + frame[2] / 2, frame[1] + frame[3] / 2
    return outer[0] <= x <= outer[0] + outer[2] and outer[1] <= y <= outer[1] + outer[3]


def reaction_pill(app: kit.App, text: str) -> Optional[str]:
    """The label of the reaction pill under the message showing `text`, when it names REACTION with a count ("Thumbs Up,
    1", DESIGN.md C49)."""
    cell = message_cell(app, text)
    if cell is None:
        return None
    return next((label_of(n) for n in app.tree() if n["path"].startswith(cell["path"] + "/") and n["role"] == "AXButton"
                 and label_of(n).lower().startswith(REACTION_NAME) and any(ch.isdigit() for ch in label_of(n))), None)


def reacted(author: Any, room: str, event: str) -> Optional[str]:
    """The author's reaction to `event` at the server: the event type and key, or None. In an encrypted room the
    relation stays outside the encrypted payload; the key is then not readable."""
    for e in author.messages(room):
        relation = e.get("content", {}).get("m.relates_to", {})
        if relation.get("rel_type") == "m.annotation" and relation.get("event_id") == event and e.get("sender") == author.user_id:
            if e.get("type") == "m.room.encrypted":
                return "an encrypted m.reaction"
            if e.get("type") == "m.reaction" and plain(relation.get("key", "")) == REACTION:
                return f"m.reaction {relation.get('key')}"
    return None


def react(t: Row, app: kit.App, room: str, author: Any, text: str, event: str) -> List[str]:
    """Reacts to the message showing `text` (event `event`) as a person does with a mouse: a real right-click on it,
    Add reaction… in the menu as it opened, a real click on REACTION in the picker. Requires the reaction at the server
    and its pill under the message. Returns what a person would have seen go wrong, in sentences; raises Fail when the
    path stops before the picker."""
    problems: List[str] = []
    if open_menus(app) and not close_menu(t, app):
        raise Fail("a menu of the app stayed open before the right-click on the message")
    cell = message_cell(app, text)
    if cell is None:
        raise Fail(f"the row could not find the message “{text}” in the transcript to right-click it")
    app.right_click(f"path={cell['path']}")
    try:
        t.wait("the message's menu after a right-click", lambda: open_menus(app), 10)
    except Fail:
        raise Fail(f"A person who right-clicked the message “{text}” to react would see no menu") from None
    items = menu_items(app)
    choice = next((n for n in items if n["title"].lower().startswith(ADD_REACTION)), None)
    if choice is None:
        close_menu(t, app)
        raise Fail(f"A person who right-clicked the message “{text}” would see a menu without Add reaction… "
                   f"({[n['title'] for n in items]})")
    if not press_menu_item(t, app, choice):
        problems.append(f"A person who chose {choice['title']} would still see the menu open")
    try:
        t.wait("the emoji picker", lambda: picker_showing(app), 10)
    except Fail:
        raise Fail(f"A person who chose {choice['title']} on “{text}” would see no emoji picker") from None
    # First as the picker opens, without a search: REACTION among its first rows (frequently used) is clicked where
    # Accessibility says it is. Then, when it is not there or that click chose nothing, after a search for its name, as a
    # person who types in the search field does (the grid lists every emoji; one far down is not on screen). A click that
    # chooses without the search and not after it points at the emoji's Accessibility frame going stale with the search.
    route: Optional[str] = None
    buttons, cells = emoji_buttons(app)
    outer = next((g.get("frame") for g in picker_showing(app) if g.get("frame")), None)
    shown = [n for n in cells if within_picker(app, n, outer)]
    if shown:
        app.click(f"path={shown[0]['path']}")
        try:
            t.wait(f"the picker to close after a real click on {REACTION} without a search", lambda: not picker_showing(app), 3)
            route = f"a real click on {REACTION} where the picker shows it as it opens, without a search"
        except Fail:
            problems.append(f"A person who clicked {REACTION} in the picker as it opens would see nothing chosen and the "
                            f"picker still open (the click was at its Accessibility frame {shown[0].get('frame')}, no search)")
    else:
        # The control without a search: the first emoji the picker shows as it opens, clicked at its frame. If that one
        # is chosen and the searched one is not, the search leaves the emoji's frame stale.
        first = next((n for n in buttons if within_picker(app, n, outer)), None)
        t.note(f"step 5c: {REACTION} is not on screen in the picker as it opens (its first buttons: "
               f"{[label_of(n) for n in buttons[:6]]})")
        if first is not None:
            app.click(f"path={first['path']}")
            try:
                t.wait("the picker to close after a real click on its first emoji", lambda: not picker_showing(app), 3)
                t.note(f"step 5c, without a search: a real click on “{label_of(first)}”, the first emoji the picker shows, "
                       f"at its Accessibility frame {first.get('frame')}, chose it and closed the picker")
                reopen_picker(t, app, text)
            except Fail:
                problems.append(f"A person who clicked “{label_of(first)}”, the first emoji the picker shows as it opens, "
                                f"would see nothing chosen and the picker still open (the click was at its Accessibility "
                                f"frame {first.get('frame')}, no search)")
    if route is None:
        app.set(f"role=AXTextField;label={PICKER_SEARCH}", REACTION_NAME)
        time.sleep(0.5)
        inside, cells = emoji_buttons(app)
        if not cells:
            app.ax("action", f"role=AXGroup;label={PICKER}", "AXCancel", check=False)
            raise Fail(f"A person would find no {REACTION} ({REACTION_NAME}) in the emoji picker (its first buttons: "
                       f"{[label_of(n) for n in inside[:12]]})")
        app.click(f"path={cells[0]['path']}")
        try:
            t.wait(f"the picker to close after a real click on {REACTION}", lambda: not picker_showing(app), 3)
            route = f"a real click on {REACTION} in the picker after a search for “{REACTION_NAME}”"
        except Fail:
            cell_query = f"path={cells[0]['path']}"
            problems.append(f"A person who searched for “{REACTION_NAME}” and clicked {REACTION} would see nothing chosen "
                            f"and the picker still open (the click was at its Accessibility frame {cells[0].get('frame')}): "
                            f"{what_the_click_met(app, cell_query)}")
            app.ax("press", cell_query, check=False)
            route = f"{REACTION} pressed through Accessibility after the real click chose nothing"
            try:
                t.wait(f"the picker to close after {REACTION} was pressed", lambda: not picker_showing(app), 5)
            except Fail:
                app.ax("action", f"role=AXGroup;label={PICKER}", "AXCancel", check=False)
                problems.append(f"A person who chose {REACTION} would see the picker stay open")
                return problems
    try:
        at_server = t.wait(f"the reaction to “{text}” at the server", lambda: reacted(author, room, event), 30)
    except Fail:
        at_server = None
    try:
        pill = t.wait(f"the {REACTION} pill under “{text}”", lambda: reaction_pill(app, text), 15)
    except Fail:
        pill = None
    if pill and at_server:
        t.note(f"step 5c: reacted to “{text}” with {REACTION} through a real right-click, {choice['title']} and {route}: "
               f"{at_server} at the server and the pill “{pill}” under the message")
    elif pill:
        problems.append(f"A person who chose {REACTION} would see the pill “{pill}” under the message, but the reaction "
                        "never reached the server within 30 s: nobody else would see it")
    elif at_server:
        problems.append(f"The reaction reached the server ({at_server}), but a person would see no {REACTION} under the "
                        "message")
    else:
        problems.append(f"A person who chose {REACTION} in the picker would see the picker close and no reaction appear, "
                        "and none reached the server")
    return problems


class RefusingProxy(Proxy):
    """Row D8's proxy between the app and its server (every request passes it, nothing is changed), which can also refuse
    the app's text messages: while `refusing`, a PUT of an `m.room.message` is answered 400 M_UNKNOWN without reaching the
    server, so the message fails as a refused send does ("Not delivered", Try Again)."""

    def __init__(self, t: Row, upstream_port: int, port: int):
        super().__init__(t, upstream_port, port)
        self.refusing = False
        self.refusals = 0
        self.message_puts = 0

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if h.command == "PUT" and "/send/m.room.message/" in h.path:
            self.message_puts += 1
            if self.refusing:
                length = int(h.headers.get("Content-Length") or 0)
                if length:
                    h.rfile.read(length)
                data = b'{"errcode":"M_UNKNOWN","error":"refused by the row\'s proxy"}'
                self.refusals += 1
                h.send_response(400)
                h.send_header("Content-Type", "application/json")
                h.send_header("Content-Length", str(len(data)))
                h.end_headers()
                h.wfile.write(data)
                return
        super().handle(h)


def failure_line(app: kit.App, text: str) -> Optional[Dict[str, Any]]:
    """The failure line ("Not delivered, <reason>") of the message showing `text`, None while it shows none."""
    cell = message_cell(app, text)
    if cell is None:
        return None
    return next((n for n in app.tree() if n["path"].startswith(cell["path"] + "/")
                 and (n.get("title") or n.get("description") or "").startswith("Not delivered")), None)


def fix_point(app: kit.App, line: Dict[str, Any]) -> Optional[tuple]:
    """Where on the failure line the inline fix (Try Again) is, found in the app: the point, from the line's top-left, at
    which the window's own hit test meets the fix's button (`first-click`, in-app). The inline fix is not an
    Accessibility element of its own (VoiceOver reaches it through the line's Options), so its place is found this way."""
    # A tree node carries its frame ([x, y, width, height] in screen points), not a width and height of its own.
    frame = line.get("frame") or [0, 0, 0, 0]
    width, height = float(frame[2]), float(frame[3])
    query = f"role={line['role']};label=Not delivered"
    x = 4.0
    while x < width:
        result = app.ax("first-click", query, f"{x:.0f},{height / 2:.0f}", check=False, backend=kit.backends.IN_APP)
        lines = [json.loads(out) for out in result.stdout.splitlines() if out.startswith("{")]
        if lines and lines[0].get("hit") == "RowFixButton":
            return (x + 6, height / 2)
        x += 6
    return None


def try_again_after_refusal(t: Row, app: kit.App, proxy: RefusingProxy, room: str, author: Any) -> None:
    """Step 7: a message the server refused shows "Not delivered" with Try Again in red; a real click on Try Again, made
    from another app as every click of this row is, sends nothing (the proxy sees no new send for 3 s); Try Again from
    the message's actions, as the person's next click presses it, sends it, and it reaches the server."""
    text = f"basic path refused {int(time.time())}"
    proxy.refusing = True
    app.set(BOX, text)
    app.press("role=AXButton;exact=Send")
    try:
        line = t.wait(f"“{text}” to show Not delivered", lambda: failure_line(app, text), 60)
    finally:
        proxy.refusing = False
    t.note(f"step 7: the proxy refused {proxy.refusals} send(s) of “{text}”; the message shows "
           f"“{line.get('title') or line.get('description')}”")
    point = fix_point(app, line)
    if point is None:
        raise Fail(f"step 7: the failure line of “{text}” has no Try Again where the window's hit test meets it "
                   f"(probed across its {(line.get('frame') or [0, 0, 0])[2]} pt in the app)")
    before = proxy.message_puts
    app.click(f"path={line['path']}", at=point)
    refused_until = time.monotonic() + 3
    while time.monotonic() < refused_until:
        if proxy.message_puts > before or [m for m in author.texts(room) if m["body"] == text]:
            raise Fail(f"step 7: a click on Try Again of “{text}”, made from another app, sent the message again: that "
                       "click may only bring the window forward")
        time.sleep(0.25)
    t.note(f"step 7: a real click on Try Again at {point} of the failure line, from another app, sent nothing in 3 s "
           "(no send reached the proxy)")
    cell = message_cell(app, text)
    actions = [a for a in (cell or {}).get("actions", []) if a == "Try Again"]
    if not actions:
        raise Fail(f"step 7: the message “{text}” offers no Try Again action after the refused click")
    app.ax("action", f"role=AXCell;label={text}", actions[0])
    try:
        t.wait(f"“{text}” at the server after Try Again", lambda: [m for m in author.texts(room) if m["body"] == text], 60)
    except Fail:
        raise Fail(f"step 7: Try Again pressed after the refused click did not send “{text}”: the other person would "
                   "never get it") from None
    t.note(f"step 7: Try Again pressed after the refused click sent “{text}”; it is at the server")


def leave_nothing_failed(t: Row, app: kit.App, text_prefix: str) -> None:
    """A message step 7 left failed holds its conversation's serial lane (a failed send waits for the person, and
    everything after it in that conversation waits behind it), so it is deleted before the row goes on: Delete Message
    from the message's actions, only where its failure line shows."""
    table = messages_table(app)
    tree = app.tree()
    cells = [n for n in tree if n["role"] == "AXCell" and table and n["path"].startswith(table + "/")
             and text_prefix in (n.get("title", "") + n.get("description", "") + str(n.get("value", "")))]
    for cell in cells:
        failed = any(n["path"].startswith(cell["path"] + "/")
                     and (n.get("title") or n.get("description") or "").startswith("Not delivered") for n in tree)
        if failed and "Delete Message" in cell.get("actions", []):
            app.ax("action", f"path={cell['path']}", "Delete Message", check=False)
            t.note(f"a message step 7 left failed was deleted (Delete Message) so its conversation's lane goes on")


def open_settings_tab(t: Row, app: kit.App, name: str) -> None:
    """Details › Settings of `name`, as row B11 opens them, with waits long enough for a loaded Mac."""
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 60, role="AXTextArea", label="Message")
    try:
        b11.open_details(t, app, name)
    except Fail:
        app.menu("View/Show Details")
        app.wait_for("the Details sheet's About tab", 60, role="AXRadioButton", exact="About")
    app.wait_for("the Settings tab", 60, role="AXRadioButton", exact="Settings")
    app.press("role=AXRadioButton;exact=Settings")
    t.wait("the Settings tab's Who can join row", lambda: b11.setting_row(app, "Who can join"), 60)


def save_changes_after_refusal(t: Row, app: kit.App, room: str, name: str, admin: Any, author: Any) -> None:
    """Step 8: Room Settings' Save Changes. `admin` makes the account an administrator of `room`; in Details › Settings,
    Edit on the Name row and a new name typed in; a real click on Save Changes, from another app, saves nothing (the
    server's name is unchanged and the sheet stays for 3 s); Save Changes pressed after it saves the name."""
    levels = b11.state(admin, room, "m.room.power_levels") or {}
    levels.setdefault("users", {})[author.user_id] = 100
    b11.put_state(admin, room, "m.room.power_levels", levels)
    open_settings_tab(t, app, name)
    edit = t.wait("Edit on the Name row once the account may rename the room", lambda: b11.edit_of(app, "Name"), 60)
    app.press(f"path={edit['path']}")
    app.wait_for("the Name sheet's Save Changes", 15, role="AXButton", exact="Save Changes")
    renamed = f"Basic Path Renamed {int(time.time())}"
    app.set("role=AXTextField;label=e.g. Design Review", renamed)
    t.wait("Save Changes to be enabled", lambda: (app.find(role="AXButton", exact="Save Changes") or {}).get("enabled"), 10)
    app.click("role=AXButton;exact=Save Changes")
    refused_until = time.monotonic() + 3
    while time.monotonic() < refused_until:
        if (b11.state(admin, room, "m.room.name") or {}).get("name") == renamed:
            raise Fail(f"step 8: a click on Save Changes, made from another app, renamed the room to “{renamed}”: that "
                       "click may only bring the window forward")
        time.sleep(0.25)
    if not app.find(role="AXButton", exact="Save Changes"):
        raise Fail("step 8: a click on Save Changes, made from another app, closed the Name sheet")
    t.note("step 8: a real click on Save Changes from another app saved nothing in 3 s and the sheet stayed")
    app.press("role=AXButton;exact=Save Changes")
    try:
        t.wait("m.room.name at the server to hold the new name",
               lambda: (b11.state(admin, room, "m.room.name") or {}).get("name") == renamed, 60)
    except Fail:
        raise Fail("step 8: Save Changes pressed after the refused click did not rename the room") from None
    t.note(f"step 8: Save Changes pressed after the refused click renamed the room to “{renamed}” at the server")
    b11.close_details(t, app)


@row("A16", "The basic path: click the box, send, switch conversations, right-click, quit", unlocked=True)
def a16(t: Row) -> None:
    t.seen_events = set()
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    # Every request of the app passes the row's proxy, which step 7 has refuse one message.
    proxy = RefusingProxy(t, server.port, t.instance.port_base + 7)
    steps.sign_in(t, app, SimpleNamespace(url=proxy.url), alice)
    first = steps.open_room(t, app, alice, bob, FIRST)
    second = bob.create_room(SECOND, invite=[alice.user_id])
    alice.join(second)
    steps.wait_shows(t, app, SECOND, timeout=30)
    t.note(f"signed in; “{FIRST}” is open and “{SECOND}” is in the sidebar")

    failures: List[str] = []
    t.note(f"the copy was built from {kit.built_from(t.bundle)}")
    t.note(FIRST_CLICKS)

    # 2. The first click on the message box gives it the keyboard. Before it, the keyboard is moved off the box, so the
    # click alone can give it back.
    elsewhere = keyboard_off_box(app)
    if elsewhere is None:
        raise Fail("the row could not move the keyboard off the message box before clicking it, so a click could prove "
                   f"nothing ({describe_keyboard(app)})")
    t.note(f"before the click on the message box, {elsewhere}")
    app.click(BOX)
    # A failure's explanation is read in the app (`what_the_click_met`), which turns on what VoiceOver turns on for the
    # rest of the run; it is read after step 4, so no in-app read comes before a must-pass click.
    box_missed: Optional[str] = None
    try:
        evidence = t.wait("the message box to have the keyboard after a click on it", lambda: box_has_keyboard(app), 5)
        t.note(f"a real click on the message box: {evidence}")
    except Fail:
        box_missed = describe_keyboard(app)

    # 3. Text in, Send with a real click: in the timeline and at the server.
    original = f"basic path one {int(time.time())}"
    send(t, app, first, alice, original, f"“{FIRST}”")

    # 4. A real click on another conversation: it opens, and the box takes the keyboard without another click, as in
    # Slack, where switching channels leaves the cursor in the message box.
    app.click(f"role=AXCell;label={SECOND}")
    try:
        app.wait_for(f"“{SECOND}” to open after a click on its row", 15, role="AXTextArea", label=SECOND)
        opened = True
    except Fail:
        failures.append(f"step 4: A person who clicked “{SECOND}” in the sidebar would still see “{FIRST}”: the click "
                        f"did not open it; {what_the_click_met(app, f'role=AXCell;label={SECOND}')}")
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
    if box_missed is not None:
        failures.append(f"step 2: A person who clicked the message box would have no cursor in it and their typing "
                        f"would go elsewhere: after a real click on the box, {box_missed}; read after step 4 in "
                        f"“{SECOND}”'s box: {what_the_click_met(app, BOX)}")
    last = f"basic path two {int(time.time())}"
    event = send(t, app, second, alice, last, f"“{SECOND}”")

    # 3b. Edit that message as a person would; the edit at the server and in the transcript. Reported, not must-pass.
    edited = f"basic path two edited {int(time.time())}"
    try:
        edit(t, app, second, alice, last, event, edited)
    except Fail as failure:
        failures.append(f"step 3b: {failure}")

    # 5c. React to that message with a mouse: a real right-click, Add reaction… in the menu, a real click on an emoji;
    # the reaction at the server and its pill under the message. Reported, not must-pass.
    if editor_open(app, last) and app.find(role="AXButton", exact="Cancel"):
        app.press("role=AXButton;exact=Cancel")
        t.note("step 5c: the editor 3b left open was cancelled first, so the right-click meets the message")
    last = next((n for n in (edited, last) if message_cell(app, n)), last)
    try:
        failures.extend(f"step 5c: {problem}" for problem in react(t, app, second, alice, last, event))
    except Fail as failure:
        failures.append(f"step 5c: {failure}")
    # The picker keeps the click that closes it (its outside-click watcher, on purpose): one left open would take the
    # next step's click. It must be gone before step 5.
    if picker_showing(app):
        app.ax("action", f"role=AXGroup;label={PICKER}", "AXCancel", check=False)
        try:
            t.wait("the emoji picker to close after AXCancel", lambda: not picker_showing(app), 5)
            t.note("step 5c left the emoji picker open; it was closed with AXCancel before step 5")
        except Fail:
            failures.append("step 5c: the emoji picker stayed open after the reaction and after AXCancel, so the next "
                            "click would only close it")
    else:
        t.note("the emoji picker is closed before step 5")

    # 5. Right-clicks: a conversation's row and a message each open their menu with what the app claims.
    for target, what in ((f"role=AXCell;label={FIRST}", f"the sidebar row “{FIRST}”"),
                         (message_query(app, last), f"the message “{last}”")):
        try:
            if target is None:
                raise Fail(f"the row could not find the message “{last}” in the transcript to right-click it")
            menu_after_right_click(t, app, target, what)
        except Fail as failure:
            failures.append(f"step 5: {failure}")

    # 7. A failed message's Try Again and 8. Room Settings' Save Changes: a real click from another app acts for nobody,
    # the press after it does. Reported, not must-pass. They come after every must-pass click: step 7 reads in the app.
    # Step 8 renames the first conversation, not the one step 7 used: a message that failed there would hold that
    # conversation's lane, and the rename behind it, until the person tries it again or deletes it.
    for step, body in (("7", lambda: try_again_after_refusal(t, app, proxy, second, alice)),
                       ("8", lambda: save_changes_after_refusal(t, app, first, FIRST, bob, alice))):
        try:
            body()
        except Fail as failure:
            failures.append(f"step {step}: {failure}" if not str(failure).startswith("step") else str(failure))
        if step == "7":
            leave_nothing_failed(t, app, "basic path refused")

    # 6. Quit from the menu: the process ends, nothing of the copy runs but the background agent, and the Dock shows the
    # app as not running 10 s after (read at 2, 10 and 60 s, as row A14 reads it).
    agent = t.agent_pid()
    ended = time.monotonic()
    try:
        took = app.quit()
        others = lambda: [p for p in kit.processes_under(t.app_folder) if p != agent]  # noqa: E731
        try:
            t.wait("nothing of the copy to run but its agent after Quit", lambda: not others(), 15)
            ended = time.monotonic()
            t.note(f"Quit from the menu ended the app in {took:.1f} s and nothing of the copy runs but its agent (pid {agent})")
        except Fail:
            failures.append(f"step 6: After Quit from the menu, parts of the app kept running in the background besides "
                            f"its agent: {[(p, kit.executable(p).rsplit('/', 1)[-1]) for p in others()]}")
    except Fail:
        failures.append("step 6: A person who chose Quit from the menu would still see the app running 20 s later")

    def tile() -> Optional[Dict[str, Any]]:
        dock = kit.run([str(kit.AXDRIVE), "dock", str(t.bundle)], check=False).stdout.strip()
        return json.loads(dock) if dock.startswith("{") else None

    # Read as row A14 reads it: 2, 10 and 60 s after the app's last process ended. The Dock updates its tile a little after
    # an app ends, so "running" at 2 s alone is the Dock catching up; "running" at 10 s or later is a dot a person sees
    # stay (as when the background part is tied to an app process of the copy).
    readings = []
    for after in DOCK_READINGS:
        time.sleep(max(0.0, ended + after - time.monotonic()))
        readings.append((time.monotonic() - ended, tile()))
    shown = "; ".join(f"{at:.1f} s: {'running' if r and r.get('running') else 'not running' if r else 'no item'}"
                      for at, r in readings)
    alive = t.agent_pid()
    t.note(f"the Dock after Quit, read from the Dock's own Accessibility tree: {shown}; the background agent "
           f"{'(pid ' + str(alive) + ') still runs' if alive else 'no longer runs'}")
    stays = [at for at, r in readings if r and r.get("running") and at >= DOCK_STAYS]
    if stays:
        failures.append(f"step 6: A person would still see the app as running in the Dock {stays[0]:.0f} s after Quit "
                        f"({shown}; the background agent {'pid ' + str(alive) + ' runs' if alive else 'does not run'})")

    if failures:
        raise Fail(f"{len(failures)} step(s) of the basic path failed: " + " | ".join(failures))
