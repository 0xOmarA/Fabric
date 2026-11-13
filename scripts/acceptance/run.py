"""The acceptance runner: runs rows of docs/ACCEPTANCE.md against the real bundle built from this folder.

Usage: scripts/acceptance.sh [--only ROW...] [--instance N] [--no-build] [--keep] [--hidden] [--when-locked]
                             [--driver auto|outside|in-app] [--compare] [--when-unlocked]
                             [--configuration debug|release] [--record] [--list]
                             [--server tuwunel|synapse]
       scripts/acceptance.sh --request-notification-permission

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
                  it is locked, the outside driver is given no windows: on it, rows marked "needs an unlocked screen"
                  are skipped, and so is any row that launches the app, whatever its marks; "--driver auto" runs them
                  on the in-app driver instead
  --driver D      how the driver reaches the app's windows (scripts/acceptance/backends.py): "outside" through
                  Accessibility by process id, as VoiceOver does; "in-app" through the test copy's own socket, which
                  works while the screen is locked; "auto" (the default) outside on a lit screen, in-app while locked.
                  Each row prints the backend it used. Rows marked "needs an unlocked screen" run on the in-app driver
                  while locked (they needed it for Accessibility); rows marked "needs pixels" never run locked
  --compare       run each row on the outside backend and walk the in-app backend beside it: every tree the row reads
                  and every query it acts on are compared, and every difference is printed and written to
                  .build/acceptance/compare/<row>.txt. Needs a lit screen
  --when-unlocked wait (reading only the session's lock state, every 30 s) until the screen is unlocked, then run
  --record        write each row's result and date under .build/acceptance/records; only a row run on the outside
                  backend is written, since the in-app backend can see what VoiceOver does not
  --list          list the automated rows and exit
  --server S      the homeserver every row's `t.server()` starts: "tuwunel" (the default) or "synapse" (Synapse from
                  .tools/synapse, scripts/install-synapse.sh, on the instance's ports, cloned from the machine's
                  template). A run on Synapse is never recorded: records are reserved for the tuwunel outside driver

  --request-notification-permission
                  for the owner, at the Mac, once: make or refresh the notification test identity's bundle
                  (app.fabric.mac.notifytest, "Fabric Notify Test", in .tools/notify-identity/) and ask macOS for its
                  notification permission. macOS shows its prompt while the permission is undecided, and the owner
                  answers it within five minutes. Prints the permission and runs no row. Every notification row reads
                  the permission first and is skipped while it is not given. Nothing else in the runner can show
                  that prompt

Exit status: 0 every row passed, 1 a row failed, 2 the runner could not set up. With
--request-notification-permission: 0 the permission is given, 1 it is not.
"""

from __future__ import annotations

import argparse
import os
import importlib
import inspect
import re
import sys
import time
import traceback
from datetime import date
from pathlib import Path
from typing import Dict, List, Optional

import backends
import kit
import rowcheck

HERE = Path(__file__).resolve().parent
TABLE = kit.REPO / "docs" / "ACCEPTANCE.md"
COMPARE = kit.WORK / "compare"
# The backend each row of this run used, so only outside runs become the record.
BACKEND_OF: Dict[str, str] = {}


def stale_files(files: List[Path]) -> List[Path]:
    """The rows files develop once had and deleted, and does not have now: left behind by `git checkout develop --
    scripts/acceptance`, which never deletes a file. A rows file develop never had (a helper's new row) is not stale.
    Nothing is reported when git or develop cannot be read."""
    def names(*arguments: str) -> Optional[set]:
        result = kit.run(["/usr/bin/git", "-C", str(kit.REPO), *arguments, "--", "scripts/acceptance"], check=False)
        return {line.strip() for line in result.stdout.splitlines() if line.strip()} if result.returncode == 0 else None
    deleted = names("log", "develop", "--diff-filter=D", "--name-only", "--format=")
    present = names("ls-tree", "-r", "--name-only", "develop")
    if deleted is None or present is None:
        return []
    return [path for path in files if f"scripts/acceptance/{path.name}" in deleted - present]


