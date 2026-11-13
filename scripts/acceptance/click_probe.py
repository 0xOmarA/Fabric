"""The proof that the driver's real clicks are safe and reach what a person's click reaches, in a throwaway app.

Builds click_probe/ClickProbe.swift into an app off the Dock (LSUIElement), launches it as the runner launches a test
copy (LaunchServices, not activated), and through the runner's driver process (`kit.drive`) posts: a left click on a
stock button, a right click and a control-click on a stock table row (its menu, for that row), a left click on a view
in a row that takes the first click, and as measured limits a plain left click on a row and a drag across a text view,
which arrive and which AppKit drops in an inactive app (as a person's first click there). Then it reads what reached the app from the app's own log, and from outside: the real
pointer's position, the frontmost application and its front window, before and after; whether the app or the system's
sound server played audio output during each click (CoreAudio, sampled every 0.1 s); where the app's windows lie
against the built-in display. Prints one line per check and exits 1 if any failed. The app quits itself when this
script creates its quit file; nothing is signalled.

Run: /usr/bin/python3 -I -B scripts/acceptance/click_probe.py
"""

from __future__ import annotations

import json
import plistlib
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

SOURCE = Path(__file__).resolve().parent / "click_probe" / "ClickProbe.swift"
FOLDER = kit.SCRATCH / "click-probe"
BUNDLE = FOLDER / "ClickProbe.app"
LOG = FOLDER / "probe.log"


def build() -> None:
    if FOLDER.exists():
        shutil.rmtree(FOLDER)
    executable = BUNDLE / "Contents" / "MacOS" / "ClickProbe"
    executable.parent.mkdir(parents=True)
    with open(BUNDLE / "Contents" / "Info.plist", "wb") as handle:
        plistlib.dump({"CFBundleIdentifier": "app.fabric.click-probe", "CFBundleExecutable": "ClickProbe",
                       "CFBundleName": "Click Probe", "CFBundlePackageType": "APPL", "LSUIElement": True}, handle)
    kit.run(["/usr/bin/xcrun", "swiftc", "-O", "-swift-version", "5", "-o", str(executable), str(SOURCE)], timeout=300)


def frontmost() -> tuple:
    """The frontmost application's pid and the number of its front window (the first of its normal windows in the
    window server's front-to-back order)."""
    pid = int(kit.drive(["frontmost"], check=True).stdout.strip() or "0")
    front = next((w["number"] for w in kit.windows() if w["pid"] == pid and w["layer"] == 0), None)
    return pid, front


def pointer() -> str:
    return kit.drive(["pointer"], check=True).stdout.strip()


def wait_for(what: str, predicate, timeout: float = 20):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.2)
    raise SystemExit(f"probe: {what} did not happen within {timeout:g} s")


SOUNDS: list = []


def sound(pid: int) -> None:
    """Notes whether the probe app or the system's sound server plays audio output at this moment."""
    for name, process in (("the probe app", pid), ("systemsoundserverd", SOUND_SERVER)):
        if process and kit.drive(["sounding", str(process)]).stdout.strip() == "yes":
            SOUNDS.append(f"{name} at {time.strftime('%H:%M:%S')}")


def sound_server() -> int:
    out = kit.run(["/bin/ps", "-axo", "pid=,comm="], check=False).stdout
    return next((int(line.split()[0]) for line in out.splitlines() if line.strip().endswith("/systemsoundserverd")), 0)


SOUND_SERVER = 0


def log_lines() -> list:
    return LOG.read_text().splitlines() if LOG.exists() else []


