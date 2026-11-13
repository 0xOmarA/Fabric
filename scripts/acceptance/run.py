"""The acceptance runner: runs rows of docs/ACCEPTANCE.md against the real bundle built from this folder.

Usage: scripts/acceptance.sh [--only ROW...] [--instance N] [--no-build] [--keep] [--hidden] [--when-locked]
                             [--configuration debug|release] [--record] [--list]

  --only ROW...   the rows to run (default: every automated row)
  --configuration debug|release
                  the SwiftPM configuration of the test copy (default debug); release is the optimised build the
                  owner's app is made with, still a --suite gui copy, in its own folders beside the debug one's
  --instance N    the instance number, 1 to 3054 (default 1); runs with different numbers never meet, and each
                  number's windows have their own place on the built-in display
  --no-build      reuse the bundle the last run built instead of assembling this folder's code again
  --keep          keep the instance's folder (data root, server logs, bundle copy) for a failed row's evidence
  --hidden        launch every window hidden: no display shows it, so a window on the display link gets no refreshes,
                  while one on the timer frame source (every row not marked "display frames") still updates.
                  Accessibility still reaches a hidden window while the screen is unlocked; with the screen locked it
                  reaches no window at all, hidden or not
  --when-locked   wait (reading only the session's lock state, every 30 s) until the screen is locked, then run. While
                  it is locked, rows marked "needs an unlocked screen" are skipped, and so is any row that launches
                  the app, whatever its marks: macOS gives the outside driver no windows then. Only rows that drive
                  no window run
  --record        write each row's result and date under .build/acceptance/records
  --list          list the automated rows and exit

Exit status: 0 every row passed, 1 a row failed, 2 the runner could not set up.
"""

from __future__ import annotations

import argparse
import os
import importlib
import re
import sys
import time
import traceback
from datetime import date
from pathlib import Path
from typing import Dict, List

import kit

HERE = Path(__file__).resolve().parent
TABLE = kit.REPO / "docs" / "ACCEPTANCE.md"


def load_rows() -> None:
    for module in sorted(HERE.glob("rows_*.py")):
        importlib.import_module(module.stem)


def order(row_id: str) -> tuple:
    match = re.match(r"([A-Z]+)(\d+)", row_id)
    return (match.group(1), int(match.group(2))) if match else (row_id, 0)


def record(results: Dict[str, str]) -> None:
    """Write the outside driver's results beside the other local run artifacts."""
    import json
    import tempfile
    folder = TABLE.parent.parent / ".build" / "acceptance" / "records"
    folder.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=folder, suffix=".json", delete=False) as out:
        json.dump({"date": date.today().isoformat(), "results": results}, out, indent=2)
        out.write("\n")
    print(f"Acceptance results written to {out.name}", flush=True)


def run_row(instance: kit.Instance, spec: kit.RowSpec, bundles: Dict[str, Path], keep: bool, hidden: bool) -> str:
    identity = kit.NOTIFYING if spec.notifications else kit.parallel_identity(instance)
    print(f"{spec.id}  {spec.title}", flush=True)
    locked = kit.screen_locked()
    if locked and spec.unlocked:
        print(f"SKIP {spec.id}: needs an unlocked screen, and the screen is locked", flush=True)
        return "skipped: needs an unlocked screen"
    if spec.notifications:
        print(f"  !! {spec.id} runs on the authorised identity {kit.NOTIFYING}: real notifications will show on this "
              f"Mac's screen; its data root is {instance.folder / spec.id} and its agent the launchd job "
              f"{instance.label}, never the login item", flush=True)
    channel_before = kit.channel_state()
    login_item_before = kit.job(f"{kit.NOTIFYING}.agent")
    t = None
    started = time.monotonic()
    passed = False
    blind = False
    refused = ""
    try:
        t = kit.Row(instance, spec.id, identity, bundles, hidden=hidden, frames=spec.frames)
        spec.body(t)
        passed = True
    except kit.WindowsUnreachable:
        blind = True
    except kit.LaunchRefused as refusal:
        refused = str(refusal) or "refused"
    except kit.Fail as failure:
        if t:
            t.note(f"FAILED: {failure}")
        else:
            print(f"  FAILED: {failure}")
    except kit.SetupError as error:
        message = f"SETUP FAILED: {error}"
        t.note(message) if t else print("  " + message)
    except Exception:  # noqa: BLE001 - a broken row is a failed row, never a crashed run
        message = "ERROR: " + traceback.format_exc().strip().replace("\n", "\n    ")
        t.note(message) if t else print("  " + message)
    finally:
        # A row that launched a window and did not pass while the windows were out of reach (the screen locked before
        # or during it) is skipped: nothing it saw is about the app.
        if t and not passed and (t.blind or (t.apps and kit.windows_unreachable())):
            blind = True
        if t:
            for line in ([] if blind or refused else t.evidence):
                print(f"  - {line}")
            try:
                t.clean(keep)
            except Exception as error:  # noqa: BLE001
                print(f"  - clean-up failed: {error}")
                passed = blind = False
    if kit.channel_state() != channel_before:
        print(f"  !! a channel data folder ({', '.join(str(r) for r in kit.CHANNEL_ROOTS)}) changed during {spec.id}; "
              f"this runner's launches never use them, so check other processes", flush=True)
    if login_item_before is None and kit.job(f"{kit.NOTIFYING}.agent") is not None:
        kit.bootout(f"{kit.NOTIFYING}.agent")
        print(f"  !! the real login item {kit.NOTIFYING}.agent appeared during {spec.id}; booted it out", flush=True)
        passed = blind = False
    if blind:
        print(f"SKIP {spec.id}: {kit.LOCKED_SKIP[len('skipped: '):]}", flush=True)
        return kit.LOCKED_SKIP
    if refused and not passed:
        print(f"SKIP {spec.id}: {kit.REFUSED_SKIP[len('skipped: '):]} ({refused[:160]})", flush=True)
        return kit.REFUSED_SKIP
    verdict = "PASS" if passed else "FAIL"
    conditions = ", ".join(c for c in ("screen locked" if locked or kit.screen_locked() else "screen unlocked",
                                       "windows hidden" if hidden else "", f"{spec.frames} frames") if c)
    print(f"{verdict} {spec.id} ({time.monotonic() - started:.1f} s, {conditions})"
          + (f", kept in {instance.folder / spec.id}" if keep else ""), flush=True)
    return "pass" if passed else "fail"