def load_rows() -> None:
    """Imports every rows file, after checking each keeps the rule on signals (`rowcheck`): a file that breaks it is
    refused before any of its code runs."""
    files = sorted(HERE.glob("rows_*.py"))
    stale = stale_files(files)
    if stale:
        raise kit.SetupError(f"{', '.join(path.name for path in stale)}: develop deleted "
                             f"{'this file' if len(stale) == 1 else 'these files'}, so {'it is' if len(stale) == 1 else 'each is'} {kit.STALE_HINT}")
    broken = [line for path in files for line in rowcheck.check_file(path)]
    if broken:
        raise kit.SetupError("rows files that signal processes themselves (scripts/acceptance/rowcheck.py):\n  "
                             + "\n  ".join(broken))
    for module in files:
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


def in_app_calls(spec: kit.RowSpec) -> int:
    """How many in-app steps the row's code asks for (`App.in_app_menu`, `App.in_app_menu_items`), counted in its
    source; a loop may run one more than once."""
    try:
        source = inspect.getsource(spec.body)
    except (OSError, TypeError):
        return 0
    return len(re.findall(r"\.in_app_menu(?:_items)?\(", source))


def run_row(instance: kit.Instance, spec: kit.RowSpec, bundles: Dict[str, Path], keep: bool, hidden: bool,
            driver: str = backends.AUTO, compare: bool = False) -> str:
    identity = kit.NOTIFYING if spec.notifications else kit.parallel_identity(instance)
    print(f"{spec.id}  {spec.title}", flush=True)
    locked = kit.screen_locked()
    backend = backends.OUTSIDE if compare else backends.choose(driver, locked)
    if locked and spec.pixels:
        print(f"SKIP {spec.id}: needs pixels on a lit screen, and the screen is locked", flush=True)
        return "skipped: needs an unlocked screen"
    if locked and spec.unlocked and backend == backends.OUTSIDE:
        print(f"SKIP {spec.id}: needs an unlocked screen for the outside driver, and the screen is locked", flush=True)
        return "skipped: needs an unlocked screen"
    if backend == backends.IN_APP and spec.notifications:
        print(f"SKIP {spec.id}: a notification row reads Notification Center's banners and the Dock from outside the "
              f"app, which the in-app driver cannot reach, and the in-app driver was chosen "
              f"({'the screen is locked' if locked else 'asked for'})", flush=True)
        return "skipped: the in-app driver cannot reach Notification Center"
    BACKEND_OF[spec.id] = backend
    print(f"  {backends.describe(backend, locked, backends.OUTSIDE if compare else driver)}", flush=True)
    if locked and spec.unlocked:
        print(f"  {spec.id} is marked as needing an unlocked screen; it runs because the in-app driver reaches the "
              f"windows while locked (a row that needs pixels fails here and should say pixels=True)", flush=True)
    comparison = backends.Comparison() if compare else None
    if spec.notifications:
        print(f"  !! {spec.id} runs on the notification test identity {kit.NOTIFYING} ({kit.NOTIFY_BUNDLE}): real "
              f"notifications will show on this Mac's screen; its data root is {instance.folder / spec.id} and its agent "
              f"the launchd job {instance.label}, never a login item", flush=True)
    channel_before = kit.channel_state()
    watched_items = [f"{identity}.agent" for identity in (kit.NOTIFYING,) + kit.OWNER_IDENTITIES]
    items_before = {label: kit.job(label) for label in watched_items}
    t = None
    started = time.monotonic()
    passed = False
    blind = False
    refused = ""
    skipped = ""
    try:
        t = kit.Row(instance, spec.id, identity, bundles, hidden=hidden, frames=spec.frames, driver=backend,
                    comparison=comparison)
        if spec.notifications:
            t.require_notification_permission()
        spec.body(t)
        passed = True
    except kit.Skip as reason:
        skipped = str(reason)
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
        if t and not passed and backend == backends.OUTSIDE and (t.blind or (t.apps and kit.windows_unreachable())):
            blind = True
        if t and t.driver_check:
            t.note(t.driver_check.summary())
            for line in t.driver_check.differences:
                t.note(line)
        if t:
            try:
                t.clean(keep)
            except Exception as error:  # noqa: BLE001
                t.note(f"clean-up failed: {error}")
                passed = blind = skipped = False
            for line in ([] if blind or refused or skipped else t.evidence):
                print(f"  - {line}")
    if kit.channel_state() != channel_before:
        print(f"  !! a channel data folder ({', '.join(str(r) for r in kit.CHANNEL_ROOTS)}) changed during {spec.id}; "
              f"this runner's launches never use them, so check other processes", flush=True)
    for label in watched_items:
        if items_before[label] is None and kit.job(label) is not None:
            kit.bootout(label)
            print(f"  !! a login item {label} appeared during {spec.id}; booted it out", flush=True)
            passed = blind = skipped = False
    if skipped:
        print(f"SKIP {spec.id}: {skipped}", flush=True)
        return f"skipped: {skipped}"
    if blind:
        print(f"SKIP {spec.id}: {kit.LOCKED_SKIP[len('skipped: '):]}", flush=True)
        return kit.LOCKED_SKIP
    if refused and not passed:
        print(f"SKIP {spec.id}: {kit.REFUSED_SKIP[len('skipped: '):]} ({refused[:160]})", flush=True)
        return kit.REFUSED_SKIP
    verdict = "PASS" if passed else "FAIL"
    conditions = ", ".join(c for c in ("screen locked" if locked or kit.screen_locked() else "screen unlocked",
                                       "windows hidden" if hidden else "", f"{spec.frames} frames") if c)
    steps = t.in_app_steps if t else []
    if steps:
        conditions += f", {len(steps)} step{'s' if len(steps) != 1 else ''} done in-app: " + "; ".join(steps)
    print(f"{verdict} {spec.id} ({time.monotonic() - started:.1f} s, {conditions}, {backend} driver)"
          + (f", kept in {instance.folder / spec.id}" if keep else "")
          + ("; not the record: run on the in-app driver" if backend == backends.IN_APP else ""), flush=True)
    if comparison is not None:
        lines = comparison.report()
        COMPARE.mkdir(parents=True, exist_ok=True)
        (COMPARE / f"{spec.id}.txt").write_text("\n".join(lines) + "\n")
        print(f"  backends compared: {lines[0]}; written to {COMPARE / (spec.id + '.txt')}", flush=True)
        for line in lines[1:]:
            print(f"    - {line}", flush=True)
    return "pass" if passed else "fail"


