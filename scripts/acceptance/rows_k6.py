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
from datetime import datetime, timedelta
from typing import Any, Callable, Dict, List, Optional, Tuple

import kit
import matrix
import rows_c2 as c2
import nio_peers
import rows_h as h
import steps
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
    files: List[str] = field(default_factory=list)
    seen: Dict[Tuple[str, str], str] = field(default_factory=dict)
    report: Dict[str, List[str]] = field(default_factory=dict)
    flow: List[str] = field(default_factory=list)


@dataclass
class Surface:
    name: str
    opener: Optional[Callable[[Context], None]]
    shows: Dict[str, str]                          # a query App.find answers when the surface is open
    closer: Optional[Callable[[Context], None]] = None


# MARK: Driving, with the answers a fully loaded Mac gives

# While the Mac is fully loaded the app misses the driver's five-second answer now and then: the driver then reports
# no windows or no menu bar, and the same command a second later is answered. These answers are retried.
TRANSIENT = ("no windows", "no menu bar")
# Standard parts VoiceOver names by their subrole ("close button", "page up"), not by a label of their own.
WINDOW_BUTTONS = {"AXCloseButton", "AXMinimizeButton", "AXFullScreenButton", "AXZoomButton", "AXIncrementPage",
                  "AXDecrementPage", "AXIncrementArrow", "AXDecrementArrow"}
# Commands that act on "the window in front" are dropped while a test copy is not the frontmost application, which it
# never is; a surface reached only through one says so (Edit › Find › Search).
NOT_FRONTMOST = "a test copy is never frontmost, so commands for the window in front are dropped"


def drive(ctx: "Context", *arguments: str, timeout: float = 30) -> subprocess.CompletedProcess:
    """One axdrive command on the app, repeated while its answer is one of TRANSIENT."""
    deadline = time.monotonic() + timeout
    while True:
        try:
            result = ctx.app.ax(*arguments, check=False)
        except subprocess.TimeoutExpired:
            result = subprocess.CompletedProcess(list(arguments), 124, "", "the app did not answer within 60 s")
        if result.returncode == 0 or not any(w in result.stderr for w in TRANSIENT) or time.monotonic() > deadline:
            return result
        time.sleep(1)


def answer(result: subprocess.CompletedProcess) -> str:
    return (result.stdout.strip().splitlines() or ["ok"])[-1] if result.returncode == 0 else result.stderr.strip()


# MARK: Reading the tree


def audit(ctx: "Context") -> List[Dict[str, Any]]:
    """The app's windows, each element once (`axdrive audit`), without the menu bar: the system's Apple menu lists the
    owner's recent items, which no evidence may carry. While the login session is locked macOS answers every app's
    AXWindows with the application itself (seen on every app on the Mac), so a locked screen fails the walk."""
    result = drive(ctx, "audit", "60")
    if result.returncode != 0:
        raise Fail(f"axdrive audit: {result.stderr.strip()}")
    nodes = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    if any(n["depth"] == 0 and n["role"] == "AXApplication" for n in nodes):
        raise Fail("Accessibility answers the app's windows with the application itself"
                   + (" because the screen is locked" if kit.screen_locked() else " although the screen is not locked"))
    menus = [n["path"] + "/" for n in nodes if n["role"] == "AXMenuBar"]
    return [n for n in nodes if n["role"] != "AXMenuBar" and not any(n["path"].startswith(m) for m in menus)]


def matches(node: Dict[str, Any], role: Optional[str] = None, subrole: Optional[str] = None,
            label: Optional[str] = None, exact: Optional[str] = None, text: Optional[str] = None,
            title: Optional[str] = None, value: Optional[str] = None, selected: Optional[bool] = None) -> bool:
    """App.find's query over one audit line, and: `text`, the whole title, description or value; `title`, a window's
    whole title; `value`, the whole value; `selected`, its AXSelected."""
    if role and node["role"] != role or subrole and node["subrole"] != subrole:
        return False
    if exact is not None and exact not in (node.get("title"), node.get("description")):
        return False
    if text is not None and text not in (node.get("title"), node.get("description"), node.get("value")):
        return False
    if title is not None and (node["depth"] != 0 or node.get("title") != title):
        return False
    if value is not None and node.get("value") != value:
        return False
    if selected is not None and node.get("selected") != selected:
        return False
    fields = [node.get(k) or "" for k in ("title", "description", "value", "placeholder", "identifier", "titleElement")]
    return label is None or any(label.lower() in f.lower() for f in fields)


