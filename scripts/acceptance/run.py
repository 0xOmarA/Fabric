"""The acceptance runner: runs the registered checks against the real bundle built from this folder.

Usage: scripts/acceptance.sh [--only ROW...] [--instance N] [--no-build] [--keep] [--hidden] [--when-locked]
                             [--driver auto|outside|in-app] [--compare] [--when-unlocked]
                             [--configuration debug|release] [--record] [--list]
                             [--server tuwunel|synapse]
       scripts/acceptance.sh --prepare-notification-identity [--no-build] [--configuration debug|release]
       scripts/acceptance.sh --request-notification-permission | --check-notification-permission

  --only ROW...   the rows to run (default: every automated row)
  --configuration debug|release
                  the SwiftPM configuration of the test copy (default debug); release is the optimised build the
                  owner's app is made with, still a --suite gui copy, in its own folders beside the debug one's
  --instance N    the instance number, 1 to 3054 (default 1, and 3054 for the permission commands); runs with
                  different numbers never meet, and each number's windows have their own place on the built-in display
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
  --may-come-forward
                  let a row bring its copy to the front (the frontmost application, its window key), and then only
                  after 600 s without input at the Mac. Without it no row does: a step that needs the front reads
                  "NOT RUN: the copy may not come forward on this Mac" and counts as not run. Only the lead passes it,
                  when the owner said the Mac is free: a copy in front takes the person's menu bar and keystrokes
  --list          list all rows, including manual fixtures that require --only, and exit
  --server S      the homeserver every row's `t.server()` starts: "tuwunel" (the default) or "synapse" (Synapse from
                  .tools/synapse, scripts/install-synapse.sh, on the instance's ports, cloned from the machine's
                  template). A run on Synapse is never recorded: records are reserved for the tuwunel outside driver

  --plant-crash POINT
                  every launch of the run's app gets FABRIC_CRASH_POINTS=POINT=trap, so a debug copy dies of
                  the trap instruction, as of a Swift runtime trap, when it first reaches the crash point POINT: the proof
                  that a crashed copy shows no Problem Reporter window and that its row fails with "the app crashed"
                  and the crash's top frames. shared.uiState.afterCommit is reached by the app alone, as it opens its
                  window state at launch; a sync point such as sync.afterParse is reached by whichever process owns the
                  account. A run with it is never recorded

  --search-engine ENGINE
                  every launch of the run's app gets FABRIC_SUITE_SEARCH_ENGINE=ENGINE (blind-index or search-file;
                  without it, ACCEPTANCE_SEARCH_ENGINE, else the copy's shipped choice, search-file). With the search
                  file selected, the app and its agent job use it once the move ends. A name
                  no engine has refuses the run. A rows file never sets it (rowcheck), so every row of a run proves the
                  engine the run names

  --prepare-notification-identity
                  build the app (unless --no-build) and install it as the notification test identity's one bundle
                  (app.fabric.mac.notifytest, "Fabric Notify Test", in .tools/notify-identity/), under the
                  notification turn. Launches nothing and asks nothing: run it before the owner's step below
  --request-notification-permission
                  for the owner, at the Mac, once, after --prepare-notification-identity: read the test identity's
                  notification permission and, only while macOS has had no answer, ask for it. macOS shows its
                  request as a notification at the top right of the screen, and the owner clicks Allow; the command
                  waits up to 30 minutes and says what to do in every case (a refused permission is switched on in
                  System Settings > Notifications, since macOS never asks twice). Builds nothing and runs no row.
                  Every notification row reads the permission first and is skipped while it is not given. Nothing
                  else in the runner can show that request
  --check-notification-permission
                  read the test identity's notification permission and say whether the notification rows can run;
                  asks nothing

Exit status: 0 every row passed, 1 a row failed, 2 the runner could not set up. With
--request-notification-permission or --check-notification-permission: 0 the permission is given, 1 it is not, 2 it
could not be read (or the test identity is not prepared).
"""

from __future__ import annotations

import argparse
import os
import importlib
import inspect
import json
import re
import sys
import time
import traceback
from datetime import date
from pathlib import Path
from typing import Any, Callable, Dict, List, Mapping, Optional

import backends
import kit
import expected
import rowcheck

HERE = Path(__file__).resolve().parent
COMPARE = kit.WORK / "compare"
# The backend each row of this run used, so only outside runs become the record.
BACKEND_OF: Dict[str, str] = {}
# Each row whose app or agent crashed, with the crash as the runner reports it (`kit.Crash.summary`).
CRASHED: Dict[str, str] = {}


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
        raise kit.SetupError("rows files that break a rule of scripts/acceptance/rowcheck.py:\n  "
                             + "\n  ".join(broken))
    for module in files:
        importlib.import_module(module.stem)