def request_permission(args: argparse.Namespace) -> int:
    """The owner's one grant: reads the notification test identity's permission, asks for it only while it is not
    given (macOS shows its prompt), and prints it. Returns 0 when it is given."""
    instance = kit.Instance(args.instance)
    try:
        instance.acquire()
        kit.build_driver()
        bundles = kit.build_bundles(args.no_build, instance, args.configuration, notifying=True)
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
        instance.release(keep=False)
        return 2
    given = False
    try:
        with kit.NotificationLock():
            t = None
            try:
                t = kit.Row(instance, "PERMISSION", kit.NOTIFYING, bundles, hidden=True)
                permission = t.notification_permission()
                given = kit.permission_given(permission)
                if not given:
                    print(f"{kit.NOTIFYING} ({kit.NOTIFY_BUNDLE}): status {permission.get('status', '?')}, alerts "
                          f"{permission.get('alerts', '?')}. Asking now: macOS shows its prompt for "
                          f"“{kit.NOTIFY_NAME}”; choose Allow (waits up to {kit.PERMISSION_ANSWER_SECONDS // 60} "
                          f"minutes)", flush=True)
                    permission = t.request_notification_permission()
                    given = kit.permission_given(permission)
                print(f"{kit.NOTIFYING}: status {permission.get('status', '?')}, alerts "
                      f"{permission.get('alerts', '?')}, alert style {permission.get('alertStyle', '?')}: "
                      + ("notification rows can run" if given else "notification rows are skipped"), flush=True)
            except (kit.Fail, kit.SetupError) as error:
                print(f"the permission could not be read or asked for: {error}", file=sys.stderr)
            finally:
                if t is not None:
                    t.clean(False)
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
    finally:
        instance.release(False)
    return 0 if given else 1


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
    parser.add_argument("--driver", choices=backends.CHOICES, default=backends.AUTO)
    parser.add_argument("--compare", action="store_true")
    parser.add_argument("--when-unlocked", action="store_true")
    parser.add_argument("--configuration", choices=kit.CONFIGURATIONS, default="debug")
    parser.add_argument("--server", choices=kit.HOMESERVERS, default="tuwunel")
    parser.add_argument("--request-notification-permission", action="store_true")
    args = parser.parse_args(argv)

    try:
        load_rows()
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
        return 2
    if args.list:
        for row_id in sorted(kit.ROWS, key=order):
            spec = kit.ROWS[row_id]
            flags = (("[notifications] " if spec.notifications else "") + ("[needs an unlocked screen] " if spec.unlocked else "")
                     + ("[display frames] " if spec.frames == "display" else "") + ("[needs pixels] " if spec.pixels else "")
                     + (f"[in-app steps: {in_app_calls(spec)}] " if in_app_calls(spec) else ""))
            print(f"{row_id:5} {flags}{spec.title}")
        return 0
    if args.request_notification_permission:
        return request_permission(args)
    selected = [r.upper() for r in args.only] or sorted(kit.ROWS, key=order)
    unknown = [r for r in selected if r not in kit.ROWS]
    if unknown:
        print(f"not automated yet: {', '.join(unknown)} (scripts/acceptance.sh --list)", file=sys.stderr)
        return 2

    instance = kit.Instance(args.instance)
    instance.homeserver = args.server
    try:
        instance.acquire()
        print(f"instance {instance.number}: {instance.folder}, ports {instance.port_base}+, agent job {instance.label}, "
              f"server {instance.homeserver}", flush=True)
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
    if args.when_unlocked and kit.screen_locked():
        print("waiting for the screen to be unlocked", flush=True)
        while kit.screen_locked():
            time.sleep(30)
        print(f"the screen is unlocked ({kit.stamp()}); running", flush=True)
    if args.compare and kit.screen_locked():
        print("--compare needs a lit screen: the outside backend reaches no window while the screen is locked "
              "(add --when-unlocked to wait for it)", file=sys.stderr)
        instance.release(keep=False)
        return 2
    results: Dict[str, str] = {}
    try:
        for row_id in selected:
            spec = kit.ROWS[row_id]
            for attempt in (1, 2):
                if spec.notifications:
                    with kit.NotificationLock():
                        results[row_id] = run_row(instance, spec, bundles, args.keep, args.hidden, args.driver,
                                                  args.compare)
                else:
                    results[row_id] = run_row(instance, spec, bundles, args.keep, args.hidden, args.driver,
                                                  args.compare)
                if results[row_id] != kit.REFUSED_SKIP or attempt == 2:
                    break
                wait_for_load()
                print(f"  retrying {row_id} once", flush=True)
    except KeyboardInterrupt:
        print("interrupted; cleaning up", file=sys.stderr)
    finally:
        instance.release(args.keep)
    if args.record and results and args.server != "tuwunel":
        print(f"not recorded, run on {args.server}: records are reserved for the tuwunel outside driver", flush=True)
    elif args.record and results:
        inside = [r for r in results if BACKEND_OF.get(r) == backends.IN_APP]
        if inside:
            print(f"not recorded, run on the in-app driver: {' '.join(inside)}", flush=True)
        outside = {r: v for r, v in results.items() if r not in inside}
        if outside:
            record(outside)
    failed = [r for r, v in results.items() if v == "fail"]
    skipped = [r for r, v in results.items() if v.startswith("skipped")]
    passed = len(results) - len(failed) - len(skipped)
    print(f"{passed} passed, {len(failed)} failed" + (f": {' '.join(failed)}" if failed else "")
          + (f", {len(skipped)} skipped while locked: {' '.join(skipped)}" if skipped else ""))
    return 1 if failed or len(results) < len(selected) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
