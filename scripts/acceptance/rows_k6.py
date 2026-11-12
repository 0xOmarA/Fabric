"""K6. VoiceOver reaches and operates every screen, checked from outside the app through the Accessibility interface
VoiceOver itself reads (never by switching VoiceOver on: it speaks and takes the keyboard).

For each surface in SURFACES the row opens it through Accessibility only and walks every window's tree with
`axdrive audit`, which prints each element once with how its parent reaches it. It records, per surface:

- an element its parent offers only as a table row (AXRows) or only in navigation order, not among its AXChildren:
  VoiceOver's walk through children does not enter it;
- an element whose AXParent does not name the parent that offered it;
- a visible control with no role, no name, or no action where it needs one (a button that cannot be pressed, a row
  that can neither be pressed nor selected, a text field whose value cannot be set);
- a message row that does not read out its sender, its text and its time.

A finding is reported for the first surface it shows on (the windows still on screen are walked again for every
surface). Then the main flow runs through Accessibility alone and is checked on the server: open a room from the
sidebar by pressing its row, send a message, react to one, open Settings.

Add a surface with one line in SURFACES: its name, the opener (a function of the row's context; None when the surface
is already showing) and what has to show for it to count as open.
"""

from __future__ import annotations

import json
import re
import secrets
import subprocess
import time
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
from kit import Fail, Row, row

# Roles a person operates, and the action each needs to be operated.
PRESSED = {"AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton", "AXLink", "AXDisclosureTriangle", "AXTab",
           "AXMenuItem", "AXMenuBarItem"}
POPPED = {"AXPopUpButton", "AXComboBox"}
EDITED = {"AXTextField", "AXTextArea", "AXSearchField"}
ADJUSTED = {"AXSlider", "AXIncrementor", "AXStepper"}
ROWS = {"AXRow", "AXCell"}
CONTROLS = PRESSED | POPPED | EDITED | ADJUSTED | ROWS


@dataclass
class Finding:
    kind: str
    element: str

    def key(self) -> Tuple[str, str]:
        return (self.kind, self.element)


@dataclass
class Context:
    """What the openers share: the row, the app, the users, the room and the messages in it."""
    t: Row
    app: kit.App
    server: kit.Server
    alice: Any
    bob: Any
    room: str = ""
    room_name: str = ""
    plain: str = ""
    thread_root: str = ""
    seen: Dict[Tuple[str, str], str] = field(default_factory=dict)
    report: Dict[str, List[str]] = field(default_factory=dict)
    flow: List[str] = field(default_factory=list)


@dataclass
class Surface:
    name: str
    opener: Optional[Callable[[Context], None]]
    shows: Dict[str, str]                          # a query App.find answers when the surface is open
    closer: Optional[Callable[[Context], None]] = None


# MARK: Reading the tree


def audit(app: kit.App) -> List[Dict[str, Any]]:
    """The app's windows, each element once (`axdrive audit`), without the menu bar: the system's Apple menu lists the
    owner's recent items, which no evidence may carry. While the login session is locked macOS answers every app's
    AXWindows with the application itself (seen on every app on the Mac), so a locked screen fails the walk."""
    try:
        result = app.ax("audit", "60", check=False)
    except subprocess.TimeoutExpired:
        raise Fail("the app did not answer an Accessibility walk within 60 s") from None
    if result.returncode != 0:
        raise Fail(f"axdrive audit: {result.stderr.strip()}")
    nodes = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    if any(n["depth"] == 0 and n["role"] == "AXApplication" for n in nodes):
        raise Fail("Accessibility answers the app's windows with the application itself"
                   + (" because the screen is locked" if kit.screen_locked() else " although the screen is not locked"))
    menus = [n["path"] + "/" for n in nodes if n["role"] == "AXMenuBar"]
    return [n for n in nodes if n["role"] != "AXMenuBar" and not any(n["path"].startswith(m) for m in menus)]


