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
from kit import Row, row

PICTURES = kit.WORK / "d13"
LIGHT = ["-NSRequiresAquaSystemAppearance", "YES"]
DARK = ["-AppleInterfaceStyle", "Dark"]
LINE = "won't get what you send here"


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
    peer = nio_peers.NioHost(t, extensions=[nio_peers.ROWS_EXTENSION], peer_class=TamperedPeer).open(bob)
    name = f"Harbour plans {secrets.token_hex(3)}"
    room = peer.call("create_room", name=name, invite=[alice.user_id], encrypted=True)["room_id"]
    alice.join(room)
    shutil.rmtree(PICTURES, ignore_errors=True)
    seen: dict[str, list[str]] = {}
    for index, (mode, arguments) in enumerate((("light", LIGHT), ("dark", DARK))):
        app = t.launch(agent=False, arguments=arguments)
        if index == 0:
            steps.sign_in(t, app, server, alice)
        d.open_room_by_name(t, app, name)
        seen[mode] = t.wait(f"{mode}: the composer's line about bob's device", lambda: warning(app), 60)
        picture(t, app, mode)
        app.quit()
    expected = ("One of bob's devices has keys that don't check out, so it won't get what you send here. "
                "Signing in again on that device fixes it.")
    for mode, texts in seen.items():
        t.check(any(expected[expected.index("devices"):] in text for text in texts),
                f"{mode}: the line names one device of bob's whose keys don't check out and what fixes it: {texts}")
        t.check(not any("server" in text or "verif" in text for text in texts),
                f"{mode}: the line blames neither the server nor verification: {texts}")
