"""B55 reads the picture each timeline row draws without clicking the attachment."""

from __future__ import annotations

import secrets
import time
from pathlib import Path
from typing import Any

import kit
import matrix
import steps
from kit import row
from rows_b30 import record
from rows_c2 import CountingProxy, media_rows, upload
from rows_d7 import close_settings, settings_window


def picture_parts(ticks: list[dict[str, Any]], event: str) -> list[set[str]]:
    """Colour samples of the drawn frame and the playback mark for this event on each tick."""
    return [
        {part["name"] for part in row.get("parts", []) if part["name"].startswith("picture ")}
        for tick in ticks
        for row in tick["rows"]
        if tick["at"] <= 2 and row.get("event") == event and row.get("shown", True)
    ]


@row("B55", "A conversation plays a GIF inline without a click, and obeys the autoplay preference", unlocked=True)
def b55(t: kit.Row) -> None:
    fixture = t.folder / "dance.gif"
    source = Path(__file__).with_name("animated_picture_fixture.swift")
    prebuilt = kit.WORK / "bin" / "animated-picture-fixture"
    ready = prebuilt.is_file() and prebuilt.stat().st_mtime >= source.stat().st_mtime
    command = [str(prebuilt)] if ready else ["/usr/bin/xcrun", "swift", str(source)]
    kit.run([*command, str(fixture)], timeout=60)
    data = fixture.read_bytes()
    server = t.server()
    proxy = CountingProxy(server.port, t.instance.port_base + 9)
    try:
        exercise(t, server, proxy, fixture.name, data)
    finally:
        proxy.stop()


def exercise(t: kit.Row, server: kit.Server, proxy: CountingProxy, filename: str, data: bytes) -> None:
    """Sends a new GIF to an open conversation and reads what the copy actually draws."""
    reader, sender = server.register("fixture-reader"), server.register("fixture-sender")
    name = f"Picture test {secrets.token_hex(2)}"
    room = sender.create_room(name, invite=[reader.user_id])
    reader.join(room)
    uri = upload(sender, data, "image/gif", filename)
    app = t.launch(agent=False)
    steps.sign_in(t, app, proxy, reader)
    app.wait_for("the picture test conversation", 60, role="AXCell", label=name)
    app.select(f"role=AXCell;label={name}")
    steps.wait_open(t, app, name, 30)
    choose_autoplay(t, app, "On")
    event = sender.call(
        "PUT", f"/_matrix/client/v3/rooms/{matrix.quote(room)}/send/m.room.message/{secrets.token_hex(8)}",
        {"msgtype": "m.image", "body": filename, "url": uri,
         "info": {"mimetype": "image/gif", "w": 64, "h": 48, "size": len(data)}}
    )["event_id"]
    t.wait("the GIF message", lambda: media_rows(app, sender.localpart, "Photo"), 20)

    autoplay = capture(t, app, event)
    frames = frame_ids(autoplay)
    t.note(f"before any open: {[request.shown() for request in proxy.requests('/media/')]}")
    t.check(len(frames) >= 2 and all("picture playback control" not in tick for tick in autoplay),
            f"two drawn images of one GIF in two seconds without a click or a play mark (read {len(frames)})")

    choose_autoplay(t, app, "Off")
    still = capture(t, app, event)
    frames = frame_ids(still)
    t.check(len(frames) == 1 and all(red_first_frame(frame) for frame in frames)
            and still and all("picture playback control" in tick for tick in still),
            f"Off leaves one drawn image with a play mark for two seconds (read {len(frames)} images over {len(still)} ticks)")


def capture(t: kit.Row, app: kit.App, event: str) -> list[set[str]]:
    """Reads the event at each 60 Hz tick over two seconds."""
    record(app, "start")
    try:
        deadline = time.monotonic() + 2
        t.wait("two seconds of inline drawing", lambda: time.monotonic() >= deadline, 4)
    finally:
        ticks = record(app, "stop")
    return picture_parts(ticks, event)


def frame_ids(ticks: list[set[str]]) -> set[str]:
    """Colour samples from animated frames assigned to the picture layer during the read."""
    return {part for tick in ticks for part in tick if part.startswith("picture animation ")}


def red_first_frame(frame: str) -> bool:
    """The fixture's first frame is red. ImageIO may quantize the exact RGB values."""
    red, green, blue = map(int, frame.removeprefix("picture animation ").split(","))
    return red > green and red > blue


def choose_autoplay(t: kit.Row, app: kit.App, choice: str) -> None:
    """Changes the actual Accessibility preference and closes the Settings window."""
    name = kit.plist_value(t.bundle, "CFBundleName")
    app.menu(f"{name}/Settings…")
    window = t.wait("the Settings window", lambda: settings_window(app), 25)
    pane = app.wait_for("the Accessibility settings row", 20, role="AXCell", label="Accessibility", within=window)
    app.press(f"path={pane['path']}")
    menu = app.wait_for("the animation preference", 20, role="AXPopUpButton", label="Allow animated images and emoji")
    app.in_app_menu(f"path={menu['path']}", choice, "the animation preference")
    close_settings(t, app)