def matches(node: Dict[str, Any], role: Optional[str] = None, subrole: Optional[str] = None,
            label: Optional[str] = None, exact: Optional[str] = None) -> bool:
    """App.find's query over one audit line."""
    if role and node["role"] != role or subrole and node["subrole"] != subrole:
        return False
    if exact is not None and exact not in (node.get("title"), node.get("description")):
        return False
    fields = [node.get(k) or "" for k in ("title", "description", "value", "placeholder", "identifier", "titleElement")]
    return label is None or any(label.lower() in f.lower() for f in fields)


def wait_shown(ctx: "Context", what: str, timeout: float = 30, **query: Any) -> Dict[str, Any]:
    """Waits until an element matching `query` shows, read with the audit walk (which never loops on an element that
    lists itself, as `tree` does while the screen is locked)."""
    return ctx.t.wait(what, lambda: next((n for n in audit(ctx.app) if matches(n, **query)), None), timeout, 0.5)


def name_of(node: Dict[str, Any]) -> str:
    return node.get("title") or node.get("description") or node.get("titleElement") or ""


def describe(node: Dict[str, Any]) -> str:
    words = name_of(node) or node.get("value") or node.get("placeholder") or node.get("help") or ""
    words = re.sub(r"\s+", " ", words)[:60]
    return f"{node['role'] or '(no role)'}{'/' + node['subrole'] if node.get('subrole') else ''} “{words}”"


def visible(node: Dict[str, Any], window: Optional[List[float]]) -> bool:
    x, y, w, h = node.get("frame") or [0, 0, 0, 0]
    if w <= 0 or h <= 0:
        return False
    if not window:
        return True
    wx, wy, ww, wh = window
    return x < wx + ww and x + w > wx and y < wy + wh and y + h > wy


def subtree_text(nodes: List[Dict[str, Any]], index: int) -> str:
    """Every text an element and its descendants read out: what VoiceOver says for a row or cell without a label."""
    path = nodes[index]["path"]
    words = []
    for node in nodes[index:]:
        if node["path"] != path and not node["path"].startswith(path + "/"):
            break
        words += [node.get(k) for k in ("title", "description", "value") if node.get(k)]
    return " ".join(words)


def findings_in(nodes: List[Dict[str, Any]]) -> List[Finding]:
    found: List[Finding] = []
    windows: Dict[str, List[float]] = {n["path"]: n["frame"] for n in nodes if n["depth"] == 0}
    for index, node in enumerate(nodes):
        role = node["role"]
        window = windows.get(node["path"].split("/")[0])
        if node["via"] in ("rows", "navigation"):
            found.append(Finding(f"offered by its parent only through AX{'Rows' if node['via'] == 'rows' else 'ChildrenInNavigationOrder'}, "
                                 f"not AXChildren", describe(node)))
        elif node["depth"] > 0 and not node["parentOK"]:
            found.append(Finding("its AXParent is not the element that lists it", describe(node)))
        if not visible(node, window) or node["depth"] == 0:
            continue
        if not role:
            found.append(Finding("visible element with no role", describe(node)))
            continue
        if role not in CONTROLS or not node.get("enabled", True):
            continue
        actions = set(node.get("actions") or [])
        if role in ROWS:
            spoken = name_of(node) or subtree_text(nodes, index)
            if not spoken.strip():
                found.append(Finding("row or cell reads out nothing", describe(node)))
        elif role in EDITED:
            if not (name_of(node) or node.get("placeholder")):
                found.append(Finding("text field with no name", describe(node)))
        elif not name_of(node) and not (role == "AXCheckBox" and node.get("value") not in ("", "0", "1")):
            found.append(Finding("control with no name", describe(node)))
        if role in PRESSED and "AXPress" not in actions:
            found.append(Finding("control with no AXPress", describe(node)))
        elif role in POPPED and not actions & {"AXPress", "AXShowMenu"}:
            found.append(Finding("pop-up with no AXPress or AXShowMenu", describe(node)))
        elif role in ADJUSTED and not actions & {"AXIncrement", "AXDecrement"} and not node.get("valueSettable"):
            found.append(Finding("adjustable control that cannot be adjusted", describe(node)))
        elif role in EDITED and not node.get("valueSettable") and node.get("subrole") != "AXSecureTextField" \
                and "AXPress" not in actions and node.get("description") != "Messages":
            # A read-only text area (a message's text) is not a field; only an editable-looking one is checked.
            if node.get("placeholder"):
                found.append(Finding("text field whose value cannot be set", describe(node)))
    return found


