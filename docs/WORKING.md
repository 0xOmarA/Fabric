# Fabric: how work runs here

Fabric is a native macOS Matrix client written in Swift. `docs/REQUIREMENTS.md` holds what the owner asked for and wins over every other document. `docs/ACCEPTANCE.md` is the definition of done: the list of things the real app must do, each with its current result.

This file is the only description of how work is done. Anything else that describes a process is history. If a comment, script or document mentions waves, W-numbers, CR numbers, runs, a queue, a merge train, admission, tiers or review rounds, do not follow it and do not add more of it.

## Build and test

Use `scripts/test.sh` for a suite, `scripts/test-targets.py` for selected targets and `scripts/lint.sh --changed` for changed files. Keep SwiftPM products under `.build/`. Run acceptance checks with `scripts/acceptance.sh` using an isolated test application and account.

## Adding a row

**Before anything else: never run a row on a runner older than develop c6efc7e74.** On 2026-11-13 the runner of one row sent SIGTERM to every process of the owner's login session: macOS refused to start the app, the driver reported its process id as -1, and the clean-up called `kill(-1, SIGTERM)`. The runner now refuses that in several places, and these rules keep it so:

- Start rows only through `scripts/acceptance.sh`. Never build the runner's `Row`, `Instance` or `App` objects by hand, never call its clean-up yourself, never copy an older `kit.py` or `axdrive.swift` over develop's.
- In a rows file, never call `os.kill`, `pkill` or `killall`, and never signal a process id you computed. End only processes you started, through the `Popen` object you hold.
- A runner test (`scripts/acceptance/test_*.py`) never touches a launchd job, a process or a file outside its own scratch folder, whatever its lock folder says: what it boots out, signals or removes is something the test itself made there. On 2026-11-17 the runner's sweep of leftover agent jobs read this Mac's real launchd list while `test_kit_guard` had moved the runner's lock folder to one of its own, where every instance looked free, and it booted out the agent job of a live run on instance 9 three times (A10 and D8 failed for it); the sweep now runs only on the runners' real folder (`kit.RUNNERS_SCRATCH`), and a test fails if it sweeps anywhere else.
- Merge develop before each batch of runs.

A row of `docs/ACCEPTANCE.md` is automated by one function in `scripts/acceptance/rows_<group>.py`:

```python
@row("B9", "Typing notices both ways")    # notifications=True: real notifications; unlocked=True: needs a lit screen
def b9(t):
    server = t.server(); alice, bob = server.register("alice"), server.register("bob")
    app = t.launch()                                # the real bundle, own data root, agent job of the instance
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, "Typing room")
    t.check(..., "what an independent side saw")    # server API, nio peer, unified log, lsof, launchd
```