def shown(ctx: "Context", **query: Any) -> Optional[Dict[str, Any]]:
    return next((n for n in audit(ctx) if matches(n, **query)), None)


def wait_shown(ctx: "Context", what: str, timeout: float = 30, **query: Any) -> Dict[str, Any]:
    """Waits until an element matching `query` shows, read with the audit walk (which never loops on an element that
    lists itself, as `tree` does while the screen is locked)."""
    return ctx.t.wait(what, lambda: shown(ctx, **query), timeout, 0.5)


def name_of(node: Dict[str, Any]) -> str:
    return node.get("title") or node.get("description") or node.get("titleElement") or ""


def subtree_text(nodes: List[Dict[str, Any]], index: int) -> str:
    """Every text an element and its descendants read out: what VoiceOver says for a row or cell without a label."""
    path = nodes[index]["path"]
    words = []
    for node in nodes[index:]:
        if node["path"] != path and not node["path"].startswith(path + "/"):
            break
        words += [node.get(k) for k in ("title", "description", "value") if node.get(k)]
    return " ".join(words)


def describe(node: Dict[str, Any], words: str) -> str:
    words = re.sub(r"[\s⁨⁩]+", " ", words).strip()[:70]
    return f"{node['role'] or '(no role)'}{'/' + node['subrole'] if node.get('subrole') else ''} “{words}”"


def visible(node: Dict[str, Any], window: Optional[List[float]]) -> bool:
    x, y, w, h = node.get("frame") or [0, 0, 0, 0]
    if w <= 0 or h <= 0:
        return False
    if not window:
        return True
    wx, wy, ww, wh = window
    return x < wx + ww and x + w > wx and y < wy + wh and y + h > wy


def findings_in(nodes: List[Dict[str, Any]]) -> List[Finding]:
    found: List[Finding] = []
    windows: Dict[str, List[float]] = {n["path"]: n["frame"] for n in nodes if n["depth"] == 0}
    for index, node in enumerate(nodes):
        role = node["role"]
        spoken = name_of(node) or node.get("value") or node.get("placeholder") or node.get("help") or ""
        label = describe(node, spoken or subtree_text(nodes, index))
        if node["depth"] == 0:
            continue
        if not role:
            # VoiceOver walks into an element with no role whether or not it has a frame: it hears nothing there.
            found.append(Finding("element with no role, no name and no action", f"{label} at {node['path']}"))
            continue
        if node["via"] in ("rows", "navigation"):
            found.append(Finding("offered by its parent only through AX" + ("Rows" if node["via"] == "rows" else
                                 "ChildrenInNavigationOrder") + ", not AXChildren, so VoiceOver's walk does not enter it",
                                 label))
        elif not node["parentOK"]:
            found.append(Finding("its AXParent is not the element that lists it", label))
        names = [a.split("\n")[0][5:] for a in node.get("actions") or [] if a.startswith("Name:")]
        repeated = sorted({n for n in names if names.count(n) > 1})
        if repeated:
            found.append(Finding("lists the same custom actions twice", f"{label} ({', '.join(repeated)})"))
        if role in ROWS and "in thread" in spoken and not node["children"]:
            found.append(Finding("a thread root's replies button is not exposed (the message has no children)", label))
        if not visible(node, windows.get(node["path"].split("/")[0])):
            continue
        if role not in CONTROLS or not node.get("enabled", True):
            continue
        actions = set(node.get("actions") or [])
        if role in ROWS:
            if not (name_of(node) or subtree_text(nodes, index)).strip():
                found.append(Finding("row or cell reads out nothing", label))
            if role == "AXRow" and "AXPress" not in actions and not node.get("selectedSettable"):
                found.append(Finding("row that can be neither pressed nor selected", label))
        elif role in EDITED:
            if not (name_of(node) or node.get("placeholder")):
                found.append(Finding("text field with no name", label))
            elif not node.get("valueSettable") and node.get("subrole") != "AXSecureTextField" and node.get("placeholder"):
                found.append(Finding("text field whose value cannot be set", label))
        elif not name_of(node) and node.get("subrole") not in WINDOW_BUTTONS \
                and not (role == "AXCheckBox" and node.get("value") not in ("", "0", "1")):
            found.append(Finding("control with no name", label))
        if role in PRESSED and "AXPress" not in actions:
            found.append(Finding("control with no AXPress", label))
        elif role in POPPED and not actions & {"AXPress", "AXShowMenu"}:
            found.append(Finding("pop-up with no AXPress or AXShowMenu", label))
        elif role in ADJUSTED and not actions & {"AXIncrement", "AXDecrement"} and not node.get("valueSettable"):
            found.append(Finding("adjustable control that cannot be adjusted", label))
    return found