def message_findings(nodes: List[Dict[str, Any]], messages: List[Dict[str, Any]], names: Dict[str, str]) -> List[Finding]:
    """Each message the server holds and the window shows must read out its sender, its text and its time from one
    element, as VoiceOver reads a message row."""
    found = []
    labels = [(name_of(n) + " " + (n.get("value") or "")) for n in nodes if n["role"] not in ("AXStaticText", "AXTextArea")]
    shown = [n for n in nodes if any(m["body"] in (n.get("value") or "") + name_of(n) for m in messages)]
    if messages and not shown:
        return [Finding("no element reads any message of the open conversation", f"{len(messages)} messages on the server")]
    for message in messages:
        if not any(message["body"] in (n.get("value") or "") + name_of(n) for n in nodes):
            continue  # scrolled out of view
        stamp = datetime.fromtimestamp(message["ts"] / 1000)
        times = {stamp.strftime("%H:%M"), stamp.strftime("%-I:%M")}
        sender = names[message["sender"]]
        if not any(message["body"] in label and sender in label and any(t in label for t in times) for label in labels):
            closest = next((label for label in labels if message["body"] in label), "")
            found.append(Finding("message does not read out its sender, text and time in one element",
                                 f"“{message['body']}” from {sender} at {stamp:%H:%M}; read as “{closest[:120]}”"))
    return found


def record(ctx: Context, surface: str, findings: List[Finding]) -> None:
    fresh = []
    for finding in findings:
        if finding.key() in ctx.seen:
            continue
        ctx.seen[finding.key()] = surface
        fresh.append(finding)
    grouped: Dict[str, List[str]] = {}
    for finding in fresh:
        grouped.setdefault(finding.kind, []).append(finding.element)
    lines = []
    for kind, elements in grouped.items():
        sample = "; ".join(elements[:4]) + (f"; and {len(elements) - 4} more" if len(elements) > 4 else "")
        lines.append(f"{kind} ({len(elements)}): {sample}")
    ctx.report[surface] = lines


def walk_surface(ctx: Context, surface: Surface) -> None:
    app = ctx.app
    try:
        if surface.opener:
            surface.opener(ctx)
        wait_shown(ctx, f"the {surface.name} surface", 60, **surface.shows)
    except Fail as failure:
        ctx.report[surface.name] = [f"could not be opened through Accessibility: {failure}"]
        return
    nodes = audit(app)
    findings = findings_in(nodes)
    if surface.name == "conversation" and ctx.room:
        messages = [{"sender": e["sender"], "body": e["content"].get("body", ""), "ts": e["origin_server_ts"]}
                    for e in ctx.alice.messages(ctx.room) if e.get("type") == "m.room.message"
                    and "m.relates_to" not in e.get("content", {})]
        names = {ctx.alice.user_id: ctx.alice.localpart, ctx.bob.user_id: ctx.bob.localpart}
        findings += message_findings(nodes, messages, names)
    record(ctx, surface.name, findings)
    ctx.t.note(f"{surface.name}: walked {len(nodes)} elements; "
               + ("nothing found" if not ctx.report[surface.name] else f"{len(ctx.report[surface.name])} kinds of finding"))
    if surface.closer:
        try:
            surface.closer(ctx)
        except Fail as failure:
            ctx.report[surface.name].append(f"could not be closed through Accessibility: {failure}")


# MARK: Openers


