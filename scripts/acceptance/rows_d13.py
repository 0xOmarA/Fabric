"""D13. A device whose keys fail their own signature gets no keys, and the line above the composer says so in words a
person understands, in light and in dark; the window draws itself into pictures kept for a person's eye."""

from __future__ import annotations

import secrets
import shutil
from pathlib import Path

import kit
import nio_peers
import rows_d1_d2 as d
import steps
from rows_activity_inbox import capture
from kit import Row, row

PICTURES = kit.WORK / "d13"
LIGHT = ["-NSRequiresAquaSystemAppearance", "YES"]
DARK = ["-AppleInterfaceStyle", "Dark"]
LINE = "can’t receive messages"


class TamperedPeer(nio_peers.NioPeer):
    """A device that publishes a listing changed after it was signed, before the host's first sync."""

    def call(self, command: str, timeout: float = 60, **args):
        """Publishes the tampered listing on login, then drives the peer normally."""
        answer = super().call(command, timeout, **args)
        if command == "login":
            super().call("ext_rows_bad_signature", timeout)
        return answer


def warning(app: kit.App) -> list[str]:
    """The composer notices that say a device won't get what is sent."""
    return [text for text in app.texts() if LINE in text]


def picture(t: Row, app: kit.App, mode: str) -> Path:
    """The main window as the copy draws it, kept as a PNG."""
    answer = app.in_app_picture(f"d13-{mode}", f"the {mode} window")
    PICTURES.mkdir(parents=True, exist_ok=True)
    kept = PICTURES / f"{mode}.png"
    kit.run(["/usr/bin/sips", "-s", "format", "png", str(answer["path"]), "--out", str(kept)], check=False)
    t.note(f"{mode}: the window drew itself (appearance {answer.get('appearance')}), kept as {kept}")
    return kept


@row("D13", "A device whose keys fail their own signature: the composer says so plainly, light and dark", unlocked=True)
def d13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    host = nio_peers.NioHost(t, extensions=[nio_peers.ROWS_EXTENSION], peer_class=TamperedPeer)
    peer = host.open(bob)
    name = f"Harbour plans {secrets.token_hex(3)}"
    room = peer.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    carol = server.register("carol")
    second_peer = host.open(carol)
    group_name = "Studio delivery"
    group = peer.call("create_room", name=group_name, invite=[alice.user_id, carol.user_id], encrypted=True)["room_id"]
    alice.join(group)
    second_peer.call("join", room=group)
    shutil.rmtree(PICTURES, ignore_errors=True)
    seen: dict[str, list[str]] = {}
    for index, (mode, arguments) in enumerate((("light", LIGHT), ("dark", DARK))):
        app = t.launch(agent=False, arguments=arguments)
        if index == 0:
            steps.sign_in(t, app, server, alice)
        d.open_room_by_name(t, app, name)
        seen[mode] = t.wait(f"{mode}: the composer's line about bob's device", lambda: warning(app), 60)
        app.resize(472, 550)
        picture(t, app, mode)
        capture(app, f"trust-one-{mode}")
        # The detail fills a narrow window. Reopen the room list before selecting the second room.
        app.resize(1040, 650)
        d.open_room_by_name(t, app, group_name)
        t.wait("the warning names both affected people", lambda: any("bob" in line.lower() and "carol" in line.lower()
               for line in warning(app)), 60)
        app.resize(472, 550)
        capture(app, f"trust-two-{mode}")
        app.resize(1040, 650)
        app.quit()
    for mode, texts in seen.items():
        t.check(any("bob" in line.lower() and "Its owner can sign in again" in line for line in texts),
                f"{mode}: the warning identifies both the person and who can repair the device")
