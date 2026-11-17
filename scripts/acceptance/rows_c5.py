"""C5. A file dropped on the window while a sheet is open is neither sent nor uploaded.

A real drop on a test copy needs a drag session started by another process, which moves the Mac's pointer and posts
events to the whole session; neither is allowed. The row drops with the in-app drop step (`App.in_app_drop`, the
copy's `SuiteDrop`): the copy hands the drop to the view AppKit would hand a drag from Finder at that point, through
the same dragging-destination calls, with a stand-in dragging info on a privately named pasteboard of the drop's own
that holds only the row's file (AppKit takes no pasteboard of another class). It
is named in the evidence and on the result line like the in-app menu step.

What the step does not settle, and stays a question for a real drag: whether AppKit offers a drag to a window under a
sheet at all (the window server decides that before any destination is asked). The step always offers it, so the row
checks the harder case: the drop reaches the conversation under the sheet.

Checked, all through a recording proxy the app is signed in through and the server's own timeline:
1. control, no sheet: a drop of a file on the message box reaches the conversation's drop target and the box shows
   the file as a chip, so the step reaches the app's real drop path (a row may never pass on "nothing happened");
2. with Add people open as a sheet on the window, a drop of a second file on the message box: no upload is asked
   (`/media/…/upload`, `/media/v1/create`) and no event is sent, while the sheet stays open and for ten seconds after
   it closes; whether the box shows the second file as a chip is noted.
"""

from __future__ import annotations

import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import rows_a10_b20 as b20
import rows_b12 as b12
import steps
from kit import Fail, Row, row

QUIET_AFTER_CLOSE = 10.0


def uploads_and_sends(proxy: b20.TokenProxy, after: float) -> List[str]:
    """The app's upload requests and event sends that reached the proxy after `after`."""
    return [f"{r['method']} {r['path']}" for r in proxy.seen(after)
            if ("/upload" in r["path"] or "/media/v1/create" in r["path"]) or
            (r["method"] == "PUT" and "/send/" in r["path"])]


def sent_by(user: matrix.User, room: str, sender: str, after_ts: int) -> List[Dict[str, Any]]:
    """The room's message events from `sender` since `after_ts` (server time, milliseconds), as the server holds them."""
    return [e for e in user.messages(room, limit=50)
            if e.get("sender") == sender and e.get("origin_server_ts", 0) >= after_ts and e.get("type") == "m.room.message"]


@row("C5", "A file dropped on the window while a sheet is open is neither sent nor uploaded", unlocked=True)
def c5(t: Row) -> None:
    server = t.server()
    proxy = b20.TokenProxy(server, t.instance.port_base + 9)
    try:
        c5_body(t, server, proxy)
    finally:
        proxy.close()


def sheet_button(app: kit.App, field: str, titles: Tuple[str, ...]) -> Optional[Dict[str, Any]]:
    """The button of the sheet that holds the element `field` names: walking out from that element, the first enclosing
    element that holds a button titled (or described) by one of `titles`, in their order, gives it; so the nearest
    Cancel wins over one of a sheet or window further out. None when there is no such field or button."""
    tree = app.tree()
    held = next((n for n in tree if field in (n.get("title"), n.get("description"), n.get("placeholder"))), None)
    if held is None:
        return None
    parts = held["path"].split("/")
    for scope in ("/".join(parts[:i]) for i in range(len(parts) - 1, 0, -1)):
        for title in titles:
            found = next((n for n in tree if n["role"] == "AXButton" and n["path"].startswith(scope + "/")
                          and title in (n.get("title"), n.get("description"))), None)
            if found is not None:
                return found
    return None

def c5_body(t: Row, server: kit.Server, proxy: b20.TokenProxy) -> None:
    alice, bob = server.register("alice"), server.register("bob")
    drops = t.folder / "drops"
    drops.mkdir()
    first, second = drops / f"control-{secrets.token_hex(2)}.txt", drops / f"under-sheet-{secrets.token_hex(2)}.txt"
    first.write_text("dropped with no sheet open\n")
    second.write_text("dropped while a sheet was open\n")
    app = t.launch()
    steps.sign_in(t, app, b20.Via(proxy.url), alice)
    name = f"Drop room {secrets.token_hex(2)}"
    room = steps.open_room(t, app, alice, bob, name)
    box = f"role=AXTextArea;label=Message {name}"

    # 1. Control: the step reaches the conversation's drop target and the file becomes a chip.
    control = app.in_app_drop(box, [first], f"the message box of “{name}”, no sheet open")
    if not control.get("performed"):
        raise Fail(f"the control drop with no sheet open was not taken ({control}): the step does not reach the "
                   f"app's drop target here, so it cannot show what a drop under a sheet does")
    t.wait(f"the message box to show {first.name} as a chip", lambda: steps.shows_anywhere(app, first.name), 20)
    t.note(f"control: the drop reached {control.get('destination')} and the message box shows {first.name} as a chip")

    # 2. A sheet on the window: Add people.
    tab = b12.show_details(t, app, name, lambda: app.find(role="AXRadioButton", label="Members"), "the details' Members tab")
    app.press(f"path={tab['path']}")
    add = t.wait("Add people in the Members tab", lambda: app.find(label="Add people"), 20)
    app.press(f"path={add['path']}")
    t.wait("the Add people sheet", lambda: app.find(label="Name or Matrix ID"), 20)
    before = time.monotonic()
    server_ts = int(time.time() * 1000) - 2000
    under = app.in_app_drop(box, [second], f"the message box of “{name}”, Add people open as a sheet")
    t.note(f"under the sheet the drop reached {under.get('destination') or 'no view'} "
           f"({'taken' if under.get('performed') else 'not taken'})")
    t.wait("five seconds with the sheet open", lambda: time.monotonic() - before > 5, 10, interval=1)
    chip = steps.shows_anywhere(app, second.name)
    open_requests = uploads_and_sends(proxy, before)
    # The sheet's own Cancel (or Close, Done), found inside the sheet that holds the Add people field and pressed by its
    # path at once: the window holds other buttons of the same name (the Details sheet under it, the composer's chip).
    leave = sheet_button(app, "Name or Matrix ID", ("Cancel", "Close", "Done"))
    if leave is None:
        raise Fail("the Add people sheet offers no Cancel, Close or Done inside it")
    app.press(f"path={leave['path']};role=AXButton")
    t.wait("the Add people sheet to close", lambda: not app.find(label="Name or Matrix ID"), 20)
    closed = time.monotonic()
    t.wait(f"{QUIET_AFTER_CLOSE:.0f} seconds after the sheet closed", lambda: time.monotonic() - closed > QUIET_AFTER_CLOSE,
           QUIET_AFTER_CLOSE + 5, interval=1)
    requests = uploads_and_sends(proxy, before)
    events = sent_by(alice, room, alice.user_id, server_ts)
    t.note(f"after the drop under the sheet the message box {'shows' if chip else 'does not show'} {second.name} as a "
           f"chip (nothing is uploaded until Send in either case)")
    t.check(not open_requests and not requests,
            f"no upload and no send reached the proxy from the drop to {QUIET_AFTER_CLOSE:.0f} s after the sheet closed"
            + (f": {requests}" if requests else f" ({len(proxy.seen(before))} requests of the app in that time)"))
    t.check(not events, f"the server holds no message from alice in the room since the drop"
            + (f": {[e.get('content', {}).get('body') for e in events]}" if events else ""))