def press_any(app: kit.App, *queries: str) -> str:
    for query in queries:
        if app.ax("press", query, check=False).returncode == 0:
            return query
    raise Fail(f"none of {', '.join(queries)} could be pressed")


def sign_in_password_page(ctx: Context) -> None:
    ctx.app.set("role=AXTextField", ctx.server.url)
    ctx.app.press("role=AXButton;exact=Continue")


def finish_sign_in(ctx: Context) -> None:
    app, alice = ctx.app, ctx.alice
    before = {d["device_id"] for d in alice.devices()}
    app.set("role=AXTextField;label=Matrix ID", alice.localpart)
    app.set("subrole=AXSecureTextField", alice.password)
    app.press("role=AXButton;exact=Continue")
    ctx.t.wait(f"a new device of {alice.user_id} on the server",
               lambda: [d for d in alice.devices() if d["device_id"] not in before], 60)
    ctx.room_name = f"Reach room {secrets.token_hex(2)}"
    ctx.room = ctx.bob.create_room(ctx.room_name, invite=[alice.user_id])
    alice.join(ctx.room)
    ctx.plain = f"plain words {secrets.token_hex(3)}"
    ctx.bob.send_text(ctx.room, ctx.plain)
    ctx.thread_root = f"thread root {secrets.token_hex(3)}"
    root = ctx.bob.send_text(ctx.room, ctx.thread_root)
    ctx.bob.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(ctx.room)}/send/m.room.message/{secrets.token_hex(8)}",
                 {"msgtype": "m.text", "body": f"thread reply {secrets.token_hex(3)}",
                  "m.relates_to": {"rel_type": "m.thread", "event_id": root, "is_falling_back": True,
                                   "m.in_reply_to": {"event_id": root}}})
    wait_shown(ctx, f"“{ctx.room_name}” in the room list", 90, label=ctx.room_name)


def open_room_by_press(ctx: Context) -> None:
    """VoiceOver opens a conversation by pressing its row (VO-Space). Selecting the table's row is what a mouse click
    does; it is the fallback only so the remaining surfaces can still be walked, and the flow records it."""
    app = ctx.app
    pressed = press_any(app, f"role=AXRow;label={ctx.room_name}", f"role=AXCell;label={ctx.room_name}")
    try:
        wait_shown(ctx, "the conversation to open after the row was pressed", 30, role="AXTextArea", label="Message")
        ctx.flow.append(f"opened “{ctx.room_name}” by AXPress on its row ({pressed})")
    except Fail:
        ctx.flow.append(f"FAILED: AXPress on the conversation row of “{ctx.room_name}” ({pressed}) did not open it; "
                        f"the remaining surfaces were reached by selecting the row (AXSelectedRows), as a click does")
        app.select(f"role=AXCell;label={ctx.room_name}")


def open_thread(ctx: Context) -> None:
    press_any(ctx.app, "role=AXButton;label=1 reply", "role=AXButton;label=repl")


def close_card(ctx: Context) -> None:
    press_any(ctx.app, "role=AXButton;exact=Close", "role=AXButton;label=Close")


def open_details(ctx: Context) -> None:
    ctx.app.menu("View/Show Details")


def open_members(ctx: Context) -> None:
    press_any(ctx.app, "role=AXRadioButton;label=Members", "role=AXTab;label=Members", "role=AXButton;label=Members")


def open_search(ctx: Context) -> None:
    ctx.app.menu("Edit/Find/Search")


def search_for_message(ctx: Context) -> None:
    open_search(ctx)
    wait_shown(ctx, "the search field", 30, role="AXTextField", label="Search")
    ctx.app.set("role=AXTextField;label=Search", ctx.plain.split()[0])


def cancel_search(ctx: Context) -> None:
    query = "role=AXTextField;label=Search"
    if ctx.app.ax("action", query, "AXCancel", check=False).returncode != 0:
        press_any(ctx.app, "role=AXButton;exact=Cancel", "role=AXButton;label=Clear", "role=AXButton;label=Close")


