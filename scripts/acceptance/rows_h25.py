"""H25. The search results' filters fit the window the app opens at its default size, and More's Date offers Custom
Range… (C-197): its sheet's two calendars start on the last seven days, Search writes them into the field as `after:` the
day before the first and `before:` the day after the last, and the message sent today stays listed; a second range
ending yesterday, its last day set in the calendar through Accessibility (`axdrive set-date`), lists nothing."""

from __future__ import annotations

import datetime
import secrets

import kit
import rows_h as h
import search_rows
from kit import Fail, Row, row

QUICK = {"From", "In", "Mentions Me", "Has a Link", "In a Thread", "Last 7 Days", "More"}
MORE = "role=AXPopUpButton;exact=More"
FIELD = dict(role="AXTextField", label="fabric.toolbar.search")
FIRST_DAY = "First day searched"
LAST_DAY = "Last day searched"
FILTER_ROLES = ("AXButton", "AXPopUpButton", "AXCheckBox")


@row("H25", "The full filter bar shows on search results at the default window size", unlocked=True)
def h25(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    room = bob.create_room("Index coverage", invite=[alice.user_id])
    alice.join(room)
    # Leave older history behind the first sync page. The search examines the account while it is still catching up.
    for i in range(120):
        bob.send_text(room, f"Previous dispatch {i}")
    text = f"filterbar{secrets.token_hex(3)}"
    bob.send_text(room, text)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    h.open_results(t, app, text)
    h.hits(t, app, text, 30)
    tree = app.tree()
    page = h.results_page(tree)
    assert page is not None
    controls = {search_rows.label(node): node for role in FILTER_ROLES
                for node in h.under(tree, page, role) if node.get("enabled")}
    missing = QUICK - controls.keys()
    t.check(not missing, f"the default-size results page shows {sorted(QUICK & controls.keys())}; missing {sorted(missing)}")
    window = next(node for node in tree if node["path"] == page["path"].split("/")[0])
    wx, wy, ww, wh = window["frame"]
    for name in sorted(QUICK):
        x, y, w, height = controls[name]["frame"]
        t.check(w > 0 and height > 0 and wx <= x and x + w <= wx + ww + 0.5 and wy <= y and y + height <= wy + wh + 0.5,
                f"the whole {name} control ({w:g} by {height:g}) fits the default {ww:g} by {wh:g} window")

    groups = app.in_app_built_menu(MORE, "Direct Messages Only", "More search filters")["items"]
    t.check(set(groups) >= {"Date", "Has", "With…", "Mentions…", "Direct Messages Only"}, f"More offers {groups}")
    dates = app.in_app_built_menu(MORE, "Date/Today", "date filters")["items"]
    t.check(set(dates) >= {"Any Time", "Today", "Yesterday", "Last 30 Days", "This Year"}, f"Date offers {dates}")
    holds = app.in_app_built_menu(MORE, "Has/File", "message content filters")["items"]
    t.check(set(holds) >= {"Link", "File", "Image", "Video", "Audio", "Poll", "Location", "Pinned", "Reaction"},
            f"Has offers {holds}")
    t.check("Custom Range…" in dates, f"Date offers Custom Range… after its presets: {dates}")
    today = datetime.date.today()
    day = lambda d: d.strftime("%Y-%m-%d")  # noqa: E731
    week = f"after:{day(today - datetime.timedelta(days=7))} before:{day(today + datetime.timedelta(days=1))}"
    h.open_results(t, app, text)  # the steps above chose Direct Messages Only and Has › File: search the word alone again
    h.hits(t, app, text, 30)
    sheet = custom_range(t, app, text, None)
    t.note(f"Custom Range…'s sheet reads {sheet}")
    t.check(f"{text} {week}" == field_text(app), f"Search on the sheet's first days wrote “{field_text(app)}”, expected “{text} {week}”")
    h.hits(t, app, text, 30)
    t.check(True, f"the message sent today is listed under {week}")
    yesterday = today - datetime.timedelta(days=1)
    custom_range(t, app, text, yesterday)
    ended = f"after:{day(today - datetime.timedelta(days=7))} before:{day(today)}"
    t.check(f"{text} {ended}" == field_text(app), f"a range ending yesterday wrote “{field_text(app)}”, expected “{text} {ended}”")
    t.wait("no result for a range ending yesterday", lambda: h.results(app) == [], 30)
    t.check(True, "a range ending yesterday lists nothing")


def field_text(app) -> str:
    """The toolbar search field's text."""
    return (app.find(**FIELD) or {}).get("value") or ""


def custom_range(t: Row, app, text: str, last) -> list:
    """Opens More › Date › Custom Range…, sets its last day to `last` through Accessibility when given, presses the
    sheet's Search and waits for the field to change; the sheet's words."""
    before = field_text(app)
    app.in_app_built_menu(MORE, "Date/Custom Range…", "date filters")
    calendars = t.wait("Custom Range…'s two calendars", lambda: (lambda found: found if len(found) == 2 else None)(
        [n for n in app.tree() if FIRST_DAY in (n.get("title"), n.get("description")) or LAST_DAY in (n.get("title"), n.get("description"))]), 20)
    tree = app.tree()
    holders = [n["path"] for n in tree if n["role"] == "AXSheet" and calendars[0]["path"].startswith(n["path"] + "/")]
    if not holders:
        raise Fail("Custom Range…'s calendars are not in a sheet of the window")
    words = app.sheet_words(holders[0], tree)
    if last is not None:
        calendar = next(n for n in calendars if LAST_DAY in (n.get("title"), n.get("description")))
        noon = datetime.datetime.combine(last, datetime.time(12))
        chosen = app.ax("set-date", f"path={calendar['path']}", f"{noon.timestamp():.0f}", check=False)
        if chosen.returncode != 0:
            raise Fail(f"the calendar “{LAST_DAY}” takes no date through Accessibility: {chosen.stderr.strip()[:200]}")
    search = next((n for n in tree if n["path"].startswith(holders[0] + "/") and n["role"] == "AXButton" and kit.named(n, "Search")), None)
    if search is None:
        raise Fail(f"Custom Range…'s sheet has no Search button: {words}")
    app.press(f"path={search['path']}")
    t.wait("the field to take the range", lambda: field_text(app) not in ("", before), 15)
    return words

