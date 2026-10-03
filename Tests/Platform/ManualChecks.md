# Manual platform checks PN-M1 to PN-M8 (owner present)

These are the manual rows of PN 0.3 and the checklist of PN 4.2, owned by PLAN W0.7.
They run on the scratch bundle `app.fabric.mac.platformtest`, whose executable is
the platform probe playing both roles (`Sources/FabricPlatformProbe`). Every probe
process records what it saw as JSON files in `build/FabricPlatformTest.results/`
next to the bundle; the commands below send probe commands with the helper
`probe` defined in step 0 (`Tests/Platform/Tools/send-probe-command.swift`).

Record each answer as a PN fact (F-PN16 onward, PN 0.2) and in REQUIREMENTS
("Verified platform behaviour"), naming which branch of PN 0.3 is primary.

## 0. Setup

```sh
scripts/bundle.sh --suite platform        # prints build/FabricPlatformTest.app
APP=build/FabricPlatformTest.app
probe() { swift Tests/Platform/Tools/send-probe-command.swift "$@"; }   # probe <agent|app> <command> [argument]
open -n "$APP"                            # UI role (the window says "UI role, pid N")
```

Authorise notifications once for the scratch identifier (the only command that
can show the system prompt; answer Allow):

```sh
probe app requestAuthorization
```

Then register the agent:

```sh
probe app register                        # launchd starts the headless role
ls build/FabricPlatformTest.results       # a *-launched.json with "role":"agent"
```

Clean up after the session:

```sh
probe app unregister; probe app quit
open -n -W "$APP" --args --platform-probe=keychain-cleanup
rm -rf build/FabricPlatformTest.results
```

## Checks

| # | Steps | Record |
|---|-------|--------|
| PN-M1 (W0-1, W0-3 warm) | Both roles running. `probe agent post m1-agent` and `probe app post m1-app`. Click each banner; then use Reply and Mark as Read on new ones. | Which role's `*-notificationResponse.json` appears for click, reply and action. Whether the UI window comes to the front, and whether a second Dock tile, menu-bar switch or switcher entry appears while an activator runs (`*-activatorYielded.json`). |
| PN-M2 (W0-2, W0-3 cold) | `probe app quit`, so only the headless role runs. `probe agent post m2`. Click the banner. | Whether the headless role records the response (it then relays with `openFreshInstance`) or macOS launches the UI itself (a `launched` record of role `app` without a response record in the agent). Whether the UI opens in front. |
| PN-M3 (W0-4, W0-8) | Open System Settings, General, Login Items & Extensions, "Allow in the Background". Switch the item off, `probe app registrationStatus`, switch it on. Look at the Dock, the menu bar and Cmd-Tab while only the headless role runs; open the bundle from Finder and from the Dock. | The name and icon shown; the status reported when off (expected `requiresApproval`); that the headless role never shows a Dock icon, menu bar or switcher entry; that opening from Finder or the Dock starts the UI role (a new `launched` record of role `app`). |
| PN-M4 | Repeat the Reply of PN-M1 with both roles and with only the headless role. | That a reply response (`"kind":"textReply"`) is recorded in either routing. |
| PN-M5 | Deferred to the ring presenter (W8.1, W10.1): the probe posts no ring. | The ring re-alerts every 25 s without stacking; closing the ring banner stops the re-alerts. |
| PN-M6 | Turn on a Focus mode that silences Fabric Platform Test, then "Deliver Quietly"; post from each role. | Whether banners appear and whether `listDelivered` still lists the notifications. |
| PN-M7 (W0-10) | Turn off "Show in Notification Center" for Fabric Platform Test. Post, wait for the banner to disappear, `probe app listDelivered`. | Whether the delivered list empties after the banner disappears. |
| PN-M8 (W0-5) | Reset the permission to not determined (remove Fabric Platform Test from System Settings, Notifications), keep only the headless role running, `probe agent requestAuthorization` and `probe agent post m8`; then `probe app requestAuthorization` from a UI role. | Whether a prompt can appear from the headless role (expected: no; the record shows `notGranted`, possibly with code 1), and that the UI role's request shows it. |