def message_findings(nodes: List[Dict[str, Any]], messages: List[Dict[str, Any]], names: Dict[str, str]) -> List[Finding]:
    """Each message the server holds and the window shows must read out its sender, its text and its time from one
    element, as VoiceOver reads a message row."""
    found = []
    labels = [(name_of(n) + " " + (n.get("value") or "")) for n in nodes if n["role"] not in ("AXStaticText", "AXTextArea")]
    shows = [n for n in nodes if any(m["body"] in (n.get("value") or "") + name_of(n) for m in messages)]
    if messages and not shows:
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


def record(ctx: "Context", surface: str, findings: List[Finding]) -> None:
    fresh = []
    for finding in findings:
        if finding.key() in ctx.seen:
            continue
        ctx.seen[finding.key()] = surface
        fresh.append(finding)
    grouped: Dict[str, List[str]] = {}
    for finding in fresh:
        grouped.setdefault(finding.kind, []).append(finding.element)
    lines = ctx.report.setdefault(surface, [])
    for kind, elements in grouped.items():
        sample = "; ".join(elements[:4]) + (f"; and {len(elements) - 4} more" if len(elements) > 4 else "")
        lines.append(f"{kind} ({len(elements)}): {sample}")


def walk_surface(ctx: "Context", surface: Surface) -> None:
    try:
        if surface.opener:
            surface.opener(ctx)
        wait_shown(ctx, f"the {surface.name} surface", 60, **surface.shows)
    except Fail as failure:
        ctx.report[surface.name] = [f"could not be opened through Accessibility: {failure}"]
        return
    nodes = audit(ctx)
    findings = findings_in(nodes)
    if surface.name == "conversation" and ctx.room:
        messages = [{"sender": e["sender"], "body": e["content"].get("body", ""), "ts": e["origin_server_ts"]}
                    for e in ctx.alice.messages(ctx.room) if e.get("type") == "m.room.message"
                    and "m.relates_to" not in e.get("content", {})]
        names = {ctx.alice.user_id: ctx.alice.localpart, ctx.bob.user_id: ctx.bob.localpart}
        findings += message_findings(nodes, messages, names)
    record(ctx, surface.name, findings)
    ctx.t.note(f"{surface.name}: walked {len(nodes)} elements; "
               + (f"{len(ctx.report[surface.name])} kinds of finding" if ctx.report[surface.name] else "nothing found"))
    if surface.closer:
        try:
            surface.closer(ctx)
        except Fail as failure:
            ctx.report[surface.name].append(f"could not be closed through Accessibility: {failure}")


# MARK: Operating through Accessibility; every step is judged by what shows after it, since AppKit answers some
# presses with an error although it acted (and the reverse)


def press_until(ctx: "Context", what: str, queries: List[str], outcome: Dict[str, Any], timeout: float = 20) -> str:
    """Presses the first of `queries` that matches an element and waits for `outcome`, then the next; returns the
    driver's answers, or fails with them when nothing brought the outcome."""
    answers = []
    for query in queries:
        result = drive(ctx, "press", query)
        answers.append(f"{query}: {answer(result)}")
        if result.returncode == 3:
            continue
        try:
            wait_shown(ctx, what, timeout, **outcome)
            return "; ".join(answers)
        except Fail:
            continue
    raise Fail(f"{what} did not happen ({'; '.join(answers)})")


def perform(ctx: "Context", what: str, target: Callable[[Dict[str, Any]], bool], action: str,
            outcome: Dict[str, Any], timeout: float = 20) -> str:
    """Performs the custom action named `action` on the first element `target` accepts, then waits for `outcome`."""
    node = next((n for n in audit(ctx) if target(n)), None)
    if node is None:
        raise Fail(f"no element to {what}")
    full = next((a for a in node.get("actions") or [] if a.split("\n")[0] == f"Name:{action}"), None)
    if full is None:
        raise Fail(f"{describe(node, name_of(node))} offers no action “{action}”")
    result = drive(ctx, "action", f"path={node['path']};role={node['role']}", full)
    wait_shown(ctx, what, timeout, **outcome)
    return f"“{action}” on {describe(node, name_of(node))}: {answer(result)}"