def order(row_id: str) -> tuple:
    match = re.match(r"([A-Z]+)(\d+)", row_id)
    return (match.group(1), int(match.group(2))) if match else (row_id, 0)


def selected_rows(only: List[str]) -> List[str]:
    if only:
        return [row.upper() for row in only]
    return sorted((key for key, spec in kit.ROWS.items() if not spec.manual), key=order)


def record(results: Dict[str, str]) -> None:
    """Write the outside driver's results beside the other local run artifacts."""
    import json
    import tempfile
    folder = kit.REPO / ".build" / "acceptance" / "records"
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


# The runner's environment variable that names the run's search engine when `--search-engine` does not.
SEARCH_ENGINE_ENVIRONMENT = "ACCEPTANCE_SEARCH_ENGINE"


def search_engine(flag: Optional[str], environment: Mapping[str, str]) -> Optional[str]:
    """The search engine a run gives every launch: `--search-engine`, else `ACCEPTANCE_SEARCH_ENGINE`, else None (the
    copy's shipped choice). Raises ValueError, with the message to print, for a name no engine has, so a typo never runs
    the rows on the shipped engine while the run says otherwise."""
    value = flag if flag is not None else environment.get(SEARCH_ENGINE_ENVIRONMENT)
    if value is None or value == "":
        return None
    if value not in kit.SEARCH_ENGINES:
        source = "--search-engine" if flag is not None else SEARCH_ENGINE_ENVIRONMENT
        raise ValueError(f"{source} takes {' or '.join(kit.SEARCH_ENGINES)}, not {value!r}")
    return value


NOT_APPLICABLE = "not applicable: "


def not_applicable(spec: kit.RowSpec, configuration: str) -> str:
    """Why `spec` does not apply to a copy built in `configuration`, or "" when it does: a row that needs a debug-only
    facility (`row(debug_only=...)`) has nothing to run against in a release-configuration copy."""
    if configuration == "release" and spec.debug_only:
        return f"it needs {spec.debug_only}, and this copy is a release build"
    return ""


def run_row(instance: kit.Instance, spec: kit.RowSpec, bundles: Dict[str, Path], keep: bool, hidden: bool,
            driver: str = backends.AUTO, compare: bool = False, configuration: str = "debug") -> str:
    print(f"{spec.id}  {spec.title}", flush=True)
    reason = not_applicable(spec, configuration)
    if reason:
        print(f"N/A {spec.id}: {reason}; neither passed nor failed", flush=True)
        return NOT_APPLICABLE + reason
    identity = kit.NOTIFYING if spec.notifications else kit.parallel_identity(instance)
    locked = kit.screen_locked()
    backend = backends.OUTSIDE if compare else backends.choose(driver, locked)
    if locked and spec.pixels:
        print(f"SKIP {spec.id}: needs pixels on a lit screen, and the screen is locked", flush=True)
        return "skipped: needs an unlocked screen"
    if locked and spec.unlocked and backend == backends.OUTSIDE:
        print(f"SKIP {spec.id}: needs an unlocked screen for the outside driver, and the screen is locked", flush=True)
        return "skipped: needs an unlocked screen"
    if spec.measures and (backend == backends.IN_APP or compare):
        print(f"SKIP {spec.id}: it measures the app, and the {'comparison' if compare else 'in-app driver'} would set the "
              f"app's AXEnhancedUserInterface, as VoiceOver does, which changes what it measures"
              f"{' (the screen is locked)' if locked and not compare else ''}", flush=True)
        return "skipped: a measurement never runs with the in-app driver"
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
    reporter_before = kit.problem_reporter_windows()
    t = None
    started = time.monotonic()
    passed = False
    blind = False
    refused = ""
    skipped = ""
    try:
        t = kit.Row(instance, spec.id, identity, bundles, hidden=hidden, frames=spec.frames, driver=backend,
                    comparison=comparison, measures=spec.measures)
        if spec.notifications:
            t.require_notification_permission()
        spec.body(t)
        passed = True
    except kit.Skip as reason:
        skipped = str(reason)
    except kit.WindowsUnreachable:
        blind = True
    except kit.AutofillUp as up:
        # Nothing in the list was pressed or closed; the row ends here and its clean-up ends the copy as usual.
        message = f"FAILED: {up}"
        t.note(message) if t else print("  " + message)
        print(f"  !! {up}", flush=True)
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
        # A crash of the row's app or agent is the row's failure, whatever the row saw after it (no windows, a
        # timeout): read before the clean-up removes the data root that holds the crash file.
        crashes = t.crashes(passed) if t else []
        if crashes:
            passed = blind = False
            skipped = refused = ""
            t.evidence[:0] = [f"FAILED: {crash.summary()}" for crash in crashes]
            CRASHED[spec.id] = crashes[0].summary()
            appeared = kit.new_problem_reporter_windows(reporter_before, kit.PROBLEM_REPORTER_WAIT)
            t.evidence[len(crashes):len(crashes)] = [
                f"!! {len(appeared)} {kit.PROBLEM_REPORTER} window(s) appeared after the crash: "
                + "; ".join(f"pid {w.get('pid')} {w.get('titles')}" for w in appeared) if appeared
                else f"no {kit.PROBLEM_REPORTER} window appeared within {kit.PROBLEM_REPORTER_WAIT:g} s of the crash "
                     f"({len(reporter_before)} were on screen before the row, none new)"]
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
          + (f": {CRASHED[spec.id]}" if spec.id in CRASHED else "")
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


