"""Steps several rows share: signing in through the window, and waiting for what the window shows."""

from __future__ import annotations

import time
from typing import List

import kit
import matrix


def sign_in(t: kit.Row, app: kit.App, server: kit.Server, user: matrix.User, identifier: str = "") -> str:
    """Signs `user` in through the window: the server's address, then `identifier` (the localpart by default) and the
    password, each set through Accessibility. Returns the device the server issued, checked on the server."""
    before = {d["device_id"] for d in user.devices()}
    app.wait_for("the sign-in page", label="Sign in to Matrix")
    app.set("role=AXTextField", server.url)
    app.press("role=AXButton;exact=Continue")
    app.wait_for("the password page", subrole="AXSecureTextField")
    app.set("role=AXTextField;label=Matrix ID", identifier or user.localpart)
    app.set("subrole=AXSecureTextField", user.password)
    app.press("role=AXButton;exact=Continue")
    started = time.monotonic()
    new = t.wait(f"a new device of {user.user_id} on the server",
                 lambda: [d["device_id"] for d in user.devices() if d["device_id"] not in before], 30)
    t.note(f"server lists a new device {new[0]} for {user.user_id} {time.monotonic() - started:.1f} s after Continue")
    return new[0]


def shows(app: kit.App, text: str) -> bool:
    return any(text in found for found in app.texts())


def wait_shows(t: kit.Row, app: kit.App, text: str, timeout: float = 20) -> float:
    """Waits until the window shows `text`; returns the seconds it took."""
    started = time.monotonic()
    t.wait(f"the window to show “{text}”", lambda: shows(app, text), timeout)
    return time.monotonic() - started


def keys_uploaded(user: matrix.User, device: str) -> bool:
    """Whether the server holds device keys for `device` of `user` (the engine's first key upload)."""
    answer = user.call("POST", "/_matrix/client/v3/keys/query", {"device_keys": {user.user_id: []}})
    return device in answer.get("device_keys", {}).get(user.user_id, {})


def rows_named(app: kit.App, text: str) -> List[dict]:
    return [n for n in app.tree() if n["role"] == "AXRow" and text in (n.get("title", "") + n.get("description", ""))]


def open_room(t: kit.Row, app: kit.App, me: matrix.User, other: matrix.User, name: str) -> str:
    """`other` creates a room called `name` with `me` in it (joined over the API); the window then opens it. The room's
    id is kept as `t.room`."""
    room = other.create_room(name, invite=[me.user_id])
    me.join(room)
    wait_shows(t, app, name)
    app.select(f"role=AXCell;label={name}")
    app.wait_for(f"the composer of “{name}”", 15, role="AXTextArea", label="Message")
    t.room = room
    return room