def settings_row(ctx: "Context", index: int) -> Optional[str]:
    """The path of the `index`-th row of the Settings section list."""
    nodes = audit(ctx)
    sections = next((n for n in nodes if matches(n, label="Settings sections")), None)
    if sections is None:
        return None
    rows = [n for n in nodes if n["path"].rsplit("/", 1)[0] == sections["path"] and n["role"] == "AXRow"]
    return rows[index]["path"] if index < len(rows) else None


def open_settings_row(ctx: "Context", what: str, label: str, index: int, outcome: Dict[str, Any]) -> str:
    """Opens a row of the Settings section list as VoiceOver would: by its name (pressed, else selected), else, since
    the rows read out nothing, by selecting the row at its place in the list (`index`). The outcome decides."""
    if shown(ctx, **outcome):
        return "already showing"
    try:
        return "pressed by name: " + press_until(ctx, what, [f"role=AXCell;label={label}", f"role=AXRow;label={label}"],
                                                 outcome)
    except Fail as pressed:
        named = drive(ctx, "select", f"role=AXCell;label={label}")
        if named.returncode == 0:
            try:
                wait_shown(ctx, what, 20, **outcome)
                return f"selected by name (no press: {pressed})"
            except Fail:
                pass
        path = settings_row(ctx, index)
        if path is None:
            raise Fail(f"{what}: no row named “{label}” and no row {index + 1} in the Settings section list") from None
        placed = drive(ctx, "select", f"path={path};role=AXRow")
        wait_shown(ctx, what, 20, **outcome)
        return (f"reachable only by place: no row reads “{label}”, so row {index + 1} was selected "
                f"({answer(placed)})")


def sign_in_password_page(ctx: "Context") -> None:
    drive(ctx, "set", "role=AXTextField", ctx.server.url)
    drive(ctx, "press", "role=AXButton;exact=Continue")


def finish_sign_in(ctx: "Context") -> None:
    alice = ctx.alice
    before = {d["device_id"] for d in alice.devices()}
    drive(ctx, "set", "role=AXTextField;label=Matrix ID", alice.localpart)
    drive(ctx, "set", "subrole=AXSecureTextField", alice.password)
    drive(ctx, "press", "role=AXButton;exact=Continue")
    ctx.t.wait(f"a new device of {alice.user_id} on the server",
               lambda: [d for d in alice.devices() if d["device_id"] not in before], 60)
    steps.skip_first_run(ctx.t, ctx.app)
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


def open_conversation(ctx: "Context") -> None:
    """VoiceOver opens a conversation by pressing the room list's row it is on (VO-Space). Selecting the row is what a
    click does; it is the fallback only so the remaining surfaces can still be walked, and the flow records it."""
    if shown(ctx, title=ctx.room_name):
        raise Fail(f"“{ctx.room_name}” was open before its row was pressed")
    cell = shown(ctx, role="AXCell", label=ctx.room_name)
    queries = ([f"path={cell['path'].rsplit('/', 1)[0]};role=AXRow", f"path={cell['path']};role=AXCell"] if cell else [])
    try:
        answers = press_until(ctx, "the conversation to open (the window's title)", queries, {"title": ctx.room_name})
        ctx.flow.append(f"opened “{ctx.room_name}” by pressing its row ({answers})")
    except Fail as failure:
        ctx.flow.append(f"FAILED: pressing the room list's row of “{ctx.room_name}” did not open it: {failure}; the "
                        f"remaining surfaces were reached by selecting the row (AXSelectedRows), as a click does")
        drive(ctx, "select", f"role=AXCell;label={ctx.room_name}")


def open_thread(ctx: "Context") -> None:
    perform(ctx, "the thread to open", lambda n: n["role"] == "AXCell" and ctx.thread_root in name_of(n),
            "Reply in Thread", {"role": "AXButton", "exact": "Close Thread"})


def close_thread(ctx: "Context") -> None:
    drive(ctx, "press", "role=AXButton;exact=Close Thread")


def open_details(ctx: "Context") -> None:
    """Presses the header's title, which reads the name, then the kind and whether the conversation is encrypted since
    C-383 (2026-11-21), with direction marks round the name (`steps.header_title`)."""
    title = ctx.t.wait(f"the header's title “{ctx.room_name}”", lambda: steps.header_title(ctx.app.tree(), ctx.room_name), 15)
    press_until(ctx, "the details card", [f"path={title['path']}"], {"exact": "About"})


