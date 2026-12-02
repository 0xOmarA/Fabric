"""B38. Everyone who read a message is listed (the owner's report: "no way to see everyone who read a message").

alice's message is read by 25 other members of the room: 20 send their read receipt on the message itself and 5 on a
later message of alice's (a server keeps one read position per person, so they have read it too). From outside the app,
as VoiceOver does: Show Menu on the message's cell opens its card (an assistive client reads it; no menu tracking, so no
front is needed); "Seen by 25" there opens its list, which names 20 and ends in "Show All 25" after a separator;
pressing that opens the sheet "Seen by 25" under "Read up to this message or later.", one cell per reader labelled
"Name, at 9:14 AM" (a receipt on this message) or "Name, by 9:14 AM" (one on a later message).

Checked against the receipts the server holds (alice's sync): the count in the card, the sheet's title and its number
of cells agree with them; every reader's name is in exactly one cell; the 20 who read the message itself read "at", the
5 who read the later one "by". Then a 26th member reads the message while the sheet is open: the footer must say "1 more
since you opened this", Reload must list them with the newest minute's readers, in name order (the list's order since
11-24), and still nobody twice.

What the row cannot see: the readers' pictures, the order of equal times, and pages beyond the first (it uses 26
readers, one page of 200).
"""

from __future__ import annotations

import re
import secrets
import time
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import steps
from kit import Fail, Row, row

READERS_AT = 20
READERS_BY = 5
SUBTITLE = "Read up to this message or later."
CELL = re.compile(r"^(?P<name>.+), (?P<word>at|by) (?P<time>.+)$")


def label(node: Optional[Dict[str, Any]]) -> str:
    """What an assistive client reads as the element's name: its title, else its description."""
    if not node:
        return ""
    return (node.get("title") or node.get("description") or "").strip()


def server_readers(receipts: Dict[str, Any], message: str, later: str, own: List[str]) -> Dict[str, str]:
    """Who the server says has read `message`, from the content of a room's `m.receipt` event (event id → receipt type →
    user → data): each user's public read position is `message` ("at") or the `later` message ("by"); the users of
    `own` (the account and the message's sender) never count. A position elsewhere is not counted."""
    readers: Dict[str, str] = {}
    for event, kinds in receipts.items():
        for user in (kinds.get("m.read") or {}):
            if user in own:
                continue
            if event == later:
                readers[user] = "by"
            elif event == message:
                readers.setdefault(user, "at")
    return readers


def parse_cell(text: str) -> Optional[Tuple[str, str]]:
    """A sheet cell's label read as (name, "at" or "by"), or None when it is neither. The label is read without its
    direction marks (`kit.NAME_MARKS`): the app isolates the name and the time ("⁨Reader 23⁩, ⁨by ⁨12:21 PM⁩⁩")."""
    found = CELL.match(text.translate(kit.NAME_MARKS).strip())
    return (found.group("name"), found.group("word")) if found else None


def cell_time(text: str) -> Optional[str]:
    """The time a sheet cell's label shows (“10:00 PM”), the minute the list orders by; None when it reads as no reader."""
    found = CELL.match(text.translate(kit.NAME_MARKS).strip())
    return found.group("time") if found else None


def natural(name: str) -> List[Any]:
    """`name` as the app's name order compares it (`localizedStandardCompare`): digits by their value, case ignored."""
    return [int(part) if part.isdigit() else part.casefold() for part in re.split(r"(\d+)", name)]


def newest_first(cells: List[str], newest: str) -> Optional[str]:
    """What breaks the Seen by order for the reader `newest`, who read last, in the cells after a Reload; None when it
    holds. Since 11-24 (5bb47077dc, the owner's report of 11-23) the list orders by the minute read, newest first, and
    people who read in the same minute by name: so `newest` stands among the cells of the first cell's minute, which
    are in name order, and not after a cell of an earlier minute."""
    parsed = [(parse_cell(c), cell_time(c)) for c in cells]
    names = [p[0][0] if p[0] else None for p in parsed]
    if newest not in names:
        return f"“{newest}” is not listed"
    top = parsed[0][1]
    group = [n for (cell, time_), n in zip(parsed, names) if time_ == top]
    if newest not in group:
        return f"“{newest}” is not among the newest minute's readers ({top}: {', '.join(n or '?' for n in group)})"
    if group != sorted(group, key=lambda n: natural(n or "")):
        return f"the newest minute's readers are not in name order: {', '.join(n or '?' for n in group)}"
    if names.index(newest) >= len(group):
        return f"“{newest}” stands after a reader of an earlier minute"
    return None


