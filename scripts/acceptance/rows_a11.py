"""A11: the real display path. Every other row gives its window a timer frame source (`FABRIC_SUITE_FRAMES=timer`); this
one keeps the window's display link, as the shipping app has it, and shows that its refreshes arrive: the app logs
which source its window got, the launch's first frame came from a refresh and not from the two-second fallback, and
content that reaches the window only at a frame shows up while the window is on the built-in display."""

from __future__ import annotations

import secrets

import steps
from kit import Row, row

SOURCE = "the window's frames come from"
FALLBACK = "no display refresh showed the launch content in time"


@row("A11", "The window's frames come from its display link, and they arrive", unlocked=True, frames="display")
def a11(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, f"Display room {secrets.token_hex(2)}")
    for index in range(3):
        text = f"drawn at a display refresh {index} {secrets.token_hex(3)}"
        bob.send_text(t.room, text)
        took = steps.wait_transcript_shows(t, app, t.room_name, text, timeout=10)
        t.note(f"bob's “{text}” showed in the transcript {took:.2f} s after the server accepted it")
    entries = t.log(f'processID == {app.pid} AND (eventMessage BEGINSWITH "{SOURCE}" OR eventMessage BEGINSWITH "{FALLBACK}" '
                    f'OR eventMessage == "launch milestone: firstFrame")')
    messages = [e["eventMessage"] for e in entries]
    sources = [m for m in messages if m.startswith(SOURCE)]
    t.check(sources == [f"{SOURCE} the display link"],
            f"the app (pid {app.pid}) logged that its window's frames come from the display link: {sources}")
    t.check("launch milestone: firstFrame" in messages and not any(m.startswith(FALLBACK) for m in messages),
            "its launch's first frame came at a display refresh: the firstFrame milestone is logged and the two-second "
            "fallback for a window no display shows never fired")