def close_details(ctx: "Context") -> None:
    """Closes the details with their own Close button (a window that is not active ignores View › Hide Details), so the
    surfaces after them are not under their sheet."""
    tree = ctx.app.tree()
    sheet = next((n["path"] for n in tree if n["role"] == "AXSheet"), None)
    nodes = [n for n in tree if sheet is None or n["path"].startswith(sheet + "/")]
    close = next((n for n in nodes if n["role"] == "AXButton" and "Close" in (n.get("title"), n.get("description"))), None)
    if close is None:
        raise Fail("the details have no Close button")
    drive(ctx, "press", f"path={close['path']}")
    ctx.t.wait("the details to close", lambda: not shown(ctx, exact="About"), 20)


def open_members(ctx: "Context") -> None:
    press_until(ctx, "the member list", ["role=AXRadioButton;exact=Members", "role=AXTab;exact=Members",
                                         "role=AXButton;exact=Members", "role=AXButton;label=members"],
                {"label": "Find members"})


# The search results as the window shows them since search-results-source (2026-11-19): the results page, found by its
# header ("Results for: <words>"), a heading since then (AXHeading, not AXStaticText; probe 1129-053855-418a).
SEARCH_RESULTS = {"label": "Results for:"}


def search_for_message(ctx: "Context") -> None:
    """Searches a word of bob's message as VoiceOver does: types it in the toolbar's field and presses the suggestion
    that searches it (`rows_h.open_results`); then, if that opened nothing, confirms the field (Return) and presses its
    Search button; the results must show."""
    try:
        h.open_results(ctx.t, ctx.app, ctx.plain.split()[-1])
        wait_shown(ctx, "the search results", 15, **SEARCH_RESULTS)
        return
    except Fail:
        pass
    drive(ctx, "menu", "Edit/Find/Search")
    drive(ctx, "set", "subrole=AXSearchField", ctx.plain.split()[-1])
    answers = [f"AXConfirm: {answer(drive(ctx, 'action', 'subrole=AXSearchField', 'AXConfirm'))}"]
    try:
        wait_shown(ctx, "the search results", 15, **SEARCH_RESULTS)
        return
    except Fail:
        pass
    answers.append(f"its Search button: {answer(drive(ctx, 'press', 'role=AXButton;exact=Search'))}")
    try:
        wait_shown(ctx, "the search results", 15, **SEARCH_RESULTS)
    except Fail as failure:
        raise Fail(f"{failure}; the field's value was set to a word of a message, then {'; '.join(answers)}; "
                   f"Edit › Find › Search was pressed first, and {NOT_FRONTMOST}") from None


def close_search(ctx: "Context") -> None:
    drive(ctx, "action", "subrole=AXSearchField", "AXCancel")
    if shown(ctx, **SEARCH_RESULTS):
        press_until(ctx, "the search results to close", ["role=AXButton;exact=Close Conversation",
                                                         "role=AXButton;exact=Back"], {"title": ctx.room_name})


# The Files tab's grid as VoiceOver reads it: one group named "Files" listing every file of the tab (DESIGN 3.13.8).
FILES_GRID = {"role": "AXGroup", "exact": "Files"}
# More pictures than the tab shows at once at the window's size, so some are below the fold.
FILES_COUNT = 40


def files_in_grid(ctx: "Context") -> Tuple[Optional[Dict[str, Any]], List[Dict[str, Any]]]:
    """The Files group and the buttons it lists, in its order."""
    nodes = audit(ctx)
    grid = next((n for n in nodes if matches(n, **FILES_GRID)), None)
    if grid is None:
        return None, []
    return grid, [n for n in nodes if n["path"].rsplit("/", 1)[0] == grid["path"] and n["role"] == "AXButton"]


def open_files_tab(ctx: "Context") -> None:
    """Bob shares FILES_COUNT small pictures in the room, more than the Files tab shows at once; then the header's Files
    tab is pressed, and the tab counts as open once its group lists every one of them."""
    for index in range(FILES_COUNT):
        name = f"reach-{index:02d}.png"
        data = c2.png(8, 6)
        mxc = c2.upload(ctx.bob, data, "image/png", name)
        c2.send_media(ctx.bob, ctx.room, "m.image", name, mxc, {"mimetype": "image/png", "w": 8, "h": 6, "size": len(data)})
        ctx.files.append(name)
    press_button("Files", FILES_GRID)(ctx)
    ctx.t.wait(f"the Files group to list the {FILES_COUNT} pictures bob shared", lambda: len(files_in_grid(ctx)[1]) >= FILES_COUNT,
               90, 1)


