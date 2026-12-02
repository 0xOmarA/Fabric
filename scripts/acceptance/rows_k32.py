"""Verify the date overlay during a wheel gesture in a real conversation and measure a wide screenshot."""
import json
import time

import rows_b30
import rows_b4_b5 as messages
import rows_c2
import steps
from kit import Row, row


@row("K32", "Only sustained transcript scrolling shows the floating date, and thin pictures fit their message")
def k32(t: Row) -> None:
    # Own history cannot raise an unread-message bar that intentionally takes precedence over the date.
    _, sender, _, app = messages.setup(t, "Design review")
    for number in range(80):
        sender.send_text(t.room, f"Review note {number + 1}: the channel history remains readable while scrolling.")
    width, height = 1440, 84
    uri = rows_c2.upload(sender, rows_c2.png(width, height), "image/png", "toolbar.png")
    image = messages.send(sender, t.room, "m.room.message", {
        "msgtype": "m.image", "body": "toolbar.png", "url": uri,
        "info": {"w": width, "h": height, "mimetype": "image/png"}})
    following = sender.send_text(t.room, "This is the message after the toolbar screenshot.")
    steps.wait_transcript_shows(t, app, t.room_name, "message after the toolbar", timeout=40)

    def picture_and_next():
        rows = rows_b30.record_now(app)
        picture = next((part["frame"] for r in rows if r.get("event") == image for part in r.get("parts", [])
                        if part["name"].startswith("picture ")), None)
        below = next((r["frame"] for r in rows if r.get("event") == following), None)
        return (picture, below) if picture and below else None

    picture, below = t.wait("the fitted screenshot and following message", picture_and_next, 20)
    gap = picture[1] - (below[1] + below[3])
    t.check(picture[2] / picture[3] > 15 and -2 <= gap < 40, f"wide picture {picture}, following row {below}, gap {gap:g} pt")
    app.in_app_picture("panorama", "a thin screenshot and the next message")
    tree = app.tree()
    table = next(n for n in tree if n["role"] == "AXTable" and "Messages" in (n.get("title"), n.get("description")))
    viewport = max((n["path"] for n in tree if n["role"] == "AXScrollArea" and table["path"].startswith(n["path"] + "/")), key=len)
    query = "path=" + viewport

    def dates():
        return [r for r in rows_b30.record_now(app) if r.get("kind") == "datePill" and r.get("shown", True)]

    t.check(not dates(), "no date floats above the newest messages at rest")
    app.scroll(query, by=-2)
    t.check(not dates(), "a two-point wheel movement keeps the date hidden")
    app.in_app_picture("date-nudge", "the transcript after a two-point scroll")
    rows_b30.record(app, "start")
    app.scroll(query, by=-26, times=8)
    t.wait("the date during travel into older messages", dates, 0.7, interval=0.02)
    app.in_app_picture("date-browsing", "the date during deliberate travel")
    t.wait("the date to settle after movement ends", lambda: not dates(), 3, interval=0.08)
    ticks = rows_b30.record(app, "stop")
    states = [any(r.get("kind") == "datePill" and r.get("shown", True) for r in tick.get("rows", [])) for tick in ticks]
    changes = [v for i, v in enumerate(states) if not i or states[i-1] != v]
    (t.folder / "date-motion.json").write_text(json.dumps({"frames": len(states), "transitions": changes}))
    t.check(changes in ([False, True, False], [True, False]), f"{len(states)} rendered frames; date visibility {changes}")
    app.in_app_picture("date-rest", "the settled transcript")