def main() -> int:
    global SOUND_SERVER
    kit.build_driver()
    build()
    SOUND_SERVER = sound_server()
    results = []
    before = (pointer(), frontmost())
    launched = kit.run([str(kit.AXDRIVE), "launch", str(BUNDLE), "--env", f"CLICK_PROBE_LOG={LOG}"], timeout=90)
    pid = int(launched.stdout.strip().splitlines()[-1])
    try:
        wait_for("the probe's window", lambda: "ready active=false" in "\n".join(log_lines()) and
                 kit.drive(["find", str(pid), "role=AXButton;exact=Probe Button"]).returncode == 0)
        steps = [
            ("a left click fires a stock button", ["click", str(pid), "role=AXButton;exact=Probe Button"], "button fired"),
            ("LIMIT a plain left click on a stock table row arrives and is dropped (it would activate the app)",
             ["click", str(pid), "role=AXStaticText;label=Row One"], "selected row 0"),
            ("a right click opens the row's menu for that row", ["right-click", str(pid), "role=AXStaticText;label=Row Two"],
             "menu opened for row 1"),
            ("a control-click opens the row's menu for that row",
             ["click", str(pid), "role=AXStaticText;label=Row Three", "--modifiers", "control"], "menu opened for row 2"),
            ("a left click reaches a view in a table row that takes the first click",
             ["click", str(pid), "label=First Click Target"], "first-click view mouse down"),
            ("LIMIT a drag across a stock text view arrives and is dropped (it would activate the app)", ["drag", str(pid), "role=AXTextArea", "--from", "4,8", "--to", "150,8"], "text selected"),
        ]
        for what, argv, expected in steps:
            seen = len(log_lines())
            answer = kit.drive(argv)
            deadline = time.monotonic() + 5
            reached = []
            while not reached and time.monotonic() < deadline:
                reached = [line for line in log_lines()[seen:] if line.startswith(expected)]
                sound(pid)
                time.sleep(0.1)
            for _ in range(5):
                sound(pid)
                time.sleep(0.1)
            arrived = [line for line in log_lines()[seen:] if line.startswith("event ")]
            # A limit is measured, not wished away: its events arrive and AppKit drops them, as it drops a person's first
            # click on an inactive app; if they ever take effect, the line says so and WORKING.md's rule can change.
            limit = what.startswith("LIMIT ")
            ok = answer.returncode == 0 and (bool(arrived) and not reached if limit else bool(reached))
            results.append((ok, what, f"{answer.stdout.strip() or answer.stderr.strip()}; the app received "
                                       f"{len(arrived)} mouse events and logged {reached or 'nothing for it'}"))
            time.sleep(0.6)
        after = (pointer(), frontmost())
        area = [int(v) for v in kit.drive(["area"], check=True).stdout.split()]
        own = [w for w in kit.windows() if w["pid"] == pid]
        outside = [w for w in own if not (area[0] <= w["x"] and area[1] <= w["y"] and w["x"] + w["width"] <= area[0] + area[2]
                                          and w["y"] + w["height"] <= area[1] + area[3])]
        results.append((not SOUNDS, "no sound: neither the probe app nor the system's sound server played output while it was clicked",
                        f"sampled every 0.1 s during and after each click; heard {SOUNDS or 'nothing'} (systemsoundserverd {SOUND_SERVER})"))
        results.append((after[0] == before[0], "the real pointer did not move", f"before {before[0]}, after {after[0]}"))
        results.append((after[1] == before[1], "the frontmost application and its front window did not change",
                        f"before {before[1]}, after {after[1]}"))
        active = [line for line in log_lines() if "active=true" in line or line.startswith("became active")]
        results.append((not active, "the probe app never became the active application", active[0] if active else "never"))
        results.append((bool(own) and not outside, "the probe's windows lie on the built-in display",
                        f"{len(own)} windows, {len(outside)} outside {area}"))
    finally:
        (FOLDER / "probe.log.quit").write_text("quit")
        wait_for("the probe app to quit", lambda: not kit.alive(pid) or not kit.executable(pid).startswith(str(BUNDLE)), 20)
    for ok, what, evidence in results:
        print(f"{'PASS' if ok else 'FAIL'} {what}: {evidence}")
    return 0 if all(ok for ok, _, _ in results) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    finally:
        kit.DRIVER.stop()