- The window gets its frames from a timer of the suite bundle (`FABRIC_SUITE_FRAMES=timer`), so it updates hidden or covered by other test windows. Only a row that proves the real display path passes `frames="display"`; the runner then places and raises its window on the built-in display before each read. A row that drives the window passes `unlocked=True`: a locked session gives an outside process no windows through Accessibility.
- Run it: `scripts/acceptance.sh --only B9 --instance <n>`; take the instance number the lead gave you, so parallel runs never meet. `--no-build` reuses the last bundle; `--keep` keeps the folder for a failed row; `--list` lists rows.
- Start the app only with `t.launch()`, never `open` or a bundle of your own: it runs a `--suite gui` copy under the instance's own identifier, data folder, keychain file and launchd job, and refuses anything that could run as the real app (its login item, `~/Library/Application Support/Fabric Dev`, the real keychain); only `notifications=True` rows use the notification test identity `app.fabric.mac.notifytest` ("Fabric Notify Test", one fixed bundle in `.tools/notify-identity/`), one at a time, announced and cleaned up, and each is skipped in one line while that identity has no notification permission. The permission prompt comes only from `scripts/acceptance.sh --request-notification-permission`, which the owner runs once at the Mac after the lead has run `--prepare-notification-identity` (builds and installs that bundle, launches nothing); never run either yourself. `--check-notification-permission` reads the permission and asks nothing. No bundle or row is ever made under `app.fabric.mac` or `app.fabric.mac.dev`. Each row starts from clean settings: the runner deletes the user defaults of its copy's identity before the first launch (`kit.clear_defaults`), so nothing a row sets in the app reaches the next row.
- Drive the app only through `app.set/press/select/menu` (Accessibility by process id) and its real clicks, `app.click/right_click/drag` and `app.press(query, real_click=True)`. `app.tree()` prints what the window exposes.
- A real click is mouse-down and mouse-up, left or right, that the outside driver posts to the test copy's own process id, at a point of an element, with modifiers if the row asks; the app's own hit testing decides what it reaches, the real pointer does not move and the frontmost application does not change (`scripts/acceptance/click_probe.py` proves it). Never post a click to the session as a whole or to any other process, and never post a keystroke: typing goes through `app.set`. A test copy is never the active application, so AppKit drops a plain left click, a double click or a drag on a view that does not take the first click of an inactive window (a table row, text) as it drops a person's first click there: such a click shows nothing about the view, and a row must never pass on "nothing happened" after one. A button or any view that takes the first click (`acceptsFirstMouse`), a right click, a control-click and a command-click reach the view. Real clicks need the outside driver: on a locked screen the row is skipped.
- The driver has two backends with the same commands and output: outside (Accessibility, what VoiceOver gets; the only one a `--record` run writes) and in-app (the test copy walks its own accessibility tree over a socket in its data root). `--driver auto`, the default, uses the outside one on a lit screen and the in-app one while the screen is locked, so a row marked `unlocked=True` also runs locked; mark `pixels=True` only if it needs something a locked screen cannot give whichever driver runs it. Each row prints the backend it used.
- A pop-up or context menu never shows its items to the outside driver (a test copy is never frontmost): read and pick it with `app.in_app_menu_items(query, "Space menu")` and `app.in_app_menu(query, "Browse Conversations", "Space menu")`, the one allowed in-app step in a recorded run, named in the evidence and the result line. It reaches a menu the control carries (a view's menu, a pop-up button, a context menu). A menu the control builds when it is pressed (an action that pops a menu up, SwiftUI's `Menu`) is picked with `app.in_app_built_menu(query, item, "Add menu")`: the press is performed in the app, the menu it built is taken at AppKit's pop-up call before it shows and the item performed through it, also named in the evidence; that an outside client can open such a menu is checked once, by B32, which brings its copy to the front only where `notify.raise_app` allows it.
- Check the outcome from outside the app, put the evidence in `t.check`/`t.note`, and wait with `t.wait`, never a bare sleep.
- Files without a panel: `t.launch(extra_env=t.choose_files(photo, ...))` sets `FABRIC_SUITE_CHOOSE`. Every open request (Photos…, Files…, Choose Photo…, key import) answers the files of `t.folder / "choose"` sorted by name, and every save (key export, Export Logs) writes its suggested name there; call `t.choose_files` again to change the next answer.
- When the row passes, change its "how it is checked" cell to the command and run it once with `--record`.

## What the code must keep

These come from the owner's requirements.

- Swift only. No JavaScript or HTML interface.
- Dependencies are allowed, under the rules in `docs/DEPENDENCIES.md`: look first for an Apple system framework, then for a trusted, established package that passes every gate there. Where one gives equal function and guarantees, use it; do not rebuild it. Propose a new dependency in your report with the evidence for each gate, and add it only when your brief says so. Nothing made by Element goes into the app's code; Element servers such as Synapse may be used in tests.
- Type safety throughout: enums instead of flags and sentinel values, typed errors, no force unwraps.
- Logging goes through `os.Logger` under the app's subsystem. User content is private in logs; secrets and message text are never logged.
- Unsafe code lives only in the approved files that `docs/REQUIREMENTS.md` names.
- Tests check Fabric against software we did not write: tuwunel, matrix-nio, vodozemac, aiortc and the MCP Python SDK. No Element software, ever.
- No test waits on real time; time is an injected clock the test moves. No flaky test stays: find the cause, and if a test cannot be made deterministic, delete it and cover the behaviour another way.
- A unit test runs well under a second, any other test under ten seconds.
- Every design starts from the problem, not from how another Matrix client solved it. `docs/research/` is there to show what goes wrong, not what to copy.
