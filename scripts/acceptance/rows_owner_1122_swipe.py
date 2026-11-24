"""U1122S: what a REAL click on a sidebar swipe action does (the owner's report 6 of 2026-11-22, the lead's order of
2026-11-23 06:41), with the copy not in front and, when the runner may bring it forward, in front: Hide Alerts must mute
the room on the server, Mark as Read must move the read marker to the newest message, and Leave must ask before it
leaves (a first click from another app on Leave only brings the window forward, and the strip stays open for the next
click). Each click is a real pointer event
posted to the copy; the swipe itself is the in-app gesture B54 uses. Made-up accounts only.
"""

from __future__ import annotations

import json
import secrets
from typing import Any, Dict, List

import backends
import kit
import notify
import rows_owner_1117
import steps
from kit import Fail, Row, row


def row_input(app: kit.App, query: str, operation: str, *args: str) -> Dict[str, Any]:
    """The sidebar row's in-app input step (as B54 uses it)."""
    result = app.ax("row-input", query, operation, *args, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the sidebar row did not {operation}: {result.stderr.strip()}")
    return json.loads(result.stdout)


def first_click(app: kit.App, query: str) -> str:
    """What a click on the element `query` matches meets in its window, as the in-app driver reports it."""
    result = app.ax("first-click", query, check=False, backend=backends.IN_APP)
    return (result.stdout or result.stderr).strip()[:300]


@row("U1122S", "A real click on a sidebar swipe action does what it says, with the copy in front or not", unlocked=True)
def u1122s(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    results: List[str] = []
    modes = ["background"] + (["front"] if kit.MAY_COME_FORWARD else [])
    rooms: Dict[str, str] = {}
    for mode in modes:
        for kind in ("alerts", "read"):
            name = f"Swipe {kind} {mode} {secrets.token_hex(2)}"
            room = bob.create_room(name, invite=[alice.user_id])
            alice.join(room)
            rooms[f"{kind}-{mode}"] = room
            steps.wait_listed(t, app, name)
    home = f"Swipe home {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, home)
    last: Dict[str, str] = {}
    for key, room in rooms.items():
        if key.startswith("read"):
            last[key] = bob.send_text(room, f"unread message {secrets.token_hex(3)}")

    def find_cell(key: str) -> Dict[str, Any]:
        prefix = f"Swipe {key.split('-')[0]} {key.split('-')[1]} "
        return t.wait(f"the row of {key}", lambda: rows_owner_1117.sidebar_cell(app, prefix), 30)

    def muted(room: str) -> bool:
        rules = alice.call("GET", "/_matrix/client/v3/pushrules/global/")
        return any(rule.get("rule_id") == room for group in ("override", "room") for rule in rules.get(group, [])
                   if rule.get("enabled") and rule.get("actions") in ([], ["dont_notify"]))

    def read_up_to(room: str, event: str) -> bool:
        try:
            marker = alice.call("GET", f"/_matrix/client/v3/user/{alice.user_id}/rooms/{room}/account_data/m.fully_read")
        except Exception:  # no marker yet: the server answers 404
            return False
        return isinstance(marker, dict) and marker.get("event_id") == event

    def attempt(mode: str, key: str, title: str, edge: str, done) -> None:
        cell = find_cell(key)
        query = f"path={cell['path']}"
        shown = row_input(app, query, "swipe", edge)
        titles = [b["title"] for b in shown["buttons"]]
        if title not in titles:
            results.append(f"{mode} {title}: not offered (offered {titles})")
            return
        meets = first_click(app, f"role=AXButton;exact={title}")
        app.click(f"role=AXButton;exact={title}")
        after = row_input(app, query, "inspect")
        ok = False
        try:
            t.wait(f"{title} to take effect on the server ({mode})", done, 15)
            ok = True
        except Fail:
            pass
        sheet = any(n["role"] == "AXSheet" for n in app.tree())
        if title == "Leave" and mode == "background":
            # A first click from another app on Leave only brings the window forward (rule 3); the strip stays open
            # for the next click, so leaving never takes a second swipe (the owner's report 6).
            ok = not sheet and "Leave" in [b["title"] for b in after["buttons"]]
        trace = [e.get("eventMessage", "")[:80] for e in t.log(f'processID == {app.pid} AND eventMessage BEGINSWITH "swipe "')][-6:]
        results.append(f"{mode} {title}: effect {'yes' if ok else 'NO'}; strip after {[b['title'] for b in after['buttons']]}; "
                       f"key {after.get('key')}; sheet {sheet}; the app's swipe log: {trace}; the click meets: {meets}")
        t.note(results[-1])
        if sheet:
            app.press("role=AXButton;exact=Cancel")
        if after["buttons"]:
            row_input(app, query, "swipe", "240" if edge.startswith("-") else "-240")

    for mode in modes:
        front = 0
        if mode == "front":
            try:
                front = notify.raise_app(app.pid)
            except kit.MayNotComeForward as refusal:
                results.append(f"front: not run ({refusal})")
                t.note(results[-1])
                continue
        try:
            attempt(mode, f"alerts-{mode}", "Hide Alerts", "-240", lambda m=mode: muted(rooms[f"alerts-{m}"]))
            attempt(mode, f"read-{mode}", "Mark as Read", "240", lambda m=mode: read_up_to(rooms[f"read-{m}"], last[f"read-{m}"]))
            attempt(mode, f"alerts-{mode}", "Leave", "-240", lambda: any(n["role"] == "AXSheet" for n in app.tree()))
        finally:
            if front:
                notify.give_back(front)
    failed = [line for line in results if ": effect NO" in line]
    if failed:
        raise Fail("a real click on a swipe action did nothing: " + " | ".join(failed))