def judge_cells(cells: List[str], expected: Dict[str, str]) -> List[str]:
    """What is wrong with the sheet's cells (`cells`, their labels in order) against `expected` (display name → "at" or
    "by"): a cell that reads as no reader, a name listed twice, a reader missing, a name the server does not hold as a
    reader, a time with the wrong word, and a count that differs."""
    problems: List[str] = []
    seen: Dict[str, int] = {}
    for text in cells:
        parsed = parse_cell(text)
        if parsed is None:
            problems.append(f"a cell reads “{text}”, not “Name, at …” or “Name, by …”")
            continue
        name, word = parsed
        seen[name] = seen.get(name, 0) + 1
        if name not in expected:
            problems.append(f"“{name}” is listed, and the server holds no receipt of theirs at or after the message")
        elif expected[name] != word:
            problems.append(f"“{name}” reads “{word}”; a receipt {'on the message itself' if expected[name] == 'at' else 'on a later message'} "
                            f"should read “{expected[name]}”")
    for name, count in seen.items():
        if count > 1:
            problems.append(f"“{name}” is listed {count} times")
    missing = sorted(set(expected) - set(seen))
    if missing:
        problems.append(f"{len(missing)} reader(s) the server holds are not listed: {missing[:5]}")
    if len(cells) != len(expected):
        problems.append(f"the sheet lists {len(cells)} cell(s); the server holds {len(expected)} reader(s)")
    return problems


def room_receipts(user: matrix.User, room: str) -> Dict[str, Any]:
    """The content of the room's `m.receipt` event in `user`'s sync: every member's current receipts."""
    sync_filter = '{"room":{"rooms":["' + room + '"],"timeline":{"limit":1},"state":{"types":[]}},"presence":{"types":[]},"account_data":{"types":[]}}'
    answer = user.call("GET", f"/_matrix/client/v3/sync?timeout=0&filter={matrix.quote(sync_filter)}")
    events = (((answer.get("rooms") or {}).get("join") or {}).get(room) or {}).get("ephemeral", {}).get("events", [])
    content: Dict[str, Any] = {}
    for event in events:
        if event.get("type") == "m.receipt":
            for event_id, kinds in (event.get("content") or {}).items():
                for kind, users in kinds.items():
                    content.setdefault(event_id, {}).setdefault(kind, {}).update(users)
    return content


def sheet_node(app: kit.App, count: int) -> Optional[Dict[str, Any]]:
    """The Seen by sheet titled "Seen by `count`" (its window, or the sheet element under the main window)."""
    title = f"Seen by {count}"
    tree = app.tree()
    holders = [n for n in tree if n["role"] in ("AXSheet", "AXWindow")]
    named = next((n for n in holders if kit.named(n, title)), None)
    if named is not None:
        return named
    # A sheet whose element carries no title, or a stale one (`stale_name`): the innermost sheet or window holding a
    # heading that reads the title (an AXHeading since seen-by-announces-on-the-first-page, an AXStaticText before).
    heading = next((n for n in tree if n["role"] in ("AXStaticText", "AXHeading")
                    and title in (n.get("value"), n.get("title"), n.get("description"))), None)
    if heading is None:
        return None
    return max((n for n in holders if heading["path"].startswith(n["path"] + "/")), key=lambda n: len(n["path"]), default=None)


def stale_name(sheet: Dict[str, Any], count: int) -> Optional[str]:
    """What is wrong with the name the sheet's own element gives VoiceOver when its heading reads "Seen by `count`":
    another count (on develop a37558b8ca, after Reload the heading read "Seen by 26" while the sheet still said
    "Seen by 25"), or None."""
    named = [str(sheet.get(key) or "") for key in ("title", "description")]
    said = [m.group(1) for m in (re.match(r"Seen by (\d+)$", name.strip()) for name in named) if m]
    if said and any(int(n) != count for n in said):
        return f"the sheet's own name still says “Seen by {said[0]}” while its heading reads “Seen by {count}”"
    return None


def reader_cells(tree: List[Dict[str, Any]], sheet: Dict[str, Any]) -> List[Dict[str, Any]]:
    """The sheet's reader cells in the list's order, one per reader row: a labelled cell that holds another labelled
    cell is the row's container, which reads the same words, and is not counted again (on 2026-11-18 the row read 50
    cells for 25 readers so). Two labelled cells side by side still count twice: that is the sheet listing a reader
    twice."""
    cells = [n for n in tree if n["role"] == "AXCell" and n["path"].startswith(sheet["path"] + "/") and label(n)]
    return [c for c in cells if not any(o is not c and o["path"].startswith(c["path"] + "/") for o in cells)]


def sheet_cells(app: kit.App, sheet: Dict[str, Any]) -> List[str]:
    """The labels of the sheet's reader cells, in the list's order (`reader_cells`)."""
    return [label(n) for n in reader_cells(app.tree(), sheet)]


