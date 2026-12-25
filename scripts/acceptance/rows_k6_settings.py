"""K6S. The Settings sidebar, as VoiceOver gets it from outside the app: one part of K6 that runs in about a minute.

Opens Settings from the app menu and reads the list “Settings sections” through the Accessibility interface an
outside client uses (`axdrive audit`): the list must offer its rows among its AXChildren, and each row must hold one
element that reads the row's name (the account, Add Account…, each pane), says whether it is the chosen pane, and
presses: a pane's press chooses it (the window's title becomes the pane's name), Add Account…'s opens sign-in.
Nothing is chosen by its place in the list.
"""

from __future__ import annotations

import json
from typing import Any, Dict, List, Optional

import backends
import kit
import steps
from kit import Fail, Row, row
from rows_activity_inbox import capture

PANES = ["Notifications", "Appearance", "Messages & media", "Keyboard Shortcuts", "Calls", "Privacy & security", "Agents", "Storage",
         "Sync", "Software Updates", "Diagnostics", "Accessibility"]


# What the last read of the windows found, for the evidence when a wait runs out.
LAST = [""]


def audit(app: kit.App) -> List[Dict[str, Any]]:
    """Every element of the app's windows once, with how its parent reaches it, read from outside the app."""
    result = app.ax("audit", "60", check=False, backend=backends.OUTSIDE)
    if result.returncode != 0:
        raise Fail(f"axdrive audit: {result.stderr.strip()}")
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def name_of(node: Dict[str, Any]) -> str:
    return node.get("title") or node.get("description") or ""


def sidebar(app: kit.App) -> Optional[Dict[str, Any]]:
    """Each row of “Settings sections” with the named element inside it: [{row, element}] in list order; nothing while
    the window is not there or the app is too busy to answer (a fully loaded Mac), so a wait asks again."""
    try:
        nodes = audit(app)
    except Fail as failure:
        LAST[0] = str(failure)
        return None
    LAST[0] = f"{len(nodes)} elements; lists: {[n.get('description') for n in nodes if n['role'] == 'AXList']}; " \
        f"windows: {[name_of(n) for n in nodes if n['depth'] == 0]}"
    listing = next((n for n in nodes if n["role"] == "AXList" and n.get("description") == "Settings sections"), None)
    if listing is None:
        return None
    rows = [n for n in nodes if n["role"] == "AXRow" and n["path"].rsplit("/", 1)[0] == listing["path"]]
    found = []
    for each in rows:
        inside = [n for n in nodes if n["path"].startswith(each["path"] + "/") and name_of(n)]
        found.append({"row": each, "element": inside[0] if inside else None})
    containers = [n for n in nodes if n["role"] in ("AXWindow", "AXSheet") and listing["path"].startswith(n["path"] + "/")]
    window = max(containers, key=lambda n: len(n["path"]), default=None)
    return {"list": listing, "rows": found, "window": window}


def named(rows: List[Dict[str, Any]]) -> List[str]:
    return [name_of(r["element"]) if r["element"] else "" for r in rows]


@row("K6S", "The Settings sidebar names, selects and presses every row through Accessibility", unlocked=True,
     pixels=True)
