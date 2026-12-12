"""Verify the date overlay during a wheel gesture in a real conversation and measure a wide screenshot."""
import json
import time

import rows_b30
import rows_b4_b5 as messages
import rows_c2
import rows_k29
import steps
from kit import Row, row


@row("K32", "The pinned date stays in place across scrolling, and thin pictures fit their message")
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
        return rows_k29.pills({"rows": rows_b30.record_now(app)})

    # All messages are from today. The inline divider is several screens above the viewport.
    # The pinned date must keep its label, bounds and opacity even through a tiny wheel movement.
    initial = dates()
    t.check(len(initial) == 1 and initial[0][0] == "Today" and initial[0][2:] == ("opacity 100%", False),
            f"one solid date above the newest messages at rest: {initial}")
    rows_b30.record(app, "start")
    app.scroll(query, by=-2)
    t.check(dates() == initial, "a two-point wheel movement keeps the date in place")
    app.in_app_picture("date-nudge", "the transcript after a two-point scroll")
    app.scroll(query, by=-26, times=8)
    app.in_app_picture("date-browsing", "the date during deliberate travel")
    # Include the old 900 ms dismissal deadline in the recording.
    time.sleep(1.1)
    ticks = rows_b30.record(app, "stop")
    changed = [{"at": tick.get("at"), "dates": observed} for tick in ticks
               if (observed := rows_k29.pills(tick)) != initial]
    (t.folder / "date-motion.json").write_text(json.dumps({"frames": len(ticks), "initial": initial, "changes": changed}))
    t.check(bool(ticks) and not changed and dates() == initial,
            f"date holds its position while scrolling and at rest across {len(ticks)} frames, changes: {changed[:3]}")
    app.in_app_picture("date-rest", "the settled transcript")
