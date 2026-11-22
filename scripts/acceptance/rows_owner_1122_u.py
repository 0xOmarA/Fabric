"""U1122 draws the four places the owner called ugly on 2026-11-22 (reports 2, 3, 6, 15, 16) in the copy's own window and
keeps the pictures for a person's eye: the sign-in pages empty and filled, the New Message pane's To field, a sidebar
row's swipe actions, and the rail with the pointer over a tab's label. It judges nothing itself; the centring is judged
by `CenteredTextTests` in the component library. Made-up accounts and names only.

Pictures go to `$FABRIC_U1122_PICTURES` (default `.build/u1122-pictures`), each a PNG named after its place.
"""

from __future__ import annotations

import json
import os
import secrets
from pathlib import Path
from typing import Any, Dict

import backends
import kit
import rows_owner_1117
import steps
from kit import Fail, Row, row


def keep(t: Row, app: kit.App, name: str) -> None:
    """The window as the copy draws it now, kept as `<name>.png` in the pictures folder."""
    answer = app.in_app_picture(name, name)
    folder = Path(os.environ.get("FABRIC_U1122_PICTURES", ".build/u1122-pictures"))
    folder.mkdir(parents=True, exist_ok=True)
    kept = folder / f"{name}.png"
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(answer["path"]), "--out", str(kept)], check=False)
    t.note(f"{name}: {answer.get('width')} x {answer.get('height')} pixels at scale {answer.get('scale')}, kept as {kept}")


def row_input(app: kit.App, query: str, operation: str, *args: str) -> Dict[str, Any]:
    """The sidebar row's in-app input step (as B54 uses it)."""
    result = app.ax("row-input", query, operation, *args, check=False, backend=backends.IN_APP)
    if result.returncode != 0:
        raise Fail(f"the sidebar row did not {operation}: {result.stderr.strip()}")
    return json.loads(result.stdout)


@row("U1122", "The sign-in pages, New Message, swipe actions and the rail drawn for the owner's centring reports", unlocked=True)
def u1122(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    app.wait_for("the sign-in page", label="Sign in to Matrix")
    keep(t, app, "signin-server-empty")
    app.set("role=AXTextField", server.url)
    keep(t, app, "signin-server-filled")
    app.press("role=AXButton;exact=Continue")
    app.wait_for("the password page", subrole="AXSecureTextField")
    keep(t, app, "signin-password-empty")
    app.set("role=AXTextField;label=Matrix ID", alice.localpart)
    keep(t, app, "signin-password-name")
    app.set("subrole=AXSecureTextField", alice.password)
    app.press("role=AXButton;exact=Continue")
    t.wait(f"a device of {alice.user_id} on the server", lambda: alice.devices(), 30)
    steps.skip_first_run(t, app)

    name = f"Design review {secrets.token_hex(2)}"
    steps.open_room(t, app, alice, bob, name)
    keep(t, app, "rail-and-sidebar")
    try:
        app.hover("role=AXStaticText;exact=DMs")
        keep(t, app, "rail-hover-label")
    except Exception as failure:  # the in-app driver has no hover; the picture is then left out
        t.note(f"no hover picture: {failure}")

    cell = t.wait("the room in the Home list", lambda: rows_owner_1117.sidebar_cell(app, name), 30)
    query = f"path={cell['path']}"
    shown = row_input(app, query, "swipe", "-240")
    t.note(f"swipe actions {[(b['title'], b['frame']) for b in shown['buttons']]} in the row {shown['row']}")
    keep(t, app, "swipe-actions")
    row_input(app, query, "swipe", "240")

    app.menu("File/New Message")
    t.wait("the New Message pane", lambda: next(
        (n for n in app.tree() if n["role"] == "AXGroup" and n.get("description") == "New Message"), None), 30)
    keep(t, app, "new-message-empty")
    app.set("role=AXTextField;label=Name or Matrix ID", "bo")
    keep(t, app, "new-message-typed")