NAME = f"“{kit.NOTIFY_NAME}”"
# What the owner's command says, by outcome (`kit.permission_step`).
ALLOWED = (f"Allowed: {NAME} may send notifications. The notification checks can run now; nothing more is needed "
           f"from you.")
TO_SETTINGS = (f"{NAME} is not allowed to send notifications, and macOS will not ask again. To allow it: System "
               f"Settings > Notifications > {kit.NOTIFY_NAME} > switch on Allow notifications, with the Banners style. "
               f"Then run this command again; it only reads the setting and asks nothing.")
ASKING = (f"Asking macOS whether {NAME} may send notifications. Within a few seconds a notification titled "
          f"“{NAME} Notifications” appears at the top right of the screen. Click Allow (if it shows Options, click "
          f"Options, then Allow). Keep this window open until you have clicked; it waits up to "
          f"{kit.PERMISSION_ANSWER_SECONDS // 60} minutes.")
NOT_PREPARED = (f"{NAME} is not installed yet, or its copy is older than this check: run scripts/acceptance.sh "
                f"--prepare-notification-identity first (it builds and installs it, and asks nothing). Nothing was "
                f"asked.")
HIDDEN = (f"macOS has not shown the request as a banner (a Focus may be holding it). Click the date and time at the "
          f"right of the menu bar to open Notification Center, find {NAME} and click Allow there.")


class PromptWatch:
    """While the owner's command waits for his answer: says once whether the request is on screen as a banner (read
    through Notification Center's Accessibility tree, only when this shell may use Accessibility; nothing is pressed),
    and every five minutes that it is still waiting."""

    def __init__(self, readable: bool, show: Callable[[str], None] = print) -> None:
        self.readable = readable
        self.show = show
        self.seen = False
        self.hinted = not readable
        self.next_look = 2.0
        self.next_reminder = 300.0

    def __call__(self, waited: float) -> None:
        if not self.seen and not self.hinted and waited >= self.next_look:
            self.next_look = waited + 2
            if self.on_screen():
                self.seen = True
                self.show("The request is on screen at the top right.")
            elif waited >= 15:
                self.hinted = True
                self.show(HIDDEN)
        if waited >= self.next_reminder:
            self.next_reminder += 300
            self.show(f"Still waiting for your answer ({waited / 60:.0f} minutes so far).")

    def on_screen(self) -> bool:
        listed = kit.run([str(kit.AXDRIVE), "banners"], check=False).stdout.splitlines()
        banners = [json.loads(line) for line in listed if line.startswith("{")]
        return any(kit.NOTIFY_NAME in text for banner in banners for text in banner.get("texts", []))


def prepare_identity(args: argparse.Namespace) -> int:
    """Builds the driver and the shared app (unless --no-build) and installs the test identity's fixed bundle; launches
    nothing and asks nothing, so the owner's command afterwards only reads and asks."""
    started = time.monotonic()
    try:
        kit.build_driver()
        bundle = kit.prepare_notify_identity(args.no_build, args.configuration)
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
        return 2
    print(f"{NAME} ({kit.NOTIFYING}) is ready at {bundle}, build {kit.plist_value(bundle, 'FabricBuildID')}, after "
          f"{time.monotonic() - started:.0f} s. Nothing was launched or asked. The owner's step now only asks: "
          f"scripts/acceptance.sh --request-notification-permission", flush=True)
    return 0