def check_files_tab(ctx: "Context") -> None:
    """Reads the Files group from outside as VoiceOver walks it: every picture bob shared is a button named by its file,
    newest first; one laid out below the group's visible frame is pressed, which must scroll to it and open it in
    Fabric's own viewer inside the window (C2's `viewer_parts`; no Quick Look window). Then the viewer's Close closes it
    and the Messages tab is chosen again."""
    lines = ctx.report.setdefault("Files tab", [])
    grid, items = files_in_grid(ctx)
    named = [next((f for f in ctx.files if f in name_of(item)), None) for item in items]
    expected = list(reversed(ctx.files))
    if named != expected:
        lines.append(f"the Files group does not name every picture newest first: read {named[:6]}… of {len(items)} buttons, "
                     f"expected {expected[:6]}… of {len(expected)}")
    below = [(item, name) for item, name in zip(items, named) if name and not visible(item, grid["frame"] if grid else None)]
    if not below:
        lines.append("no picture was below the fold, so reaching one off screen was not checked")
    else:
        item, name = below[-1]
        pressed = answer(drive(ctx, "press", f"path={item['path']};role=AXButton"))
        # Since image-viewer (544cb646b) a picture opens in Fabric's own viewer inside the window, as C2 checks: a group
        # named "<file>, image viewer" holding the picture and its Close; never a Quick Look window for it.
        try:
            viewer = ctx.t.wait(f"Fabric's viewer showing {name}", lambda: (lambda v: v if v and v["picture"] else None)(
                c2.viewer_parts(ctx.app, name)), 30, 0.5)
            quick_look = [n.get("title") for n in ctx.app.tree(0) if n["role"] == "AXWindow" and n.get("title") == name]
            if quick_look:
                ctx.flow.append(f"FAILED: pressing {name}, below the fold of the Files tab ({pressed}), opened a Quick "
                                f"Look window besides Fabric's viewer")
            else:
                ctx.flow.append(f"pressed {name}, below the fold of the Files tab ({pressed}): Fabric's viewer opened "
                                f"inside the window, showing the picture “{c2.plain(viewer['picture'].get('description') or '')}”")
            close = (c2.viewer_parts(ctx.app, name) or viewer)["close"]
            if close is None:
                ctx.flow.append(f"FAILED: Fabric's viewer of {name} offers no Close to an outside client")
            else:
                drive(ctx, "press", f"path={close['path']};role=AXButton")
                ctx.t.wait(f"Fabric's viewer of {name} to close", lambda: c2.viewer_parts(ctx.app, name) is None, 20, 0.5)
        except Fail as failure:
            ctx.flow.append(f"FAILED: pressing {name}, below the fold of the Files tab ({pressed}), opened no viewer "
                            f"showing it: {failure}")
    press_button("Messages", {"role": "AXTextArea", "label": "Message"})(ctx)


def open_settings(ctx: "Context") -> None:
    drive(ctx, "menu", "Fabric/Settings…")


# The Settings section list: the account rows (one here), Add Account… (the hairline drawn at its foot), then the panes
# (DESIGN 3.24).
FIRST_PANE_ROW = 2


def settings_pane(name: str, outcome: Optional[Dict[str, Any]] = None,
                  index: Optional[int] = None) -> Callable[["Context"], None]:
    def opener(ctx: "Context") -> None:
        place = FIRST_PANE_ROW + PANES.index(name) if index is None else index
        how = open_settings_row(ctx, f"the {name} pane", name, place, outcome or {"title": name})
        ctx.t.note(f"Settings, {name}: {how}")
        line = f"the {name} pane is {how}"
        if how.startswith("reachable only by place") and line not in ctx.report.setdefault("Settings", []):
            ctx.report["Settings"].append(line)
    return opener


def press_button(label: str, outcome: Dict[str, Any]) -> Callable[["Context"], None]:
    """Presses the button, radio button or tab named `label`, then waits for `outcome`; when it does not show, the
    failure lists what the elements carrying `label` report, so the next run can be pointed at the right one."""
    roles = ("AXButton", "AXRadioButton", "AXTab")

    def opener(ctx: "Context") -> None:
        try:
            press_until(ctx, f"{label} to open", [f"role={r};exact={label}" for r in roles], outcome)
        except Fail as failure:
            near = [f"{n['path']} {n['role']}/{n['subrole']} value={n['value']!r} selected={n['selected']} "
                    f"actions={[a.split(chr(10))[0] for a in n['actions']]}" for n in audit(ctx) if label in name_of(n)]
            raise Fail(f"{failure}; elements named “{label}”: {'; '.join(near) or 'none'}") from None
    return opener