def k6s(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    app.wait_for("the main window's sidebar", 60, role="AXRadioButton", label="Home")
    name = kit.plist_value(app.row.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    try:
        # The account row shows first, the rest once the panes are built: wait for every row the list will hold, the
        # account, Add Account… and the nine panes. The hairline under Add Account… is drawn in its row and is no row
        # of its own since 5b5a2779f (an empty row and cell to VoiceOver before).
        seen = t.wait(f"the Settings window's list “Settings sections” with its {len(PANES) + 2} rows",
                      lambda: (lambda now: now if now and len(now["rows"]) >= len(PANES) + 2 else None)(sidebar(app)), 30)
    except Fail as failure:
        tree = app.tree()
        raise Fail(f"{failure}; the last read: {LAST[0]}; the app is {'running' if app.alive() else 'gone'}; a tree read "
                   f"finds {len(tree)} elements, lists {[n.get('description') for n in tree if n['role'] == 'AXList']}")\
            from None
    rows = seen["rows"]
    names = named(rows)
    t.note(f"from outside: “Settings sections” holds {len(rows)} AXRows reading {names}")
    t.check(all(r["row"]["via"] == "children" for r in rows) and rows,
            f"the list offers its {len(rows)} rows among its AXChildren (found: "
            f"{sorted({r['row']['via'] for r in rows})})")
    expected = [alice.localpart, "Add Account…"] + PANES
    spoken = [n for n in names if n]
    t.check(len(spoken) == len(expected) and alice.user_id in spoken[0] and spoken[1] == "Add Account…"
            and all(s.startswith(p) for s, p in zip(spoken[2:], PANES)),
            f"each row reads its name: the account, Add Account…, then the nine panes in order "
            f"(read: {spoken})")
    t.check(len(names) == len(expected) and all(names),
            f"the list holds exactly those {len(expected)} rows and none reads nothing (no hairline row; "
            f"{len(names)} rows, {sum(1 for n in names if not n)} read nothing)")
    chosen = [name_of(r["element"]) for r in rows if r["element"] and r["element"].get("selected")]
    t.note(f"chosen when Settings opened: {chosen}; window title “{name_of(seen['window'] or {})}”")
    t.check(len(chosen) == 1, f"exactly one row says it is the chosen one (read: {chosen})")

    for pane in PANES:
        target = t.wait(f"the element that reads “{pane}”", lambda: next(
            (r["element"] for r in (sidebar(app) or {"rows": []})["rows"]
             if r["element"] and name_of(r["element"]).startswith(pane)), None), 30)
        t.check("AXPress" in (target.get("actions") or []), f"the “{pane}” element offers AXPress "
                f"({target.get('actions')})")
        pressed = app.ax("press", f"path={target['path']};role={target['role']}", check=False, backend=backends.OUTSIDE)
        t.note(f"pressed “{name_of(target)}” ({target['role']}): status {pressed.returncode} "
               f"{pressed.stderr.strip()[:80]}")
        t.check(pressed.returncode == 0, f"the press on “{pane}” is answered without an error "
                f"({pressed.stderr.strip()[:80]})")

        def opened() -> Optional[Dict[str, Any]]:
            now = sidebar(app)
            if now and now["window"] and name_of(now["window"]) == pane:
                chosen = [name_of(r["element"]) for r in now["rows"] if r["element"] and r["element"].get("selected")]
                return now if len(chosen) == 1 and chosen[0].startswith(pane) else None
            return None
        t.wait(f"the {pane} pane to open with its row the one chosen", opened, 20)
        t.note(f"the window's title is “{pane}” and its row alone reads as chosen")
        capture(app, "preferences-" + pane.lower().replace(" & ", "-").replace(" ", "-"))
        if pane == "Calls":
            original = next(node["frame"] for node in app.tree() if node["role"] == "AXWindow")
            app.resize(472, 650)
            nodes = app.tree()
            for notice in [node for node in nodes if node["role"] == "AXGroup" and "Permissions below" in kit.name_of(node)]:
                area = next(n for n in reversed(nodes) if n["role"] == "AXScrollArea" and notice["path"].startswith(n["path"] + "/"))
                left, top, width, height = notice["frame"]
                t.check(area["frame"][0] < left and left + width < area["frame"][0] + area["frame"][2],
                        "both sides of the microphone warning fit inside the compact content column")
                label = next(n for n in nodes if n["role"] == "AXStaticText" and n["path"].startswith(notice["path"] + "/"))
                _, y, _, h = label["frame"]
                t.check(top < y and y + h < top + height, "the wrapped warning clears both painted edges")
            capture(app, "preferences-calls-minimum")
            app.resize(int(original[2]), int(original[3]))

    add = t.wait("the element that reads “Add Account…”", lambda: next(
        (r["element"] for r in (sidebar(app) or {"rows": []})["rows"]
         if r["element"] and name_of(r["element"]) == "Add Account…"), None), 30)
    account = t.wait("the element that reads the account", lambda: next(
        (r["element"] for r in (sidebar(app) or {"rows": []})["rows"]
         if r["element"] and alice.user_id in name_of(r["element"])), None), 30)
    pressed = app.ax("press", f"path={account['path']};role={account['role']}", check=False, backend=backends.OUTSIDE)
    t.check(pressed.returncode == 0, f"the press on the account row is answered without an error "
            f"({pressed.stderr.strip()[:80]})")
    def account_pane() -> Optional[str]:
        """The window's title once the account's pane shows: the account row the one chosen, the window no longer
        titled for the pane open before (Storage) or any other pane, and the user ID read in the pane itself, outside
        the sidebar's list, whose account row reads it too."""
        now = sidebar(app)
        if not now or not now["window"] or name_of(now["window"]) in PANES:
            return None
        if not any(r["element"] and r["element"].get("selected") and alice.user_id in name_of(r["element"])
                   for r in now["rows"]):
            return None
        listed = now["list"]["path"] + "/"
        in_pane = [n for n in app.tree() if n["role"] == "AXStaticText" and not n["path"].startswith(listed)
                   and any(alice.user_id in (n.get(k) or "") for k in ("title", "description", "value"))]
        return name_of(now["window"]) if in_pane else None
    title = t.wait("the account's pane, which names its user ID outside the sidebar, with the account row the one "
                   "chosen and the window no longer titled for another pane", account_pane, 20)
    t.note(f"pressing the account row from outside opened its pane (window title “{title}”)")
    pressed = app.ax("press", f"path={add['path']};role={add['role']}", check=False, backend=backends.OUTSIDE)
    t.check(pressed.returncode == 0, f"the press on Add Account… ({add['role']}) is answered without an error "
            f"({pressed.stderr.strip()[:80]})")
    t.wait("the sign-in window that Add Account… opens", lambda: app.find(label="Sign in to Matrix"), 20)
    t.note("Add Account… pressed from outside opened the sign-in window")