def wait_for_load(limit: float = 600) -> None:
    """Waits, at most `limit` seconds, until the one-minute load average is below twice the number of cores: after
    macOS refused to start an app because its policy check timed out."""
    ceiling = 2 * (os.cpu_count() or 8)
    started = time.monotonic()
    while os.getloadavg()[0] >= ceiling and time.monotonic() - started < limit:
        time.sleep(10)
    print(f"  load {os.getloadavg()[0]:.0f} after {time.monotonic() - started:.0f} s (waits below {ceiling})", flush=True)


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(add_help=True, usage=__doc__)
    parser.add_argument("--only", nargs="+", default=[])
    parser.add_argument("--instance", type=int, default=1)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--keep", action="store_true")
    parser.add_argument("--record", action="store_true")
    parser.add_argument("--hidden", action="store_true")
    parser.add_argument("--when-locked", action="store_true")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--configuration", choices=kit.CONFIGURATIONS, default="debug")
    args = parser.parse_args(argv)

    load_rows()
    if args.list:
        for row_id in sorted(kit.ROWS, key=order):
            spec = kit.ROWS[row_id]
            flags = (("[notifications] " if spec.notifications else "") + ("[needs an unlocked screen] " if spec.unlocked else "")
                     + ("[display frames] " if spec.frames == "display" else ""))
            print(f"{row_id:5} {flags}{spec.title}")
        return 0
    selected = [r.upper() for r in args.only] or sorted(kit.ROWS, key=order)
    unknown = [r for r in selected if r not in kit.ROWS]
    if unknown:
        print(f"not automated yet: {', '.join(unknown)} (scripts/acceptance.sh --list)", file=sys.stderr)
        return 2

    instance = kit.Instance(args.instance)
    try:
        instance.acquire()
        print(f"instance {instance.number}: {instance.folder}, ports {instance.port_base}+, agent job {instance.label}",
              flush=True)
        kit.build_driver()
        kit.check_accessibility()
        bundles = kit.build_bundles(args.no_build, instance, args.configuration,
                                    notifying=any(kit.ROWS[r].notifications for r in selected))
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
        instance.release(keep=False)
        return 2

    if args.when_locked and not kit.screen_locked():
        print("waiting for the screen to be locked", flush=True)
        while not kit.screen_locked():
            time.sleep(30)
        print(f"the screen is locked ({kit.stamp()}); running", flush=True)
    results: Dict[str, str] = {}
    try:
        for row_id in selected:
            spec = kit.ROWS[row_id]
            for attempt in (1, 2):
                if spec.notifications:
                    with kit.NotificationLock():
                        results[row_id] = run_row(instance, spec, bundles, args.keep, args.hidden)
                else:
                    results[row_id] = run_row(instance, spec, bundles, args.keep, args.hidden)
                if results[row_id] != kit.REFUSED_SKIP or attempt == 2:
                    break
                wait_for_load()
                print(f"  retrying {row_id} once", flush=True)
    except KeyboardInterrupt:
        print("interrupted; cleaning up", file=sys.stderr)
    finally:
        instance.release(args.keep)
    if args.record and results:
        record(results)
    failed = [r for r, v in results.items() if v == "fail"]
    skipped = [r for r, v in results.items() if v.startswith("skipped")]
    passed = len(results) - len(failed) - len(skipped)
    print(f"{passed} passed, {len(failed)} failed" + (f": {' '.join(failed)}" if failed else "")
          + (f", {len(skipped)} skipped while locked: {' '.join(skipped)}" if skipped else ""))
    return 1 if failed or len(results) < len(selected) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