def cancel_sheet(ctx: "Context") -> None:
    for query in ("role=AXButton;exact=Cancel", "role=AXButton;exact=Close", "role=AXButton;exact=Done"):
        if drive(ctx, "press", query).returncode == 0:
            return
    raise Fail("the sheet offers no Cancel, Close or Done button")


def close_settings(ctx: "Context") -> None:
    """Presses the close button of the window that holds the Settings section list (its title is the pane's name)."""
    nodes = audit(ctx)
    sections = next((n for n in nodes if matches(n, label="Settings sections")), None)
    if sections is None:
        return
    parents = [n["path"] for n in nodes if n["role"] in ("AXWindow", "AXSheet") and sections["path"].startswith(n["path"] + "/")]
    if not parents:
        raise Fail("the Settings section list has no parent window or dialog")
    window = max(parents, key=len) + "/"
    close = next((n for n in nodes if n["path"].startswith(window) and n["role"] == "AXButton"
                  and (n["subrole"] == "AXCloseButton" or name_of(n) == "Close")), None)
    if close is None:
        raise Fail("the Settings window has no close button")
    drive(ctx, "press", f"path={close['path']};role=AXButton")
    ctx.t.wait("the Settings window to close", lambda: not shown(ctx, label="Settings sections"), 20)


# The call window's Leave: its words read "Leave" and its tooltip "Leave Call"; its identifier names it in any language.
CALL_WINDOW = {"role": "AXButton", "label": "hangUp"}


def start_voice_call(ctx: "Context") -> None:
    """Presses the header's Start Voice Call with bob as VoiceOver does; when no call window comes, the failure names
    what the app's call log said after the press, so the cause is read, not guessed."""
    close_settings(ctx)
    pressed = datetime.now() - timedelta(seconds=1)
    try:
        press_until(ctx, "the call window", ["role=AXButton;label=Start Voice Call with"], CALL_WINDOW, 30)
    except Fail as failure:
        lines = [e.get("eventMessage", "")[:200] for e in ctx.t.log(
            f'processID == {ctx.app.pid} AND category == "voip"', since=pressed)]
        raise Fail(f"{failure}; the app's call log after the press: {'; '.join(lines[-6:]) or 'nothing'}") from None


def leave_call(ctx: "Context") -> None:
    drive(ctx, "press", "role=AXButton;id=hangUp")


PANES = ["Notifications", "Appearance", "Messages & media", "Keyboard Shortcuts", "Calls", "Privacy & security", "Agents", "Storage",
         "Sync", "Software Updates", "Diagnostics", "Accessibility"]

SURFACES: List[Surface] = [
    Surface("sign-in: server page", None, {"label": "Sign in to Matrix"}),
    Surface("sign-in: password page", sign_in_password_page, {"subrole": "AXSecureTextField"}),
    Surface("sidebar", finish_sign_in, {"role": "AXRadioButton", "label": "Home"}),
    Surface("conversation", open_conversation, {"role": "AXTextArea", "label": "Message"}),
    Surface("message box", lambda ctx: drive(ctx, "focus", "role=AXTextArea;label=Message"),
            {"role": "AXTextArea", "label": "Message"}),
    Surface("thread", open_thread, {"role": "AXButton", "exact": "Close Thread"}, close_thread),
    Surface("room details", open_details, {"exact": "About"}, close_details),
    Surface("member list", open_members, {"label": "Find members"}),
    Surface("search", search_for_message, SEARCH_RESULTS, close_search),
    Surface("Files tab", open_files_tab, FILES_GRID, check_files_tab),
    Surface("Settings", open_settings, {"label": "Settings sections"}),
    *[Surface(f"Settings: {pane}", settings_pane(pane), {"title": pane}) for pane in PANES],
    Surface("Settings: account", lambda ctx: settings_pane("alice", {"label": "Account information"}, 0)(ctx),
            {"label": "Account information"}),
    Surface("Settings: devices", press_button("Devices", {"role": "AXButton", "exact": "Devices", "selected": True}),
            {"exact": "Devices"}),
    Surface("Settings: server settings", press_button("Server settings", {"role": "AXButton", "exact": "Server settings",
                                                             "selected": True}),
            {"exact": "Server settings"}),
    Surface("recovery sheet", lambda ctx: (settings_pane("Privacy & security")(ctx),
                                           press_button("Set Up Recovery…", {"text": "Set up recovery"})(ctx)),
            {"text": "Set up recovery"}, cancel_sheet),
    # Privacy & security offers Verify This Mac… only while another device of the account can verify this one: alice's
    # phone, which holds the account's cross-signing identity (`k6`). The recovery sheet left the pane showing. Since
    # 11-23 the press opens the sheet that asks how (Use Another Device, Use Recovery Key), titled "Verify This Mac"
    # without the button's ellipsis; the row waited for an element read exactly "Verify", which no sheet shows any more.
    Surface("verification sheet", press_button("Verify This Mac…", {"text": "Verify This Mac"}), {"text": "Verify This Mac"},
            cancel_sheet),
    Surface("call window", start_voice_call, CALL_WINDOW, leave_call),
]