def permission_command(args: argparse.Namespace, ask: bool) -> int:
    """`--request-notification-permission` (`ask`): reads the test identity's permission and asks for it only while
    macOS has had no answer, then says what to do next; `--check-notification-permission`: reads it and asks nothing.
    Neither builds anything. Returns 0 when the permission is given, 1 when it is not, 2 when it could not be read."""
    if not kit.NOTIFY_BUNDLE.exists() or not kit.supports_permission_self_tests(kit.NOTIFY_BUNDLE):
        print(NOT_PREPARED, flush=True)
        return 2
    instance = kit.Instance(args.instance or kit.PERMISSION_INSTANCE)
    step = "unknown"
    try:
        if not kit.driver_fresh():
            print("Compiling the runner's driver first (about a minute).", flush=True)
        instance.acquire()
        kit.build_driver()
        with kit.NotificationLock():
            t = None
            try:
                t = kit.Row(instance, "PERMISSION", kit.NOTIFYING, {kit.NOTIFYING: kit.NOTIFY_BUNDLE}, hidden=True)
                permission = t.notification_permission()
                step = kit.permission_step(permission)
                if step == "ask" and ask:
                    print(ASKING, flush=True)
                    try:
                        permission = t.request_notification_permission(waiting=PromptWatch(accessibility()))
                    except kit.Fail as failure:
                        print(f"No answer arrived ({failure}).", flush=True)
                        permission = t.notification_permission()
                    step = kit.permission_step(permission)
                report(step, permission, ask)
            except KeyboardInterrupt:
                print("Stopped before an answer. If macOS still shows the request, click Allow and run this again.",
                      flush=True)
            except (kit.Fail, kit.SetupError) as error:
                print(f"The permission could not be read: {error}. Nothing was changed.", file=sys.stderr)
            finally:
                if t is not None:
                    try:
                        t.clean(False)
                    except (kit.Fail, kit.SetupError, kit.SignalRefused) as error:
                        print(f"Clean-up after the check: {error}", file=sys.stderr)
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
    finally:
        instance.release(False)
    return {"given": 0, "unknown": 2}.get(step, 1)


def accessibility() -> bool:
    """Whether this shell may read other processes' windows through Accessibility (never prompts)."""
    return kit.run([str(kit.AXDRIVE), "trusted"], check=False).stdout.strip() == "yes"


