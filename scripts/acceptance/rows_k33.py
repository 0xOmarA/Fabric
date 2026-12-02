"""A signed-in app returns to its last window frame on quit and relaunch."""
import json

import kit
import steps
from kit import Row, row


@row("K33", "A quit and relaunch preserves the window frame on each attached display")
def k33(t: Row) -> None:
    server = t.server()
    user = server.register("windowreview")
    # Normal AppKit frame persistence. The suite socket still keeps launch in the background.
    launch = {"agent": False, "extra_env": {"FABRIC_WINDOW_SCREEN": "system"}}
    app = t.launch(**launch)
    steps.sign_in(t, app, server, user)
    for display in ("builtin", "external"):
        def frame(operation):
            return kit.drive(["restore-frame", str(app.pid), operation], timeout=12)
        move = frame(display)
        if move.returncode == 3 and "display unavailable" in move.stderr:
            t.note(display + " display unavailable")
            continue
        t.check(move.returncode == 0, f"position the isolated window on {display}: {move.stdout.strip()} {move.stderr.strip()}")
        desired = json.loads(move.stdout)
        # AX position and size writes can settle on separate window-server turns.
        def settled():
            reading = frame("read")
            current = json.loads(reading.stdout) if reading.returncode == 0 else None
            if current and all(abs(a - b) <= 1 for a, b in zip(desired, current)):
                return current
            frame(display)
            return None
        placed = t.wait("settled size and origin", settled, 8)
        t.note(f"settled {display} frame {placed}")
        app.in_app_picture("placed-" + display, "the resized window before Quit")
        app.quit()
        saved = kit.run(["/usr/bin/defaults", "read", t.identity, "NSWindow Frame FabricMainWindow"], check=False)
        t.note(f"frame persisted on quit: {saved.stdout.strip()}")
        app = t.launch(**launch)
        # Read directly before any outside-driver layout or window placement.
        restored = t.wait("the relaunched main window", lambda: frame("read").stdout.strip(), 20)
        actual = json.loads(restored)
        t.check(all(abs(a-b) <= 1 for a, b in zip(placed, actual)),
                f"{display}: before Quit {placed}, after launching {actual}")
        app.in_app_picture("restored-" + display, "the restored main window")