def open_settings(ctx: Context) -> None:
    ctx.app.menu("Fabric/Settings…")


def settings_pane(name: str) -> Callable[[Context], None]:
    def opener(ctx: Context) -> None:
        query = f"role=AXRow;label={name}"
        if ctx.app.ax("press", query, check=False).returncode != 0:
            ctx.app.select(f"role=AXCell;label={name}")
    return opener


def press_button(label: str) -> Callable[[Context], None]:
    """Presses the button, radio button or tab named `label` (exactly first, then containing it)."""
    roles = ("AXButton", "AXRadioButton", "AXTab")
    return lambda ctx: press_any(ctx.app, *[f"role={r};exact={label}" for r in roles],
                                 *[f"role={r};label={label}" for r in roles])


def cancel_sheet(ctx: Context) -> None:
    press_any(ctx.app, "role=AXButton;exact=Cancel", "role=AXButton;exact=Close", "role=AXButton;exact=Done")


def close_settings(ctx: Context) -> None:
    """Presses the close button of the window that holds the Settings section list (its title is the pane's name)."""
    nodes = audit(ctx.app)
    sections = next((n for n in nodes if matches(n, label="Settings sections")), None)
    if sections is None:
        raise Fail("no Settings window to close")
    window = sections["path"].split("/")[0] + "/"
    close = next((n for n in nodes if n["path"].startswith(window) and n["subrole"] == "AXCloseButton"), None)
    if close is None:
        raise Fail("the Settings window has no close button")
    ctx.app.press(f"path={close['path']};subrole=AXCloseButton")


def start_voice_call(ctx: Context) -> None:
    ctx.app.menu("Conversation/Start Voice Call")


def end_call(ctx: Context) -> None:
    press_any(ctx.app, "role=AXButton;label=End", "role=AXButton;label=Leave", "role=AXButton;label=Hang")


PANES = ["Notifications", "Appearance", "Messages & media", "Calls", "Privacy & security", "Agents", "Storage",
         "Advanced"]

SURFACES: List[Surface] = [
    Surface("sign-in: server page", None, {"label": "Sign in to Matrix"}),
    Surface("sign-in: password page", sign_in_password_page, {"subrole": "AXSecureTextField"}),
    Surface("sidebar", finish_sign_in, {"role": "AXRadioButton", "label": "Home"}),
    Surface("conversation", open_room_by_press, {"role": "AXTextArea", "label": "Message"}),
    Surface("message box", lambda ctx: ctx.app.ax("focus", "role=AXTextArea;label=Message"),
            {"role": "AXTextArea", "label": "Message"}),
    Surface("thread", open_thread, {"label": "Thread"}, close_card),
    Surface("room details", open_details, {"role": "AXRadioButton", "label": "Members"}),
    Surface("member list", open_members, {"label": "Find members"}),
    Surface("search", search_for_message, {"role": "AXTextField", "label": "Search"}, cancel_search),
    Surface("Settings", open_settings, {"label": "Settings sections"}),
    *[Surface(f"Settings: {pane}", settings_pane(pane), {"label": pane}) for pane in PANES],
    Surface("Settings: account", settings_pane("@alice"), {"label": "Account information"}),
    Surface("Settings: devices", press_button("Devices"), {"label": "Devices"}),
    Surface("Settings: server settings", press_button("Server settings"), {"label": "Server settings"}),
    Surface("recovery sheet", lambda ctx: (settings_pane("Privacy & security")(ctx),
                                           press_button("Set Up Recovery…")(ctx)),
            {"label": "Set up recovery"}, cancel_sheet),
    Surface("verification sheet", press_button("Verify This Device"), {"label": "Verif"}, cancel_sheet),
    Surface("call window", lambda ctx: (close_settings(ctx), start_voice_call(ctx)), {"label": "End"}, end_call),
]


# MARK: The flow