def keep_sheet(t: Row, app: kit.App, sheet: Dict[str, Any], name: str) -> None:
    """Keeps the sheet's part of the window's tree in the row's folder, the evidence of what the row counted."""
    import json
    nodes = [n for n in app.tree() if n["path"] == sheet["path"] or n["path"].startswith(sheet["path"] + "/")]
    (t.folder / name).write_text("\n".join(json.dumps(n) for n in nodes))
    t.note(f"the sheet's tree ({len(nodes)} elements) is kept in {t.folder / name}")


def sheet_texts(app: kit.App, sheet: Dict[str, Any]) -> List[str]:
    return [t for n in app.tree() if n["path"].startswith(sheet["path"] + "/")
            for t in (n.get("title"), n.get("description"), n.get("value")) if isinstance(t, str) and t]


@row("B38", "Everyone who read a message is listed: Seen by › Show All opens a sheet of every reader with a time, and a "
            "reader who arrives while it is open is announced", unlocked=True)
def b38(t: Row) -> None:
    server = t.server()
    alice = server.register("alice")
    tag = secrets.token_hex(2)
    names: Dict[str, str] = {}
    people: List[matrix.User] = []
    for i in range(READERS_AT + READERS_BY + 1):
        person = server.register(f"reader{i:02d}{tag}")
        name = f"Reader {i:02d} {tag}" if i < READERS_AT + READERS_BY else f"Reader 00 {tag} A"
        person.call("PUT", f"/_matrix/client/v3/profile/{matrix.quote(person.user_id)}/displayname", {"displayname": name})
        names[person.user_id] = name
        people.append(person)
    late = people.pop()
    room_name = f"Seen by everyone {tag}"
    room = alice.create_room(room_name, invite=[p.user_id for p in people + [late]])
    for person in people + [late]:
        person.join(room)
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.wait_shows_anywhere(t, app, room_name, 60)
    app.select(f"role=AXCell;label={room_name}")
    steps.wait_open(t, app, room_name, 30)
    text = f"who read this {tag}"
    message = alice.send_text(room, text)
    later = alice.send_text(room, f"a later message {tag}")
    for person in people[:READERS_AT]:
        person.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(message)}", {})
    for person in people[READERS_AT:]:
        person.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(later)}", {})
    total = READERS_AT + READERS_BY
    held = t.wait(f"the server to hold {total} readers of the message", lambda: (lambda r: r if len(r) == total else None)(
        server_readers(room_receipts(alice, room), message, later, [alice.user_id])), 30)
    expected = {names[user]: word for user, word in held.items()}
    t.note(f"the server holds {sum(w == 'at' for w in held.values())} receipts on the message and "
           f"{sum(w == 'by' for w in held.values())} on the later one")

    def message_cell() -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXCell" and text in (n.get("description") or "")
                     and not (n.get("description") or "").startswith(room_name)), None)

    def card_item(prefix: str) -> Optional[Dict[str, Any]]:
        return next((n for n in app.tree() if n["role"] == "AXMenuItem" and label(n).startswith(prefix)), None)

    def show_menu() -> None:
        # Show Menu on the message's cell, found at the act; the card it opens is read from the window alone.
        kit.act_on_message(app, f"Show Menu on “{text}”", message_cell,
                           lambda query, _: app.ax("action", query, "AXShowMenu", check=False), read_back=True)
        time.sleep(1)

    def seen_by_now() -> Optional[Dict[str, Any]]:
        if message_cell() is None:
            return None
        if card_item("Seen by") is None:
            show_menu()
        item = card_item("Seen by")
        if item is not None and label(item) not in ("Seen by", f"Seen by {total}"):
            # The card reads the readers as it opens: open it again until the app has synced every receipt.
            show_menu()
            item = card_item("Seen by")
        return item if item is not None and label(item) == f"Seen by {total}" else None

    seen = t.wait(f"the message's card (Show Menu on its cell) to read “Seen by {total}”", seen_by_now, 60, interval=2)
    t.note(f"Show Menu on the message's cell opened its card; it reads “{label(seen)}”")
    app.press(f"path={seen['path']}")
    show_all = t.wait(f"“Show All {total}” in the Seen by list", lambda: card_item("Show All"), 15)
    menus = [n for n in app.tree() if n["role"] == "AXMenu"]
    holder = max((m for m in menus if show_all["path"].startswith(m["path"] + "/")), key=lambda m: len(m["path"]), default=None)
    items = [label(n) for n in app.tree() if n["role"] == "AXMenuItem" and holder and n["path"].startswith(holder["path"] + "/")
             and n["path"].count("/") == show_all["path"].count("/")]
    t.note(f"the Seen by list reads, in order: {items}")
    t.check(label(show_all) == f"Show All {total}", f"the list's last row reads “Show All {total}” (it reads “{label(show_all)}”)")
    t.check(bool(items) and items[-1] == label(show_all), f"“Show All {total}” is the list's last row ({items[-3:]})")
    t.check(len(items) == 20 + 1, f"the list names 20 readers before “Show All” ({len(items) - 1} named)")
    app.press(f"path={show_all['path']}")
    sheet = t.wait(f"the sheet “Seen by {total}”", lambda: sheet_node(app, total), 20)
    cells = t.wait(f"the sheet's {total} reader cells", lambda: (lambda c: c if len(c) >= total else None)(sheet_cells(app, sheet)), 30)
    words = sheet_texts(app, sheet)
    tree = app.tree()
    labelled = [n["path"] for n in tree if n["role"] == "AXCell" and n["path"].startswith(sheet["path"] + "/") and label(n)]
    counted = [n["path"] for n in reader_cells(tree, sheet)]
    t.note(f"the sheet holds {len(labelled)} labelled cells; {len(counted)} are reader rows (the rest hold one), e.g. "
           f"{labelled[:3]} -> {counted[:2]}")
    t.note(f"the sheet “Seen by {total}” lists {len(cells)} cell(s), e.g. {cells[:2]}")
    t.check(SUBTITLE in words, f"the sheet reads “{SUBTITLE}” under its title")
    problems = judge_cells(cells, expected)
    if problems:
        keep_sheet(t, app, sheet, "sheet-tree.jsonl")
    t.check(not problems, "every reader the server holds is listed once with “at” for a receipt on the message and “by” "
                          "for one on a later message" + (": " + " | ".join(problems) if problems else ""))

    from rows_activity_inbox import capture
    selected_name = parse_cell(cells[2])[0]
    selected_id = next(user for user, name in names.items() if name == selected_name)
    app.select("role=AXCell;label=" + selected_name)
    capture(app, "third-reader-before-refresh")
    # A 26th member reads while the sheet is open.
    late.call("POST", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(message)}", {})
    t.wait("the server to hold the 26th reader", lambda: late.user_id in server_readers(
        room_receipts(alice, room), message, later, [alice.user_id]), 30)
    expected[names[late.user_id]] = "at"
    announced = "1 more since you opened this"
    try:
        t.wait(f"the sheet's footer to say “{announced}”", lambda: any(announced in w for w in sheet_texts(app, sheet)), 30)
    except Fail as failure:
        raise Fail(f"{failure}: the sheet reads {sheet_texts(app, sheet)[-6:]}; in the fix the sheet looks for new "
                   f"readers only after it names a page (SeenBySheet.loadMore → lookForNewReaders), and {total} readers fit "
                   f"its first page, so nothing makes it look again") from None
    reload = t.wait("Reload in the sheet's footer", lambda: next(
        (n for n in app.tree() if n["role"] == "AXButton" and kit.named(n, "Reload") and n["path"].startswith(sheet["path"] + "/")), None), 10)
    app.press(f"path={reload['path']}")
    sheet = t.wait(f"the sheet “Seen by {total + 1}” after Reload", lambda: sheet_node(app, total + 1), 20)
    cells = t.wait(f"the sheet's {total + 1} reader cells after Reload",
                   lambda: (lambda c: c if len(c) >= total + 1 else None)(sheet_cells(app, sheet)), 30)
    problems = judge_cells(cells, expected)
    if problems:
        keep_sheet(t, app, sheet, "sheet-after-reload-tree.jsonl")
    order = newest_first(cells, names[late.user_id])
    t.check(order is None, f"Reload lists the new reader “{names[late.user_id]}” with the newest minute's readers, in "
                           f"name order (first cell “{cells[0] if cells else ''}”)" + (f": {order}" if order else ""))
    t.check(not problems, "after Reload every reader is listed once, the new one included"
            + (": " + " | ".join(problems) if problems else ""))
    stale = stale_name(sheet, total + 1)
    t.check(stale is None, "the sheet's own name, which VoiceOver announces, follows its heading after Reload"
            + (f": {stale}" if stale else ""))
    table_query = "role=AXTable;label=" + SUBTITLE
    selected = app.drawn(table_query, "the reader selected after Reload")["selectedRows"]
    t.check(len(selected) == 1 and parse_cell(cells[selected[0]])[0] == selected_name and selected[0] != 2,
            f"the focused reader moved from row 3 to {selected} and kept their identity")
    capture(app, "third-reader-after-refresh")
    app.in_app_step("keys", table_query, "open the selected reader", "return")
    steps.wait_shows_anywhere(t, app, selected_id, 20)
    capture(app, "third-reader-profile")