# MARK: The flow


def send_and_react(ctx: "Context") -> None:
    """Sends a message and reacts to bob's, through Accessibility alone; both are checked on the server. Reacting
    opens the emoji picker, which is walked as a surface of its own."""
    alice, bob, t = ctx.alice, ctx.bob, ctx.t
    text = f"sent by accessibility {secrets.token_hex(3)}"
    drive(ctx, "set", "role=AXTextArea;label=Message", text)
    sent = answer(drive(ctx, "press", "role=AXButton;exact=Send"))
    try:
        t.wait("the message on the server", lambda: [m for m in bob.texts(ctx.room) if m["body"] == text
                                                     and m["sender"] == alice.user_id], 30)
        ctx.flow.append(f"sent “{text}” by setting the composer and pressing Send: the server holds it from "
                        f"{alice.user_id}")
    except Fail as failure:
        ctx.flow.append(f"FAILED: send through Accessibility (Send answered {sent}): {failure}")
    target = next((m for m in bob.texts(ctx.room) if m["body"] == ctx.plain), None)
    if target is None:
        ctx.flow.append("FAILED: bob's message is not on the server")
        return
    try:
        how = perform(ctx, "the emoji picker", lambda n: n["role"] == "AXCell" and ctx.plain in name_of(n), "React",
                      {"label": "Emoji picker"})
    except Fail as failure:
        ctx.flow.append(f"FAILED: react through Accessibility: {failure}")
        return
    record(ctx, "reaction picker", findings_in(audit(ctx)))
    # VoiceOver types a name in the picker's search and confirms, as Return does: the first emoji found is chosen. (Each
    # emoji is also a named button a press chooses; row D8 takes that way.)
    drive(ctx, "set", "role=AXTextField;label=Search all emoji", "thumbs")
    confirmed = answer(drive(ctx, "action", "role=AXTextField;label=Search all emoji", "AXConfirm"))

    def reaction() -> Optional[Dict[str, Any]]:
        return next((e for e in bob.messages(ctx.room) if e.get("type") == "m.reaction" and e.get("sender") == alice.user_id
                     and e["content"].get("m.relates_to", {}).get("event_id") == target["event_id"]), None)
    try:
        found = t.wait("alice's reaction on the server", reaction, 30)
        ctx.flow.append(f"reacted to bob's message ({how}; searched the picker for “thumbs” and confirmed: {confirmed}): "
                        f"the server holds {found['content']['m.relates_to'].get('key')} from {alice.user_id}")
    except Fail as failure:
        ctx.flow.append(f"FAILED: react through Accessibility ({how}; searched the picker for “thumbs” and confirmed: "
                        f"{confirmed}): {failure}")
    if shown(ctx, label="Emoji picker"):
        drive(ctx, "action", "role=AXTextField;label=Search all emoji", "AXCancel")
        drive(ctx, "press", "role=AXButton;exact=Emoji")
        if shown(ctx, label="Emoji picker"):
            ctx.report.setdefault("reaction picker", []).append(
                "stays open: neither AXCancel on its search field nor the composer's Emoji button closes it")


@row("K6", "VoiceOver reaches and operates every screen", unlocked=True)
def k6(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    # Alice's phone (a matrix-nio device) publishes the account's cross-signing identity and signs itself, as the owner's
    # account is set up, so this Mac can be verified by it: the app offers Verify this Mac on the first-run page (skipped)
    # and Verify This Mac… in Settings, which the verification sheet's surface presses.
    phone = nio_peers.open_peer(t, alice, device_name="alice's phone")
    phone.call("ext_ei_verify_identity", password=alice.password)
    t.note(f"outside the app: alice's phone {phone.device_id} published a cross-signing identity and signed itself")
    ctx = Context(t, t.launch(agent=False), server, alice, bob)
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
