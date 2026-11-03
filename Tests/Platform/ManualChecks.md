# Platform checks: the one-time grant and the unattended run

There are no manual platform checks any more. PN-M1 to PN-M4 and PN-M6 to
PN-M8 (PN 0.3 W0-1 to W0-5, W0-8, W0-10; PN 4.2) are automated tests in this
folder, driven by the platform probe (`Sources/FabricPlatformProbe`, scratch
identifier `app.fabric.mac.platformtest`) and by `FabricTestDriver`
(`Sources/FabricTestDriver`), a test-only Accessibility driver that clicks
banners, presses Reply and Mark as Read, answers the notification permission
prompt, switches Login Items, notification settings and Do Not Disturb, and
reports Dock tiles, menu-bar ownership and app-switcher entries. PN-M5 (the
ring) stays with the ring presenter (W8.1, W10.1). The file keeps its name
because the manifest excludes it by that name.

## One-time step for the owner

The driver is `build/Fabric Test Driver.app` (bundle identifier
`app.fabric.mac.testdriver`), assembled by `scripts/bundle-test-driver.sh` and
signed with the Apple Development identity of `Packaging/Identity.plist`.
macOS keys the Accessibility and Screen Recording grants to its designated
requirement (identifier plus certificate, no cdhash), so each is given once and
survives every rebuild:

1. Run `scripts/bundle-test-driver.sh` (or `scripts/test.sh platform --opt-in`,
   which builds it and stops with this instruction when the grant is missing).
2. Run `open "build/Fabric Test Driver.app" --args --request-accessibility`,
   which makes macOS list the driver and open System Settings > Privacy &
   Security > Device Control and Data Access (macOS 27's Accessibility page);
   switch "Fabric Test Driver" on (click + and choose the app if it is not
   listed).
3. For the glass checks (DESIGN.md 2.9.11): run `open "build/Fabric Test
   Driver.app" --args --request-screen-recording` and switch Fabric Test Driver
   on in Privacy & Security > Screen & System Audio Recording; if macOS offers
   to quit and reopen the app, choose Later. The driver's status read confirms
   both grants, and a run stops with the exact step when one is missing or the
   screen is locked.

Nothing else needs the owner: the scratch identifier's notification permission
is answered by the driver, and every setting the driver changes (Do Not Disturb
included) is read and journaled before it is pressed, and restored after each
check (every check runs inside `SettingsGuard`, which also refuses to start a
check while an earlier change cannot be restored) and at the start and end of
every run. An entry whose target is gone (the scratch job's background item, an
application no longer listed under Notifications) is dropped and logged. An
entry that cannot be restored fails the check and the run, and the runner names
it; it stays journaled and every run tries it again first. To settle one by
hand, put the setting back in System Settings or Control Center and delete its
line from the journal. A run that finds the grant missing still names every
journaled setting as a failure beside the grant instruction.

## Machine-wide state and one run at a time

Focus, Login Items and notification settings belong to the Mac, not to a
checkout, so the platform suite keeps its state in
`~/Library/Application Support/Fabric Test Driver/`, never under `build/`
(which every worktree and clone has its own copy of, and `git clean` deletes):

- `settings-journal.jsonl`: the driver's journal of changed settings, so a run
  from any worktree or clone restores what a crashed run elsewhere left
  changed.
- `platform-run.lock`: a symbolic link to the pid of the runner that holds the
  platform run. `scripts/test.sh` takes it before it assembles the driver and
  releases it once the driver has quit, so a second platform run (another
  worktree, another clone, the same checkout twice) is refused, naming the live
  run, instead of undoing the first run's settings mid-check or replacing its
  driver. A lock whose runner is gone is taken over. Platform checks started
  outside the runner that holds the lock do not start.
- `platform-facts-PN-M8.json`: PN-M8's once-per-machine record (below).

## The two permanent changes

A notification permission, once decided, cannot be forgotten through any
interface macOS offers, so two decisions outlive every run; everything else is
restored.

1. The scratch identifier `app.fabric.mac.platformtest` ("Fabric Platform
   Test"): the first platform run on a Mac finds its permission undecided, and
   the driver answers the UI role's prompt with Allow, because every check that
   posts needs it. Its System Settings > Notifications entry stays from then
   on, authorised, and every later run finds it so (a run that finds it denied
   switches "Allow notifications" on through the journal, so it is switched off
   again afterwards).
2. PN-M8 (the headless role's request while the permission is undecided) uses
   one fixed scratch identifier of its own,
   `app.fabric.mac.platformtest.permission2` ("Fabric Platform Permission"),
   and runs only while
   `~/Library/Application Support/Fabric Test Driver/platform-facts-PN-M8.json`
   does not exist or names another identifier: it writes that record just
   before its first permission request and is skipped by every later run, from
   any worktree or clone, whose summary includes the record. PN-M8 finally asks
   the driver to remove that identifier's entry, recording whether macOS
   offered a way (it offers none). Deleting the record re-enables PN-M8, which
   then fails unless that entry is gone (its permission must be undecided
   again).

So at most two entries, one per scratch identifier, are added to System
Settings > Notifications from now on. PN-M8's first version, on
`app.fabric.mac.platformtest.permission`, left a third one on the first Mac,
decided `denied`: it waited for the headless role's request as if it had to
complete and stopped while the prompt was still unanswered.

## Running

```sh
scripts/test.sh platform --opt-in
```

The runner takes the machine-wide run lock, assembles the driver, starts it
through LaunchServices (so it is its own responsible process for the grant),
restores anything an earlier run left changed, runs the whole `platform` suite
(PN-P1 to PN-P6, W0-11, W0-12, EI K12 and K13, the automated PN-M checks and
the driver's own checks, which use a private driver of their own), restores the
settings (a setting that stays changed fails the run with a non-zero exit
status), quits the driver (killing it if it does not answer), releases the lock
and writes every recorded fact, with each check's pass, fail or skip and
whether the final restore was complete, to `<run>/platform-facts/summary.json`
and `build/platform-facts-summary.json`.
Each check writes its facts as it observes them, so a check that fails half-way
still leaves what it saw (marked `"_record": "incomplete"`).
The driver's channel is `<run>/driver/requests.jsonl` and
`<run>/driver/responses.jsonl` (one JSON object per line), a transcript of
every interface step of the run.
