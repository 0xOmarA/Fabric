"""A signed-in app returns to its last window frame on quit and relaunch."""
import json
import plistlib

from rows_activity_inbox import capture

import backends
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

    app.quit()
    # Only the disposable copy's defaults domain is changed. Supply both a lost
    # display and coordinates that would leave its title bar beyond either screen.
    saved = t.folder / "missing-display.plist"
    kit.run(["/usr/bin/defaults", "export", t.identity, str(saved)])
    values = plistlib.loads(saved.read_bytes())
    values["FabricMainWindowDisplayPlacement"] = {
        "display": "disconnected-display", "left": 9000., "top": -2000., "width": 650., "height": 525.}
    saved.write_bytes(plistlib.dumps(values))
    kit.run(["/usr/bin/defaults", "import", t.identity, str(saved)])
    app = t.launch(**launch)
    t.wait("the repaired main window", lambda: frame("read").stdout.strip(), 20)
    bounds = json.loads(frame("read").stdout)
    areas = json.loads(frame("areas").stdout)
    x, y, w, h = bounds
    t.check(abs(w - 650) <= 1 and abs(h - 525) <= 1, f"restored the saved size on a replacement display: {bounds}")
    t.check(any(ax-1 <= x and ay-1 <= y and x+w <= ax+aw+1 and y+h <= ay+ah+1 for ax, ay, aw, ah in areas),
            f"the title bar and all four corners are inside an attached visible frame: {bounds} in {areas}")
    capture(app, "missing-display-restored")
    # The free strip to the left of Help is part of the native title bar.
    def movable_strip():
        for px in range(int(w) - 44, 85, -12):
            probe = app.ax("first-click", "role=AXWindow", f"{px},15", backend=backends.IN_APP)
            hit = json.loads(probe.stdout.splitlines()[0])
            if hit["movesWindow"]:
                return px, hit["hit"]
        return None
    handle = movable_strip()
    t.check(handle is not None, f"AppKit exposes a reachable draggable title-bar area immediately after restore: {handle}")