def report(step: str, permission: Dict[str, Any], asked: bool) -> None:
    """The one line the permission commands end with."""
    state = (f"(status {permission.get('status', '?')}, alerts {permission.get('alerts', '?')}, alert style "
             f"{permission.get('alertStyle', '?')})")
    if step == "given":
        print(f"{ALLOWED} {state}", flush=True)
    elif step == "settings":
        print(f"{TO_SETTINGS} {state}", flush=True)
    elif step == "ask":
        print(f"{NAME} has not been asked yet {state}. The owner's step asks: scripts/acceptance.sh "
              f"--request-notification-permission" if not asked else
              f"No answer yet {state}. If the request is still in Notification Center, click Allow there and run "
              f"this again.", flush=True)
    else:
        print(f"The permission could not be read {state}. Nothing was changed.", flush=True)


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
    parser.add_argument("--instance", type=int, default=None)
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
    parser.add_argument("--plant-crash", default=None)
    parser.add_argument("--search-engine", default=None)
    parser.add_argument("--request-notification-permission", action="store_true")
    parser.add_argument("--check-notification-permission", action="store_true")
    parser.add_argument("--prepare-notification-identity", action="store_true")
    parser.add_argument("--may-come-forward", action="store_true")
    args = parser.parse_args(argv)
    # SIGTERM and SIGHUP clean up as Ctrl-C does.
    kit.install_stop_signals()
    if args.may_come_forward:
        kit.MAY_COME_FORWARD = True
        print(f"--may-come-forward: a row may bring its copy to the front, only after {kit.forward_idle():.0f} s without "
              f"input at the Mac ({'the owner is away: ' if kit.OWNER_AWAY.exists() else 'no '}marker {kit.OWNER_AWAY})",
              flush=True)

    if args.plant_crash is not None:
        if not re.fullmatch(r"[A-Za-z0-9_.]+(\([0-9*]+\))?", args.plant_crash):
            print(f"--plant-crash takes a crash point's name, such as shared.uiState.afterCommit, not {args.plant_crash!r}",
                  file=sys.stderr)
            return 64
        kit.PLANTED_CRASH = args.plant_crash

    try:
        kit.SEARCH_ENGINE = search_engine(args.search_engine, os.environ)
    except ValueError as error:
        print(str(error), file=sys.stderr)
        return 64
    if kit.SEARCH_ENGINE:
        print(f"search engine: {kit.SEARCH_ENGINE} for every launch ({kit.SEARCH_ENGINE_VARIABLE})", flush=True)

    try:
        load_rows()
    except kit.SetupError as error:
        print(f"setup failed: {error}", file=sys.stderr)
        return 2
    if args.list:
        for row_id in sorted(kit.ROWS, key=order):
            spec = kit.ROWS[row_id]
            calls = in_app_calls(spec)
            flags = (("[notifications] " if spec.notifications else "") + ("[needs an unlocked screen] " if spec.unlocked else "")
                     + ("[display frames] " if spec.frames == "display" else "") + ("[needs pixels] " if spec.pixels else "")
                     + (f"[in-app steps: {calls}] " if calls else "")
                     + ("[manual, --only] " if spec.manual else "")
                     + ("[debug builds only] " if spec.debug_only else ""))
            print(f"{row_id:5} {flags}{spec.title}")
        return 0
    if args.prepare_notification_identity:
        return prepare_identity(args)
    if args.request_notification_permission or args.check_notification_permission:
        return permission_command(args, ask=args.request_notification_permission)
    selected = selected_rows(args.only)
    unknown = [r for r in selected if r not in kit.ROWS]
    if unknown:
        print(f"not automated yet: {', '.join(unknown)} (scripts/acceptance.sh --list)", file=sys.stderr)
        return 2

    instance = kit.Instance(args.instance or 1)
    instance.homeserver = args.server
    try:
        instance.acquire()
        print(f"instance {instance.number}: {instance.folder}, ports {instance.port_base}+, agent job {instance.label}, "
              f"server {instance.homeserver}", flush=True)
        kit.build_driver()
        if args.driver != backends.IN_APP or args.compare:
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
                                                  args.compare, args.configuration)
                else:
                    results[row_id] = run_row(instance, spec, bundles, args.keep, args.hidden, args.driver,
                                                  args.compare, args.configuration)
                if results[row_id] != kit.REFUSED_SKIP or attempt == 2:
                    break
                wait_for_load()
                print(f"  retrying {row_id} once", flush=True)
    except KeyboardInterrupt:
        print("interrupted; cleaning up", file=sys.stderr)
    finally:
        instance.release(args.keep)
    if args.record and results and args.plant_crash:
        print("not recorded, run with a planted crash", flush=True)
    elif args.record and results and args.server != "tuwunel":
        print(f"not recorded, run on {args.server}: records are reserved for the tuwunel outside driver", flush=True)
    elif args.record and results:
        inside = [r for r in results if BACKEND_OF.get(r) == backends.IN_APP]
        if inside:
            print(f"not recorded, run on the in-app driver: {' '.join(inside)}", flush=True)
        outside = {r: v for r, v in results.items() if r not in inside}
        if outside:
            record(outside)
    print(summary(results))
    # Only the surprises: every row whose result differs from what expected.txt says it reads today.
    unexpected = expected.surprises(results)
    print(f"{len(unexpected)} surprise(s) against {expected.FILE.name}" + (":" if unexpected else ""), flush=True)
    for line in unexpected:
        print(f"  SURPRISE {line}", flush=True)
    failed = [r for r, v in results.items() if v == "fail"]
    return 1 if failed or len(results) < len(selected) else 0


def summary(results: Dict[str, str]) -> str:
    """The run's last line: passed, failed, skipped and not applicable, each counted apart."""
    failed = [r for r, v in results.items() if v == "fail"]
    skipped = [r for r, v in results.items() if v.startswith("skipped")]
    inapplicable = [r for r, v in results.items() if v.startswith(NOT_APPLICABLE)]
    passed = [r for r, v in results.items() if v == "pass"]
    crashed = [r for r in results if r in CRASHED]
    return (f"{len(passed)} passed, {len(failed)} failed" + (f": {' '.join(failed)}" if failed else "")
            + (f", {len(crashed)} crashed: {' '.join(crashed)}" if crashed else "")
            + (f", {len(skipped)} skipped while locked: {' '.join(skipped)}" if skipped else "")
            + (f", {len(inapplicable)} not applicable to this build: {' '.join(inapplicable)}" if inapplicable else ""))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