def send_and_react(ctx: Context) -> None:
    """Sends a message and reacts to bob's, through Accessibility alone; both are checked on the server."""
    app, alice, bob, t = ctx.app, ctx.alice, ctx.bob, ctx.t
    text = f"sent by accessibility {secrets.token_hex(3)}"
    try:
        app.set("role=AXTextArea;label=Message", text)
        app.press("role=AXButton;exact=Send")
        t.wait("the message on the server", lambda: [m for m in bob.texts(ctx.room) if m["body"] == text
                                                     and m["sender"] == alice.user_id], 30)
        ctx.flow.append(f"sent “{text}”: the server holds it from {alice.user_id}")
    except Fail as failure:
        ctx.flow.append(f"FAILED: send through Accessibility: {failure}")
    target = next((m for m in bob.texts(ctx.room) if m["body"] == ctx.plain), None)
    if target is None:
        ctx.flow.append("FAILED: bob's message is not on the server")
        return
    row_node = next((n for n in audit(app) if ctx.plain in name_of(n) and any("React" in a or "Reaction" in a
                                                                              for a in n.get("actions") or [])), None)
    if row_node is None:
        ctx.flow.append(f"FAILED: no element reading “{ctx.plain}” offers a reaction action")
        return
    action = next(a for a in row_node["actions"] if "React" in a or "Reaction" in a)
    query = f"path={row_node['path']};role={row_node['role']}"
    result = app.ax("action", query, action, check=False)
    if result.returncode != 0:
        ctx.flow.append(f"FAILED: the message's action {action.splitlines()[0]} answered {result.stderr.strip()}")
        return
    if "Add Reaction" in action:
        # The picker opens; its first emoji is chosen through Accessibility. The picker is walked as a surface too.
        wait_shown(ctx, "the reaction picker", 30, label="Emoji picker")
        record(ctx, "reaction picker", findings_in(audit(app)))
        emoji = next((n for n in audit(app) if n["role"] in ("AXButton", "AXCell")
                      and re.fullmatch(r"[^\w\s]{1,8}", name_of(n) or n.get("value") or "")), None)
        if emoji is None:
            ctx.flow.append("FAILED: the reaction picker offers no emoji button through Accessibility")
            return
        app.press(f"role={emoji['role']};exact={name_of(emoji)}")

    def reaction() -> Optional[Dict[str, Any]]:
        return next((e for e in bob.messages(ctx.room) if e.get("type") == "m.reaction" and e.get("sender") == alice.user_id
                     and e["content"].get("m.relates_to", {}).get("event_id") == target["event_id"]), None)
    try:
        found = t.wait("alice's reaction on the server", reaction, 30)
        ctx.flow.append(f"reacted to bob's message through its action “{action.splitlines()[0]}”: the server holds "
                        f"{found['content']['m.relates_to'].get('key')} from {alice.user_id}")
    except Fail as failure:
        ctx.flow.append(f"FAILED: react through Accessibility: {failure}")


@row("K6", "VoiceOver reaches and operates every screen", unlocked=True)
def k6(t: Row) -> None:
    server = t.server()
    ctx = Context(t, t.launch(agent=False), server, server.register("alice"), server.register("bob"))
    for surface in SURFACES:
        if surface.name == "thread":
            send_and_react(ctx)
        walk_surface(ctx, surface)
    opened = not any(line.startswith("could not be opened") for line in ctx.report.get("Settings", []))
    ctx.flow.append("opened Settings from its menu item" if opened else "FAILED: Settings did not open from its menu item")
    for surface in [s.name for s in SURFACES] + ["reaction picker"]:
        for line in ctx.report.get(surface, []):
            t.note(f"[{surface}] {line}")
    for line in ctx.flow:
        t.note(f"[flow] {line}")
    problems = sum(len(v) for v in ctx.report.values()) + sum(1 for line in ctx.flow if line.startswith("FAILED"))
    t.check(problems == 0, f"{problems} accessibility problems across {len(ctx.report)} surfaces and the flow (above)")
