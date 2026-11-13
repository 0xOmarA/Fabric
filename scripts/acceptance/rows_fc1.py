"""FC1. A first click from another app acts (batch B24, the lead's decision 4 of 2026-11-13).

A test copy is never the active application, so every real click the driver posts to it is a click from another app:
AppKit spends it on bringing the window forward unless the view under it takes the first click
(`acceptsFirstMouse(for:)`). So one real click on the conversation header's Threads tab must select the tab, and one
real click on a link in a message must open it, which a test copy records in `opened-links.txt` in its data root instead
of reaching the browser. Run on an app without `FirstClick.swift`, both clicks do nothing.

    scripts/acceptance.sh --only FC1
"""

from __future__ import annotations

import secrets
import time
from typing import List

import kit
import matrix
import steps
from kit import Fail, Row, row

ROOM = "First click"


def link_message(sender: matrix.User, room: str, url: str) -> str:
    """`sender` posts a message whose text holds one link showing its own address (a link whose words name another
    host asks to confirm its real target first, ES 1.7.4); returns its event id."""
    body = {"msgtype": "m.text", "body": f"see {url}", "format": "org.matrix.custom.html",
            "formatted_body": f"see <a href=\"{url}\">{url}</a>"}
    sent = sender.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/fc1-{secrets.token_hex(6)}",
                       body)
    return sent["event_id"]


def opened_links(t: Row) -> List[str]:
    """The links the test copy opened, as its recorder wrote them in the data root."""
    record = t.root / "opened-links.txt"
    return record.read_text(errors="replace").splitlines() if record.exists() else []


def tab_selected(app: kit.App, name: str) -> bool:
    node = app.find(role="AXRadioButton", label=name)
    return bool(node) and str(node.get("value")) in ("1", "True", "true")


@row("FC1", "A first click from another app selects a header tab and opens a message link", unlocked=True)
def fc1(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()
    steps.sign_in(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, ROOM)
    url = f"https://example.org/first-click/{secrets.token_hex(4)}"
    event = link_message(bob, room, url)
    app.wait_for(f"the link “{url}” in “{ROOM}”", 60, role="AXLink", label=url)
    t.note(f"signed in; “{ROOM}” is open and shows bob's message {event} with a link to {url}; a test copy is never "
           f"the active app, so each real click below is a first click from another app")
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
    app.wait_for(f"the link “{url}” again", 30, role="AXLink", label=url)

    # The link: one real click opens it.
    known = len(opened_links(t))
    clicked = time.monotonic()
    app.click(f"role=AXLink;label={url}")
    try:
        opened = t.wait(f"{url} to be opened after one real click on the link",
                        lambda: [line for line in opened_links(t)[known:] if url in line], 10)
        t.note(f"one real click on the link opened it {time.monotonic() - clicked:.1f} s later: the copy recorded "
               f"{opened[0].strip()[:160]}")
    except Fail:
        # What the window showed: where the link's element is next to its message, and whether a sheet came up.
        node = app.find(role="AXLink", label=url)
        cells = [n for n in app.tree() if n.get("role") == "AXCell" and url in (n.get("label") or "")]
        sheets = [n.get("title") or n.get("label") for n in app.tree() if n.get("role") == "AXSheet"]
        t.note(f"after the click: the link element {node and node.get('frame')}, its message's cell "
               f"{cells[0].get('frame') if cells else 'not found'}, sheets {sheets or 'none'}")
        failures.append(f"a person coming from another app who clicks a link in a message once sees nothing happen: "
                        f"{url} was not opened after one real click (the copy recorded {opened_links(t)[known:] or 'nothing'})")
    if failures:
        raise Fail("; ".join(failures))
