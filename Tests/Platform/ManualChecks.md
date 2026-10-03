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
macOS keys the Accessibility grant to its designated requirement (identifier
plus certificate, no cdhash), so it is given once and survives every rebuild:

1. Run `scripts/bundle-test-driver.sh` (or `scripts/test.sh platform --opt-in`,
   which builds it and stops with this instruction when the grant is missing).
2. Open System Settings > Privacy & Security > Accessibility, click +, choose
   `build/Fabric Test Driver.app` in the repository and switch "Fabric Test
   Driver" on. (`open "build/Fabric Test Driver.app" --args
   --request-accessibility` first makes macOS add the entry, switched off.)

Nothing else needs the owner: the scratch identifier's notification permission
is answered by the driver, and every setting the driver changes is journaled in
`build/Fabric Test Driver.journal.jsonl` and restored after each check and at
the start and end of every run.

## Running

```sh
scripts/test.sh platform --opt-in
```

The runner assembles the driver, starts it through LaunchServices (so it is its
own responsible process for the grant), restores anything an earlier run left
changed, runs the whole `platform` suite (PN-P1 to PN-P6, W0-11, W0-12, EI K12
and K13, the automated PN-M checks and the driver's own checks), restores the
settings, quits the driver and writes every recorded fact to
`<run>/platform-facts/summary.json` and `build/platform-facts-summary.json`.
The driver's channel is `<run>/driver/requests.jsonl` and
`<run>/driver/responses.jsonl` (one JSON object per line), a transcript of
every interface step of the run.
