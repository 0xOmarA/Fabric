# Fabric architecture 10: process and notifications

Status: subsystem design, builds on `00-backbone.md` (binding). Owner: **PN**
(process-and-notifications). PN owns the targets `FabricPush`, `FabricNotify`,
`FabricRuntime`, `FabricPlatform`, `FabricAgentRole` (the library holding the
headless role of the one `Fabric` executable), the `Fabric` executable (its
role dispatch, backbone 1.4.1), `FabricHost`, `FabricPlatformProbe` and
`scripts/bundle.sh` (backbone 1.1, 10.1). Where this document needs the
backbone to change, it says so in section 6; everything else stays inside the
backbone's contracts.

Inputs: `docs/REQUIREMENTS.md`, including the owner's signing decision and the
"Verified platform behaviour (notification and signing probe)" section, which
override every earlier fact about bundles and signing; `docs/research/FAILURE-MODES.md` (Laws 1 to 24,
C1 to C106); the domain reports `notifications-missed-delayed-wrong` (N1 to
N20), `unread-counts-badges-receipts` (U1 to U13),
`e2ee-multi-process-and-store-integrity` (MP1 to MP14, numbered as in that
report), `voip-calls` (V1 to V11), `desktop-native-integration-ui-ux`
(DESKTOP-01 to DESKTOP-12); the Matrix v1.19 source in `.tools/matrix-spec`;
the v1 archive (facts and critic gaps only); experiments run for this document
in `.tools/experiments/pn/`, `.tools/experiments/agent-auth/` and
`.tools/experiments/devsign/`; the attack rounds in `attacks/` and
`attacks/round2/` and `attacks/round3/` (decisions in `attacks/RESOLUTION.md`,
`attacks/round2/RESOLUTION-notifications.md` and
`attacks/round3/RESOLUTION-notifications.md`).

Contents

0. Decisions and verified facts
1. Design
2. Failure-mode defenses
3. Spec coverage
4. Test strategy
5. Interfaces needed from other subsystems
6. Backbone issues and changes requested
Appendix. Superseded facts

---

## 0. Decisions and verified facts

### 0.1 The decisions in one table

| # | Decision | Why (section) |
|---|----------|---------------|
| PN-D1 | There is one bundle, one bundle identifier, one signature and one notification permission. The agent is the headless role of the app's own executable: the `SMAppService.agent` plist points `BundleProgram` at `Contents/MacOS/Fabric` with the one agent argument `LaunchRole.agentArgument` (the canonical role dispatch of backbone 1.4.1, which this document cites and does not restate), `RunAtLoad` and `KeepAlive = true`; it is always running while registered, also while the app runs. The two roles are two processes of the same executable, distinguished only by launch arguments; the headless role sets activation policy `.prohibited`. | A nested helper bundle can never obtain notification permission (F-PN11); the main executable launched by launchd shares the app's permission and Keychain access, also across rebuilds (F-PN12, F-PN13). An always-running agent removes every "start the background process in time" race (1.2). |
| PN-D2 | Registration is verified by liveness, never by `SMAppService.status`. The app re-registers (`unregister()` then `register()`) whenever the bundle's build ID or path differs from the last registration. | After a re-sign launchd refused to spawn the registered agent while `status` said `.enabled` (F-PN3, measured with ad-hoc signing); re-registering per build is correct whatever wave 0 finds under the stable identity (0.3 W0-7) (1.2.3). |
| PN-D3 | Sync and crypto ownership follow the backbone (kernel `flock` plus fencing generation). No record of how an owner left is kept: each response's events are classified live or catch-up from evidence the receiving process measures itself (its observation window and the events' clamped ages); the window of an owner's first response runs from the machine receipt the previous owner stored with the position (backbone 2.3, CR-W13-4), a measurement on the machine's one continuous clock, not a claim about how that owner left. | A persisted "handover" claim can go stale and disable flood limits (attacks R1-IC-03, R1-B4); measured evidence cannot (1.3.4). |
| PN-D4 | Notifications are a projection (`NotificationLedger`) committed in the same transaction that places their events, with a decision journal (candidates) and presented rows. An event becomes a candidate exactly once: when it is first placed in its room's order after the room's notification horizon, whichever writer places it (sync, gap fill, bootstrap chunk, pagination, island merge). | Laws 4, 5 and 7; C1. First placement cannot race: a slot is unique per event (DC 7.3), so no writer can "consume" an event's notification (attacks R1-IC-01, R1-B1) (1.7). |
| PN-D5 | The poster of an account is its owner. The owner's `PresentationReconciler` makes the operating system's delivered notifications equal to the account store's presented rows; there is no poster store, no poster lock, no transfer and no replacement handshake. | With one bundle identifier both roles see one delivered list and may remove any Fabric notification, and authorisation is shared, so every reason for a separate poster role disappeared; a poster in the power-safe account store also removes the cross-store cursor that a power cut could tear (round 2: R2-NOTIFICATIONS-10, R2-INTEGRITY-04) (1.8). |
| PN-D6 | Delivered reconciliation reads the OS's delivered list before the store; a row the OS no longer lists is recorded as dismissed and never re-presented, and the dismissal is reported to the ledger in the same transaction. Subjects that recur per room (summaries, quarantine alerts) carry a generation kept in a row that is never pruned, so a dismissal ends one episode, never the room's future notifications; candidates decided into a generation after its last add and before its dismissal was learned move to the next generation. | Attacks R1-IC-04, R1-IC-05, R1-B9; round 2: R2-NOTIFICATIONS-05, R2-INTEGRITY-06; round 3: R3-NOTIFICATIONS-03, R3-NOTIFICATIONS-08 (1.7.1, 1.7.5, 1.8.3). |
| PN-D7 | Push rules are evaluated locally by one pure evaluator with three-valued conditions; missing context is fetched, never defaulted to "no match". | C4, N11 (1.6). |
| PN-D8 | One function decides what counts toward unread; DC's unread projection and PN's ledger both call it. Counts are never taken from the server. | U4, C42 (1.11). |
| PN-D9 | Read receipts can only be built from typed evidence: `seen` (produced only by the attention gate in the app) or `userAction` (produced only by a notification action or an explicit UI command). The agent has no attention source. Attention is published as raw facts with instants and judged against the clock when used; input recency is the system-wide input idle time (no permission needed), read by the consumer at evaluation, with a longer threshold for focus suppression (5 minutes) than for receipts (120 s). | C5; attack R1-B2; round 2: R2-NOTIFICATIONS-06 (1.7.9, 1.11.3). |
| PN-D10 | Ringing is decided by the ledger after the room's whole delta is applied and decrypted; a live invite rings for its lifetime from receipt less a plausibility-bounded age; ring deadlines are persisted on the homeserver's clock; rings live in their own posting lane and always carry their own sound. | C106, V1 to V3; tuwunel's age carries federation skew (backbone F21, attacks R1-IC-08, R1-B5); round 2: R2-INTEGRITY-07 (1.9). |
| PN-D11 | "Notifications paused" is a typed `DeliveryHealth` per account and per agent, shown as a banner while the app runs and as one health notification while it is closed; quitting the app while background delivery is unavailable shows the reason first. A denied or lost notification permission is a health state of both roles. | C2, Law 15 (1.8.1, 1.10). |
| PN-D12 | No XPC. Data moves only through stores; processes wake each other with the backbone's payload-free signals. Both roles install the same notification response router, so a click or action is handled whichever process macOS delivers it to; the headless role opens the UI through one relay that always launches a fresh UI-role instance. | Durable data path only (C1); the click routing between two processes of one bundle is not yet verified, so the design works for both outcomes (0.3 W0-1, W0-2) (1.8.7). |
| PN-D13 | The headless role's code closure is small by construction: the agent role lives in the `FabricAgentRole` library, whose closure excludes every UI, media and WebRTC target (manifest check G3); the executable's `main` selects the role through the backbone's `LaunchRole.select` (1.4.1) before any UI type is touched (G8, L15), and a malformed role argument exits instead of falling back to the app role; a footprint audit of the bundled executable in the headless role bounds what dyld maps but never runs. | One binary must not mean one footprint (1.2.5). |
| PN-D14 | Catch-up presentation is decided per episode, not per transaction: catch-up candidates of a segmented response stay pending until its final segment, which ranks them across the whole response and grants individual slots and the one catch-up sound; gap-fill pages created by that response share the episode's budget and grant individual slots only to highlights. | Segments and gap-fill pages each had their own cap and sound (round 2: R2-NOTIFICATIONS-03, R2-INTEGRITY-07) (1.7.5). |

### 0.2 Platform requirements

| Reference | Requirement |
|---|---|
| F-PN8 | Ringing uses UserNotifications (1.9). |
| F-PN9 | Handover latency budgets assume the clamp; system tests set `client_sync_timeout_min = 0`. The agent syncs with `set_presence=offline` (1.3.6). |
| F-PN10 | Fabric's evaluator treats `related_event_match` as unknown (spec: never matches) and lower-cases with Swift `lowercased()` (locale-independent, same mapping as ruma). Differential tests account for the extra rules (4.1). |
| F-PN12 | The agent is the headless role of the main executable (1.2). |
| F-PN13 | Permission and Keychain continuity across updates; `FabricBuildID` still changes per assembly and remains the registration stamp (1.2.2). |
| F-PN14 | `bundle.sh` refuses self-signed and ad-hoc signatures for real bundles (1.2.2). |
| F-PN15 | Tests that write the Keychain launch the bundle through LaunchServices or launchd (EI); `FabricHost` never touches the real Keychain. |
| F-PN16 | W0-1: no process can be assumed; both roles install the same `NotificationResponseRouter` (PN-D12, 1.8.7), and the headless role's warm path (an activator that yields to the running UI) is exercised in normal use, not only as a fallback. |
| F-PN17 | W0-2, expected branch: `ActivationRelay`'s cold path (1.8.7). |
| F-PN18 | W0-3, other outcome: the warm fallback order (`activate(from:options:)`, then `requestUserAttention`) is primary. Superseded for the headless role on 2026-11-13: it creates no `NSApplication` (1.2.4), so macOS cannot activate it and it never owns the menu bar or shows as an application; its cold path hands no activation over (1.8.7 step 2). Whether the UI role it launches ends up in front after a click is row E4's to show. |
| F-PN19 | W0-4, primary design: the release bundle's `CFBundleName` is "Fabric"; `.requiresApproval` maps to `needsApproval` (1.2.3). The icon is checked later, with the real bundle (PLAN W11.1). |
| F-PN20 | W0-5: the headless role's request is a real prompt, so the primary design stands. The headless role requests only while the user is present (1.8.1), a precaution that holds whatever an unanswered request does. |
| F-PN21 | W0-6, primary branch (both yes); `codeIdentityBoundList` stays a tested branch only (1.8.5). |
| F-PN22 | W0-7: branch `restartOnUpdate` is primary (1.4); PN-D2's re-registration per build stays. |
| F-PN23 | W0-8, other outcome, superseded on 2026-11-13: the open handed to the headless process left the Dock tile of that open shown running after the UI role quit, for as long as the agent ran (row A14 on develop 21c8ecfeb). The headless role now creates no `NSApplication`, so LaunchServices does not know it: a Finder or Dock open starts the UI role itself (row A14), and the reopen and open-URL handlers are removed. |
| F-PN24 | W0-9, primary branch (1.2.4); the dormant agent never waits for the completion. |
| F-PN25 | W0-10: such notifications stay `presented` until removed or dismissed (1.7.5, 1.8.3); the release notes need no caveat. |
| F-PN26 | W0-11, primary branch: one executable links everything (1.2.5); PN-P7 measures the real agent role (PLAN W11.1). |
| F-PN27 | W0-12, superseded on 2026-11-13: the headless role creates no `NSApplication`, so `NSRunningApplication` no longer resolves it. `RunningProcessProbe` recognises it from the kernel, by its executable (`proc_pidpath`) and its role argument (`KERN_PROCARGS2`, read with `LaunchRole.parse`), the only way the package recognises it (1.2.3, 1.3.3); it finds the UI role through `NSRunningApplication` (policy `.regular`). The instance-id fallback stays unused. |
| F-PN28 | A restart can take up to 10 s after an exit that follows a recent launch; the update branch of 1.4 waits 20 s before raising `agentOutdated`. |
| F-PN29 | F-PN5 and F-PN6 hold for the one executable (1.5, 1.8.7). |
| F-PN30 | F-PN12, F-PN13 and F-PN15 hold on the one-bundle layout; F-PN15's open point is answered (shell-launched writes succeed silently), and tests still write only through LaunchServices or launchd (EI). |
| F-PN31 | Quiet delivery behaves as 1.7.9 assumes; Do Not Disturb itself is not yet verified on this Mac and PN-M6 records it in a run without an active Focus. |
| F-PN32 | The rule of 1.8.1 (post only under `.authorized` or `.provisional`) is enforced by reading the setting before every post, never by an `add` failure; the loss is a health state of both roles (PN-D11). |
| F-PN33 | The agent's plist sets `MallocSpaceEfficient=1` (1.2.1, 1.15). In the default mode BB-A22's agent peaked at 143.7 MB with 12 to 18 MB in use; in the space-efficient mode its peak follows what it uses. |
| F-PN34 | Evidence, never a pass condition: the shipping app does not load its job itself; it registers through Service Management, which associates the agent with the app by design (Apple: launch agents in the app bundle "automatically associate with that app in the Login Items panel"). Whether the Dock keeps the shipping app's tile running is unverified; the owner's hand-over check (quit, look at the Dock; open again, quit, look again) shows it. A nested helper bundle with its own identifier is no way out (F-PN11). |

### 0.3 Platform checks run in wave 0, unattended

These questions are not answered by any experiment yet. Each row names the
primary design, what the design does under the other outcome, and what the
check decides. Every branch below is specified in section 1 and exercised by
system tests under both outcomes (4.4 `--response-routing`), so no answer
invalidates the poster, the ledger or the runtime; the check only fixes which
branch is primary, and the platform facts that W0-1 to W0-12 record (F-PN16 to
F-PN32 in 0.2; the answers and the branches they make primary follow the table).
The checks run before the poster is built (section 5.4, PLAN wave 0). Every row
is an automated test of the opt-in platform suite on the scratch identifier
`app.fabric.mac.platformtest`, run unattended by `scripts/test.sh platform
--opt-in` (4.2). Rows that need macOS's own interface (clicking a banner,
answering the permission prompt, System Settings, Control Center, the Dock) are
driven through the Accessibility API by the test-only `FabricTestDriver` (ES
1.13.7); the owner's only involvement is granting that driver Accessibility
once, a grant keyed to its stable designated requirement that survives rebuilds.
The driver also answers the scratch identifier's permission prompt, so no other
owner step remains.

| # | Question | Primary design | Other outcome | Kind |
|---|----------|----------------|---------------|------|
| W0-1 | With both roles running, which process receives a notification click, a Reply and an action button? | Either: both roles install the same `NotificationResponseRouter` (1.8.7). Expected: the UI-role process (the regular application of the bundle). | The headless role receives it: commands go to the inbox from there, activation goes through `ActivationRelay`'s warm path (1.8.7). | automated (driver), PN-M1 |
| W0-2 | With only the headless role running, does macOS launch the UI (delivering the response to the new process) or deliver the response to the headless process? | Either. Expected: delivered to the running headless process, which relays activation through the cold path (launch of a fresh UI-role instance with the destination). | macOS launches the UI role itself; the headless role never sees the response. | automated (driver), PN-M2 |
| W0-3 | Does the relay bring the UI to the front? Cold: `openApplication(at: bundleURL)` with `createsNewApplicationInstance = true`, `activates = true` from the headless role. Warm: the short-lived activator instance calls `NSApp.yieldActivation(to:)` for the running UI, which then calls `NSApp.activate()`. Does the activator stay out of the Dock and the app switcher (every UI-role process runs with activation policy `.accessory` until it holds `app.lock`, 1.13)? | Both work; no second Fabric tile or switcher entry appears. | Warm fallback order: the activator calls `NSRunningApplication.activate(from:options:)` on the UI; if that is refused too, the UI navigates and calls `NSApp.requestUserAttention(.informationalRequest)` (Dock bounce). If a tile still flashes, the UI role takes `app.lock` before it creates `NSApplication`, so an activator never registers as a regular application. The check records which step is primary (round 3: R3-NOTIFICATIONS-09). | automated (driver), PN-M1, PN-M2, plus PN-P3 |
| W0-4 | What does System Settings show under Login Items ("Allow in the Background") for this agent, and what does `status` report when the user switches it off? | "Fabric" with the app icon (`AssociatedBundleIdentifiers`); switching off gives `.requiresApproval`, rendered as `needsApproval` (1.2.3). | Another name or icon: `Identity.plist` display keys are adjusted; a different status code maps to the same state. | automated (driver), PN-M3 |
| W0-5 | While the permission is `.notDetermined`, does `requestAuthorization` from the headless role show the system prompt? | The UI role requests; the headless role tries once per process instance (1.8.1). | It fails (code 1) or shows nothing: the headless role records `notificationsNotAuthorized(.notDetermined)` and the app requests at its next activation; nothing else changes. | automated (driver), PN-M8 |
| W0-6 | (a) Is a notification posted by one role listed by `deliveredNotifications()` in the other and removable by it? (b) After a rebuild and re-sign, does the new build list the previous build's notifications? | Both yes (one bundle identifier, stable designated requirement). | (b) no: the build-change rule of 1.8.5 re-adds the still-open rows of the previous build silently and leaves the old copies as residual orphans. (a) no would contradict F-PN12's single identity and stops implementation until resolved. | automated, PN-P6 |
| W0-7 | After an in-place rebuild, does launchd start the new executable on a `KeepAlive` restart without re-registration? | Re-registration at the next app launch regardless (PN-D2). | Yes: the agent may exit when its disk build differs, so launchd starts the new build at once and the version-skew window of 1.4 shrinks to seconds; the check decides whether 1.4's `restartOnUpdate` branch is enabled. | automated, PN-P2 |
| W0-8 | With activation policy `.prohibited` set before `finishLaunching` and an `Info.plist` without `LSUIElement`, does the headless process stay out of the Dock, menu bar and app switcher? While only the headless role runs, does opening `Fabric.app` from Finder or the Dock launch the UI role? | Yes to both. | If LaunchServices routes the open to the headless process, its `applicationShouldHandleReopen(_:hasVisibleWindows:)` and `application(_:open:)` hand it to `ActivationRelay`'s cold path; if a Dock icon flashes, the role is selected before `NSApplication` is created (1.2.4). | automated (driver), PN-M3 |
| W0-9 | Does `SMAppService.agent(plistName:).unregister()` called by the headless role itself remove the job? | Yes: an agent that is dormant because background delivery is not wanted unregisters itself (1.2.4). | No: it stays idle without exiting, so `KeepAlive` never restarts it in a loop. An agent dormant because it is not the registered copy never unregisters in either case (1.2.4). | automated, PN-P1 |
| W0-10 | With "Show in Notification Center" off for Fabric, does `deliveredNotifications()` empty after a banner disappears? | Either is safe: such notifications become `dismissed`, and generations keep later episodes visible (1.7.5, 1.8.3). | Recorded only, so the release notes can describe the behaviour. | automated (driver), PN-M7 |
| W0-11 | Physical footprint and dirty memory of the headless role of the bundled executable (WebRTC and UI frameworks mapped by dyld but never used), idle and after a 10,000-event catch-up. | Dirty memory attributed to WebRTC and the UI frameworks under 3 MB; one executable links everything (1.2.5). | Above it: ES moves `FabricCallMedia` and WebRTC into a plug-in bundle loaded only by the UI role (section 5.3). | automated report: in wave 0 on the skeleton executable (`SkeletonFootprintReportTests`, opt-in platform suite): the mapped-but-unused dirty memory and both footprints are figures of the W0-11 fact record read against the target, never a gate (docs/TESTING.md rule 3; BB CR-W13-151), and the check fails only when the linked skeleton did not map WebRTC or the baseline did; the full PN-P7, idle and after a catch-up, once the agent role exists (PLAN W11.1) |
| W0-12 | Does `NSRunningApplication(processIdentifier:)` resolve the launchd-spawned headless role, with its executable URL and activation policy `.prohibited` (backbone F24)? | Yes: `RunningProcessProbe` confirms a holder pid by executable URL (this bundle's `Contents/MacOS/Fabric`) and activation policy (1.2.3, 1.3.3). | No: the probe confirms the pid through the holder record's instance id echoed in `agent_status.instance_id` together with a live `kill(pid, 0)` (backbone 3.3); the UI role is still found through `NSRunningApplication` (policy `.regular`). | automated, PN-P1 |

Answers of the platform suite (2026-10-04, macOS 27.0; F-PN16 to F-PN32). Each
row names the branch that is primary from now on; the other branch stays built
and tested where 4.4 exercises it.

| # | Answer | Primary branch |
|---|--------|----------------|
| W0-1 | Either process, not consistently between runs (F-PN16). | Either: the shared router in both roles; the warm path through an activator is a normal path. |
| W0-2 | Delivered to the running headless process (F-PN17). | Expected branch: `ActivationRelay`'s cold path. |
| W0-3 | The process that receives a response is activated, the headless role included; a launched UI role does not stay in front by itself (F-PN18). | Other outcome: the warm fallback order is primary; the UI navigates and requests attention when it is not frontmost. The cold path's hand-over to the launched UI role (`yieldActivation(to:)`, then `activate(from:)`, repeated for 5 s) was removed on 2026-11-13 with the headless role's `NSApplication`, which macOS can no longer activate. |
| W0-4 | Listed by `CFBundleName`; off reads `.requiresApproval` and stops the agent (F-PN19). | Primary design. |
| W0-5 | The headless role's request shows the prompt and completes once answered (F-PN20). What it does when nobody answers is UNVERIFIED. | Primary design; the headless role requests only while the user is present (1.8.1), a precaution that holds whatever an unanswered request does. |
| W0-6 | (a) yes, (b) yes (F-PN21). | Primary design; `codeIdentityBoundList` stays a tested branch. |
| W0-7 | Yes (F-PN22). | `restartOnUpdate` (1.4). |
| W0-8 | Invisible while it runs alone; a Finder or Dock open reached the headless role's reopen handler, not a new UI role (F-PN23), and the Dock kept that open's tile shown running after the UI role quit (row A14). | Superseded on 2026-11-13: the headless role creates no `NSApplication`, so a Finder or Dock open starts the UI role itself; the reopen and open handlers are removed. |
| W0-9 | Yes; the caller ends before its completion handler runs (F-PN24). | Primary design. |
| W0-10 | Still listed after the banner went away (F-PN25). | Recorded; nothing changes. |
| W0-11 | 147,456 bytes attributed in every run; the footprint stays within about ±0.35 MB of the baseline, run-to-run noise (F-PN26). | Primary design: one executable. |
| W0-12 | Resolved with executable URL and `.prohibited` (F-PN27) while the headless role created `NSApplication`. | Superseded on 2026-11-13: `RunningProcessProbe` by executable and role argument, read from the kernel; the headless role is no application. |

---

## 1. Design

### 1.1 Components and targets

| Target (L) | Component | Isolation | Responsibility |
|-----------|-----------|-----------|----------------|
| FabricPush (3) | `PushRuleset`, `PushEvaluator`, `Notability`, generated `SpecDefaultRules` | pure values | Decode rules per rule; evaluate an event against rules and context with three-valued conditions; classify unread effect. Used by DC (counts) and PN (ledger). |
| FabricNotify (6) | `NotificationLedger` (projection, stage `crossRoom`) | inside the writer transaction | Candidates, decisions, catch-up episodes, withdrawals, rings, alerts, gap work, presented rows. |
| FabricNotify | `NotificationContentBuilder` | pure | Typed notification text from summaries, effective content and privacy level. |
| FabricNotify | `GapFillWorkSource` implementation (DC 7.4) | reader | Answers a gap-fill intent's assignment from `notify_gap_work` by its `intent_id` (1.7.7). |
| FabricNotify | `PresentationReconciler`, `NotificationPresenter` (protocol), `PresentationRequest`, `ActivationURL`, `HealthScope`, `HealthNoticeTag`, `DeliveryHealth`, `NotificationWipe` | owner component, values, protocol, writer-free remover | Makes the OS's delivered notifications of one account equal its presented rows; boundary to UserNotifications; health model; `NotificationWipe.removeDelivered(account:)` removes an account's delivered notifications for the logout journal (1.8.5, 5.2). |
| FabricRuntime (7) | `ProcessRuntime`, `AccountRuntime` (backbone), `OwnershipCoordinator` | actors | Roles, acquisition, yield, escalation. (The role argument is parsed by the backbone's `LaunchRole` in FabricCore, 1.4.1.) |
| FabricRuntime | `LedgerDeadlines` | lease-scoped actor | The one timer actor for every ledger deadline (decryption grace, context grace, update grace, ring re-alert, ring end, alert expiry), committing each as a job transaction; it dies with the lease. Ring re-alerts are ledger decisions the reconciler adds, so nothing but the reconciler ever adds (1.8.4, 1.9). (Observation windows are measured by DC's `SyncEngine`, backbone 2.3.) |
| FabricRuntime | `AuthorizationMonitor`, `HealthNoticer` (agent), `HealthNotices` | actors | The one notification permission, read and requested (1.8.1); health notices while the app is closed (1.10.3). |
| FabricRuntime | `AgentRegistrar` (app), `DeliveryWatchdog`, `StartupMachine` | actors | Registration state machine, liveness expectations, startup phases. |
| FabricRuntime | `NotificationResponseRouter`, `ActivationRelay` | main actor | Handles a notification response in whichever role receives it; opens the UI from the headless role (1.8.7). They import `ActivationURL` (value codec, FabricNotify, CR-W8-2). |
| FabricRuntime | `ReceiptGate` and its `ReceiptGateDriver` (one-shot dwell and idle timers), over backbone `AttentionFacts` (and `ReadEvidence`, declared in FabricCore) | values, pure, plus a main-actor driver | When the app may mark events read (C5). |
| FabricPlatform (8) | `UserNotificationPresenter`, `ServiceManagementRegistration`, `WorkspaceSystemEvents`, `SystemInputIdle`, `DistributedProcessSignals`, `RunningProcessProbe`, `ApplicationLauncher`, `OSLogExporter`, `BundleBuildReader` | actors, adapters | The only code touching UserNotifications, ServiceManagement, `NSWorkspace`, `NSRunningApplication`, `DistributedNotificationCenter`, `OSLogStore` and the CoreGraphics input-idle call. |
| FabricAgentRole (9, library) | `AgentRole.run()` | main run loop | The headless role: no `NSApplication` (1.2.4), the main run loop, signal handling, `ProcessRuntime(role: .agent)`. Its closure contains no UI, media or WebRTC target (backbone G3, 1.2.5). |
| Fabric (11, executable, PN) | `main.swift` role dispatch | | Exactly the canonical dispatch of backbone 1.4.1: `LaunchRole.select(CommandLine.arguments)` before any other work; the agent argument calls `AgentRole.run()`, no role argument calls `AppRole.run()` (`FabricAppRole`, level 10, ES), and any other role-like argument exits with `EX_USAGE` and a `fault` log, so a plist and parser that disagree fail loudly at launch instead of starting a UI from launchd (backbone G8, L15, BB-A32; 1.2.5; round 3: R3-NOTIFICATIONS-02). |
| FabricPlatformProbe (10, executable, test only) | wave-0 probes | | The platform probes that need code of their own (backbone 1.1), bundled only by the `platform` suite under the scratch identifier with its own `--platform-probe=<name>`; probes about the two roles start the production `Fabric` executable (0.3, 4.2). |
| FabricTestDriver (10, executable, test only) | Accessibility driver | JSON lines | Drives macOS's own interface for the platform suite (banners, Notification Center, the permission prompt, System Settings, Control Center, Dock and menu-bar presence) so PN-M1 to PN-M8 run unattended; its own bundle `build/Fabric Test Driver.app`, never part of `Fabric.app` (ES 1.13.7). |
| FabricHost (11, test) and FabricHostKit (10, test support) | headless runtime in role `.app` or `.agent` | JSON lines | System tests (4.4). The executable holds only its entry point; the host is the library FabricHostKit, so an in-process rig composes the same host (backbone 1.1, CR-W13-102). |
| `scripts/bundle.sh` | bundle assembly | script | Layout, plists, build ID, sound, signing with the Apple Development identity (1.2.1, 1.2.2). |

### 1.2 Bundle, registration and the agent process

#### 1.2.1 Layout

```
build/Fabric.app/Contents/
  Info.plist                                     CFBundleIdentifier = <id>; FabricBuildID = <32 hex>; no LSUIElement
  MacOS/Fabric                                   the only executable; app role with no role argument, headless
                                                 role with LaunchRole.agentArgument (backbone 1.4.1; 1.2.5)
  Frameworks/WebRTC.framework                    mapped in both roles, used only by the UI role (ES, 1.2.5)
  Resources/Assets.car, Resources/AppIcon.icns   shown in notifications and in System Settings (ES 1.12, CR-W14-32)
  Resources/Sounds/fabric-ring.caf               25 s ring clip
  Resources/<lang>.lproj/Localizable.strings
  Library/LaunchAgents/<id>.agent.plist
```

`<id>` is `BuildIdentity.bundleIdentifier` (`app.fabric.mac` for the release
channel, `app.fabric.mac.dev` for the development channel). The channel also
selects the data root (`Fabric` or `Fabric Dev` under Application Support), so
two channels never share stores, keychain items or notifications; two copies of
the same channel share one root and are serialised by `app.lock` (C12). Each
channel's identifier needs the owner's notification permission once (F-PN12);
there is no other bundle identifier to authorise. There is no
`Contents/Library/LoginItems` and no nested `FabricAgent.app` (F-PN11).

Launch agent plist (rendered by `bundle.sh` from `Packaging/agent.plist.template`,
with the label and bundle identifier from `Identity.plist`; backbone 1.4.1):

| Key | Value | Reason |
|-----|-------|--------|
| `Label` | `<id>.agent` | One job per channel. |
| `BundleProgram` | `Contents/MacOS/Fabric` | The main executable, so the process has the main bundle identifier and its permission (F-PN12). |
| `ProgramArguments` | The literal array of the checked-in template `Packaging/agent.plist.template` (backbone 1.4.1): the executable path and `LaunchRole.agentArgument` | Selects the headless role through `LaunchRole.select`; LaunchServices launches (Finder, Dock, notification clicks, `NSWorkspace`) never carry it, so they always start the UI role. `bundle.sh` renders only the label and the bundle identifier and fails unless the rendered array equals the template's; BB-A32 parses that array with `LaunchRole.parse`, so plist and parser can never disagree. |
| `AssociatedBundleIdentifiers` | `[<id>]` | System Settings shows the item under Fabric (0.3 W0-4). |
| `EnvironmentVariables` | `MallocSpaceEfficient = 1` | The system allocator's space-efficient mode, the mode Apple's own launchd jobs run in (F-PN33): freed memory leaves the footprint at once, so the agent's footprint follows what it uses (1.15). Read by the allocator when the process starts, so it is a launch setting rather than code; `bundle.sh` fails unless the rendered dictionary equals the template's, and a test host or launchd job a suite starts in the agent role gets the template's dictionary. |
| `RunAtLoad` | `true` | Starts at login and at registration. |
| `KeepAlive` | `true` | Restarted after any exit, including `SIGTERM` escalation (F-PN4). |
| `ProcessType` | `Standard` | `Background` throttles I/O, which would slow full-fsync commits and miss the delivery budget (1.15). |
| `LimitLoadToSessionType` | `Aqua` | UserNotifications needs a GUI login session. |

#### 1.2.2 Build identity and signing

- `bundle.sh` generates 16 random bytes per assembly and writes them as
  `FabricBuildID` into `Info.plist` before signing. It is the registration
  stamp (1.2.3) and the update detector (1.4). It is read at runtime by
  `BundleBuildReader` (`Bundle.main.object(forInfoDictionaryKey:)` for the
  running build; `PropertyListDecoder` over `Contents/Info.plist` read from
  disk for update detection).
- Signing follows the owner's decision (REQUIREMENTS "Signing and secrets") and
  the one signing rule of backbone 1.4:
  one free Apple Development certificate (Personal Team, issued through Xcode,
  private key in the login keychain). `Identity.plist` names it by the SHA-1
  of the certificate; `bundle.sh` signs inside out (`WebRTC.framework`, then
  the app) with `codesign --force --sign <sha1> --identifier <id>
  --timestamp=none`, the app with the hardened runtime and the entitlements of
  `Packaging/Fabric.entitlements` (backbone 1.4, CR-W12-58, CR-W12-88); the
  re-signed WebRTC framework shares the app's Team ID, so library validation
  admits it without `disable-library-validation` (AA-P5). Only a `gui`-suite
  bundle built `--debuggable` adds `get-task-allow`, for BB-A28's `heap`
  reading of its agent (backbone 1.4).
- `bundle.sh` refuses to finish unless `codesign -dr -` on the result shows a
  designated requirement with `identifier "<id>"`, `anchor apple generic`, a
  leaf certificate and no `cdhash`: that requirement is stable across
  rebuilds, which is what keeps the notification permission and silent
  Keychain access after every update (F-PN13). An ad-hoc or self-signed
  signature breaks both (F-PN14) and is refused for every real bundle; ad-hoc
  remains only for unit-test bundles whose secret store is
  `EphemeralSecretStore`, which never request notification permission or touch
  the Keychain.
- There is one bundle identifier, so there is no bundle tag in notification
  identifiers and no per-bundle delivered list (1.7.10, 1.8).

#### 1.2.3 Registration state machine (app only)

```swift
/// Whether background delivery should exist at all (stored in `registry.sqlite` table
/// `device_preference`, powerSafe, never in `ui.sqlite`, so a damaged UI database can never turn
/// background syncing back on against the user's choice, attack R1-IC-15; default `.on`).
package enum BackgroundDeliveryPreference: Int, Sendable, Equatable {
    /// Register the agent after the first initialised account.
    case on = 1
    /// The user turned background delivery off; keep the agent unregistered.
    case off = 2
}

/// Whether this Mac serves agent access (agent access 2.3, owner decision 17; FabricRuntime): the always-on MCP
/// server's switch, stored beside `BackgroundDeliveryPreference` in `device_preference` version 2's own table
/// `agent_access_preference` (one row; absent means `.on`, CR-W12-93 (2)). Only the app writes it, and each write posts
/// `agentStatusChanged`. A code a newer build wrote reads as `AgentAccessReading.unrecognized`, which standing treats
/// as `.off`.
package enum AgentAccessPreference: Int64, Sendable, Equatable, CaseIterable {
    /// Serve agent access: the agent stays registered and listens even with delivery off or no account.
    case on = 1
    /// Do not serve: standing follows background delivery alone.
    case off = 2
}

/// The app's view of the agent registration (FabricRuntime; published, logged at notice).
package enum RegistrationState: Sendable, Equatable {
    /// Neither preference wants the agent (no initialised account or delivery off, and agent access off); the
    /// agent is unregistered.
    case notWanted(NotWantedReason)
    /// `register()` or the unregister-register pair is in progress.
    case registering
    /// Registered; waiting for a live agent of this build: up to 30 s of awake time after a registration this pass
    /// made, 10 s for an item found registered (step 6).
    case verifying(attempt: RegistrationAttempt)
    /// Registered in place of another build's item (step 4: an update, or another copy); waiting as
    /// `verifying(.first)` does. Its availability is `agentOutdated` ("Fabric is updating its background item.", 1.4).
    case updating
    /// A live agent of this build runs from this bundle.
    case running(AgentInstance)
    /// A live agent of this build serves agent access without delivering notifications (agent access 2.3): no
    /// account exists, or background delivery is off. Its `availability` is `notWanted`'s, so the notification
    /// pane, the quit sheet and `EffectiveNotificationState` (1.10.1) read it as they read `notWanted`; the Agents
    /// pane reads the case itself.
    case serving(AgentInstance, ServingReason)
    /// The user must enable the item in System Settings (`.requiresApproval`).
    case needsApproval
    /// Registered but no live agent of this build within the bound: after a registration this pass made, or after one
    /// more unregister-register pair for an item found registered without a live agent.
    case notRunning(RegistrationFailure)
}

/// Why registration is not wanted (agent access off in both cases).
package enum NotWantedReason: Sendable, Equatable {
    /// No account store is initialised.
    case noAccounts
    /// `BackgroundDeliveryPreference.off`.
    case userTurnedOff
}

/// Why a registered agent serves agent access without delivering notifications (agent access 2.3).
package enum ServingReason: Sendable, Equatable {
    /// No account store is initialised (the agent's phase `serving(.noAccounts)`).
    case noAccounts
    /// Background delivery is off (the agent's phase `serving(.onDemand)`).
    case deliveryOff
}

/// Which verification attempt is running.
package enum RegistrationAttempt: Int, Sendable, Equatable {
    /// The first look: after this pass's own `register()`, or at an item found registered.
    case first = 1
    /// After one more unregister-register pair, for an item found registered with no live agent.
    case second = 2
}

/// A verified agent process.
package struct AgentInstance: Sendable, Equatable {
    /// Its pid (from agent.sqlite, confirmed by `RunningProcessProbe`).
    package let pid: Int32
    /// Its build ID, equal to the app's.
    package let build: BuildID
}

/// Why no agent runs after registration (declared in FabricNotify, because `DeliveryProblem`
/// carries it).
package enum RegistrationFailure: Sendable, Equatable {
    /// `register()` threw; the OS status code is kept for the log and the banner.
    case registerFailed(code: Int)
    /// launchd did not produce a live agent of this build (F-PN3 class failures).
    case noLiveAgent
}
```

Reconciliation runs at every app launch after `app.lock` and before any
ownership acquisition (1.13), and again when either preference or the account set
changes. It follows agent access 2.3's standing table (CR-W12-52): the agent is
wanted while background delivery is on and an initialised account exists, and
otherwise serves while `AgentAccessPreference` is `.on`; it is not wanted only
when both preferences say so.

An older copy never runs it when a newer copy already moved the Mac's data past
what it understands (`NewerStoreCheck`, FabricRuntime): before the app opens any
store, it reads every file's catalog on a read-only connection (each account's
store and inbox under `accounts/`, `registry.sqlite`, `agent.sqlite`,
`ui.sqlite`), and when one is a file this build may not write (an account store
with a module newer than this build or unknown to it, or any file whose floor
excludes this build), the app registers and replaces nothing, opens no store,
writes no file and shows the store page with "This is an older version of
Fabric. Your account was opened by a newer one. Open the newer Fabric." and
Quit. The background part registered stays the newest one that ran. Builds made
before this check (the owner's builds 1 to 6) still take the item in step 4 and
their agent then waits on `schemaTooNew`; the next launch of the newer copy finds
the stamp naming the older copy and takes the item back in step 4, and its log
names whose background part it replaced (`RegistrationTakeover`).

| Step | Action |
|------|--------|
| 1 | No initialised account, or background delivery `.off`, and `AgentAccessPreference` `.off`: if `status` is `.enabled` or `.requiresApproval`, `unregister()` (the agent receives `SIGTERM` and exits, F-PN4); state `notWanted`. With agent access `.on` the steps below run as for a wanted agent, whose verified state is then `serving` (step 7). Notifications the agent posted stay visible and remain fully managed: they belong to the one bundle identifier, so the owner's reconciler withdraws them like any other (1.8.3). |
| 2 | Read the stamp `agent_registration(build_id, app_path)` from `registry.sqlite` (`device_preference` module, PN-owned) and `status`. The stamp records the copy the app intends to run as the agent, never that an agent was verified. A copy whose bundle on disk holds another build (replaced while this app stays open) touches neither the item nor the stamp and is `updating`: the item and its agent are the new build's (U-C-7). The same is asked again just before every write a pass makes (the stamp, `unregister()`, `register()`), together with whether the stamp is still the one the pass read: a pass already under way when the bundle is replaced, or when another copy writes its stamp, yields there, so an old window never puts the background part back to its own build, whichever copy started first. A bundle that cannot be read (a replacement half done) concludes nothing (`ReplacedBundleRegistrationTests`). |
| 3 | `.notRegistered` or `.notFound`: write the stamp (own build, own bundle path), then `register()`. |
| 4 | `.enabled` and (stamp build ≠ own build or stamp path ≠ own bundle path): write the stamp (own build, own bundle path), then `unregister()` and `register()`. The stamp is written before `register()`, so the agent launchd starts reads its own path and runs (1.2.4); an agent of another copy that reads the new stamp idles and never unregisters anything (1.2.4), so it can never race this registration. The old agent has already yielded every account because the app holds `app.lock` (1.3.3), so no lease is held while migrations run later; nothing about its notifications needs a handshake (1.8.5). |
| 5 | `.requiresApproval`: state `needsApproval`; the banner offers `SMAppService.openSystemSettingsLoginItems()`. Re-checked on activation. |
| 6 | Verify, at every launch whether or not step 3 or 4 ran: `agent.sqlite`'s `agent_status` shows `build_id == own` and `phase` is `running`, `servingNoAccounts` or `servingOnDemand` (a `dormant` agent never passes, and a serving agent that owns nothing costs no unregister-register pair), its `instance_id` differs from the one read before this reconcile's `register()` (when step 3 or 4 ran, during the wait's first 10 s; after that an agent still running that instance is the item's own, which `register()` left running when Service Management had it loaded while its status lagged, and is accepted), and `RunningProcessProbe` confirms the pid as this bundle's headless role (its executable `Contents/MacOS/Fabric` and its agent argument, read from the kernel; the headless role is no application `NSRunningApplication` resolves, 1.2.4); no `LoginItems` path is ever checked. After this pass's own `register()` (step 3 or 4) the agent is waited for up to 30 s of awake time (`SuspendingClock`) and the item is never removed: launchd starts a newly loaded job about 10 s late on a loaded Mac and holds a job whose agent ended less than 10 s before for its 10 s throttle (F-PN28), and the agent then needs about half a second, a few seconds while its stores open, to report `running`; 30 s covers a late start and one throttled restart. The state stays `verifying` meanwhile, which the notification pane shows as waiting for the helper and which neither the health banner nor the quit sheet names (1.10.1, 1.10.4). An item found registered (step 2 read `enabled` with this copy's stamp) is looked for 10 s; on failure one more unregister-register pair (`attempt: .second`; the stamp already names this copy), unless the agent there is healthy (this build, `launching` or live, its pid confirmed), which is kept and looked for 10 s more; the pair's agent is waited for up to 30 s. No live agent by then: `notRunning(.noLiveAgent)`; an agent that starts later posts `agentStatusChanged`, which asks for another pass. |
| 7 | On success set `running`, or `serving(instance, .noAccounts)` when no initialised account exists and `serving(instance, .deliveryOff)` when background delivery is off (agent access on). Nothing is written: the next launch verifies again, so a stamp can never stand in for a live agent (round 3: R3-NOTIFICATIONS-01). |

Every write of the preference posts `agentStatusChanged`, which makes a
dormant agent re-read it (1.2.4). A stamp write posts nothing: the only agent
that must read the new stamp is the one `register()` starts, and it reads the
stamp at launch.

`status` is consulted only to choose between register, re-register and
approval; it never proves that delivery works (F-PN3). No automated test
registers a real item outside the opt-in `scripts/test.sh platform` suite,
which repeats the registration facts on the scratch identifier (4.2 PN-P1, PN-P2).

#### 1.2.4 The agent process

```swift
/// Phases of the headless role (FabricAgentRole; logged at notice).
package enum AgentPhase: Sendable, Equatable {
    /// Process started; taking `agent.lock`.
    case launching
    /// Background delivery is not wanted, or this bundle copy is not the registered one:
    /// no account is owned, nothing syncs or posts.
    case dormant(DormantReason)
    /// Singleton: agent.sqlite open, status written, accounts loaded.
    case running
    /// Serving agent access without delivering notifications (agent access 2.3): with no ownable account, or on
    /// demand with background delivery off.
    case serving(ServingMode)
    /// `SIGTERM` received: stopping owner components, then exit.
    case stopping
}

/// How a serving agent serves (FabricRuntime, agent access 2.3).
package enum ServingMode: Sendable, Hashable {
    /// No ownable account exists: the listener is up and nothing is owned (`agent_status.phase` code 7,
    /// `AgentPhaseCode.servingNoAccounts`).
    case noAccounts
    /// Background delivery is off and accounts exist: an episode owns the accounts agent work demands, posting
    /// silently (1.3.8; code 8, `AgentPhaseCode.servingOnDemand`).
    case onDemand
}

/// Why the headless role stays dormant.
package enum DormantReason: Sendable, Equatable {
    /// `BackgroundDeliveryPreference.off` in `registry.sqlite`.
    case userTurnedOff
    /// No initialised account exists.
    case noAccounts
    /// The registration stamp is absent or names another bundle path than this process's. The build is
    /// never compared: an in-place update keeps the path, and a running agent of an older build is the
    /// subject of `agentOutdated` (1.4), never of dormancy.
    case notTheRegisteredCopy
}
```

- `main.swift` of the `Fabric` executable calls `LaunchRole.select` (backbone
  1.4.1) before any other work; with the agent argument it calls
  `AgentRole.run()`, which never returns (1.2.5). It never creates
  `NSApplication`: an application object makes the process an instance of the
  bundle that LaunchServices counts as Fabric running, so a Finder or Dock open
  was handed to it and the Dock kept the tile of that open shown running after
  the UI role quit, for as long as the agent ran (F-PN23, row A14). Without one
  the process has no Dock tile, switcher entry, window or menu bar, macOS never
  activates it, a Finder or Dock open starts the UI role itself, and a quit
  addressed to Fabric reaches only the UI role; the end of the session reaches
  it as launchd's `SIGTERM`. It installs the `SIGTERM` source and the
  `UNUserNotificationCenterDelegate` (the shared `NotificationResponseRouter`,
  1.8.7) and runs the main run loop (`CFRunLoopRun`, which also runs the main
  queue). Distributed notification observers use `.deliverImmediately`.
- Singleton: `flock(agent.lock, LOCK_EX | LOCK_NB)` at launch. LaunchServices
  never starts the headless role (it never passes the agent argument), so a failure
  means a stray manual start or a new build launchd started while the old agent
  still finishes: that instance logs at `notice` and exits 0. The lock is taken
  before anything else, before the stores open: a second instance deletes no
  activation request and starts neither the relay nor the agent-access listener.
- Preference and stamp: at launch and on `accountsChanged` or
  `agentStatusChanged`, the agent reads `BackgroundDeliveryPreference`,
  `AgentAccessPreference`, the account set and the registration stamp from
  `registry.sqlite` and hands them to FabricRuntime's `ServingStanding`
  (agent access 2.3, CR-W12-59), which the agent host runs too. The role
  subscribes to this process's signals and the platform's (`StandingSignals`)
  right after composition, before `AgentTasks.run` starts the lifecycle, so a
  change committed after the lifecycle's first read is still heard (backbone
  2.5, CR-W13-146 item 4). With the stamp
  naming this bundle and agent access on, an agent that background delivery
  does not want serves instead of going dormant: `serving(.noAccounts)` with no
  initialised account, and `serving(.onDemand)` with delivery off, when an
  episode owns only the accounts agent work demands and posts silently (1.3.8).
  The phase codes are appended (`servingNoAccounts = 7`, `servingOnDemand = 8`),
  so stored codes keep their meaning and an older build reads them as
  unrecognised. It enters `dormant` (owning nothing, syncing and posting
  nothing) in two cases:
  - background delivery is not wanted (`userTurnedOff`, `noAccounts`) and
    agent access is off: it calls
    `unregister()` on its own job (0.3 W0-9: launchd removes the job and ends
    the agent before the completion handler runs, F-PN24, so nothing waits for
    it; were it refused, the agent would stay dormant without exiting, so
    `KeepAlive` never restarts it in a loop). The
    app registers only while delivery is wanted and only after it has written
    the preference and initialised the account (1.2.3 step 1), so an agent
    started by that registration reads "wanted", and this self-unregister can
    never undo a registration the app is making;
  - the stamp is absent or its path is not this bundle's path
    (`notTheRegisteredCopy`): it idles and never calls `unregister()`, because
    the job's label is shared by every copy of the channel and the registered
    copy's app replaces the job itself (1.2.3 step 4). The app writes the stamp
    before `register()`, so the agent that registration starts always finds
    its own path (round 3: R3-NOTIFICATIONS-01).
  It leaves `dormant` when a re-read shows it is wanted, or serving, and the
  registered copy. A dormant or stopped agent never syncs or posts against the
  user's choice (round 2: R2-NOTIFICATIONS-11), and `agent_status.phase` shows
  `dormant` with its reason, which registration verification never accepts
  (1.2.3 step 6). With agent access that promise is three (CR-W12-52): while
  background delivery is off the agent posts no message, call or health
  notification; agent access's own notices (agent access 2.7) follow the agent
  access preference, not background delivery; and with delivery off the agent
  syncs an account only while agent access demands it.
- `SIGTERM`: a `DispatchSource` signal source on a dedicated queue moves to
  `stopping`: owner engines stop at the next commit boundary, writers close
  (releasing every `owner.lock`), and the process calls `_exit(0)` after at
  most 5 s of awake time from the request (backbone 3.3). The stop bound
  (`StopBound`) is armed before composition, so a `SIGTERM` or an AppKit quit
  that arrives while the stores open counts from its arrival too. A stopped (`SIGSTOP`) agent handles the signal only
  when continued, so no timeout ever takes ownership from a live holder (C11).
- App Nap: the agent holds no activity assertion while idle. Each sync batch and
  each reconciler pass runs between
  `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
  reason:)` and `endActivity(_:)`. Every callback the agent's run loop
  delivers, not only batches, runs inside an `autoreleasepool`: timer firings,
  signal handlers, distributed notifications, safety passes, `notificationSettings()`
  and `deliveredNotifications()` calls, reconciler passes and `LedgerDeadlines`
  firings (backbone 6.4; round 2: R2-PERFORMANCE-08).
- The agent never creates stores, never logs in and never creates registry
  rows. It performs exactly these registry transitions (EI 1.8): the logout
  journal steps after `stoppingOwners` (`savingServerLogout`, `wipingLocal`,
  `serverLogout`, run by `RegistryJournalRunner`), and `active →
  retired(reason)` when its own custody check or token refresh produces a
  definitive verdict. It writes the Keychain in exactly three ways, all through
  EI's `SealingKeyMaintainer` capability: the custody watermark mirror
  (`SealingKeyMaintainer.recordWatermark`, written by the owner's lease-scoped
  `CustodyMirror` after commits that advanced outbound crypto, EI 1.7), the
  pending-logout item, and deletion of the sealing-key item inside
  `wipingLocal`; it has no API that creates a sealing key (creation is
  `SealingKeyCreator`, constructible only by `LoginFlows` in the UI role, EI 1.6).
  It loads accounts whose `store_meta.lifecycle` is `initialized` (backbone 2.6)
  and reacts to `accountsChanged`. The lifecycle's standing signals are
  subscribed before the lifecycle first reads the standing, and each episode's
  process runtime subscribes its own before it first reads the registry, so
  the agent hears an account signed in while it starts: a running episode
  acquires it at once, and an agent serving with no account reads its standing
  again at once and, with background delivery on, starts the episode that
  acquires it (backbone 2.5, CR-W13-146).
- EI wakeups in the agent: besides the long poll and the safety pass, an owned
  account's lease-scoped `ProactiveRefreshTimer` sleeps once on
  `ContinuousClock` until the token's due instant and re-evaluates at wake and
  acquisition (EI 1.10, 1.33); it adds one wakeup per refresh, which is one
  per half token lifetime (every 2.5 minutes with 5-minute tokens, about every
  3.5 days with tuwunel's defaults), counted in the idle-wakeup budget (1.15;
  round 3: R3-PERFORMANCE-05).

#### 1.2.5 One binary, two roles: keeping the headless role small

The two roles share one executable, so "the agent links no UI code" can no
longer be a property of a separate binary. It is enforced at three levels
(round 2 owner decision):

| Level | Mechanism | Check |
|-------|-----------|-------|
| Compile time | The headless role is the `FabricAgentRole` library (level 9), depending only on `FabricRuntime` and `FabricPlatform`. Its transitive closure excludes `FabricPresentation`, `FabricUI`, `FabricTextLayout`, `FabricMedia`, `FabricCallMedia`, `WebRTC`, `FabricAppRole` and test support, so no code reachable from `AgentRole.run()` can name a UI, media or call type. | Backbone G3 `precondition` on the closure of `FabricAgentRole`; BB-A20 (PN-B17). |
| Process start | `main.swift` is the backbone's dispatch template of 1.4.1 and nothing else (`LaunchRole` in FabricCore; `AppRole.run()` is ES's, in `FabricAppRole`; a malformed role argument exits with `EX_USAGE` inside `select`, never selects the app role). Swift globals initialise lazily and Objective-C classes initialise on first message, so in the headless role no UI, media or WebRTC initialiser of Fabric's own modules runs. | Backbone G8, lint L15 and BB-A32: `Sources/Fabric/` holds exactly `main.swift`, byte-identical to `scripts/templates/main.swift`, importing only the two role libraries; BB-A32 parses the plist template's array with the same function (PN-B17). |
| Run time | dyld still maps every linked image, including `WebRTC.framework`, and runs its static initialisers (backbone F22). The platform test PN-P7 (`AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp`) launches the bundled executable in the headless role and gates on BB-A28's class and thread censuses, idle and after a 10,000-event catch-up; its physical footprint (`footprint -j`) and the dirty memory attributed to WebRTC and the UI frameworks (`vmmap --summary`) are report figures (`AgentBundleGuiReportTests/headlessRoleFootprintReport`; docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-136). | PN-P7 (0.3 W0-11) and BB-A28. If the reported figures exceed the targets, ES moves `FabricCallMedia` and WebRTC into a plug-in bundle (`Contents/PlugIns/`) loaded with `Bundle.load()` only by the UI role (section 5.3). |

The UI role likewise never runs agent-only code paths: `ProcessRuntime(role:)`
builds the same owner components in both roles, and the only role-specific
behaviour is the table in 1.3 (priority, attention source, presence) and the
response routing of 1.8.7.

### 1.3 Ownership choreography

#### 1.3.1 Files and locks (additions to backbone 3.1)

| Path | Class | Writer | Readers | Guard |
|------|-------|--------|---------|-------|
| `agent.sqlite` | single-writer | the agent singleton (holder of `agent.lock`) | app | `agent.lock` |
| `agent.lock` | role lock (agent singleton) | | | `flock` |

There is no poster store and no poster lock: an account's notifications are
presented by its owner from rows in its own power-safe account store (1.8,
PN-B18). Logout's journal removes the account's notifications in its
`wipingLocal` step, after it holds the account's lease and before it deletes
the account directory (1.8.5, 5.2).

#### 1.3.2 Per-account ownership in one process

The backbone's `OwnershipState` (3.3) is driven by this transition table. Every
transition is logged at `notice` with role, generation and reason.

| From | Event | To | Action |
|------|-------|----|--------|
| `observing(.lowerPriority)` (agent) | while the app keeps `app.lock`: the plan changes (agent access 2.4) or the registry changes (`accountsChanged`; not the app's `storeCommitted`) | `observing(.blocked(.outOfScope))`, `observing(.blocked(.stageNotOwnable))` or `observing(.lowerPriority)` again | The attempt reads the scope and the stage again at once, so the published state follows while the app runs; one standby thread blocked on `app.lock` serves every account and outlives the wait that started it, so no change leaves a thread behind. |
| any `observing` state | an attempt reads no registry row for the account (its sign-out or removal finished, EI 1.11) | none: the account's loop ends | The key never comes back (each sign-in makes a new one), so the loop, its slot and its process task end instead of waiting for a change for the life of the process; the process forgets the key, and agent access's relay over it ends once the process forgot the account. |
| `observing(.lowerPriority)` (agent) | `flock(app.lock, LOCK_SH)` returns | `acquiring` | EI's `StoreCustody.check` (EI 1.7), then a blocking acquire of `owner.lock` on the account's lock thread. |
| `observing(.lowerPriority)` (agent) | `flock(app.lock, LOCK_SH)` returns while the account's crash-loop count says three ownerships of this build died at the store's current position before committing a final segment (`agent_account.catch_up_starts ≥ 3`, 1.10.2) | `observing(.blocked)` | `DeliveryProblem.catchUpKeepsFailing` and its health notice; no acquisition (so no recompute and no download) until the store's position digest differs (the app synced past it; re-read on `storeCommitted` and `accountsChanged`) or a process of another build runs (round 3: R3-PERFORMANCE-08). |
| `acquiring` | `owner.lock` held, before the writer is constructed | `acquiring` or `observing` | A yield asked for after the re-check below, while the runtime starts (a `loggingOut`, `retired` or `accessChanged` stage, the agent's `yieldRequested`), is kept and applied the moment the runtime exists, and a plan that leaves the account out by then ends the lease with `planChanged`, so neither is lost to the start (B-7). Registry-stage re-check under the lock: the coordinator re-reads the account's stage from `registry.sqlite` and continues only when it is `active` or `softLoggedOut`; any other stage (`loggingOut(_)`, `retired(_)`, unknown) releases `owner.lock` without opening the writer, and the account leaves the coordinator's set until `accountsChanged` shows it `active` or `softLoggedOut` again (a logging-out account is driven by the journal through `acquireForWipe`, below; EI 5.2 P1, round 2: R2-INTEGRITY-13). A read of the row that fails releases `owner.lock` the same way and is a transient failure (next row). |
| `observing` or `acquiring` | a transient failure on the way to the lease: the account's registry row (the stage check before the lease or the re-check under the lock), the custody check's binding read (EI 1.7 `undecided(.binding(.store(_)))`), the lease's store open or bump, or the owner's first store work (migrations, readers, the first transaction, the inbox) fails `busy`, `io` or with a full disk | `observing(.blocked(...))` | The attempt holds nothing (a lock it took is released, a writer it built is closed), a store failure is shown (`DeliveryProblem.storageUnavailable` with its backbone 5.2 class, from the custody check or the ownership source; an unreadable registry row is logged only), the agent counts no crash-loop start for it (1.10.2), and the coordinator tries again after backbone 4.6's backoff on the continuous clock (`RetryPolicy.decide`, profile `mustSucceed`: 2 s, 4 s, 8 s up to 300 s, jittered, never giving up; the failed attempts are counted in a row and the count starts over at a stop for a condition, a UI role's priority or an owned lease) as well as at the next change, in both roles. No signal says when such a failure passes, and a failed read is never taken for a stage, a key or a lock it did not read: an unreadable row waits as `registryUnreadable`, never as a stage that cannot be owned (C15; CR-W13-163). A failure no wait resolves (a corrupt store or projection, a newer schema, a local fault), an unavailable sealing key (its unlock, wake or answer wakes the loop, EI 1.6) and every refusal for a condition (a missing or locked key, a stage, the scope, an uninitialised store) waits for a change only. |
| `acquiring` | lease granted | `owning(g)` | Re-check `flock(app.lock, LOCK_SH \| LOCK_NB)` (agent only; on failure release and return to observing), in the agent record the ownership attempt for the crash-loop count (1.10.2), run migrations, run EI's `IdentityGate.onAcquire` in the first fenced transaction (it acts only when the boot session changed: outbound Megolm sessions retiring, one-time-key counter jumped, EI 1.7; for a guest it also confirms the gate locally, and for an upgraded guest it makes the gate pending, EI 1.36), build owner components (1.3.5) for the access of the row read under the lock (`AccountContext.access`, 1.3.7), EI's lease-scoped `CustodyMirror` included. |
| `acquiring` | `OwnershipFailure.schemaTooNew` | `observing(.blocked)` | `DeliveryProblem.storageUnavailable(.readOnly)`; no retry until the build changes. |
| `acquiring` | `OwnershipFailure.storeNotInitialized` | `observing(.blocked)` | Wait for `accountsChanged`. |
| `observing(.waitingForYield)` (app) | lock free | `acquiring` | |
| `owning(g)` | `yieldRequested` (agent) | `yielding(.requested)` | Cancel at once every `/sync` request that has received no response byte, whatever its timeout profile (an idle long poll, a repeated long poll, a computed request still waiting): nothing yet proves that the server is working or that the path is alive, and a cancelled request acknowledges nothing (backbone 2.2, 3.3; round 3: R3-PERFORMANCE-01, R3-PERFORMANCE-10). A response that is receiving bytes is finished (download, every segment, the final position) before the owner releases, because its server compute is already paid, while the app works as a reader whose commands the finishing owner imports (ES 1.3.7; round 2: R2-PERFORMANCE-03). Meanwhile the agent publishes its liveness for the escalation rule of 1.3.3 (`agent_account.yield_liveness`, 1.10.2). Then the common teardown below. |
| `owning(g)` | app `applicationShouldTerminate` | `yielding(.terminating)` | Cancel the long poll and finish only the segment in flight (a quitting app does not wait for a server compute; the agent re-requests from the same `since` and continues the same episode, 1.7.5). Then the common teardown below. |
| `owning(g)` | segment boundary and `flock(app.lock, LOCK_SH \| LOCK_NB)` fails (agent) | `yielding(.requested)` | Covers a lost `yieldRequested` (backbone 3.3). |
| `owning(g)` | `StoreFailure.fenced` | `observing(.blocked(...))` then `acquiring` | `fault` log with both generations, teardown (the writer is revoked). |
| `owning(g)` | `accountsChanged` shows the row's access changed from `guest` to `member` (EI 1.36; only the app writes it, while it owns the account) | `yielding(.accessChanged)` | Its own reason, so the `notice` log and FabricHost's `ownership` events (whose `reason` names it) never show the change as another process's request; `agent_account.ownership` stores only the state's code and is unchanged. The `/sync` work is stopped as for `requested` (its `syncStop` is `.requested`: a byte-less request is cancelled, a response that is receiving bytes is finished), then the common teardown, the reconciler's last pass included (`finalPass` is `.run`). A stronger reason that arrives meanwhile (`terminating`, `loggingOut`, `fenced`) replaces it, so a quitting app does not acquire again. Running work is never re-composed in place. |
| `owning(g)` | `accountsChanged` shows the account `retired` (its device was revoked and this owner's token refresher recorded it, EI 1.11, or another process retired it) | `yielding(.retired)` | Its own reason (CR-W12-30). The `/sync` work is stopped as for `requested` (a byte-less request is cancelled, a response that is receiving bytes is finished, so room keys only the old device received reach its store for the new store's salvage), then the common teardown, the reconciler's last pass included. The stage re-check keeps every process from owning the account again, so a new store of the user records its salvage `done` once this lease ended (EI 1.11), and the retired store stops changing. |
| `yielding(r)` | after the `/sync` work above | `yielding(r)` | Common teardown: wait at most 5 s for an in-flight token refresh to commit (EI 1.10), stop the reconciler's loop together with the owner's background work (intent engine, deferred-job drain, the app's bootstrap: each finishes the step or chunk in hand and starts nothing, so a catch-up's backlog never delays what follows; the next owner resumes it from the store, DC 5.5), run the reconciler's last pass (at most 1 s, 1.8.3; skipped for `loggingOut`, whose notifications are removed, never added, 1.8.5), let EI's `CustodyMirror` finish its in-flight Keychain watermark write (EI 1.7), tear down owner components, close the writer. Nothing about the release is recorded. |
| `yielding(r)` | writer closed | `acquiring` when `r` is `accessChanged`; otherwise `observing(.lowerPriority)` (agent) or process exit (app) | Post `ownershipReleased(account)`. For `accessChanged` the coordinator acquires the account again at once in the same process, and the owner is built for the access the row now holds (the member profile, 1.3.7). |

The coordinator implements EI's `WipeLeaseProvider` (EI 1.11, 5.1):
`acquireForWipe(account)` hands the logout journal's `wipingLocal` step the
account's exclusive lease without opening `owner.lock` a second time in the
same process (a second open conflicts with the process's own descriptor,
backbone F1). One order holds for every process (round 3:
R3-NOTIFICATIONS-10): at `stoppingOwners` every process tears down the
account's runtime (EI 1.11) with `YieldReason.loggingOut`: an owner cancels
its `/sync` work at once instead of finishing a response, stops intents, and
skips the reconciler's last pass, so no notification of the account is added
after that point. `acquireForWipe` then obtains the lease: when this process
still holds the lock (its teardown is finishing), the coordinator waits for
the teardown and hands the held lock to the wipe instead of releasing it;
when this process is still acquiring the account (the lock held, its runtime
not yet started), the wipe waits for that runtime and takes its lock the same
way the moment it exists, or, when the attempt ends without a runtime, takes
the lock the attempt released (B-7); otherwise it acquires `owner.lock` itself, first posting `yieldRequested` (a
holder that has not yet read the `loggingOut` stage yields with
`YieldReason.loggingOut`, backbone 3.3), and hands that lock over. A caller
that is cancelled while it waits for another holder gets
`WipeLeaseFailure.cancelled` at once (CR-W9-4). When the account
directory is no longer at its path (another process's journal retired it
before this lease opened `owner.lock`, or while this lease waited for that
journal's lock), `acquireForWipe` fails `WipeLeaseFailure.alreadyWiped`: the
acquisition never creates the directory (backbone 3.2 step 1), and the journal
goes on as for a directory already gone (EI 1.11, CR-W13-71). The stage
re-check above does not refuse this path, because the journal's stage is
`loggingOut(.wipingLocal)` by construction. Holding the lock proves that no
owner, and so no reconciler of the account, remains (round 2:
R2-INTEGRITY-13); only then does `wipingLocal` run
`NotificationWipe.removeDelivered(account:)` and delete the directory (1.8.5,
5.2).

#### 1.3.3 Handover sequences

| Event | Sequence | Budget |
|-------|----------|--------|
| App launches, agent owns | `app.lock`; EI's `CreationRecovery` finishes or undoes each registry row an earlier process left `creating`, reading the creation transaction's own row, before the coordinator acquires anything (local only, no request; a row whose store cannot be read is left for the next launch; nothing to do on almost every launch, EI 1.9); registration reconcile (1.2.3, never blocks the first frame); per account `LOCK_NB` fails, post `yieldRequested`, wait on the lock thread; the agent yields (1.3.2), cancelling a `/sync` request without a response byte and finishing first a response that is receiving bytes, while the app renders from readers and its commands wait in the inbox for the finishing owner's import (ES 1.3.7); the app acquires and issues its first `/sync` from the stored position; that response's window is `unobserved`, so its events are classified by clamped age (1.3.4): a handover of seconds yields live events. | p95 300 ms from launch to `owning` when the agent has no response receiving bytes (a request without a byte is cancelled at the yield); otherwise that response's completion (download, every segment) plus 300 ms (backbone 9.1). |
| Agent shows no yield progress | Escalation by liveness (backbone 3.3): the app measures awake time (`SuspendingClock`) since the agent's last liveness, which is the `yieldRequested` post itself, each change of `agent_account.yield_liveness` (a response byte or a committed segment of the response being finished, published at most once per second, 1.10.2) and each commit it observes in the account store; when that exceeds twice the idle deadline (2 × 60 s, ES 1.2.1) while the agent finishes a response that is receiving bytes, and 10 s otherwise (backbone 3.3; a yielding agent keeps no request without a byte): holder record (role `agent`), `RunningProcessProbe` confirms the pid runs this bundle's executable with activation policy `.prohibited` (the headless role, never the UI; the instance-id fallback of 0.3 W0-12), `SIGTERM`; launchd restarts it (F-PN4); the new instance sees `app.lock` and observes. The app shows "Waiting for Fabric's background helper" meanwhile and keeps accepting commands. | |
| App quits | The open sheets first, in `FabricApplication` (backbone 3.3, App quits), so no route of Quit is refused by AppKit; then `applicationShouldTerminate`: if background delivery is unavailable, the quit sheet of 1.10.4 first; then the shown account's typing stops are queued and the cancels of verification flows the quit closed recorded; then every call is ended while the app still sends for its account, a placed, answered or held call hung up and an invite ringing here left to ring on the person's other devices (leaving is not declining), and the quit waits for the hang-ups at most 2 s (`AccountCalls.quitHangUpBound`): a hang-up still unsent then stays in the account's inbox, which the agent sends once it owns the account (p95 1 s after the quit; `callHangUpTheQuittingAppLeftInTheInboxIsSentOnceByTheAgent`); then per account: yield, the accounts in parallel, each teardown waiting at most 5 s for a token refresh already on the wire (`refreshSettleBound`, so its answer is kept, EI 1.10) and 1 s for the reconciler's final pass; then exit. Quit ends within a fraction of a second with nothing on the wire, and within about 8 s at worst (an unanswered hang-up, then a refresh on the wire). Quit never waits for the person's answer to the system's notification-permission alert: a request still waiting ends at once on the quit, as `abandoned`, nothing is recorded of it and the next activation asks again; the agent's stop does the same. Whatever is still waiting, the quit sheet's facts are read for at most 2 s, and the process ends at most 10 s after the quit was decided (backbone 3.3, App quits). Closing the window does not quit (`applicationShouldTerminateAfterLastWindowClosed` is false), and the app hands its accounts to the agent only by quitting, so these are every way a call's window goes while the app ends. The agent, which runs no window, hangs up once per lease every call this Mac placed or answered that nothing settled (`OrphanCallHangUps`: told by `event_txn`, skipping a room whose call signal is still to be sent and an unanswered invite more than 5 minutes past its lifetime), so a call whose app crashed or was killed ends for the other side as soon as the agent owns the account. Nothing about notifications is handed over: the next owner's reconciler sees the same delivered list and the same presented rows (1.8.5). | p95 1 s until the agent's first segment commits. |
| App crashes or is killed | Kernel releases `app.lock` and every `owner.lock`; the agent acquires within 1 s and classifies its first response by clamped age (1.3.4). | p95 1 s. |
| Agent crashes | launchd restarts it (throttle 10 s); while the app runs nothing changes; otherwise the new agent acquires and classifies by clamped age. | |
| Machine sleeps | `willSleep`: the owner cancels the long poll (acknowledges nothing, backbone 2.6); grace timers pause with `SuspendingClock`; ring deadlines keep running on `ContinuousClock` (a lifetime is real time). | |
| Machine wakes | `didWake`: the network epoch increments at once with cause `wake` (cancels in-flight requests without a response byte, a computed one included, never one receiving bytes, ES 1.3.7), retry attempts reset, sync at once. The first response's window spans the sleep (`ContinuousClock`), so it exceeds 120 s and its events are classified by clamped age (1.3.4). | First segment within 2 s of a satisfied path. |
| Network lost and back | No ownership change. The coordinator's connectivity gate holds requests; on a satisfied path the long poll restarts at once. A short outage keeps the window under 120 s, so its events are live; after a long one (a flight with the lid open) the window exceeds 120 s and events older than 120 s get catch-up limits (attack R1-P14), still each notified once. | |
| Logout of one account | EI journal: at `stoppingOwners` every process tears the account's runtime down without a last reconciler pass; `wipingLocal` obtains the lease through `acquireForWipe` (1.3.2), so no owner component of that account (reconciler and `CustodyMirror` included) remains; under the lease it runs `NotificationWipe.removeDelivered(account:)` (prefix removal, 1.8.5) and then deletes the directory; `accountsChanged`. | |
| macOS logout or shutdown | launchd sends `SIGTERM`; the agent yields. | |

#### 1.3.4 Arrival classification

Every notification candidate is classified `live` (one individual
notification) or `catchUp` (the limits of 1.7.5). The requirement allows flood
limits only for events that waited while nothing observed the account. Wall
clocks cannot decide this (Law 14), a persisted record of how the previous
owner left can go stale (attacks R1-IC-03, R1-B4), and tuwunel's `unsigned.age` is
measured against the sending server's clock (backbone F21). So the classifier
uses only evidence the receiving process measures itself:

- the response's `ObservationWindow` (backbone 2.3), measured by DC's
  `SyncEngine` on `ContinuousClock`: `continuous(span)` when `since` came from a
  response this engine instance received, or from one whose machine receipt DC
  stored with `since` in this boot session (`span` = time between the two
  receipts, sleep included; the machine's continuous clock is one clock for
  every process, so an acquisition, a crash or a relaunch keeps the window,
  DC 6.3 step 4, CR-W13-4), `unobserved` otherwise (another boot session, a
  receipt never stamped, a continuity loss);
- each event's `EventAge` at receipt (backbone 3.7): `unsigned.age` clamped
  below at zero and, with a `continuous` window, above at `span`;
  `.unknown(.notReportedByServer)` when absent.

```swift
/// How a candidate is presented (FabricNotify; persisted as notify_candidate.arrival).
package enum ArrivalClass: Int, Sendable, Equatable {
    /// One individual notification with its own sound.
    case live = 1
    /// Subject to the catch-up limits of 1.7.5.
    case catchUp = 2
}

/// The pure classifier (FabricNotify).
package enum ArrivalClassifier {
    /// Live when the window proves the event waited at most `liveBound` (120 s); otherwise by clamped age.
    static func classify(_ evidence: ArrivalEvidence, liveBound: Duration) -> ArrivalClass
}

/// What the placing transaction knows about how long an event waited.
package enum ArrivalEvidence: Sendable, Equatable {
    /// Placed by a sync response with this window and this clamped age.
    case stream(ObservationWindow, Knowledge<EventAge>)
    /// Placed by a pagination page, gap fill, bootstrap chunk or island merge: age only.
    case fetched(Knowledge<EventAge>)
}
```

| Evidence | Class |
|----------|-------|
| `stream(.continuous(span), _)` with `span ≤ 120 s` | `live`: every event of the response reached the homeserver at most `span` before this process received it, whatever its age says |
| `stream(.continuous(span), age)` with `span > 120 s`, `stream(.unobserved, age)` or `fetched(age)`: known clamped age ≤ 120 s | `live` |
| same, known clamped age > 120 s | `catchUp` |
| same, unknown age | `catchUp` (nothing proves it is young) |

Consequences, each covered by a test in 4.2:

| Situation | Result |
|-----------|--------|
| Normal operation (long polls of up to 30 s) | every event live, ages ignored |
| Handover app ↔ agent | the first response's window runs from the receipt the previous owner stored with the position, seconds: every event is live, whatever its age says or whether the server sent one (W13.1's `spec-minimum` sweep: a server may leave `unsigned.age` out, and then an `unobserved` window put a handover's events under the catch-up limits) |
| App crash, agent takes over within 1 s | as handover |
| Sleep of 30 s / overnight | window under / over 120 s: live / overnight events catch-up, fresh events live |
| Awake network outage of 90 s / 3 hours | live / events older than 120 s catch-up (attack R1-P14) |
| Nobody owned the account overnight (agent unavailable, could not read the key, crash-looping) and the app acquires in the morning | the window from the receipt the last owner stored is the night, over 120 s: overnight events catch-up, by age (attacks R1-IC-03, R1-B4); after a reboot `unobserved`, the same |
| Gap filled hours later by notification gap fill or by the user scrolling | `fetched(age)`: old events catch-up or too old (1.7.5) |

The first response of a new store (`SkeletonKind.initialLogin`) establishes
each room's notification horizon (1.7.3) and nothing in it notifies or rings;
it needs no class.

#### 1.3.5 Lease-scoped components and cache invalidation

Built after acquisition from the `FencedWriter`, destroyed before the writer
closes; none can outlive its generation (backbone 3.5):

| Component | State it holds | Rebuilt from |
|-----------|----------------|--------------|
| `LedgerDeadlines` (one actor, one pending deadline set, one job kind `notify.deadlinesDue`) | decryption grace per live undecryptable candidate (`SuspendingClock` arrival instant, 8 s); context grace per undetermined candidate and per message held for its sender's device list (`SuspendingClock`, 30 s); update grace per shown placeholder whose update the ledger holds for its sender's device list (`SuspendingClock`, 30 s, 1.7.6); the next ring re-alert per ringing call (`SuspendingClock`, every 25 s of awake time from its present decision, 1.9); ring ends (`ContinuousClock`); verification-alert expiries (1.7.3) | grace: nothing (candidates without an instant, from a previous owner, take the conservative path of 1.7.6); context: `notify_candidate` rows in `awaitingContext` (deadline restarts); update: `notify_candidate` rows in `placeholderShown` whose event decrypted (read once per lease; deadline restarts); re-alerts: `notify_ring` rows in `ringing` (first re-alert 25 s after the new owner's first committed segment); rings and alerts: `notify_ring.ends_at` and `notify_alert.expires_at`, `ServerInstant`s on the homeserver clock (backbone 3.7), compared with the `Date` header of the new owner's first response (1.9); an alert's expiry is placed on the continuous clock anew at every pass from the homeserver's time then, so a later `Date` that moved the homeserver's time ahead brings it nearer (CR-W13-158) |
| `PresentationReconciler` | the instant (`SuspendingClock`) at which this instance first saw each `pending` row, for the stale-add rules of 1.8.3; rows pending when it starts count as already stale | `notify_presented` |
| `AccountFreshness` (CR-W13-164, CR-W13-169) | the sync engine's last freshness report, whether its answers are errors (`SyncHealth.serverTrouble`), the coordinator's connectivity of the account's homeserver in the order it published it (`ServerLink`: `pathLost` from its `pathUnsatisfied` through the `unknown` of the path's return until its next answer, ES 1.3.7), whether the engine's latest word is its own `offline` with no sign of an answer since, the process's path and the `StreamStanding` last reported to `RuntimeEnvironment.freshness` (the app's `FreshnessBoard`); the engine's `SyncWatch` of every run and two lease children, following `ProcessConditions` and `RuntimeNetwork.connectivity`, feed it, and each run reports its health from scratch, `healthy` once it has indexed its first answer, so a later run clears what an earlier one reported (DC 6.3 "Who reports freshness") | nothing: the new lease's engine reports `neverLoaded` or `catchingUp` at its start, and the path and the homeserver's connectivity are read when the followers start |
| `SyncEngine`, `IntentEngine`, `TokenRefresher` and its `ProactiveRefreshTimer` (EI 1.10), crypto services, EI's `CustodyMirror` (its in-flight Keychain write finishes before the writer closes, EI 1.7) | backbone 3.4 | the store (the refresh schedule from `credentials.refresh_due_at`, the watermark from `identity_binding`) |
| Values other parts of the process keep over the lease, attached to it through `AccountRuntime.leaseScoped(_:build:)` (one per type; today DC 7.4's `PaginationController` of the app's timelines and of `FabricHost`'s `paginate` line, which both build with `AccountRuntime.paginationController(sender:time:)` over the lease's own decryption service, CR-W6-7, DC 8.5's `ThreadLoader` of the app's threads panel, built with `AccountRuntime.threadLoader(sender:time:)`, CR-W5-8, and DC 8.8's `EventLoader` of the app's timelines and thread list, built with `AccountRuntime.eventLoader(sender:time:)`, CR-W10-7) | whatever the value holds over the lease's writer, readers and feed | built at the lease's first call; dropped when the teardown begins, after which a call answers `leaseEnded` and its caller acts as if it did not own the account |

A part outside the runtime never keeps a value built over the lease's
components itself: kept there, it would hold them until that part's next call
noticed the new lease, and the census of 1.15 would report them as outliving
their lease (the host's first `paginate` line did that).

Non-owner processes keep only reader caches keyed by `StoreVersion`
(backbone 3.5). PN keeps no cache of push rules, push context, receipts or
candidates: the ledger reads them inside its transaction.

#### 1.3.6 Sleep, wake, network and session events

```swift
/// Operating-system events the runtime reacts to (declared in FabricRuntime, implemented by
/// `WorkspaceSystemEvents` in FabricPlatform over NSWorkspace notifications and one NWPathMonitor).
package protocol SystemEvents: Sendable {
    /// Sleep, wake, session and path changes in arrival order; a tracked stream, so the runtime's loop over it is a
    /// tracked wait (backbone 3.7, CR-W13-57).
    func events() -> TrackedStream<SystemEvent>
}

/// One operating-system event.
package enum SystemEvent: Sendable, Equatable {
    /// `NSWorkspace.willSleepNotification`.
    case willSleep
    /// `NSWorkspace.didWakeNotification`.
    case didWake
    /// Fast user switch away or screen lock (`sessionDidResignActive`, screen-lock distributed note).
    case sessionInactive
    /// Back to this session, unlocked.
    case sessionActive
    /// `NSWorkspace.screensDidSleepNotification`: every display is asleep.
    case displaysAsleep
    /// `NSWorkspace.screensDidWakeNotification`.
    case displaysAwake
    /// The single `NWPathMonitor` reported a new status.
    case path(PathStatus)
}

/// Network path status as the runtime needs it.
package enum PathStatus: Sendable, Equatable {
    /// `NWPath.Status.satisfied`.
    case satisfied
    /// `.unsatisfied` or `.requiresConnection`.
    case unsatisfied
}

/// System-wide time since the last user input in this login session (declared in FabricCore beside
/// `AttentionFacts`, implemented by FabricPlatform's `SystemInputIdle` over
/// `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: <any input>)`, which
/// needs no permission and no event monitoring; `FabricHost` drives a test double).
package protocol InputIdleSource: Sendable {
    /// Seconds since the last keyboard, pointer or trackpad input anywhere in the session, read now.
    func idleNow() -> Duration
}
```

- `didWake` and `path(.satisfied)` after `unsatisfied` reach the coordinator's
  network-epoch logic (ES 1.3.7: wake increments at once, the other causes are
  debounced 2 s; every cause cancels every request that has received no
  response byte, whatever its profile, and never one receiving bytes; a long
  poll repeated with an escalated first-byte deadline stays a long poll;
  round 3: R3-PERFORMANCE-01) and the
  sync engine restarts its long poll at once; attempts reset at most once per
  60 s (backbone 4.6). Neither event is recorded: the next response's
  observation window carries the elapsed time (1.3.4).
- `sessionInactive` and `displaysAsleep`: the published `AttentionFacts.session`
  becomes `inactive` (until `sessionActive` and `displaysAwake` both hold), so
  nothing is focused (1.7.9) and receipts stop (1.11.3); delivery continues
  (macOS shows them on return).
- Input recency is never published as a conclusion and never limited to
  Fabric's own windows: the consumer of `AttentionFacts` (the writer at
  `BEGIN`, the `ReceiptGateDriver` at each evaluation) refreshes
  `AttentionFacts.lastInput` to the later of the published instant and
  `now − InputIdleSource.idleNow()`. A user who reads the open room without
  touching Fabric but uses the mouse or keyboard anywhere in the session is
  attentive; a user who touches nothing is idle by the clock, whether or not
  anything republished (attack R1-B2; round 2: R2-NOTIFICATIONS-06).
- Presence follows the person's attendance (`PresenceAttendance`, FabricSync;
  one per process in `RuntimeEnvironment.attendance`): in the app, present
  while the system-wide input idle time is under 10 minutes, the session is
  unlocked and in front and the Mac awake, away otherwise; the agent's is away
  throughout. The process feeds it `sessionInactive`, `sessionActive`,
  `willSleep` and `didWake` (a test copy with a stand-in person ignores them,
  `AttendanceSession.standIn`). Every request reads it fresh; in the app a
  process helper also judges it on a timer, but only while some account needs
  a change told at once (a user who shows when online, on a server whose
  reports show it keeps presence, `setDemand`): one deadline at the instant the
  idle time reaches 10 minutes while present, and while away for want of input
  a re-reading every 30 seconds with 10 seconds of leeway
  (`SleepLeeway.upTo`), so a Mac left alone overnight wakes for it at most
  twice a minute. Locked or asleep, presence off, a server without presence or
  no account: no timer at all. A user who shows when online has `/sync` carry
  `online` while present and `unavailable` while away (the agent's therefore
  `unavailable`, never `online`); a hidden user's carry `offline` (F-PN9). In
  the app each lease of a full account also sends one `PUT /presence` per
  change of the attendance (`AttendancePresence`), only for a user who shows
  when online and only once the account's reports show the server keeps
  presence; the agent sends none.


Change record CR-W3-3: `SystemEvent.path` carries the primary interface (`NWPath.availableInterfaces.first`) alongside the satisfied or unsatisfied status, because the request coordinator starts a network epoch when the primary interface changes (ES 1.3.7).

#### 1.3.7 Guest accounts in both roles

A guest account (EI 1.36, owner decision 13) is owned, handed over, notified
and removed like any account. Both roles build its owner from the guest
profile, chosen from `AccountContext.access` while the owner is built (the
row is re-read under the lock, 1.3.2), so a guest owner never contains work
that would send an operation outside `guest_access.md`'s list. FabricNet
refuses such an operation for a guest token anyway (ES 1.3.7); in a guest
owner that refusal is a defect, logged at `fault`.

```swift
/// Which work an owner composes (FabricRuntime), chosen from the account's access when the owner is built.
package enum AccessProfile: Sendable, Equatable {
    /// Everything backbone 10.3 registers.
    case member
    /// Only work whose every request is on `guest_access.md`'s list (EI 1.36, DC 9.10).
    case guest
}
```

| Part | Member | Guest |
|------|--------|-------|
| Intent kinds and command handlers | backbone 10.3 | the same set, so no creator meets an unregistered kind and no command row holds a lane; DC's guest variants (DC 9.10); `edge.profileEdit` runs for `displayname` only, and the name typed on the guest page is its first intent, queued at creation (EI 1.36) |
| Bootstrap | the checklist drivers `IdentityGateDriver`, `DeviceKeysDriver`, `CrossSigningDriver`, `RetiredSessionsDriver` (its devices read from the registry before the first transaction, EI 1.11), the `heldVerificationsSigned` driver and `BackupDecidedDriver`; `CrossSigningReadinessLoop` (which also re-checks `heldVerificationsSigned`, EI 1.12) and `BackupDecisionLoop` (which evaluates `backupDecided` again once the version read, `m.key_backup` or a held key moves it, EI 1.12, CR-W8-14); DC's room bootstrap (`BootstrapLoop`, app only) | `IdentityGateDriver` and `DeviceKeysDriver` only, so a guest evaluates `identityGateConfirmed` and `deviceKeysPublished` as EI 1.12 says: the gate driver's condition already holds, since `onAcquire` confirmed the guest's gate from local evidence earlier in the same transaction, and it never starts `e2ee.confirmIdentity`; DC's room bootstrap as for a member |
| Deferred jobs | backbone 10.3, with EI's `e2ee.salvageRetired` and DC's `sync.carryHeld` (app only, member owners only, EI 1.11, DC 9.10) | without `e2ee.backupUpload`, `e2ee.backupRestore`, `e2ee.answerSecrets`, `e2ee.salvageRetired` and `sync.carryHeld` |
| Identity gate | `e2ee.confirmIdentity` after a boot-session change | confirmed locally in the same transaction (EI 1.7) |
| Ledger, poster, reconciler, notification gap fill, counts | 1.7, 1.8, DC 11 | unchanged: their inputs arrive by `/sync` and `/messages`; the rules are the server's `m.push_rules` or, while none has arrived, the spec's defaults (`PushRuleset.specDefaults`) |
| Receipt gate (1.11.3) | DC's marker commands, published | the same commands; DC holds them locally (DC 9.10), so reading withdraws notifications and lowers counts at once and nothing is sent |
| Notification responses (1.8.7) | Reply, Mark as Read, Accept, Decline, call Decline | the same actions: Reply and call Decline send through `PUT /send`, Accept joins by room ID (DC 9.10), Decline leaves, Mark as Read is held locally. Accept stays offered on an invite whose room's guest access is unknown (an invite's stripped state rarely carries `m.room.guest_access`); the server must refuse the join unless the room allows guests, and that refusal reaches the user as the `responseNotSent` alert with ES 1.4.7's sentence ("This room doesn't allow guests."), the invite kept |
| Notification settings (1.12) | push-rule edits, local preferences | the local preferences only ("Notifications on this Mac", privacy, background delivery); push-rule edits are not offered, because `/pushrules` is not on the list |
| Presence | the user's choice as `set_presence`, the explicit status outbox | `set_presence` only (sync is listed); the explicit status is not offered |
| Agent role | backbone 10.3 without the app-only drains | the same profile, read from the row at each acquisition; the agent never runs the upgrade or its recovery (EI 1.36), and a token rejection it sees while the store holds a `guest_upgrade` row moves the account to `softLoggedOut(.upgradeInterrupted)`, never `retired` (EI 1.10), so the app's next acquisition still finds the account and its journal |
| Verification requests (1.7.3) | presented by the owner that receives them | the same: a guest answers SAS requests from other people by either transport (EI 1.24), so the agent records the flow and presents the request exactly as for a member (the same title, body and Verify action, nothing marking a guest; decided under owner decision 13's delegation), and its Verify action opens the app |
| Registration standing (1.2.3) | every `active` row | the same: a guest's notifications need the agent like anyone's |

#### 1.3.8 The silent posting profile (agent access)

Beside the access profile, each episode's owners are built with a posting
profile (FabricNotify, agent access 2.4, CR-W12-59), which the process's
standing chooses: `ServingStanding` plans `own(OwnershipPlan(scope:posting:))`,
and `ProcessRuntime.apply(_:)` hands the plan to the coordinator, which yields
an owned account with `YieldReason.planChanged` when the scope leaves it out or
its profile changes, and acquires it again at once when it is still in scope
(CR-W12-93 (1)).

```swift
/// How an owner posts the ledger's notices (FabricNotify), chosen by the process's standing for each episode.
package enum PostingProfile: Sendable, Hashable {
    /// The ledger presents as the account's notification preferences say.
    case standard
    /// The ledger presents nothing; every candidate is suppressed with the horizon advanced.
    case silent
}
```

A `silent` owner (the agent serving on demand with background delivery off)
runs sync, decryption, intents and token refresh as any owner. The profile
reaches the ledger through `LedgerConfiguration.posting`: its pass reads the
account's `DeviceDelivery` as `.off`, so step 8 decides every candidate
`suppressed(.deviceDeliveryOff)` with each room's horizon advanced, and the
poster and reconciler have nothing to present (no separate suppression code,
CR-W12-93 (3)). Turning background delivery on later therefore never posts what
a silent owner placed. `HealthNoticer` wants no health notice while the plan is
`silent` and withdraws the ones shown (CR-W12-93 (9)). Agent access's own
notices are not the ledger's (agent access 2.7).

Handover, sleep and wake, the startup machines and the logout order are
unchanged; an agent of an older build never owns a guest (`schemaTooNew`) and
never advances a guest's logout journal, whose steps are stored under codes it
decodes as unknown (1.4, EI 1.11). When
an upgrade lands on another device, or the guest's user signs in again as a
member (EI 1.9), the new account's row becomes `active` in the
compare-and-set that retires the guest (EI 1.8), so the coordinators of both
roles see one `accountsChanged` in which the guest stops being ownable and
the new account starts being ownable. The app finishes or undoes every row an
earlier process left `creating` when its runtime starts, before its
coordinator acquires anything (EI 1.9 `CreationRecovery`, 1.3.3), so such a
row never waits for the guest it replaces to be acquired again. When the upgrade turns the row's access into `member`, the app's
coordinator re-composes its owner: it yields with `YieldReason.accessChanged`
and acquires again at once (1.3.2); the agent, which owns no account while
the app runs, builds a member owner at its next acquisition.

### 1.4 Version skew and schema migration

Both roles are the same executable with one build ID; skew exists only while
an old headless process outlives an update of the bundle on disk.

| Scenario | Behaviour | Why it is safe |
|----------|-----------|----------------|
| Update installed while the app is closed and the old agent runs | Branch `restartOnUpdate` (primary: launchd starts a rebuilt executable without re-registration, 0.3 W0-7, F-PN22): the old agent's 5-minute safety pass (and a `DispatchSource` vnode watch on `Contents/Info.plist`) reads `FabricBuildID` from disk; when it differs from the running build, at its next segment boundary the old agent yields like a `SIGTERM` stop and exits 0, launchd starts the new build (within 10 s, its throttle between launches, F-PN28), and `DeliveryProblem.agentOutdated` with the health notice "Fabric was updated. Open Fabric once to keep notifications working when it is closed." is raised only if no agent of the disk build reports within 20 s: a delivering agent (an episode posting `standard`) that stops for an update, while the app does not run, hands the agent-scope notice `fab1.h.agent` to the notification center with a 20 s one-time trigger before it exits (`PresenterUpdateNotice`, `PresentationTiming.after`), and every agent withdraws that identifier, delivered or still waiting, as it starts, so the notice shows only when no agent came back. While the app runs, its registrar puts this build's item in place of the other build's (step 4) and publishes `updating` while it waits for this build's agent: the window says "Fabric is updating its background item." (`agentOutdated`), and, when the wait (30 s, step 6) ends without the agent, `notRunning(.noLiveAgent)`, whose banner says the background item is not running and opens the notification settings. Branch `keepRunningUntilAppOpens` (kept for a macOS that refuses the new executable, F-PN3): the old agent keeps running its loaded code and keeps delivering, and raises `agentOutdated` at once. | Under the first branch an exit would leave no agent until the app re-registers (F-PN3), so the notice is posted while delivery still works; under the second the skew window is seconds and nothing is lost, because ownership and posting resume from the store (1.8.5). |
| New app launches while the old agent owns accounts | Registration reconcile first (1.2.3 step 4): the old agent has yielded because `app.lock` is held; `unregister()` (it exits, F-PN4), `register()`, verify. Only then the app acquires and migrates. | No old process holds a lease when migrations run. |
| Unregister fails | The app still yields the old agent, acquires and migrates; the old agent's next acquisition fails `schemaTooNew` or `min_reader_build` (backbone 3.2 step 3) and it observes; `notRunning` banner. | The fence and the schema check stop an old writer whatever the registration does. |
| Downgrade (older app opens a newer store) | `schemaTooNew`: read-only, banner, `DeliveryProblem.storageUnavailable(.readOnly)`; the re-registered older agent observes with the same problem; nothing is written or deleted (backbone 5.4). | |
| The new agent acquires before the new app (app crashed right after re-registration, or `restartOnUpdate`) | The agent is the same build, so it runs schema steps under its lease (backbone 3.8); data transforms are deferred jobs with `DrainPolicy.anyOwner` in bounded chunks, each declaring a `DataJobReadiness`, and every job whose rows the notification path reads (ledger inputs, `PushContextSource`, `LedgerReadModel`, `ReadPosition`, counts) is `consumersCorrectMeanwhile` (DC 2.6, 5.5). | The agent never waits for the app to finish a migration, and the ledger decides correctly at every chunk boundary (round 2: R2-INTEGRITY-14). |
| Two copies of one channel at different paths (or a moved bundle) | `app.lock` lets one UI run; at launch it writes the stamp with its own path and re-registers when the stamp path was not its own (1.2.3 steps 4 and 6); the agent that registration starts reads its own path and runs; an agent still running from the other copy reads another path, is `dormant(.notTheRegisteredCopy)` and idles without unregistering (1.2.4). | One syncing agent, from the bundle the user last opened; verification accepts only a `running` agent of this build, so a dormant one is never reported as delivering (round 3: R3-NOTIFICATIONS-01). |
| Old agent and the new app share the non-fenced databases (`inbox.sqlite`, `registry.sqlite`, `agent.sqlite`) | Backbone 3.8: those databases evolve additively; the old agent decodes unknown registry stages as `AccountStage.unknown` (that account: `agentOutdated`). The inbox never refuses an old writer: its `min_writer_build` is pinned at 0 and every command row carries its kind and `payload_version`, so a notification reply received by the old agent's process is always committed to the inbox and imported exactly once (1.8.7). A command of a kind (or payload version) the old agent does not know, written by the new app, is left in the inbox by the old importer, without tombstone or intent, holding its lane, and is imported in order by the first owner that knows it (backbone 4.2); nothing is parked. The same rule covers intent rows in the account store: an owner neither runs nor writes an intent whose kind or payload version it does not know (backbone 4.2, round 3: R3-INTEGRITY-10), so an old agent that acquires after a failed unregister never transmits a newer build's intent without its gates. `registry.sqlite` and `agent.sqlite` keep `min_writer_build`, raised only when an old writer's rows would be wrong. Guest accounts raise nothing: an old `RegistryJournalRunner` would run a guest's post-wipe steps as a member's (`/logout`, no leaves), so a guest's journal steps are stored under their own codes, which the old agent decodes as `AccountStage.unknown` at every read, shows as `agentOutdated` and never advances (EI 1.11). That also holds for an old agent that opened the registry before the first guest existed, which a bound checked when the database opens would not stop. | An old process never fails an insert, never misreads a new code, and never loses or reorders a reply (attack R1-IC-09; round 2: R2-INTEGRITY-08, R2-INTEGRITY-11). |

Notifications need no version handling: presented rows live in the account
store under the `notify` module, so an old build that cannot read the module
cannot own the account and therefore cannot post (backbone 3.8); there is no
cross-process reader of presentation data.

### 1.5 Communication between the app and the agent

| Need | Mechanism | Durable part |
|------|-----------|--------------|
| Data of any kind | The stores (account store, inbox, `agent.sqlite`, `registry.sqlite`, `ui.sqlite`) | everything |
| Wakeups | Backbone `ProcessSignals` over `DistributedNotificationCenter`, payload-free, `deliverImmediately` (F13, F-PN6) plus PN's additions (PN-B3, PN-B19) | none needed: the 5-minute safety pass, activation and wake re-read every store |
| Ownership requests | `yieldRequested`, `flock`, escalation `SIGTERM` (backbone 3.3) | none needed: the next owner measures its own evidence (1.3.4) |
| Agent status for the app | `agent.sqlite` rows (1.10.2), `agentStatusChanged` | yes |
| Notifications | None: both roles present through the same bundle identifier; whichever owns an account presents and withdraws its notifications (1.8) | the account store |
| User actions from notifications | `CommandSubmitter` into the account's inbox (backbone 4.2) from whichever process received the response | yes |
| Opening the UI on a destination from the headless role | `ActivationRelay` (1.8.7): an `activation_request` row in `agent.sqlite`, the signal `activationRequested`, and a launch of a fresh UI-role instance | the request row (the destination is resolved from the store by the UI) |
| Requests needing the user present (authorisation prompt, keychain approval, log export) | The UI role does them itself at activation; log export uses a request row (`ui.sqlite`) and `logExportRequested` | yes |

No XPC service is used. An XPC message is a second data path that is lost when
either side dies; every failure of C1 and N1 came from decisions carried by
transient messages. Here a lost signal costs at most the safety-pass latency,
never a decision.

### 1.6 Push evaluation (FabricPush)

#### 1.6.1 Data model

```swift
/// The user's push rules decoded rule by rule from `m.push_rules` (FabricPush).
package struct PushRuleset: Sendable, Equatable {
    /// `override` rules in server order; `.m.rule.master` is evaluated first wherever it appears.
    package let override: [PushRule]
    /// `content` rules.
    package let content: [PushRule]
    /// `room` rules (rule ID is the room ID).
    package let room: [PushRule]
    /// `sender` rules (rule ID is the user ID).
    package let sender: [PushRule]
    /// `underride` rules.
    package let underride: [PushRule]
    /// Kinds this build does not evaluate (for example `postcontent`), kept verbatim for round trips.
    package let unevaluatedKinds: [RawJSON]
}

/// One push rule.
package struct PushRule: Sendable, Equatable {
    /// Rule ID; server-default IDs start with a dot.
    package let ruleId: PushRuleId
    /// Whether it can match.
    package let enablement: RuleEnablement
    /// The rule's conditions in order (predefined for room, sender and content kinds).
    package let conditions: [PushCondition]
    /// The rule's actions.
    package let actions: PushActions
}

/// Whether a rule participates.
package enum RuleEnablement: Sendable, Equatable {
    /// `enabled: true`.
    case enabled
    /// `enabled: false`; never matches.
    case disabled
}

/// One condition; unknown and malformed ones are kept, never dropped.
package enum PushCondition: Sendable, Equatable {
    /// `event_match` glob on a dotted path (word-boundary semantics for `content.body`).
    case eventMatch(key: DottedPath, pattern: GlobPattern)
    /// `event_property_is` exact scalar match.
    case eventPropertyIs(key: DottedPath, value: ScalarJSON)
    /// `event_property_contains` exact scalar membership in an array.
    case eventPropertyContains(key: DottedPath, value: ScalarJSON)
    /// Deprecated `contains_display_name` (still evaluated for user-defined rules).
    case containsDisplayName
    /// `room_member_count` with its comparison.
    case roomMemberCount(MemberCountPredicate)
    /// `sender_notification_permission` with the `notifications` key.
    case senderNotificationPermission(key: NotificationPowerKey)
    /// A kind this spec version does not define: never matches (spec).
    case unknown(RawJSON)
    /// A known kind with invalid parameters: the whole rule is skipped and logged once.
    case malformed(RawJSON, JSONDecodingError)
}

/// The effect of a matched rule; historical `dont_notify` and `coalesce` are stripped (spec).
package struct PushActions: Sendable, Equatable {
    /// Whether the rule notifies.
    package let notify: NotifyAction
    /// The `sound` tweak.
    package let sound: SoundTweak
    /// The `highlight` tweak.
    package let highlight: HighlightTweak
    /// Other tweaks, verbatim.
    package let otherTweaks: JSONObject
}

/// `notify` present or not.
package enum NotifyAction: Sendable, Equatable {
    /// The actions contain `notify`.
    case notify
    /// No `notify` action.
    case silent
}

/// The `sound` tweak.
package enum SoundTweak: Sendable, Equatable {
    /// Absent.
    case none
    /// `default`.
    case standard
    /// `ring`.
    case ring
    /// Any other name, kept for the log; presented as `standard`.
    case named(String)
}

/// The `highlight` tweak (absent means plain; present without value means highlight).
package enum HighlightTweak: Sendable, Equatable {
    /// Highlight.
    case highlight
    /// No highlight.
    case plain
}
```

#### 1.6.2 Context and three-valued evaluation

```swift
/// Facts about the room and the user that conditions read (built by DC's `PushContextSource`
/// inside the transaction; never cached, backbone 3.5).
package struct PushEvaluationContext: Sendable {
    /// The account's user ID.
    package let ownUserId: UserId
    /// The user's display name in this room (for `contains_display_name`).
    package let ownDisplayName: Knowledge<UserText>
    /// Joined members (`m.joined_member_count` of the room summary).
    package let joinedMemberCount: Knowledge<Int>
    /// The sender's effective power level (room version rules, v12 creators above every integer).
    package let senderPower: Knowledge<EffectivePower>
    /// Levels required per `notifications` key (default `room: 50`).
    package let notificationPowers: Knowledge<NotificationPowers>
}

/// Result of evaluating one event.
package enum PushDecision: Sendable, Equatable {
    /// A rule matched and notifies.
    case notify(NotifyPresentation)
    /// A rule matched without `notify`, or no rule matched.
    case silent(SilentCause)
    /// A higher-priority rule could not be decided because context is missing; `provisional` is
    /// the decision obtained by treating unknown conditions as matching (used only after the
    /// context grace of 1.7.6).
    case undetermined(missing: Set<ContextNeed>, provisional: ProvisionalDecision)
}

/// How a notifying event is presented.
package struct NotifyPresentation: Sendable, Equatable {
    /// The matched rule.
    package let rule: PushRuleId
    /// Its sound tweak.
    package let sound: SoundTweak
    /// Its highlight tweak.
    package let highlight: HighlightTweak
}

/// Why an event is silent.
package enum SilentCause: Sendable, Equatable {
    /// This rule matched without `notify` (mute, suppress_notices, member events, reactions, edits).
    case rule(PushRuleId)
    /// No rule matched.
    case noRuleMatched
    /// The sender is the user (never evaluated further).
    case ownEvent
    /// The sender is in `m.ignored_user_list`.
    case ignoredSender
}

/// Context the evaluator lacked.
package enum ContextNeed: Sendable, Hashable {
    /// Power levels or the create event of the room.
    case powerLevels
    /// The joined member count.
    case memberCount
    /// The user's display name in the room.
    case displayName
}

/// The decision used when context stays missing past the grace (unknown conditions as matches).
package enum ProvisionalDecision: Sendable, Equatable {
    /// Notifies with this presentation.
    case notify(NotifyPresentation)
    /// Silent.
    case silent(SilentCause)
}

/// The pure, total evaluator shared by every process and by DC's counts.
package struct PushEvaluator: Sendable {
    /// Evaluates `event` (decrypted clear event when available, otherwise the `m.room.encrypted`
    /// envelope) against `rules` in spec priority order.
    package func evaluate(_ event: PushableEvent, rules: PushRuleset,
                          context: PushEvaluationContext) -> PushDecision
}
```

Rules of the evaluator:

| Aspect | Rule |
|--------|------|
| Order | `.m.rule.master` first, then override, content, room, sender, underride (spec). The first rule whose conditions all hold decides. |
| Three values | Each condition yields `match`, `noMatch` or `unknown(ContextNeed)`. A rule is `match` if all match, `noMatch` if any is `noMatch`, otherwise `unknown`. Scanning stops at the first `match`; an `unknown` before it makes the decision `undetermined` (with the provisional decision computed by treating unknowns as matches). |
| Paths | `DottedPath` parses the appendix grammar with `\.` and `\\` escapes once, at decode time (N11). Lookups run over the event's `JSONView`, never a re-encoded model. |
| Globs | `*` and `?` over `Character`s after Swift `lowercased()` of both sides (locale-independent; the same mapping as ruma, F-PN10); `content.body` uses the spec's ASCII word boundary `[A-Za-z0-9_]`. No regex engine, no backtracking: the matcher is an iterative two-pointer glob (bounded O(n·m)). |
| Scalars | `event_property_is` and `_contains` compare canonical scalars exactly: strings by bytes, integers within ±(2^53 − 1), booleans, null; no casts. |
| Unknown | Unknown condition kinds never match; malformed rules are skipped and logged once per rule ID per process (`notice`); unknown kinds of rule are not evaluated (logged once). Nothing aborts evaluation of other rules or events. |
| Defaults | Predefined rule IDs missing from the server's set are filled from the generated v1.19 defaults for Fabric's own evaluation only (never written back). A predefined rule whose actions differ from the spec is used as the server sends it and reported once in diagnostics (N11). |
| Own and ignored | `sender == ownUserId` returns `.silent(.ownEvent)`; senders in the ignored list return `.silent(.ignoredSender)`. |
| Encrypted | A decrypted event is evaluated as its clear event with the container's `room_id` (EI guarantees the room match). An undecryptable event is evaluated as the `m.room.encrypted` envelope (so `.m.rule.encrypted` and `.m.rule.encrypted_room_one_to_one` apply) and re-evaluated after decryption (1.7.6). |
| Invites | The user's own invite member event from `invite_state` is evaluated (`.m.rule.invite_for_me`) with a context built from stripped state; no server fetch the invitee cannot make (N10). |

Reachability, used to avoid fetching gaps whose events cannot notify (attack
R1-P4):

```swift
/// Whether any event of a room could notify under the current rules (FabricPush, pure).
package enum RoomNotifiability: Sendable, Equatable {
    /// Some event could match a notifying rule.
    case possible
    /// No event can notify: `.m.rule.master` is enabled, or an enabled override rule whose only
    /// condition is `event_match room_id <this room>` has no `notify` action and precedes every
    /// notifying override.
    case impossible(PushRuleId)
}

extension PushEvaluator {
    /// Decides reachability from the rules alone; conservative: anything uncertain is `.possible`.
    package func notifiability(of room: RoomId, rules: PushRuleset) -> RoomNotifiability
}
```

#### 1.6.3 One definition of unread

```swift
/// Whether an event counts toward a room's unread state (FabricPush; U4).
package enum UnreadEffect: Sendable, Equatable {
    /// Counts.
    case counts
    /// Does not count.
    case doesNotCount(NotCountedReason)
}

/// Why an event does not count.
package enum NotCountedReason: Sendable, Equatable {
    /// Sent by the user.
    case ownEvent
    /// Sender ignored.
    case ignoredSender
    /// Redacted.
    case redacted
    /// A type that never counts (reaction, edit, redaction, call answer/hangup/candidates/negotiate/
    /// select_answer/reject, receipt, most state events).
    case nonCountingType
}

/// Unread effect plus push decision of one event: the only input of counts and the ledger.
package struct Notability: Sendable, Equatable {
    /// Unread effect.
    package let unread: UnreadEffect
    /// Push decision (same evaluator, same context).
    package let push: PushDecision
    /// Classifies one stored event.
    package static func classify(_ event: PushableEvent, state: EventRedactionState,
                                 rules: PushRuleset, context: PushEvaluationContext,
                                 ignored: IgnoredUsers) -> Notability
}
```

Counting types: `m.room.message` (all msgtypes, notices included),
`m.sticker`, `m.room.encrypted` while undecryptable, `m.poll.start`,
`m.call.invite`, `m.room.tombstone`, and any type whose push decision notifies.
An undecryptable event's push decision is the envelope's (`.m.rule.encrypted`,
`.m.rule.encrypted_room_one_to_one`), the same decision the ledger uses for
every undecryptable candidate, live or catch-up (1.7.6): when it notifies, the
ledger presents the event as a placeholder or counts it in its room's summary.
Counts therefore include it in `notifications` with the `undecryptable`
uncertainty exactly when the ledger presents it in one of those forms, so a
badged undecryptable DM always has a visible notification and the converse
(attack R1-B13; round 2: R2-NOTIFICATIONS-04); both recompute when it decrypts.
In-room verification requests are the one exception to "notifies means
presented as itself": the ledger represents them by their alert (1.7.3), and
counts treat them as notifying.
State events other than the tombstone, membership, every relation-only event and
an `m.server_notice` message outside the server-notices room (DC 9.9) never
count, so a room whose newest events are hidden never stays unread
(U4); marking read targets the newest event of the room whatever its type that
the user did not send (the spec says clients should not send read receipts for
their own events; the newest own event already counts toward the read position).

### 1.7 The notification ledger (FabricNotify)

The ledger is the backbone projection `NotificationLedger` (stage `crossRoom`,
inputs timeline, decryption, receipts, redactions, pushRules, membership,
callState, summary, unreadCounts, trust, outgoing; output notificationLedger).
It runs inside the same transaction as the sync segment, pagination page,
decryption chunk or job that changed its inputs, after every earlier stage. It
never awaits, never calls the network and never posts: it writes decisions and
the presented rows that say what the operating system should show. The
owner's `PresentationReconciler` makes the OS match those rows (1.8). What
should be visible is therefore a function of committed state, recomputed after
every commit, and wakeups only make the reconciler run sooner (C1, N1).

#### 1.7.1 Schema (account store, module `notify`)

Integer codes map to the Swift enums named in the comments; an unknown code
reads as `StoreFailure.corruptRow` (backbone 5.2). `NULL` appears only where a
`CHECK` ties it to an enum case.

The module is at version 3. Version 2 added `notify_history` and
`notify_ring_ignored`. Version 3 changes no table: from it a presented row's
sealed payload may hold `NotificationText.messageNotEncrypted`, the text of a
message that arrived in clear in a room this Mac knows to be encrypted
(`ClearArrival`; it says "Not encrypted" above the preview). A build that knows
only version 2 cannot decode that text, so it refuses a version 3 store as too
new (`schemaTooNew`) and leaves it unchanged.

```sql
CREATE TABLE notify_state (
  id                 INTEGER PRIMARY KEY CHECK (id = 1),
  next_decision_seq  INTEGER NOT NULL,   -- orders decisions on presented rows (1.8.2)
  store_tag          TEXT    NOT NULL    -- first 8 hex digits of store_meta.store_id; in every identifier (1.7.10)
) STRICT;

CREATE TABLE notify_prefs (
  id                  INTEGER PRIMARY KEY CHECK (id = 1),
  device_delivery     INTEGER NOT NULL,  -- DeviceDelivery: 1 on, 2 off ("Notifications on this Mac")
  privacy             INTEGER NOT NULL,  -- NotificationPrivacy: 1 full, 2 senderOnly, 3 hidden
  receipt_visibility  INTEGER NOT NULL   -- ReceiptVisibility: 1 public (m.read), 2 private (m.read.private)
) STRICT;

CREATE TABLE notify_horizon (            -- one row per room the ledger has seen (1.7.3)
  room_nid     INTEGER PRIMARY KEY,
  horizon_key  BLOB    NOT NULL,         -- DC OrderKey in the room's main sequence, compared inclusively: events whose key is >= it are eligible
                                         --   ("after X" stores X's key plus one 0x00 byte, "just below E" stores E's key; empty = room start; CR-W7-6)
  membership_epoch INTEGER NOT NULL,     -- room_meta.membership_epoch when the horizon was set; an own transition into joined is an epoch change
  cause        INTEGER NOT NULL,         -- HorizonCause: 1 initialLogin, 2 firstSeenAfterContinuityLoss, 3 joined, 4 eviction
  set_commit   INTEGER NOT NULL
) STRICT;

CREATE TABLE notify_candidate (
  room_nid         INTEGER NOT NULL,
  subject_nid      INTEGER NOT NULL,   -- event nid; for invites, the nid of the own invite member event
  source           INTEGER NOT NULL,   -- CandidateSource: 1 timeline, 2 invite
  placement        INTEGER NOT NULL,   -- PlacementSource: 1 stream, 2 notificationGapFill, 3 pagination, 4 bootstrap,
                                       --   5 islandMerge (diagnostic; never decides eligibility; code 6, a repair
                                       --   placement, is unused: repair never places events, DC 6.9)
  thread_kind      INTEGER NOT NULL,   -- 1 main, 2 thread
  thread_root_nid  INTEGER,
  stream_order     BLOB    NOT NULL,   -- DC main-sequence item key at placement, compared bytewise (DC 7.1)
  arrival_commit   INTEGER NOT NULL,
  arrival          INTEGER NOT NULL,   -- ArrivalClass: 1 live, 2 catchUp (1.3.4)
  episode          INTEGER,            -- notify_episode the catch-up candidate belongs to (1.7.5)
  age_known        INTEGER NOT NULL,   -- 1 known, 2 notReportedByServer
  age_ms           INTEGER,            -- clamped EventAge at receipt (backbone 3.7)
  state            INTEGER NOT NULL,   -- CandidateState (1.7.2)
  presentation     INTEGER,            -- Presentation: 1 individual, 2 placeholder, 3 summarised, 4 ring
  summary_gen      INTEGER,            -- the room summary generation that counts it (1.7.5)
  summary_rev      INTEGER,            -- revision of that summary's presented row whose decision first counted it
  reason           INTEGER,            -- SuppressionReason or WithdrawalReason code
  CHECK ((thread_kind = 2) = (thread_root_nid IS NOT NULL)),
  CHECK ((age_known = 1) = (age_ms IS NOT NULL)),
  CHECK (episode IS NULL OR arrival = 2),
  CHECK ((state IN (4, 5, 6)) = (presentation IS NOT NULL)),
  CHECK ((state = 6) = (summary_gen IS NOT NULL)),
  CHECK ((summary_gen IS NULL) = (summary_rev IS NULL)),
  CHECK ((state IN (7, 8)) = (reason IS NOT NULL)),
  PRIMARY KEY (room_nid, subject_nid)
) STRICT, WITHOUT ROWID;

CREATE INDEX notify_candidate_open
  ON notify_candidate (room_nid, thread_kind, thread_root_nid, stream_order)
  WHERE state IN (1, 2, 3, 4, 5, 6);

CREATE INDEX notify_candidate_episode
  ON notify_candidate (episode, room_nid, state)
  WHERE episode IS NOT NULL;

-- Four more indexes (CR-W7-6): notify_candidate_terminal (arrival_commit WHERE state IN (7, 8)),
-- notify_presented_terminal (decision_seq WHERE state IN (3, 4, 5)), notify_gap_work_episode (episode WHERE episode
-- IS NOT NULL) and notify_ring_open (state WHERE state IN (1, 2)). A fifth (CR-W11-24): notify_candidate_waiting
-- (source WHERE state IN (1, 2)), the candidates `LedgerDeadlines` reads after every commit, so that read costs the
-- waiting candidates, not every candidate the account kept.

CREATE TABLE notify_alert (              -- notifications that are not room events (1.7.3)
  alert_key   BLOB    PRIMARY KEY,       -- AlertKey encoding: verification flow ID, intent ID, or room nid
  kind        INTEGER NOT NULL,          -- AlertKind: 1 verificationRequest, 2 responseNotSent, 3 quarantinedActivity
  room_nid    INTEGER,                   -- present iff kind in (2, 3)
  generation  INTEGER NOT NULL,          -- in the identifier; a new episode of the same key takes generation + 1;
                                         --   rows of kind 3 are never pruned (1.7.1 retention)
  state       INTEGER NOT NULL,          -- AlertState: 1 shown, 2 withdrawn, 3 dismissed (reported by the reconciler)
  shown_at    INTEGER NOT NULL,          -- ServerInstant ms of this generation's present (newest Date header seen)
  expires_at  INTEGER,                   -- ServerInstant ms; present iff kind = 1 (EI's request expiry)
  CHECK ((kind IN (2, 3)) = (room_nid IS NOT NULL)),
  CHECK ((kind = 1) = (expires_at IS NOT NULL))
) STRICT, WITHOUT ROWID;

CREATE TABLE notify_summary (            -- one row per room that has had a summary (1.7.5); never pruned,
  room_nid    INTEGER PRIMARY KEY,       --   deleted only with the room's rows when the room is forgotten
  generation  INTEGER NOT NULL,          -- in the identifier s.<room>.<generation>
  counted     INTEGER NOT NULL,          -- summarised candidates of this generation not yet covered
  highlights  INTEGER NOT NULL,          -- of which highlights
  more        INTEGER NOT NULL,          -- MoreMessages: 1 none, 2 unfilledGap (1.7.7)
  state       INTEGER NOT NULL           -- SummaryState: 1 shown, 2 withdrawn, 3 dismissed
) STRICT;

CREATE TABLE notify_episode (            -- one catch-up episode (1.7.5)
  episode_id       INTEGER PRIMARY KEY AUTOINCREMENT,  -- never reused, so a fresh episode never counts an ended one's grants (R3-NOTIFICATIONS-07)
  since_digest     BLOB    NOT NULL UNIQUE,  -- the request's SyncPositionDigest (backbone 2.3): its since, or for a
                                             --   skeleton the continuity epoch it starts, so a re-request from the
                                             --   same position continues the episode and a later continuity
                                             --   loss never does
  response         INTEGER NOT NULL,         -- EpisodeResponse: 1 applying (final segment pending), 2 applied
  individual_used  INTEGER NOT NULL,         -- catch-up individual notifications granted (cap 20)
  sound            INTEGER NOT NULL          -- EpisodeSound: 1 unused, 2 used
) STRICT;

CREATE TABLE notify_gap_work (           -- one row per gap after the horizon that may hide notifications (1.7.7)
  intent_id        BLOB    PRIMARY KEY,  -- DC sync.notificationGapFill intent created in the same transaction; the
                                         --   intent finds its row by this key, never by a gap ID (1.7.7); the
                                         --   primary key is the unique index that backs GapFillWorkSource.assignment(for:)
  room_nid         INTEGER NOT NULL,
  gap_id           INTEGER NOT NULL,     -- DC gap row as it stands now; rewritten when DC coalesces gaps
  gap_key          BLOB    NOT NULL,     -- the gap's main-sequence key; the surviving gap after coalescing is the gap item directly before it
  priority         INTEGER NOT NULL,     -- DC's GapPriority codes (declared in FabricSync, DC 7.4): 1 twoMemberRoom,
                                         --   2 highlightInBatch, 3 other, 4 deep
  origin_commit    INTEGER NOT NULL,
  pages_done       INTEGER NOT NULL,     -- 100-event pages placed so far (safety cap 50)
  episode          INTEGER,              -- notify_episode whose budget its pages draw on; NULL outside an episode
  UNIQUE (room_nid, gap_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE notify_ring (
  room_nid     INTEGER NOT NULL,
  call_id      TEXT    NOT NULL,         -- opaque call ID, byte-exact
  invite_nid   INTEGER NOT NULL,
  lifetime_ms  INTEGER NOT NULL,
  end_basis    INTEGER NOT NULL,         -- RingEndBasis: 1 homeserverClock, 2 unknown (no Date header)
  ends_at      INTEGER,                  -- ServerInstant ms (backbone 3.7); present iff end_basis = 1
  state        INTEGER NOT NULL,         -- RingState: 1 ringing, 2 waiting, 3 ended
  outcome      INTEGER,                  -- RingOutcome
  CHECK ((end_basis = 1) = (ends_at IS NOT NULL)),
  CHECK ((state = 3) = (outcome IS NOT NULL)),
  PRIMARY KEY (room_nid, call_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE notify_presented (          -- what the operating system should show for this account (1.8.2)
  identifier      TEXT    PRIMARY KEY,   -- NotificationIdentifier (1.7.10)
  lane            INTEGER NOT NULL,      -- PresentLane: 1 messages, 2 ringing
  state           INTEGER NOT NULL,      -- PresentedState: 1 pending, 2 delivered, 3 withdrawn, 4 dismissed, 5 rejected
  decision_seq    INTEGER NOT NULL,      -- notify_state.next_decision_seq at the latest decision
  revision        INTEGER NOT NULL,      -- incremented by every present or update decision
  added_revision  INTEGER,               -- revision the OS was last given; NULL before the first add
  added_build     BLOB,                  -- FabricBuildID of the process that performed that add (0.3 W0-6)
  payload         BLOB,                  -- sealed PresentationRequest while the OS should show it
  reason          INTEGER,               -- RejectReason: 1 notAuthorized, 2 presenterRejected
  CHECK ((state IN (1, 2)) = (payload IS NOT NULL)),
  CHECK ((added_revision IS NULL) = (added_build IS NULL)),
  CHECK ((state = 5) = (reason IS NOT NULL))
) STRICT, WITHOUT ROWID;

CREATE INDEX notify_presented_pending ON notify_presented (lane, decision_seq) WHERE state = 1;

-- Version 2 (CR-W7-19, CR-W7-21): created empty by the module's step from version 1, schema only.
CREATE TABLE notify_history (            -- the stored, bounded history of highlight and notify decisions
  record_id       INTEGER PRIMARY KEY,   -- order of recording (ties of origin_ts)
  room_nid        INTEGER NOT NULL,      -- room integers are never released
  event_id        TEXT    NOT NULL UNIQUE, -- by ID, not event_ref integer: a record pins no integer (DC 16)
  thread_kind     INTEGER NOT NULL,      -- ThreadKind: 1 main, 2 thread
  thread_root_id  TEXT,
  kind            INTEGER NOT NULL,      -- HistoryKind: 1 highlight, 2 notify
  origin_ts       INTEGER NOT NULL,      -- the event's origin_server_ts, copied so it outlives the event row
  CHECK ((thread_kind = 2) = (thread_root_id IS NOT NULL))
) STRICT;

CREATE INDEX notify_history_newest ON notify_history (kind, origin_ts);
CREATE INDEX notify_history_room ON notify_history (kind, room_nid, origin_ts);

CREATE TABLE notify_ring_ignored (       -- why an incoming invite's ring was suppressed (1.9)
  invite_nid  INTEGER PRIMARY KEY,
  room_nid    INTEGER NOT NULL,
  reason      INTEGER NOT NULL           -- IgnoredRingReason: 1 publicRoom, 2 silentByRules, 3 notForMe
) STRICT;
```

`notify_history` (CR-W7-19; owner decision 16, answer 17) is the history the
Mentions list (DESIGN [S5], W14.4) and the Dock's Mentions section (DESIGN
3.28, W14.14) read. The ledger records every decision that notifies for a
message it could read (a clear event, or an encrypted one once decrypted; an
undecryptable envelope's decision is not the event's), with its kind
(`highlight` when the decision carries the `highlight` tweak: a mention of
the user, `@room` from a sender allowed to notify the room by `m.mentions`,
`.m.rule.is_room_mention` or the legacy `.m.rule.roomnotif`, a keyword, any
other highlight rule; `notify` otherwise), in the transaction that decides it
and before delivery, focus, age or the catch-up budget decide what the
notification becomes: a mention read on another device before it could be
shown, viewed in the timeline, too old to notify, or arriving with "Notifications
on this Mac" off is recorded all the same. A catch-up mention is recorded where
its decision is made: at intake, in the response's ranking (a pending one left
undetermined by a partial segment, and one the ranking finds too old, which it
evaluates for the record only), or in the re-evaluation after it decrypts. An
encrypted message is recorded once it decrypts whatever its candidate became
meanwhile: waiting, shown as a placeholder, summarised, or closed (too old,
read, viewed, delivery off, expired) while undecryptable; only a candidate
closed because the user left the room or ignored the sender, or because the
message was redacted, is not. A later decision of the same event (a
provisional decision replaced, 1.7.6) replaces the kind. Calls, MatrixRTC
notifications and invites are not recorded.

A message that becomes readable without ever being a candidate is checked in
the same transaction, by the same evaluation (`recordHistoryMentions`): one
placed below its room's horizon (the first sign-in's skeleton, a page scrolled
back to or filled into a gap there), one placed in an island, and one
decrypted late (a key from the backup, a keys file or another device) that has
no candidate. A server never lists a mention inside an encrypted message, so
this is how one older than the sign-in reaches the Mentions list. Its decision
is the provisional one when undetermined, since nothing re-evaluates history.
Only a highlight in a joined room, sent while the user was joined, is
recorded (the user's own member events placed nearest the message in its
sequence say so; with none stored around it the join lies earlier, in history
not loaded here; an event stored without a place in any timeline is left
out), as a `highlight` record and
nothing else: no candidate, no presentation, no count, no receipt. A record the
history already holds (this device's decision, or the server's list) is kept
as it is. The cost is one placement or candidate lookup and one evaluation per
such message, on the writer, and two seeks and an insert per mention; no
request is made. The table is kept apart from
`notify_presented`, whose terminal rows the prune removes, so a mention
outlives its notification. FabricNotify's `NotificationHistory` reads the
highlight records only: newest first by `origin_ts` then `record_id`, one page
after a cursor, of every room or of a set of rooms
(`highlights(_:page:in:)`), and the conversations with highlights by their
newest one, at most N (`conversationsWithHighlights(limit:in:)`); a record
whose event was redacted since is left out, and each record carries the room,
the event and its thread, so a row opens the message (`Destination.event`).
FabricPresentation's `MentionsDefinition` is the list's live query. Each
account's store holds its own history; a surface that lists every account
merges the accounts' reads by time (DESIGN 3.28 lists one Mentions list per
account). A record names its message and thread root by event ID, so eviction
keeps the record and still releases the event's integer (DC 16 "Interning";
every message from another member of a notifying room is a record, so records
naming integers would keep up to 10,000 of them per account), and the record
opens the message from the server. A forgotten room's records, those of
messages evicted before included, go after its events and before its
timeline, at most the chunk's 500 rows a chunk, so the room stays waiting
until none is left (DC 16 "Forgotten rooms", Law 11); while its compaction
mark waits the reads leave the room out, so no list names a conversation the
user forgot.

Retention (deferred job `notify.prune`, owner only, 50 ms chunks) runs on one
clock, `decision_seq`, so no row an identifier depends on can be pruned before
the presented rows that carry the identifier (round 3: R3-NOTIFICATIONS-03):

| Rows | Pruned when |
|------|-------------|
| `notify_presented` in a terminal state (`withdrawn`, `dismissed`, `rejected`) | its `decision_seq` is more than 10,000 decisions old |
| `notify_alert` of kinds `verificationRequest` and `responseNotSent` (each key is one flow or one intent) | in the same chunk as the presented row of their current identifier, once withdrawn or dismissed; the two rows go together, so the counter and the identifiers it protects always share one lifetime |
| `notify_summary`, `notify_alert` of kind `quarantinedActivity` | never: one small row per room keeps the room's generation counter, so a generation is never reused; deleted only with the room's rows when the room is forgotten |
| terminal candidates, ended rings | older than the newest 10,000 commits (nothing derives an identifier from them: candidate and ring identifiers use event nids, which are never reused) |
| `notify_episode` | in the transaction that leaves it applied with no gap work (1.7.5) |
| `notify_history` | beyond the newest 5,000 records of its kind by `origin_ts` (each kind counted on its own, so notify records never push a highlight out; CR-W7-19); fewer under a smaller store budget, below |
| `notify_ring_ignored` | beyond the newest 2,000 invites (CR-W7-21); fewer under a smaller store budget, below |

The history and the suppressed rings outlive their events, so eviction never
shrinks them; they take a share of the store budget instead (DC 16 "Store
budget", `LedgerRetention`). In every compaction run the pruning phase trims
them, oldest first and at most 500 rows a chunk, to what the budget in force
pays for: one record of each kind per 800,000 bytes and one suppressed ring
per 2,000,000 bytes, never more than the counts above. At the default 4 GB the
two bounds agree (5,000 and 2,000, under 0.1% of the budget); a thousandth of
the budget keeps a thousandth of the rows, so the store's residue scales with
its budget as its events do (DC 16, `storeGrowthPerDayIsZeroOnceEvictionSettles`).

Every input of the prune is in the same power-safe store, so no prune can
outrun a cursor kept elsewhere (round 2: R2-INTEGRITY-04). No row is needed to
prevent re-notification after pruning, because an event is evaluated only at
its first placement after the horizon, placements are permanent, and eviction
moves the horizon past evicted ranges (1.7.3); and no pruned presented row can
come back, because an update needs a live row (1.7.8) and a present needs a
fresh identifier (1.8.2).

#### 1.7.2 Candidate states

```swift
/// Where one notification candidate stands (FabricNotify; persisted as notify_candidate.state).
package enum CandidateState: Sendable, Equatable {
    /// Undecryptable live candidate within its decryption grace, or one whose envelope decision
    /// was silent.
    case awaitingDecryption
    /// Evaluation was undetermined, and a context fetch is enqueued; or a decrypted message reads as
    /// `notCrossSigned` while its sender's device list waits for a query (1.7.6): a live one, or a catch-up
    /// one holding the individual present its ranking granted.
    case awaitingContext
    /// Catch-up candidate placed by a sync segment that does not advance the sync position; the
    /// position-advancing segment of a response from the same position decides its presentation
    /// (1.7.5), whichever owner applies it.
    case pendingCatchUp
    /// An undecryptable event whose envelope decision notifies, shown as a placeholder; or one whose
    /// event decrypted while its update waits for the sender's device list (1.7.6).
    case placeholderShown
    /// Shown as its own notification (or as a ring for call invites).
    case shown(Presentation)
    /// Counted in its room's summary notification.
    case summarised
    /// Was shown or summarised, then withdrawn.
    case withdrawn(WithdrawalReason)
    /// Never shown.
    case suppressed(SuppressionReason)
}

/// How a shown candidate is presented.
package enum Presentation: Int, Sendable, Equatable {
    /// Its own notification.
    case individual = 1
    /// A content-free placeholder for an undecryptable event.
    case placeholder = 2
    /// Part of the room summary.
    case summarised = 3
    /// An incoming-call ring (1.9).
    case ring = 4
}

/// Why a candidate was never shown.
package enum SuppressionReason: Int, Sendable, Equatable {
    /// The app showed this room and thread at its live edge to an attentive user when it arrived.
    case focused = 1
    /// The user's receipt, read marker or own later event covered it before it was shown.
    case readBeforeShown = 2
    /// Redacted before it was shown.
    case redactedBeforeShown = 3
    /// Catch-up arrival older than `notifyMaxAge`.
    case tooOld = 4
    /// "Notifications on this Mac" was off.
    case deviceDeliveryOff = 5
    /// Decrypted, and the decrypted event does not notify.
    case silentAfterDecryption = 6
    /// A live candidate never decrypted and pushed out by the per-room pending cap.
    case expiredUndecrypted = 7
    /// The user left the room or ignored the sender first.
    case notApplicable = 8
    /// First placed by a page the user paginated while that room was shown (1.7.9).
    case viewedInTimeline = 9
    /// An in-room verification request addressed to the user: its `verificationRequest` alert is
    /// the one notification for it (1.7.3).
    case representedByAlert = 10
    /// The push decision is silent. The candidate still gets a row so that every event placed in main after
    /// the horizon has exactly one (1.7.11); CR-W7-6.
    case silentByRules = 11
    /// An `m.server_notice` message in a room without the `m.server_notice` tag, which clients must ignore
    /// (DC 9.9); the row keeps 1.7.11's audit exact; CR-W7-14.
    case serverNoticeOutsideNoticeRoom = 12
}

/// Why a shown candidate was withdrawn.
package enum WithdrawalReason: Int, Sendable, Equatable {
    /// An own `m.read` or `m.read.private` receipt from any device covers it.
    case receipt = 1
    /// `m.fully_read` moved past it.
    case readMarker = 2
    /// The user sent a later event in the same thread (implicit receipt).
    case ownLaterEvent = 3
    /// Redacted.
    case redacted = 4
    /// The user left, was kicked or banned, or the invite ended.
    case membershipEnded = 5
    /// The sender became ignored.
    case senderIgnored = 6
    /// A placeholder whose decrypted event does not notify.
    case silentAfterDecryption = 7
    /// An invite DC 9.2's `InviteVisibility` now hides: the inviter became ignored, or
    /// `m.invite_permission_config` now blocks invitations.
    case inviteHidden = 8
}
```

A user dismissing a notification does not change its candidate: the event is
still unread and still counted. The dismissal lives on the presented row and,
for summaries and alerts, on the summary or alert row (1.8.3). Logout changes
no candidate either: the rows are deleted with the account directory, and the
OS's copies are removed by prefix (1.8.5).

#### 1.7.3 Which events can become candidates

The one rule (it replaces every origin-based rule of earlier drafts, attacks
R1-IC-01, R1-B1, R1-B3, R1-B14):

> A timeline event becomes a candidate exactly once: in the transaction that
> first places it in its room's main sequence at an order key greater than the
> room's `notify_horizon.horizon_key`, whatever the writer (sync segment,
> notification gap fill, any pagination page, bootstrap chunk, island merge),
> provided its sender is not the user.

Why it cannot miss and cannot duplicate: DC gives every event at most one slot
in a room's sequences (unique index, DC 7.3) and moves an event into the main
sequence at most once (an island merge re-keys island events into main once).
So "first placement in main" happens exactly once per event, and every writer
reports it through the same `LedgerReadModel.placedInMain` (5.1). A writer
that stores an event without placing it (fetch by ID, a bundled relating event,
a reply target) does not consume anything: the event is evaluated when the
stream, a gap fill or a page later places it. A writer that places it first (a
bootstrap chunk racing the long poll, a visible-gap page, an island merge)
evaluates it then, with that transaction's evidence (1.3.4). There is no
"first insertion" property that a non-notifying writer could take away.

Horizons:

| Situation | `horizon_key` |
|-----------|---------------|
| Room first seen in the skeleton of a new store (`SkeletonKind.initialLogin`) | the key of the skeleton's latest event (or the sequence start for an empty room): nothing that existed at login notifies |
| Room first seen in a skeleton after a continuity loss (`afterContinuityLoss`) | just below the skeleton's latest event: that event can notify, history before it cannot |
| Own membership enters `joined` by any path: an incremental segment (join or rejoin made on any device) or a locally applied intent outcome (Law 16, DC 9.1) | just below the room's live end at the transition (the newest item of the main sequence, or the sequence start for a room without timeline). Everything placed after it can be post-join: the join's batch, and any gap DC records at the live end before that batch (a limited timeline whose join event lies behind the gap), which therefore lies after the horizon and gets notification gap work (1.7.4 step 11). |
| The room's own join transition event is first placed in main after the horizon (in the join's batch, or by a gap-fill page) | raised to just below that event (cause stays `joined`), in step 1 of the placing transaction, so pre-join events of the same page or batch are below the horizon and never candidates; the gap fill stops there (1.7.7). The transition event is the own `m.room.member` with membership `join` whose previous own membership was not `join`, as DC classifies it (5.1); a profile change never raises the horizon, and an own join DC cannot classify does not raise it (gap fill then continues by its age bound, and `ReadPosition`'s own-join term suppresses pre-join events) (round 2: R2-NOTIFICATIONS-01). DC classifies a join without `prev_content` or `replaces_state` by the own member event placed right before it with no gap between (DC 9.1), so a join a gap-fill page placed as its oldest event becomes classifiable when the next page places that event: that page raises the horizon to the join, its own events stay below it, and the gap work ends there as at a placed join (CR-W13-4; W13.1's `spec-minimum` sweep, PN-S47, PN-S52) |
| DC evicts a timeline range (DC 16) | moved up to the key of the first kept item, so re-paginated evicted events are never candidates again; eviction never removes a range with open `notify_gap_work` |
| Room forgotten | row deleted with the room's events; a later join sets a new horizon |

Other sources:

| Source | Candidate when | Never |
|--------|----------------|-------|
| Own membership transition to `invite` (stripped state) | committed by a sync segment; DC 9.2's `InviteVisibility` shows the invite (inviter not ignored, invitations not blocked by `m.invite_permission_config`); a hidden invite gets its row as `suppressed(.notApplicable)` | a gappy batch that also carries the user's join (the transition seen is `join`) |
| Pending candidates that decrypt or gain context | re-evaluated, whatever the origin (decryption chunk, key-share batch, state fetch) | |
| `notify_alert` `verificationRequest` | EI records a verification flow in phase `requested` with role responder from an own device (to-device) or addressed to the user in a room (EI 1.24) and marks `trust`; EI's reader gives the flow's `expiresAt`, the request's prompt deadline (a `ServerInstant`: the earlier of the request's timestamp plus 10 minutes and its receipt plus 2 minutes, EI 1.24, CR-W7-25), and it has not passed. An in-room request event (an `m.room.message` with msgtype `m.key.verification.request` whose `to` is the user) is placed like any event, but its candidate is recorded as `suppressed(.representedByAlert)`: one event, one notification (round 2: R2-NOTIFICATIONS-13) | the flow leaves `requested`, or `LedgerDeadlines` reaches `expires_at` (job `notify.deadlinesDue`): alert withdrawn whether or not EI has committed the flow's timeout yet |
| `notify_alert` `responseNotSent` | an intent whose command came from a notification response (`CommandOrigin.notificationResponse`) parks or fails (DC marks `outgoing`) | the intent is no longer parked or failed (it succeeded, was cancelled, or the user's retry put it back to pending): alert withdrawn; a later park or failure raises a new generation, and a dismissed alert is not announced again while its reply waits (CR-W8-4) |
| `notify_alert` `quarantinedActivity` | a room's delta was quarantined (backbone 2.7, DC 6.9). When the room's alert row is `withdrawn`, the quarantine starts generation + 1 at once; when it is `dismissed`, it starts generation + 1 once the homeserver clock is at least one hour past `shown_at`; when it is `shown`, nothing new is presented (if the user had already dismissed it and the reconciler has not yet learned that, the next quarantine after the hour re-announces; the quarantined events themselves are notified by the gap fill below, so the alert is never their only notification). The row is never pruned (1.7.1), so a generation is never reused. So a room whose repair has stopped (DC 6.9) re-announces new activity at most hourly after each dismissal and is never silently mute (round 2: R2-NOTIFICATIONS-05, R2-INTEGRITY-06; R1-B14; round 3: R3-NOTIFICATIONS-03) | repair verifies (DC 6.9): alert withdrawn. Nothing is re-ingested: DC turns the quarantined delta into a sealed live end plus a gap with cause `quarantined` whose fill starts from the response's `next_batch` and is bounded by the request's `since`, so it returns the quarantined timeline itself (DC 6.9, round 3: R3-INTEGRITY-01), and DC applies the delta's own receipts, `m.fully_read` and room account data in the quarantine transaction, outside the rolled-back room savepoint (DC 6.9, round 3: R3-INTEGRITY-03). The quarantined events are then placed by that gap's fill (the notification gap fill of step 11, a visible-gap page, the unread prefetch) at their server position and become candidates there by the one rule, with `ReadPosition` already covering what the user read on another device, whether or not repair has finished |

#### 1.7.4 Algorithm per transaction

| Step | Work | Notes |
|------|------|-------|
| 1 Horizons | Rooms with no `notify_horizon` row seen in this transaction get one; own membership transitions into `joined` set the join horizon; a placed own join transition event raises it (1.7.3). A skeleton of a new store stops here for those rooms: nothing notifies. | |
| 2 Collect | From `LedgerReadModel.placedInMain` (5.1): events first placed in main after the horizon in this transaction, in order, with thread assignment, sender, relation and clamped age; own invite transitions; new alert sources. Drop own events, ignored senders, already-redacted events. In-room verification requests addressed to the user become `suppressed(.representedByAlert)`. | O(new placements). |
| 3 Classify | `ArrivalClassifier` with the transaction's evidence: a sync segment gives `stream(window, age)`; every other origin gives `fetched(age)` (1.3.4). A sync response whose window is not `continuous` with span ≤ 120 s opens or continues the episode of its `SyncPositionDigest` (1.7.5); its catch-up candidates and those of its gap work carry that episode. | |
| 4 Evaluate | `Notability.classify` with rules and context read in the transaction; decrypted payloads through EI's reader; undecryptable events as envelopes; call invites routed to step 7. Pending candidates whose events decrypted (decryption scope) or whose context arrived (roomState scope) are re-evaluated. | Rules delivered in this response already applied (backbone 2.2 step 4). |
| 5 Reduce | For new and open candidates of every dirty room: DC's `ReadPosition` (receipts, read marker, own later events, own join), redaction state, own membership, ignored list, all as they stand after the room's whole delta. | Law 7: read, redacted and left events are never shown. |
| 6 Focus | New `live` candidates for which `AttentionFacts.isFocused(account, room, thread, at: context.now)` holds become `suppressed(.focused)`; candidates first placed by a `.pagination(_, .visibleGap(room))` page while that room is shown become `suppressed(.viewedInTimeline)`. | 1.7.9. |
| 7 Calls | `RingDecider` over the dirty call states (1.9). | Ring lane. |
| 8 Present | `live`: one individual notification each, in this transaction, whatever segment it is in. `catchUp`: in a sync segment that does not advance the sync position, a durable `pendingCatchUp` row; in the position-advancing segment (`BatchSegment.final`, which `LedgerReadModel` reports as advancing the position, 5.1), `CatchUpPolicy` over every `pendingCatchUp` candidate of the account, including rows left by an earlier owner's interrupted response from the same `since`, plus this segment's; in a gap-fill page or any other fetched placement, `CatchUpPolicy`'s page rules (1.7.5). Undecryptable `live`: grace (1.7.6); undecryptable `catchUp`: the envelope decision takes part in the policy as a placeholder or summary entry (1.7.6). `DeviceDelivery.off` (as a `silent` owner reads it, 1.3.8): `suppressed(.deviceDeliveryOff)`. Alerts: present, withdraw or new generation. | |
| 9 Sound | Rings always carry the ring sound and never consume another budget. Among this transaction's live presents at most one sounds (the highest of highlight with sound, other sound), whatever the episode's sound state, so a live present in a later segment is never silenced by catch-up presents of an earlier one; if the transaction belongs to an episode's response, a sounding live present marks the episode's sound used. Catch-up presents sound only through the episode's one sound (1.7.5). Updates (except one of a present the OS was never given, which keeps that present's sound, 1.8.2), summaries, placeholders that replace nothing and alerts other than verification requests are silent. | N12, N13; a ring in a later segment rings at once (round 2: R2-INTEGRITY-07). |
| 10 Emit | Upsert `notify_presented` rows: ring lane first (rings, ring withdrawals, missed calls); then the message lane: withdrawals, updates, presents in ascending stream order, each with the next `decision_seq`. Mark `notificationLedger` dirty, which wakes the owner's reconciler through the in-process change feed. | Rings never wait behind messages (C106). |
| 11 Gaps | For each gap placed after the horizon in this transaction (any cause: limited sync, join behind a gap, continuity loss, a quarantined delta's gap (DC 6.9)) in a room whose `notifiability` is `.possible` (1.6.2): insert `notify_gap_work` with the transaction's episode, if any, and a `notify.work` job mark in the same transaction; `NotifyWorkJob` then creates DC's `sync.notificationGapFill` intent (with the row's `intent_id`) or `sync.refreshRoomState` in its own transaction, because creating an intent marks `outgoing`, an input of earlier stages that a projection may not mark (`StoreFailure.projectionOrder`; CR-W7-6, 1.7.7). In a gap-fill page: apply the continuation rule of 1.7.7 to its row. For each gap DC deleted by coalescing in this transaction (`LedgerReadModel` reports (surviving ID, deleted ID); the survivor is always a gap that already existed and keeps its ID, DC 7.3): re-point the deleted gap's row to the survivor, keeping its own `intent_id`, or apply the both-rows rule when the survivor has a row too (1.7.7 rule 5). | Same transaction, so durable; muted rooms are skipped (attack R1-P4). |

Cost: O(new placements plus open candidates of dirty rooms), all lookups
indexed; the position-advancing segment's ranking is O(pending catch-up
candidates), bounded by the response; budget in backbone 9.1. No row is keyed
by a response: the only cross-segment state is the durable `pendingCatchUp`
rows and the episode keyed by the request's position (1.7.5), so a yield, kill
or crash between segments leaves nothing that a later owner cannot finish.

#### 1.7.5 Catch-up policy

```swift
/// Limits for catch-up candidates (FabricNotify; fixed values, tested as properties).
package struct CatchUpPolicy: Sendable, Equatable {
    /// Individual notifications per room per episode, gap fill included (3).
    package let individualPerRoom: Int
    /// Individual notifications per episode across rooms, segments and gap-fill pages (20).
    package let individualPerEpisode: Int
    /// Clamped age above which a candidate is summarised only (24 h).
    package let individualMaxAge: Duration
    /// Clamped age above which a candidate is not notified, still unread (7 days).
    package let notifyMaxAge: Duration
}
```

An episode is the catch-up of one sync position: it is opened by the first
segment of a response whose observation window is not `continuous` with span
at most 120 s (an acquisition, a wake, a long outage), keyed by the request's
`SyncPositionDigest` (backbone 2.3): the digest of its `since`, or, for a
skeleton (no `since`, after a continuity loss), the digest of "skeleton" with
the `sync_position.continuity_epoch` it starts (DC 3.2, 6.8), which every
continuity loss increments. A re-request from the same position (after a
yield, kill or crash in the middle of the response) has the same digest, finds
the same row and continues its budget and sound, so a handover can never
double the caps (round 2: R2-INTEGRITY-07); a later continuity loss has
another epoch and opens a fresh episode, so it never inherits a used budget or
sound (round 3: R3-NOTIFICATIONS-07, R3-INTEGRITY-07). The episode stays open
while its response is applying or any `notify_gap_work` row carries it, and
its row is deleted in the transaction that leaves it `applied` with no gap
work; every gap-work row ends (1.7.7 rule 4), so every episode ends. Every final segment, whether or not
its response has an episode, also closes each other `applying` episode whose
digest is not the request's (a continuity loss replaced the position): that
episode's `pendingCatchUp` candidates are ranked in this final segment, into
the current episode when there is one and otherwise under the stranded
episode's remaining budget, and the stranded row is marked `applied` (and
deleted once it has no gap work), so no pending candidate is stranded and no
row leaks.
Responses with a short continuous window (normal operation) open no episode:
their candidates are live.

"Final segment" here always means the transaction that advances the sync
position (`BatchSegment.final`, reported by `LedgerReadModel` as advancing the
position, DC 6.4 step 7): the ranking, the caps and the episode's catch-up
sound are applied only there, over every durable `pendingCatchUp` row of the
account. A response cut short by a yield, kill or crash leaves its earlier
segments' rows pending, and the next owner's position-advancing segment for
the same `since` ranks them together with its own, so nothing depends on which
process applied which segment (round 2: R2-INTEGRITY-07). Gap-fill pages and
other transactions outside a sync response decide their own candidates under
the page rules below.

The final segment's ranking holds only what can still change
(`FinalSegmentRanker`). It reads the pending candidates room by room and
evaluates each as it is read; once a room is read, every candidate beyond the
individual slots the room has left, or older than 24 h, joins the room's
summary at once, because no other room can change that, and the ranking keeps
only the room's best candidate (which places the room among the rooms) and its
candidates that may still take a slot. The grants, their order and the sound
are those of the whole-response rule in the table below. A catch-up of 30,000
candidates in 1,500 rooms therefore holds a few candidates per room in the
position-advancing transaction, not a view and a grant per candidate grouped
and sorted at once, which raised the agent's footprint by about 25 MB in that
one transaction and took 1.8 s to rank (backbone 9.1, BB-A22). Tests bound it
by count, never by the footprint (CR-W13-84): the ranker holds exactly each
added room's best candidate and the ones that may take its open slots after
every room (`FinalSegmentRankerTests`), and a final segment evaluates each
pending candidate once, holds one room's views at a time and evaluates again
only its individual grants (`LedgerMemory.catchUpWork`,
`FinalSegmentWorkTests`).

| Rule | Detail |
|------|--------|
| Classification | `ArrivalClass.catchUp` from 1.3.4; `live` candidates are never limited and are presented in their own segment. |
| Too old | Known clamped age > 7 days → `suppressed(.tooOld)`. Unknown age is never "too old". |
| Final segment (ranking) | Over every `pendingCatchUp` candidate of the account plus the final segment's: rooms ranked by their best candidate (highlight, then two-member rooms, then newest); in each room, candidates ordered by highlight, then newest stream order; individual slots granted while the room has fewer than 3 individual notifications in the episode (a grant held for its sender's device list counts, 1.7.6), the candidate's age is ≤ 24 h or unknown, and the episode has granted fewer than 20; every other candidate is summarised. The whole response is ranked at once, so neither the server's room order nor the segment boundary can demote a mention or a DM (round 2: R2-INTEGRITY-07). |
| Gap-fill pages of an episode | Individual slots only for highlights, within the same per-room 3 and episode 20; every other catch-up candidate joins its room's summary. Older events therefore never appear individually beside a summary of newer ones, and N busy rooms cost at most the episode's 20 individual notifications, not 3 per page (round 2: R2-NOTIFICATIONS-03). |
| Other fetched placements (no episode: a visible-gap page, bootstrap chunk, island merge, a gap fill created outside an episode) | Per transaction: individual slots only for highlights and two-member rooms, at most 3 per room; everything else summarised; never a sound. |
| Summary | One per room and generation, identifier `s.<room>.<generation>`: "N new messages in <room>" (with "including M mentions" when `highlights > 0`, and "More messages" when `more = unfilledGap`), silent, `.passive`. A summarised candidate joins the room's current generation while its state is `shown` and records the presented row's new revision in `summary_rev`; when the row is `withdrawn` or `dismissed` (or absent: the room never had one), it starts generation + 1 with `counted` reset, so a dismissed summary is never updated and never swallows a later episode (round 2: R2-NOTIFICATIONS-05, R2-INTEGRITY-06). The generation counter lives in the never-pruned `notify_summary` row (1.7.1). A dismissal the reconciler learns only after more candidates joined is resolved in its record transaction: the candidates whose `summary_rev` is above the revision the OS was given move to generation + 1, which is presented (1.8.3), so nothing decided in that window is lost (round 3: R3-NOTIFICATIONS-08). Receipts covering summarised candidates decrement `counted` of their generation; at 0 the summary is withdrawn; partial coverage updates it silently. |
| Exempt | Invites, rings, missed calls and alerts are always individual and never count against a cap. |
| Sound | One per episode: at the final segment, the best individual catch-up present sounds (highlight with sound first, then other sound) if the episode's sound is unused, which includes "no live present of this response sounded" (step 9); a gap-fill page may use it only for a highlight. Summaries never sound. A present held for its sender's device list (1.7.6) takes the sound its grant was given when it is posted. |

#### 1.7.6 Late decryption, placeholders and missing context

- An undecryptable live candidate enters `awaitingDecryption` and
  `LedgerDeadlines` starts its 8 s of awake-time grace. Keys normally arrive in
  the same batch (to-device first, backbone 2.2) or within seconds.
- Key within grace: EI marks `decryption` in the key's transaction (backbone
  2.3); the ledger evaluates the clear event and presents it as live, with its
  own sound.
- Grace expires (job `notify.deadlinesDue`): the envelope is evaluated. If it
  notifies (`.m.rule.encrypted_room_one_to_one` by default in DMs,
  `.m.rule.encrypted` in groups unless the user chose mentions only), a
  placeholder is presented: room, sender, "New message", never "unable to
  decrypt" (N7). Otherwise the candidate waits silently.
- An undecryptable catch-up candidate needs no grace: keys that came with the
  response were applied in its head segments before any room (backbone 2.2),
  so an event still undecryptable at the end of the response waits on a key
  request, backup or a withheld key. Its envelope decision takes part in the
  catch-up policy like any other decision: if it notifies, it is either an
  individual placeholder (a slot by the same ranking; envelopes of two-member
  rooms rank as two-member rooms) or counted in its room's summary; if it is
  silent, it waits silently. Overnight DMs whose keys were withheld are
  therefore notified at wake in some form, and counts, which use the same
  envelope decision, show exactly those (round 2: R2-NOTIFICATIONS-04; R1-B13).
- Decryption later: a placeholder is updated in place (same identifier,
  `.passive`, silent) with the real content (after its sender's device list,
  when that list is still being queried, below), or withdrawn if the clear
  event does not notify; a placeholder whose clear event is a call invite is
  withdrawn for the ring (1.9 "Encrypted DM"), whose remaining lifetime counts
  from the invite's receipt, so the owner keeps a shown placeholder's arrival
  instant until the placeholder leaves that state (CR-W13-5). A summarised undecryptable candidate stays counted, or is
  removed from the count if the clear event does not notify. A silent waiting
  candidate whose clear event notifies is presented individually if it is
  live (it sounds only if the owner still holds its arrival instant and fewer
  than 30 minutes of awake time passed, otherwise silently), or joins its
  room's current summary generation if it is catch-up (a highlight takes an
  individual slot if its episode is still open and has budget).
- At most 50 live candidates per room wait for decryption; older ones become
  `suppressed(.expiredUndecrypted)` (they still count as unread, U7).
- Candidates inherited from a previous owner have no arrival instant: the new
  owner's first `notify.deadlinesDue` treats their grace as expired, and what
  it presents for them (a placeholder, or a provisional decision after the
  restarted context grace) is silent: like a late decision, a present sounds
  only while its owner remembers the arrival, so an owner change never sounds
  for a message of unknown age, and a key that arrives after the handover
  never meets a sounding placeholder (CR-W7-12, PN-S9). The arrival instant is
  the one the owner saw when it first placed the candidate, kept while a
  placeholder waits for its key (1.9 "Encrypted DM", CR-W7-16): a re-evaluation
  never sets it, so an inherited candidate whose key comes before the new
  owner's first deadline and whose context is still missing waits for the
  restarted context grace without an arrival, and a key that needs context
  never restarts the 30 minutes of a remembered one.
- Undetermined evaluation (power levels, create event, member count or display
  name unknown, C4): `awaitingContext`, and DC's state fetch for that room is
  enqueued in the same transaction (5.1). When the state arrives (roomState
  scope) the candidate is re-evaluated. After 30 s of awake time without it
  (`LedgerDeadlines`, job `notify.deadlinesDue`) the provisional decision is
  used, which treats unknown conditions as matching: an extra notification is
  preferred to a missed one, and the event is logged at `notice`. A catch-up
  candidate in `awaitingContext` at its final segment is ranked with its
  provisional decision.
- Sender's device list pending: a live decrypted message whose authenticity
  reads `notCrossSigned` while its sender's device list is followed and
  `neverQueried` or `dirty` (EI 1.14) is not decided yet, because the sending
  device may simply not be stored (its recorded sender is upgraded when the
  list arrives, EI 1.16 step 4) or its signatures may be out of date: posting
  then would give a message from an identityless or cross-signed device the
  1.7.10 sentence for good. It waits in `awaitingContext` (no state fetch: EI's
  query loop already has the list queued). The transaction that changes the
  sender's trust inputs (`trust` for the user, or for the account) re-evaluates
  it once the list is settled (`fresh` or `failing`), and it is presented with
  the authenticity that list gives; after the 30 s context grace without it,
  it is presented with the authenticity it has then (`notCrossSigned`, the
  strict reading). A sender whose list is settled never delays a message.
- The same wait for catch-up: a catch-up message is ranked at its final segment
  (or by the page rules of its fetched placement, or as a late highlight) like
  any other, so the wait never holds back the rest of its response and never
  changes the slots and budget the ranking grants. If it is granted an
  individual present while its sender's list waits for a query, the present
  waits in `awaitingContext` with the grant (a summarised one waits for
  nothing: a summary carries no authenticity). The list is read only for the
  individual grants, as they are written, never for the thousands of
  candidates a response may summarise, and the list's state is read before
  the message's authenticity, so a settled sender costs one row. The held
  grant counts against its room's allowance of 3 per episode as a posted one
  does, so a later page or late highlight of the same episode never gives that
  room a fourth. Its
  view keeps its sound in the ranking, and when the ranking gives it the
  episode's one sound, the owner's `LedgerMemory` remembers that and the held
  present takes the sound when it is posted (unless another present of that
  transaction sounds): the wait delays the catch-up's one sound, never loses
  it or moves it to another present. A previous owner's held grant is posted
  silently, as its other inherited candidates are (CR-W7-12). It is released
  as a live one is, by the sender's settled list or after the 30 s context
  grace, whose `LedgerDeadlines` deadline the `awaitingContext` row gives it
  whether or not the query ever completes, and it is presented individually
  with the authenticity it has then.
- The same wait for a late key: a shown placeholder whose event decrypts while
  its sender's device list waits for a query and reads `notCrossSigned` (a key
  that came over Olm from a device the store does not hold yet, EI 1.16
  evidence `pendingDevice`) keeps its placeholder: its update waits for the
  list. The owner's `LedgerMemory` names the held placeholder, and
  `LedgerDeadlines` keeps an update grace of 30 s awake time for it; the
  sender's settled list (its trust marks) posts the update with the
  authenticity it gives, and the grace's expiry posts it with the
  authenticity it has then. The candidate stays `placeholderShown` until the
  update is posted, and nothing else posts its content meanwhile (a sender
  label update leaves the placeholder as it is). A new owner finds a previous
  owner's held placeholders once per lease, as the shown placeholders whose
  event decrypted (any other decryption updates or withdraws its placeholder
  in its own transaction), and restarts their graces.

#### 1.7.7 Gap evaluation

A limited timeline, a join behind a gap, a continuity loss or a quarantined
room delta (sealed live end plus a `quarantined` gap, DC 6.9) leaves a gap
whose events the transaction did not carry. Events in a
gap after the horizon arrived at the homeserver while Fabric observed or while
nothing did; either way they must be evaluated before the room's notification
state is final (N13, U6).

1. In the transaction that places such a gap (step 11 of 1.7.4), the ledger
   inserts `notify_gap_work` and a `notify.work` job mark; `NotifyWorkJob` creates
   DC's intent `sync.notificationGapFill` at the next drain (CR-W7-6)
   (DC 7.4: `mustSucceed`, lane `.independent`, executed by whichever process
   owns the account, the agent included, ordered by `priority`, at most 2 in
   flight per account). The order decides which fills start, not only which
   started fill pages next: FabricNotify's `GapFillWorkSource.fillOrder(in:)`
   lists the rows by `priority`, then `origin_commit`, then `intent_id`, and the
   intent engine starts the fill intents in that order (DC 5.2, 7.4; PN-S48). Both commit with the gap, so a crash, handover or yield
   cannot lose the work (the row and the mark commit with the gap; critic gap of v1), and the agent executes it (attack
   R1-B1). The intent's payload holds only the room: before each page it asks
   `GapFillWorkSource.assignment(for: intentID)` (DC 7.4, implemented by
   FabricNotify over `notify_gap_work` by its `intent_id`), which answers the
   current `gap_id` and priority of the row carrying that intent ID, or
   `.ended` when none does, so a gap ID changed by coalescing (rule 5) is
   followed, never stale (round 3: R3-INTEGRITY-04).
2. The intent paginates backward from the gap with 100-event pages,
   `to`-bounded (DC 7.4). Each page commits with origin
   `.pagination(trace, .notificationGapFill)`; its events are first placements
   after the horizon, so they become candidates by the one rule of 1.7.3 with
   evidence `fetched(age)`, presented under the page rules of 1.7.5, and
   `pages_done` is incremented in that transaction. DC resolves receipts for
   the placed events in the same transaction, so events read elsewhere are
   suppressed before they can be shown.
3. Another writer may fill the same gap first (the user scrolls into it, search
   back-fill, the unread prefetch): its pages place the events, which become
   candidates there by the same rule. The gap-fill intent then finds the gap
   closed and succeeds without a request. No ownership of the gap is needed,
   because eligibility does not depend on who places.
4. Continuation rule, applied by the ledger in each page's transaction: the row
   is deleted (and the intent ends, DC 7.4) when DC reports the gap closed; when
   the page placed the room's own join transition event (the horizon was raised
   to it, 1.7.3, and everything older is pre-join history); when the page's
   oldest placed event has a known clamped age above `notifyMaxAge` (7 days:
   nothing older can notify); or when `pages_done` reaches the safety cap of 50
   pages (5,000 events). Otherwise the intent continues; after its first 2
   pages the row's priority becomes `deep`, so every other gap's first pages
   run before a deep walk continues (round 2: R2-NOTIFICATIONS-02). The gap
   fill is bounded by what can still notify, not by an event count that a busy
   night exceeds. The row is also deleted when DC reports the gap
   `unavailable` in the recording transaction: DC ends every fill that cannot
   progress that way (a definitive rejection, the third non-progress page, a
   merge that faults deterministically, such as a quarantined room's), never
   as a terminal intent failure (DC 7.4). Gap work therefore always ends with
   its intent and can never hold an episode open (round 3:
   R3-NOTIFICATIONS-07, R3-INTEGRITY-07).
5. Coalescing: DC never keeps two gaps side by side and never gives a
   surviving gap a new ID (DC 7.3). A gap that would be inserted beside an
   existing one (a live-end gap after a quarantine gap, a quarantine gap after
   a live-end gap) is never created: the existing row keeps its `gap_id` and
   takes the new token, so its work row needs no change. When two existing
   gaps become adjacent (a spliced island's older gap next to a live-end gap,
   an eviction gap beside an older one), the older gap survives under its own
   ID and the other is deleted, and `LedgerReadModel` reports (surviving ID,
   deleted ID). In that transaction the ledger re-points only the deleted
   gap's row to the surviving gap ID; the row keeps its own `intent_id`, so
   its intent finds it by that key (rule 1). When the survivor has a row too
   (`UNIQUE (room_nid, gap_id)` admits one), one row survives: the one with
   the more urgent `priority` (on a tie, the smaller `origin_commit`), keeping
   its own `intent_id`, priority and `pages_done`, and taking the newer row's
   `episode` (the older one's when the newer has none); the other row is
   deleted, so its intent finds no row by its ID and ends (DC 7.4), and an
   episode left `applied` with no gap work by that deletion is deleted in the
   same transaction (1.7.5). A page in flight when the merge commits is
   discarded by DC as stale (its gap's tokens changed or its gap was deleted,
   DC 7.4) and the next page follows the surviving row. The merged gap is
   therefore filled once, by an intent that always finds its row (round 2:
   R2-INTEGRITY-02; round 3: R3-INTEGRITY-02, R3-INTEGRITY-04).
6. Only the safety cap or an `unavailable` gap leaves an unclosed gap that
   could still hold eligible events: a shown summary of the room shows "More messages" (`more =
   unfilledGap`, silent update), and DC keeps the room's counts as `atLeast`
   (badge and room list) until the user or the unread prefetch paginates the
   rest; events placed later still notify once, limited by their age (1.7.5).

#### 1.7.8 Withdrawal and update rules

| Trigger (as committed by DC or EI) | Effect on candidates of that room |
|-----------------------------------|----------------------------------|
| The effective read position of a scope moves to P (DC's single `ReadPosition` function, DC 11.3: own `m.read` or `m.read.private` from any device, Fabric's own receipt applied locally at command import, the newest own event, the own join) | Unthreaded at order P: every open candidate with stream order ≤ P; threaded `(T, P)`: open candidates of thread T with stream order ≤ P (thread roots belong to main). Shown → `withdrawn(.receipt)` (or `.ownLaterEvent` when an own event moved it), open → `suppressed(.readBeforeShown)`. Unresolved receipts cover nothing until DC resolves them (C43). Counts use the same function, so a notification is withdrawn exactly when its room stops counting it (attack R1-B12). |
| `m.fully_read` moves to P | Main-timeline candidates ≤ P: `withdrawn(.readMarker)`. |
| An own event lands in thread T at order P | Candidates of T ≤ P: `withdrawn(.ownLaterEvent)`. |
| Redaction of a candidate's event | `withdrawn(.redacted)` or `suppressed(.redactedBeforeShown)`; summary count decremented (N16). |
| A pending sender lookup resolves (DC 9.3) | Shown candidates of that sender in that room whose payload carried the user ID: `update` with the resolved name (silent, `.passive`; an update of a row the OS was never given keeps its present's sound, 1.8.2), under the same live-row condition as an edit (1.7.10). |
| Valid `m.replace` of a shown event | `update` with the effective content (silent, `.passive`; an update of a row the OS was never given keeps its present's sound, 1.8.2), only while its presented row is `pending` or `delivered`; a `dismissed`, `withdrawn` or pruned row is never updated, so an edit can never bring back a notification the user removed (1.8.3). Never a new notification (`.m.rule.suppress_edits`). |
| Own membership leaves `join` or `invite` | Every open candidate of the room withdrawn or suppressed; invite notification withdrawn. |
| Sender added to `m.ignored_user_list` | That sender's open candidates withdrawn. |
| Account data changes (`accountData` at `.account`) so that DC 9.2's `InviteVisibility` hides an invite (its inviter ignored, or `m.invite_permission_config` blocking) | The open invite candidate withdrawn (`withdrawn(.inviteHidden)`); lifting the block brings no notification back. |
| Push rules change | Nothing retroactive: rules apply to events evaluated after them. |
| The reconciler reports a dismissal (1.8.3) | Individual and placeholder candidates: unchanged (still unread, still counted). A summary or alert: its row becomes `dismissed`; the next summarised candidate or the next quarantine starts a new generation (1.7.3, 1.7.5). For a summary, the candidates of the dismissed generation whose `summary_rev` exceeds the presented row's `added_revision` (decided after the OS was last given the summary, so never shown) move to generation + 1 in the same transaction, which presents it (1.7.5). |

A summary is withdrawn when every event of its generation is covered; partial
coverage updates its count silently, and only while it is `shown`.

#### 1.7.9 Focus suppression

`CommitContext.attention` (backbone 2.3) holds the raw `AttentionFacts` read
from the app's `Mutex` source at `BEGIN`, and `CommitContext.now` the writer's
clock reading. The predicate is evaluated then, so recency can never be stale:

`isFocused(account, room, thread, at: now)` holds iff `window ==
.keyAndVisible`, `session == .active`, `lastInput == .last(t)` with `now − t <
5 minutes`, and `timeline == .showing(v)` with `v.account == account`, `v.room ==
room`, `v.thread == thread` and `v.liveEdge == .visible`. `lastInput` is the
later of the published instant and the system-wide last input
(`now − InputIdleSource.idleNow()`, 1.3.6), so a user reading a live
conversation without touching anything is still focused, and a user who uses
another app in front of a visible Fabric window is not (that window is not
key).

Anything else is not focused: a room open in a background window, a
scrolled-up timeline, an idle user (5 minutes without input anywhere in the
session, judged at commit even if nothing republished the facts, attack R1-B2), a
locked screen or sleeping displays (N18), another account showing the same
room (ES F-4). The threshold is longer than the receipt gate's 120 s on
purpose (1.11.3): a wrong suppression costs a banner for a room the user had
open while the phone still notifies, a wrong receipt clears notifications on
every device, so the gate errs towards no receipt and the focus predicate
towards no banner (round 2: R2-NOTIFICATIONS-06). The agent commits with
`.none`. During
a handover window the agent owns while the app shows the room, so a
notification can appear for the focused room; the receipt gate marks it read
within a second of attention and the receipt withdraws it. Rings are never
suppressed by focus.

A live candidate whose push decision waits for its room's context (1.7.6) is
judged for focus when it arrives, before it waits: focused, it is
`suppressed(.focused)` at once and asks for no context, so a message the person
read as it came never posts later against a later attention. One that waits is
judged again by the transaction that decides it, the context's arrival or its
grace's expiry, so a conversation opened while it waited suppresses it too.

#### 1.7.10 Content, identifiers and privacy

```swift
/// A stable, collision-free identifier of one notification subject, handed to UserNotifications
/// as is (FabricNotify). Format `fab1.<AccountKey>.<store tag>.<kind>.<subject>`: individual
/// notifications, placeholders, invites and rings use `<room nid>.<subject nid>`; summaries (`s`) use
/// `<room nid>.<generation>`; alerts (`v`, `r`, `q`) use the first 16 hex digits of SHA-256 of their
/// alert key, then `.<generation>` (1.7.5, 1.7.3). Nids are the store's interned integers and alert
/// keys are digested, so no Matrix identifier reaches the OS notification database; the store
/// tag (`notify_state.store_tag`) keeps a recreated store's reused nids from ever matching an old
/// notification. Health notices use the separate prefix `fab1.h.` (1.10.3). There is one bundle
/// identifier, so there is no bundle tag: every Fabric process lists and removes the same
/// notifications.
package struct NotificationIdentifier: Sendable, Hashable, JSONCodable {
    /// The encoded identifier.
    package let rawValue: String
    /// The account prefix `fab1.<AccountKey>.` that one account's reconciler owns.
    package static func accountPrefix(_ account: AccountKey) -> String
}

/// Everything the reconciler needs to present one notification (sealed in notify_presented.payload).
package struct PresentationRequest: Sendable, Equatable, JSONCodable {
    /// Identifier (re-adding it replaces the earlier notification).
    package let identifier: NotificationIdentifier
    /// Grouping: account and room, plus thread root for thread notifications.
    package let group: NotificationGroup
    /// Category, which selects actions.
    package let category: NotificationCategory
    /// Typed text, rendered and localised by the reconciler.
    package let text: NotificationText
    /// Sound after the sound rules of 1.7.4 step 9 and 1.7.5.
    package let sound: NotificationSound
    /// `.active` for presents and ring re-alerts, `.passive` for updates and summaries; the reconciler
    /// adds a stale first present `.passive` whatever this says (1.8.3).
    package let interruption: Interruption
    /// Where a click goes.
    package let destination: NotificationDestination
}

/// The text of a notification, typed so that user content is only ever an argument (C98, C104).
package enum NotificationText: Sendable, Equatable, JSONCodable {
    /// A message: room label, sender label, preview.
    case message(room: RoomLabel, sender: SenderLabel, preview: MessagePreview)
    /// A message whose session another user's cross-signed device created (a bridge): the
    /// claimed sender, the session's owner the warning names, and the preview (CR-W7-22).
    case messageViaOtherUsersDevice(room: RoomLabel, sender: SenderLabel, owner: SessionOwner, preview: MessagePreview)
    /// A message from a device its owner has not cross-signed: never any preview (CR-W7-22).
    case messageFromUnverifiedDevice(room: RoomLabel, sender: SenderLabel)
    /// A placeholder for an undecryptable message.
    case newMessage(room: RoomLabel, sender: SenderLabel)
    /// An invite, built from stripped state.
    case invite(room: RoomLabel, inviter: SenderLabel)
    /// An incoming call.
    case incomingCall(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// An incoming call while another call is active.
    case callWaiting(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// A missed call.
    case missedCall(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// A call type Fabric cannot answer (MatrixRTC).
    case unsupportedCall(room: RoomLabel, caller: SenderLabel)
    /// A room summary.
    case summary(room: RoomLabel, count: SummaryCount)
    /// Content withheld by the privacy setting.
    case activity(AccountLabel)
    /// Another own device (or a user in a room) asks to verify (1.7.3, EI 1.24);
    /// `supportedMethod` is false for a request offering no method Fabric runs
    /// (1.7.10, CR-W14-23, built by A45: CR-W7-23).
    case verificationRequest(account: AccountLabel, requester: VerificationRequester, supportedMethod: Bool)
    /// A message sent from a notification reply could not be sent and waits in the app.
    case responseNotSent(room: RoomLabel, reason: NotSentReason)
    /// New activity in a room whose latest batch Fabric could not process (repair running).
    case quarantinedActivity(room: RoomLabel)
}

/// What a message notification shows of the content.
package enum MessagePreview: Sendable, Equatable, JSONCodable {
    /// Plain-text projection of the effective content (fallback stripped, spoilers hidden,
    /// mentions resolved, at most 400 grapheme clusters).
    case text(UserText)
    /// An emote, shown with the sender.
    case emote(UserText)
    /// An image, video, audio message, sticker or location (no media is fetched).
    case media(MediaKind)
    /// A file with a sanitised leaf name.
    case file(SafeFileName)
    /// A poll question.
    case poll(UserText)
    /// No content (privacy `senderOnly`).
    case hidden
}
```

| Privacy (`notify_prefs.privacy`) | Title | Subtitle | Body |
|---------------------------------|-------|----------|------|
| `full` (default) | room, or sender in two-member rooms | sender in group rooms | preview |
| `senderOnly` | room or sender | sender | "New message" |
| `hidden` | "Fabric" | none | "New activity" |

Authenticity exceptions (CR-W7-22; spec `end_to_end_encryption.md` lines 81
to 91; owner decision 16, answer 5; EI 1.23). For a decrypted message the
builder reads EI's authenticity of the event whose content the notification
shows (`MessageAuthenticitySource`, in production `StoredMessageAuthenticity`:
EI's stored decryption evaluated by `TrustGraph` in the ledger's transaction),
the original and, when the effective content is an encrypted edit's, that
edit too; the stricter of the two applies (`notCrossSigned` over
`otherUsersDevice` over the rest):

| Authenticity | `full` | `senderOnly` | `hidden` |
|--------------|--------|--------------|----------|
| `otherUsersDevice(owner)` | `messageViaOtherUsersDevice`: body "Unconfirmed sender, via" the owner's user ID, then the preview on its own line | the warning alone | "New activity" |
| `notCrossSigned` | `messageFromUnverifiedDevice`: body "Alice sent a message from an unverified device"; no preview of any kind (text, emote, file name, poll question, media kind) is built, so none reaches the presented row | the same | "New activity" |
| the seven others (`verified`, `crossSignedUnverifiedUser`, `identitylessDevice`, `unauthenticatedSource`, `sharedByInviter`, `deletedDevice`, `senderIdentityChanged`) and clear events | the table above | the table above | "New activity" |

The owner is named by user ID, which no display name can imitate; the
`SessionOwner` also carries DC's label, which W14.14 may show where DESIGN
3.27 allows. A placeholder whose event decrypts later takes the exception of
its decryption in its silent update (1.7.6). A message is not posted with
`notCrossSigned` while its sender's device list is still being queried, nor is
a placeholder updated with it: the present or the update waits for the list,
bounded by the context grace (1.7.6). A posted notification keeps its
exception when trust changes later: an update (an edit, a resolved sender
name) is built from the authenticity its posted text carries, made stricter
only by an encrypted edit's own, so a `messageFromUnverifiedDevice`
notification never gains its content and a warning is never removed. The room
list follows the same rule for its preview (ES 1.8.4, `RoomPreview.fromUnverifiedDevice`).

Content is built at commit time by `NotificationContentBuilder` from the room
summary label (DC), the disambiguated sender label (DC, a `Knowledge<SenderLabel>`,
below), the effective content
(DC relations index over EI's decrypted payload) and FabricRichText's plain
projection; names are wrapped in FSI/PDI. Nothing the privacy level hides is
stored in the presented row. The reconciler renders the typed text with
`FabricStrings` tables in the one bundle (ES provides the tables); every key
has a base-language fallback, so a broken translation can never suppress a
notification (C104).

Sender names that are not known yet. In a room whose member list is partial,
`LedgerReadModel` gives the sender label as `.unknown(.partialData)` while
DC's `sync.resolveSenders` lookup for that sender is pending (DC 9.3, p95 1 s).
The notification is never held for the name: it is presented in its own
transaction, as every live decision is, with the sender's full user ID as the
label (wrapped in FSI/PDI like any name), because waiting would add the
lookup's latency to the delivery budget of 1.15 and could delay a ring. When
the lookup's state apply commits (it marks `membership` for the room), the
ledger rebuilds the requests of that room's shown candidates whose presented
row is `pending` or `delivered` (rings and invites included; the cost stays
within the open candidates of dirty rooms of 1.7.4), and issues a silent
`.passive` update (1.7.8) only where the text changed; a dismissed, withdrawn or pruned row is not updated, and nothing is
re-presented. With privacy `hidden` no sender appears, so nothing waits or
updates (round 2: R2-PERFORMANCE-02).

#### 1.7.11 Rebuild and the projection audit

Part of the ledger depends on ambient facts that are not primary data: the
focus at placement, the arrival class from the observation window, the episode
ranking, grace expiries, ring outcomes, user dismissals. These are recorded
when they happen (candidate `arrival`, `episode`, `presentation`, `placement`,
`reason`, `notify_ring`, `notify_horizon`, summary and alert generations and
states), so the ledger has two layers:

| Layer | Content | `rebuild` |
|-------|---------|-----------|
| Decision journal | horizons, candidate existence (one per placement after the horizon), arrival class, episode and the presentation the episode ranking granted, age, focus suppression, grace and ring outcomes, generations and dismissals | kept as recorded (primary for the ledger); the audit also checks that every event placed in main after the horizon has exactly one candidate row or a pruned-candidate commit older than the retention window (attack R1-IC-01: a missing candidate is now detectable); a forgotten or removed-from-list room is not audited from the forget's recording on (DC 16): while its forget mark is stored the compaction deletes its events and placements chunk by chunk and the journal keeps its candidates as recorded, so its placements no longer say which candidates it must hold, and once the mark is gone the room has no main sequence left to check against; the mark goes in the transaction that deletes the timeline structure, so the audit's verdict never depends on how far the deletion got (CR-W3-14) |
| Derived state | every state reachable from the journal plus receipts, redactions, membership, decryption, ignored list, summaries | recomputed; the audit (BB-A9) requires equality |
| Presented rows | `notify_presented` | kept; the audit checks consistency: every shown candidate, placeholder, shown summary and shown alert has a `pending` or `delivered` row (or a `dismissed` one), and every withdrawn one has a `withdrawn` row or none |

### 1.8 The poster

#### 1.8.1 One poster per account: its owner, and the one permission

The process that owns an account (backbone 3.3: the UI role while it runs and
can own, otherwise the agent) is the only process that presents, updates or
removes that account's notifications; the two exceptions, the logout wipe and
the prefix sweep, only remove (1.8.5). There is no poster lock, no poster
store, no eligibility negotiation and no transfer: both roles have the same
bundle identifier, so they see one delivered list, may remove any Fabric
notification and share one permission (F-PN12). The only conditions under
which an owner cannot post are conditions under which no Fabric process can:
the permission is missing, or the account cannot be owned at all.

```swift
/// The bundle's notification permission as UserNotifications reports it: one value for both roles
/// (FabricNotify; read from `notificationSettings()`, never cached beyond one reconciler pass).
package enum PresenterAuthorization: Int64, PersistedCode, CaseIterable, Sendable {
    /// `.authorized` or `.provisional`, with alerts or Notification Center enabled.
    case authorized = 1
    /// Authorised, but alerts and Notification Center are both off for Fabric.
    case alertsOff = 2
    /// The user denied it.
    case denied = 3
    /// Never asked, or reset in System Settings.
    case notDetermined = 4
}
```

| Aspect | Rule |
|--------|------|
| Reading | `AuthorizationMonitor` reads `notificationSettings()` at process start, before a reconciler pass that has adds (at most once per second), after any presenter error, on activation, on wake and in the 5-minute safety pass, and publishes the value to the health model of its process (1.10). |
| `.notDetermined` | The UI role calls `requestAuthorization(options: [.alert, .sound])` while the user is present: after the first account is initialised (onboarding) and at every activation that reads `.notDetermined` (the permission was reset, or an earlier prompt was never answered), not only once. The headless role, reading `.notDetermined`, calls it once per process instance and only while the user is present (system-wide input idle from `InputIdleSource` under the 5-minute bound of 1.7.9); its request shows the system prompt (0.3 W0-5, F-PN20). The presence condition is a precaution, not a consequence of F-PN20, which leaves unverified what a request does when nobody answers its prompt. It is right whichever way macOS behaves: only someone at the Mac can answer a prompt, and the app requests again at its next activation, so waiting for the user loses nothing; and whether macOS keeps an unanswered request pending, fails it or decides `denied`, a request made with nobody there would at best be wasted and at worst settle the permission without the user. While the request is pending, or if it fails, the headless role records `notificationsNotAuthorized(.notDetermined)`, which the app shows and acts on at its next activation. Nothing is presented while `.notDetermined` (F-PN2) (round 2: R2-NOTIFICATIONS-09). |
| Any state that does not allow posting (`.notDetermined`, `.denied`, `.alertsOff`) | Health `notificationsNotAuthorized(auth)` in both roles: the app's banner opens Fabric's page in System Settings (Notifications) or repeats the request, the quit sheet names it (1.10.4), and while the app is closed nothing can be shown, so the next launch shows it. One rule for never-added rows, whatever the state: a `pending` row that was never added and has waited 120 s of awake time since this reconciler instance first saw it (at once for a row the instance inherited) becomes `rejected(.notAuthorized)`. 120 s leaves time to answer the onboarding prompt, and no grant, hours or days later, can release a backlog of stale notifications (round 3: R3-NOTIFICATIONS-04). Removals and updates of rows already delivered continue (they need no permission). The ledger keeps deciding and counts are unaffected, so the badge and the room list still show what arrived. |
| Granted (again) | From the next pass, rows decided since then present normally; nothing rejected is re-presented. |
| `.provisional` | Counts as `authorized` (delivered quietly to Notification Center); the app's banner offers to turn on alerts. |

#### 1.8.2 Presented rows

`notify_presented` (1.7.1) holds one row per notification subject: what the
operating system should show for that identifier. Only the ledger decides,
inside the transaction that changed its inputs, and only the reconciler acts:

| Decision (ledger) | Row change |
|-------------------|------------|
| present | Insert `pending` with the sealed payload, `revision = 1`, the next `decision_seq`. Every present carries an identifier no earlier row used: one per event subject, and for summaries and alerts a generation from a counter that is never pruned before its presented rows (1.7.1). A present that nevertheless finds a row is a broken invariant: the row is left unchanged (so a subject the user removed is never presented again, attack R1-IC-05), the decision is logged at `fault`, and the transaction continues (round 3: R3-NOTIFICATIONS-03). |
| update (edit, placeholder decrypted, summary count, sender name) | Only when the row is `pending` or `delivered`: new payload, `revision + 1`, state `pending`, next `decision_seq`. The payload is `.passive` and silent once the OS was given a revision of the row (`added_revision` set); a row still `pending` with no add recorded has alerted nobody, so its update keeps the sound and interruption of the revision it replaces and becomes the first add: a sender name or an edit committing before the reconciler's pass can no longer silence a highlight, whatever the timing (CR-W11-18). If the OS was given the earlier revision without a record (a cut pass), the reconciler finds the identifier listed and adds the update quietly (1.8.3 step 5), so nothing sounds twice. A `dismissed`, `withdrawn`, `rejected` or absent row is never updated (1.7.8). |
| re-alert (ring lane only, 1.9) | Only when the ring row is `delivered` and its ring is `ringing`: the same payload with the ring sound and `.active`, `revision + 1`, state `pending`, next `decision_seq`. The reconciler adds it like an update, after reading the delivered list, so a ring the user closed is learned as dismissed and never re-added (1.8.3). |
| withdraw | State `withdrawn`, payload removed, next `decision_seq`. |

The presented rows are in the account store, which is power-safe and fenced:
they commit with the decision that produced them, so the reconciler never
imports, never keeps a cursor and never depends on a file with weaker
durability (round 2: R2-INTEGRITY-04).

There is therefore no `crashSafe` file anywhere in the presentation path, and
backbone 2.4's `CorruptionPolicy.recreate` concerns PN only for `agent.sqlite`
(1.10.2). Nothing in the account store is pruned on the strength of
crash-safe state (1.7.1 retention reads only the account store), a power cut
loses at most the records of the adds since the store's last power-safe commit
(a record makes no sync of its own, 1.8.3), and those are recovered from the
delivered list without a second add (1.8.4), so no notification is lost or
re-alerted (round 2: R2-INTEGRITY-05).

#### 1.8.3 The presentation reconciler

`PresentationReconciler` is an owner component of each owned account (built
from the `FencedWriter`, destroyed before it closes, 1.3.5), running on its own
serial executor off the main thread. One pass:

```
1. D := presenter.delivered(), filtered to NotificationIdentifier.accountPrefix(A)
2. after (1) returned, read in one snapshot: L := notify_presented rows with state ∈ {pending, delivered}
3. remove(D − L)
     withdrawn rows, leftovers of a crash or of a recreated store (another store tag), anything stale
4. dismissed := delivered rows of L whose identifier ∉ D
5. adds := pending rows of L, ring lane first, then ascending decision_seq, at most 64 per pass:
     first present (added_revision is NULL):
       identifier ∈ D, revision 1             → it was added before a crash: record it, no second add
       identifier ∈ D, a later revision       → added before a crash, then updated: the OS may show the older
                                                revision, so add it again .passive and silent, in place (CR-W7-12)
       posting not allowed (1.8.1)             → wait; rejected(.notAuthorized) once stale
       stale                                   → add .passive and silent
       otherwise                               → add with the payload's sound and interruption
     update or re-alert (added_revision is not NULL):
       identifier ∈ D, message lane           → add .passive and silent, in place (the user had the row's one
                                                alert; an update decided before the earlier add was recorded
                                                keeps the present's sound in its payload, CR-W11-18)
       identifier ∈ D, ring lane              → add with the payload's sound (a ring re-alert's carries the
                                                ring sound; an update's payload is silent)
       identifier ∉ D                         → dismissed; never re-added (attack R1-B9)
6. one write transaction: for each completed add, added_revision = revision, added_build = own build,
   state = delivered WHERE revision is unchanged; a newer decision committed while the add ran leaves the
   row pending at its newer revision with added_revision = the revision added (the OS shows that one),
   so the next pass adds the newer revision as an update in place rather than taking the listed
   identifier for a recorded add (CR-W7-12); dismissed rows; rejected rows (presenter refusal or missing permission, 1.8.1); for each
   dismissed summary or alert the ledger transition of 1.7.8 (a summary's candidates decided after
   its last add move to generation + 1); for each rejected one, its summary or alert row becomes
   withdrawn, so the next candidate or quarantine starts a new generation
```

Passes never overlap, their records included: a pass that starts while
another runs waits for it, so no pass plans while the adds of another are
unrecorded, and a row's dismissal is learned only from a record that committed
(1.8.4). Step 6 commits through the owner's writer, which the sync's batches
commit through too, without a sync of its own (`CommitFlush.deferred`,
backbone 2.4; CR-W13-175): the record holds the writer for its writes alone,
never for the `F_FULLFSYNC` that attack X2's parallel writers stretch to p95
92 ms (F4, BB-A23), so neither a batch that commits behind it nor the next pass
waits for a sync of the record's. The only power-safe commit before an add is
the sync's commit of the batch that decided it. SQLite still syncs the header
of a log it restarts after a checkpoint copied every frame, so a record that
is the first commit after such a checkpoint (at most one per 4,000 frames, DC
2.1) syncs once. A power cut can lose a record that no later commit synced;
its adds are then found again from the delivered list (1.8.4). A record that
never commits (a kill, a failed commit) leaves its adds in the delivered list
too, where the next pass records them without a second add (step 5); a pass's
activity assertion (1.2.4) lasts until its record has committed.

A pass keeps decisions, not rows. During a large catch-up `L` and `D` both
hold tens of thousands of entries (every message of a 30,000-event flood that
waited less than 120 s is live, 1.3.4), and a pass that held a header per
live row, each with its identifier string, sorted them and rebuilt the
sightings and the delivered set every 64 adds kept the agent's footprint far
above its budget (backbone 9.1, BB-A22). So step 2 reads `L` a page of 256
rows at a time in one snapshot: the live rows in identifier order (the
primary key's, so SQLite sorts nothing), against `D` sorted by the
identifiers' UTF-8 bytes (the same order), which yields `D − L` and the
delivered rows `D` lacks in one merge; then each lane's pending rows, ring
lane first, in `decision_seq` order through `notify_presented_pending`, which
yields the adds in pass order without a sort. The pass keeps only the
identifiers it removes, dismisses or records, the first 64 adds under either
answer of the permission (the permission is read after the snapshot, as
before), and the key of every pending first present, held as numbers rather
than text (a canonical identifier is a store tag and integers, 1.7.10); the
sightings are a table of those keys updated in place. A delivered row
another build added, re-added under `codeIdentityBoundList` (1.8.5), comes
after the pending rows' adds within the 64.

A first present is stale when this reconciler instance first saw its row
`pending` 120 s or more of awake time ago (`SuspendingClock`, held in
memory, 1.3.5), or when the row was already `pending` when the instance
started (a previous owner or process instance decided it, so an add may have
happened without a record). The instance reads those inherited rows, the
pending ones alone, when it prepares, which the new owner does before it owns,
so a backlog of delivered rows never lengthens a handover (backbone 9.1). A
stale row is still shown once, but never with a
sound or a banner: a burst after a presenter stall, an owner change or a
restart can only add quietly to Notification Center (round 3:
R3-NOTIFICATIONS-04). A yielding owner runs one last pass, bounded at 1 s,
before its writer closes (1.3.2; never for `loggingOut`, 1.8.5), so in a normal handover no row is pending at
the new owner's start and every notification keeps its sound.

Triggers: the in-process change feed when `notificationLedger` is dirty
(coalesced to 50 ms; a feed wakeup whose records an earlier wakeup already
took triggers nothing, CR-W13-9), component start, `didWake`, activation (UI role), the
5-minute safety pass, and a presenter error (retried under the backbone
`RetryPolicy`; `posterStalled` after 5 minutes without progress). The loop
waits for a trigger or its timed pass with one `OpenedClock.wait(for:or:since:)`
on awake time over the `ReconcileSignal`'s `WakeSignal` (the 50 ms coalescing
follows a signal only; a timed pass runs at its instant); its feed and loop
children, the last pass and its 1 s bound, and passes queued behind a running
one are tracked waits of the time source's activity (BB 3.7, CR-W13-42), and
`UserNotificationPresenter`'s center answers are `ExternalWait`s. A request
the presenter refuses as invalid becomes `rejected(.presenterRejected)` with an
`error` log, so one bad request never blocks the lane. Ring re-alerts are
ordinary decisions: `LedgerDeadlines` commits a `re-alert` (1.8.2) for each
ringing call every 25 s of awake time from its present decision (it applies only while the row is `delivered`), and the commit
triggers a pass like any other, so the reconciler is the only component that
ever adds (round 3: R3-NOTIFICATIONS-05).

#### 1.8.4 Why it is exactly once and loses nothing

- One row per subject identifier (replace, never add a second), one decision
  per ledger change, one add per row revision within an instance; inherited
  rows are reconciled against the delivered list before any add.
- Only the owner adds, and it adds and lists sequentially within one pass, so
  the removal of `D − L` in step 3 can never remove a notification that was just
  posted: every identifier the OS lists was added from a row that was in `L`
  when the add ran, and a row leaves `L` only by a later withdraw decision,
  which is the intended effect (attack R1-IC-04). There is no second adder: ring
  re-alerts are ledger decisions added by the same pass (1.8.2, 1.9), so an
  ended ring cannot be re-added after its withdrawal and a ring the user
  closed is learned as dismissed (round 3: R3-NOTIFICATIONS-05).
- `dismissed` is learned, never guessed: a row is marked only when it was
  recorded `delivered` before the pass read `D` (the record commits at the end
  of an earlier pass) and `D` no longer lists it. With one bundle identifier
  that list is complete, whichever role added the notification (round 2:
  R2-NOTIFICATIONS-10).
- Power loss: decisions and records are in the power-safe account store. A
  record commits without a sync of its own (1.8.3), so a power cut can lose
  the records that no later commit synced: those of the adds since the last
  power-safe commit of the store, which the next sync batch makes (or a
  checkpoint). Decisions are never lost with them: every decision commits in a
  power-safe batch, and a lost record only takes the log's unsynced end with
  it. At restart those rows are inherited and, because Notification Center
  persists delivered notifications, found in `D` and recorded without a second
  add (a row updated since its unrecorded add is added again quietly, in place,
  so the OS never keeps the older revision; CR-W7-12). A row whose add the OS
  itself lost is re-added silently, as every inherited row is stale. The worst
  case is one silent copy of a notification the user dismissed between its add
  and the power cut, before the store's next power-safe commit.
- Cost: no import commit and no mark commit before an add: the add follows the
  batch commit that decided it, and one commit per pass, with no sync of its
  own, records up to 64 adds (budgets in 1.15).

#### 1.8.5 Owner changes, updates and logout

| Situation | What happens |
|-----------|--------------|
| Handover in either direction | The yielding owner's last pass (1.8.3), then the new owner's reconciler starts from the same rows and the same delivered list. Nothing is transferred, re-presented or swept. |
| The app quits while no other process can own the account (sealing key unavailable to the agent, agent not running) | Notifications stay visible; the next owner withdraws those read elsewhere at its first pass. While nobody owns the account nothing is withdrawn, just as nothing new is delivered; the quit sheet named the cause (1.10.4). |
| Update installed | Primary (0.3 W0-6 (b) yes): nothing to do; the new build lists and removes the previous build's notifications. Branch `codeIdentityBoundList` (W0-6 (b) no): at the first pass of a build, `delivered` rows whose `added_build` differs from the running build and that `D` does not list are re-added `.passive` and silent instead of being marked dismissed; the old copies become residual orphans (summary of residual risks). |
| Background delivery switched off | The agent stops or stays dormant (1.2.4); its notifications remain and are managed by the app's reconciler like any other (round 2: R2-NOTIFICATIONS-11). |
| Logout | `NotificationWipe.removeDelivered(account:)` (5.2), called by the journal's `wipingLocal` step after `acquireForWipe` holds the account's lease and before the directory is deleted: every delivered identifier with the account's prefix is removed, from whichever process runs the step. It needs no writer and changes no ledger row (the rows are deleted with the directory). Holding the lease proves that no reconciler of the account runs, and every owner skipped its last pass at `stoppingOwners` (1.3.2), so nothing can be added after the removal; a crash before the deletion repeats the step, which is idempotent (round 3: R3-NOTIFICATIONS-10). |
| Prefix sweep | At app launch and at agent start, every delivered identifier `fab1.<AccountKey>.` whose account may not be owned is removed: no registry row, or a known stage other than `active` and `softLoggedOut` (the acquisition predicate of 1.3.2; a store deleted after a crash in the middle of a logout, an account retired while no process ran). An `unknown` stage (an old build reading a newer registry) is never swept. Because the swept set is exactly the set no process can own, no reconciler ever sees a swept identifier missing from `D`, so a sweep can never be recorded as a user's dismissal (round 3: R3-NOTIFICATIONS-11, R3-INTEGRITY-08). |

#### 1.8.6 Presenter mapping to UserNotifications

`UserNotificationPresenter` (FabricPlatform, actor, off the main thread):

| `PresentationRequest` | `UNMutableNotificationContent` / request |
|-----------------------|------------------------------------------|
| `identifier` | request identifier: the `NotificationIdentifier` itself |
| `group` | `threadIdentifier` (`fab1.<AccountKey>.g.<room>[.<thread root>]`) |
| `category` | `categoryIdentifier` (table below) |
| `text` | `title`, `subtitle`, `body` rendered by `NotificationTextRenderer` before the presenter is called (`PresenterRequest` carries the rendered text, CR-W8-2) |
| `sound` | `nil`, `.default`, or `UNNotificationSound(named: "fabric-ring.caf")` |
| `interruption` | `.active` or `.passive`. `.timeSensitive` is not used: it needs an entitlement that requires a provisioning profile, which this build does not embed |
| `destination` | `userInfo["x-fabric-open"]` = `ActivationURL` string |
| relevance | `relevanceScore`: highlight 1.0, two-member room 0.8, other 0.5, summary 0.3 |
| badge, attachments | never (the Dock badge belongs to the UI role, 1.11.2; no media leaves the store) |

| Category | Actions | Placeholder when previews are hidden |
|----------|---------|--------------------------------------|
| `message` | Reply (text input), Mark as Read | "Message" |
| `placeholder` | Mark as Read | "Message" |
| `invite` | Accept, Decline (destructive) | "Invitation" |
| `ring` | Answer (foreground), Decline (destructive) | "Call" |
| `callWaiting` | Answer (foreground), Decline | "Call" |
| `missedCall` | Call Back (foreground) | "Missed call" |
| `summary` | Mark as Read | "Messages" |
| `verificationRequest` | Verify (foreground: opens the flow after handover), Ignore | "Verification request" |
| `verificationRequestUnsupported` | Ignore | "Verification request" |
| `responseNotSent` | Open (foreground) | "Message not sent" |
| `quarantinedActivity` | Open (foreground) | "New activity" |
| `health` | Open (foreground) | none |
| `unsupportedCall` | none | "Call" |

A `verificationRequest` alert whose request names no method Fabric offers
(its `methods` share nothing with Fabric's `m.sas.v1`, `m.qr_code.show.v1`,
`m.qr_code.scan.v1` and `m.reciprocate.v1`) posts in
`verificationRequestUnsupported`: no Verify, since there is nothing to start,
and Ignore, the same `cancelVerification` with `m.user` as below, so the user
can reject it as `end_to_end_encryption.md` asks ("no supported method was
found ... allow him to manually reject the request"); nothing cancels it
before that. The body is DESIGN.md [S14]'s card sentence, and the alert is
withdrawn when the card goes: the earlier of the request's timestamp plus 10
minutes and its receipt plus 2 minutes, a matching cancel, or another own
device's `m.key.verification.ready`. For this the content case carries the
fact, `verificationRequest(account:requester:supportedMethod: Bool)`, read
from EI's reader of open requested flows (1.7.3), which carries the request's
`methods` with `RequestSupport` and that deadline (DESIGN.md 4.4: A45 and A47,
built as CR-W7-23 and CR-W7-25; a payload written before reads `true`); W14.14
builds the category and the poster's choice over it (CR-W14-23).

Both roles register the same categories at start (`setNotificationCategories`
is per bundle, so the set is identical whichever role registered last). Both
roles' delegates return `[.banner, .list, .sound]` from
`userNotificationCenter(_:willPresent:)`: suppression was already decided at
commit, and during a handover window the posting process can be the headless
one while the bundle is frontmost.

#### 1.8.7 Responses and activation

```swift
/// A user response to a notification, decoded by whichever role received it (FabricRuntime).
package enum NotificationResponse: Sendable, Equatable {
    /// Default click.
    case open(NotificationDestination)
    /// Inline reply text.
    case reply(NotificationDestination, UserText)
    /// Mark as Read.
    case markRead(NotificationDestination)
    /// Accept or decline an invite.
    case invite(NotificationDestination, InviteAnswer)
    /// Answer or decline a ring.
    case call(NotificationDestination, CallAnswer)
    /// Call back from a missed call.
    case callBack(NotificationDestination)
    /// Dismiss a verification request notification (CR-W9-2).
    case ignoreVerification(NotificationDestination)
}

/// What a response does; every command is in the inbox before the OS completion handler runs.
package enum ResponseEffect: Sendable, Equatable {
    /// Open the UI on the destination.
    case activate(ActivationURL)
    /// Submit a command to the account's inbox (owner executes it).
    case submit(Command)
    /// Both, command first.
    case submitThenActivate(Command, ActivationURL)
}
```

A guest account's responses are the same commands; what DC does with them
follows the guest profile (1.3.7): Mark as Read is held locally, Accept
joins by room ID, Reply and call Decline send through `PUT /send`.

| Response | Effect |
|----------|--------|
| click | `activate` the destination (room, event, thread; or the fix for a health notice) |
| reply | `submit` DC's send command in the room, with an `m.thread` relation when the notification belongs to a thread (N19): the relation is written into the content (`rel_type: m.thread` to the root, `is_falling_back` with `m.in_reply_to` the notified event), because DC sends the content as given and the command's `SendThread` only places the echo; both come from one `ReplyThread`; the owner encrypts (C34); the sent event withdraws the notification (1.7.8). A reply that cannot become that command (the store cannot name its conversation now, or the inbox refused the send) is never dropped: the UI role opens the conversation with the text after its draft in the message box, saying it was not sent; the headless role records it in the account's inbox as `sync.notificationReply` (the notification's store numbers and the text, sealed with the account's key), which the owner imports as one ordinary send under the command's identity, so it is sent once and held like any message; only when the inbox cannot take it either (the account's key locked away) does the headless role open the conversation, as before |
| Mark as Read | `submit` DC's mark-read command at the notified event (unthreaded at the newest event for summaries) with `ReadEvidence(userAction: .notificationAction)` and the user's receipt visibility |
| Accept / Decline invite | `submit` DC's join or leave command |
| Answer call | `activate` the call destination; the UI role's VoIP answers (media is UI-only) |
| Decline call | `submit` ES's reject command (sent through DC's room send) without opening a window (V5) |
| Call Back | `activate` a call-start destination |
| Verify (verification request) | `activate` the verification destination; the UI answers the request after it acquires (EI 1.24) |
| Ignore (verification request) | `submit` EI's `cancelVerification` with code `m.user` |

Every command submitted from a response carries `CommandOrigin.notificationResponse(identifier)`;
DC keeps it on the intent, and if that intent parks (`blockedByPolicy`,
`interactiveAuthRequired`, `signedOut`) or fails, the ledger presents a
`responseNotSent` alert (1.7.3) naming the room and the reason, withdrawn when
the intent succeeds or is cancelled, so a reply typed into a notification is
never silently stuck (attack R1-B10). A reply parked `blockedByPolicy` needs no
retry: acknowledging the identity change or verifying the user reopens it in
the transaction that settles the pin (EI 1.18), and it goes out. The inbox never refuses a writer of any
build (backbone 3.8: `min_writer_build` pinned at 0, `payload_version` per
row), so a response received by an outdated headless process is committed
like any other and imported exactly once through the inbox tombstone (backbone 4.2);
there is no side table and no second import path. If the importing owner does
not know the command's kind or payload version (an old agent importing what a
newer app wrote), the row waits in the inbox, holding its lane, until a build
that knows it owns the account (backbone 4.2; round 2: R2-INTEGRITY-08,
R2-INTEGRITY-11).

Routing. macOS hands a response to either process of the bundle while both
run, not consistently (0.3 W0-1, F-PN16), and to the headless process while it
runs alone (W0-2, F-PN17), so both roles install the same
`NotificationResponseRouter` as their `UNUserNotificationCenterDelegate`
before `finishLaunching`, and the router's effect does not depend on where it
runs:

| Response delivered to | Commands | Activation |
|-----------------------|----------|------------|
| The running UI role | `CommandSubmitter`, before the completion handler | navigate in-process; the click already activated the UI |
| The UI role, launched by macOS for the click (W0-2, other outcome; not observed) | the same, once the delegate receives the response at launch | the destination is queued until the store and window are ready (F-PN5) |
| The headless role while the UI runs (W0-1, observed) | the same | `ActivationRelay`, warm path |
| The headless role while no UI runs (W0-2, observed) | the same | `ActivationRelay`, cold path |

A process that does not own the account reaches its inbox and readers through
`ProcessAccounts`, and both are sealed under the account's key, which a process
holds only after a custody check found the Keychain item matched to the store
(EI 1.7). The ownership loop runs that check before it acquires, but the
agent's loop waits on `app.lock` before its check, so an agent that receives a
response while the app owns the account has never run one. `ProcessAccounts`
therefore runs the custody check itself before it hands out a non-owner's inbox
or readers whenever the key is not available: the check only reads, publishes
the key on a match and writes nothing; its verdict (health, retirement) stays
the ownership loop's to act on. Without the key the command could not be
sealed, the router would open the UI instead, and the reply would never reach
the owner (PN-S57; CR-W9-7). An account whose directory the logout journal's
wipe already retired has no inbox: opening it never creates
`accounts/<AccountKey>/` (backbone 3.1), so a response still in flight when the
wipe ran finds the submitter unavailable and is dropped, and the retired
directory does not come back (CR-W13-71).

`ActivationRelay` (headless role only) has one sequence for both paths, so it
never depends on how LaunchServices picks among processes that share a bundle
identifier:

1. Append `activation_request(seq, url)` to `agent.sqlite` and post
   `activationRequested`.
2. `ApplicationLauncher.openFreshInstance`: `NSWorkspace.openApplication(at:
   Bundle.main.bundleURL, configuration:)` with
   `createsNewApplicationInstance = true`, `activates = true` and the arguments
   `["--activation", "<seq>"]`. It can never start the headless role, which
   needs the agent argument (backbone 1.4.1). The headless role is no
   application (1.2.4), so macOS does not activate it for the response it
   delivered (F-PN18 measured that it did while the role created
   `NSApplication`), and it hands no activation over (`ApplicationLauncher`
   with `HandOver.none`): `NSApplication.shared` would make it an application
   again. The launch's `activates` brings the UI role forward; row E4 is to
   show it does.
3. The new process is a UI-role instance, running with activation policy
   `.accessory` until it holds `app.lock` (1.13). In its `instanceLock` phase:
   - it takes `app.lock` (cold path): it is the UI; it switches to `.regular`
     and navigates to request `seq`;
   - `app.lock` is held (warm path): it is an activator: it stays `.accessory`
     (no Dock tile, no switcher entry; 0.3 W0-3), finds the running UI
     (`RunningProcessProbe`: this bundle, activation policy `.regular`, pid
     not its own), calls `NSApp.yieldActivation(to:)` for it, posts
     `activationRequested` and exits without creating a window.
4. Consumption is defined by the rows alone, with no timestamp (round 3:
   R3-NOTIFICATIONS-09). The agent keeps a row for 30 s of awake time after
   appending it (instants in memory, `SuspendingClock`) and deletes every row
   at its start, so every row a UI can read is a click of the last 30 s. A UI
   process keeps its consumed position (`agent_file.file_id`, `seq`) in memory,
   initially none. At window-ready, on `activationRequested` and at every
   activation it reads the rows newer than its position, navigates to the
   newest, records it as consumed and calls `NSApp.activate()` (fallbacks in
   0.3 W0-3); a new `file_id` after a recreation resets the position (1.10.2).
   So a click that arrives while a Dock launch is starting is opened by the
   starting UI whichever of the two processes wins `app.lock`, and a request
   older than 30 s can never move a starting UI.

```sql
-- agent.sqlite (single writer: the agent singleton)
CREATE TABLE activation_request (
  seq  INTEGER PRIMARY KEY,
  url  TEXT    NOT NULL                 -- ActivationURL (store nids only); deleted 30 s after insertion
) STRICT;
```

A Finder or Dock open of `Fabric.app` never reaches the agent: it is no
application LaunchServices knows, so the open starts the UI role itself (0.3
W0-8, F-PN23 superseded, row A14). The URL is
`x-fabric-open://n?v=1&k=<kind>&a=<AccountKey>&r=<room nid>&e=<event
nid>&t=<thread root nid>` (parameters in this order, only those the kind
uses; kind `health` carries an optional `a`, a verification destination
carries `d=<alert digest>`; a ring's Answer is kind `answer` with the ring's `r`
and `e`, and a missed call's Call Back is kind `callBack` with `x=1` after `r`, so the
window answers the call or places a voice call through the header button's rules
instead of only opening the room, while a click on either notification only opens it;
decoding is strict: version, kind, exact parameter
set and order, positive nids; the codec lives in FabricNotify, CR-W8-2); the UI resolves nids through a reader, queues the
destination until its store and window are ready (it can arrive before
`applicationDidFinishLaunching`), and renders from the store with no network
(N17).

### 1.9 Call ringing

Call signalling and media belong to ES; PN decides when Fabric rings, presents
the ring through the reconciler and ends it. The decision is part of the ledger
transaction, so it sees the whole batch after decryption (V2, spec "Call Event
Liveness").

```swift
/// What the ring decider concluded for one call in one transaction (FabricNotify, pure).
package enum RingDecision: Sendable, Equatable {
    /// Start ringing for the remaining lifetime.
    case ring(remaining: Duration)
    /// The user is in another call: show a silent call-waiting alert for the remaining lifetime.
    case waiting(remaining: Duration)
    /// Do not ring.
    case noRing(NoRingReason)
    /// Stop an existing ring.
    case stop(RingOutcome)
}

/// Why an invite does not ring.
package enum NoRingReason: Sendable, Equatable {
    /// Placed by the user (any own device).
    case ownCall
    /// `invitee` names another user.
    case notForMe
    /// The room's join rule is `public` (spec recommendation); the timeline still shows it.
    case publicRoom
    /// The push decision for the invite is silent (the user disabled `.m.rule.call` or muted the room).
    case silentByRules
    /// Answered, selected, rejected or hung up already in the store.
    case alreadySettled
    /// The remaining lifetime at commit is under 10 s.
    case expired
    /// Server age unknown and the arrival is not live.
    case unknownAgeOutsideLive
    /// A catch-up invite with a known age never rings; the ledger shows "Call from" or a missed call (CR-W7-6).
    case catchUpArrival
}

/// How a ring ended (persisted in notify_ring.outcome).
package enum RingOutcome: Int, Sendable, Equatable {
    /// Answered on this Mac.
    case answeredHere = 1
    /// `m.call.answer` or `select_answer` from another own device or party.
    case answeredElsewhere = 2
    /// Declined on this Mac.
    case declinedHere = 3
    /// `m.call.reject` from another own device.
    case declinedElsewhere = 4
    /// The caller hung up or cancelled.
    case callerEnded = 5
    /// The lifetime elapsed.
    case expired = 6
    /// The user left the room.
    case membershipEnded = 7
}
```

| Rule | Detail |
|------|--------|
| Input | ES's `CallStateReader` rows changed in the transaction (5.3), normalised across `version` 0, `"1"` and other values (V11), with the invite's lifetime, `invitee`, `party_id`, media kind and every answer, select_answer, reject and hangup seen so far. |
| Start | Not own, for me, room not public, push decision notifies (`.m.rule.call` underride, sound `ring`), not settled, the invite is a candidate classified `live` (1.3.4), and remaining ≥ 10 s, where remaining = min(lifetime, 120 s) − min(clamped age, 10 s) − time since receipt on `ContinuousClock` (sleep included). The 10 s plausibility bound exists because tuwunel's age includes the sending server's clock skew (backbone F21): a live candidate reached the homeserver within its observation window, so a larger age is skew, not delay, and a slow federated clock can no longer turn a ringing call into a missed one (attacks R1-IC-08, R1-B5). The 120 s cap bounds a ghost ring when a hangup is lost and the sender's clock runs fast. |
| Unknown age | A `live` invite with unknown age rings for min(lifetime, 60 s) from receipt. A missing age is never read as zero (V2). |
| One rule for both rings | The remaining time is `InviteLiveness.remaining(lifetime:age:sinceReceipt:)` in FabricVoIP, with its constants (`ringCap`, `plausibleAge`, `unknownAgeRing`, `minimumRemaining`) and `InviteJoinRule` (`RingJoinRule`); `RingDecider` calls it, and the app's `CallSessionRegistry` presents an invite in-app (the ring mirror, ES 1.6.7) only when the room is not public and the same remaining time is at least 10 s, expiring it when that time has passed, so the mirror never shows what this ring suppresses (R149, CR-W14-50). The registry also never presents an invite whose call an event read before it already ended (this person's answer or rejection from another device, a hang-up, the caller's `select_answer`), as `alreadySettled` keeps the system ring silent: an encrypted invite whose room key arrives after those events meets them, remembered per call for `ringCap` (audit once-and-order-2, G4-1). |
| `catchUp` invite | Never rings. If its clamped age plus time since receipt is under its lifetime and it is not settled, it is shown as an individual `missedCall`-style "Call from <caller>" notification with Call Back; otherwise as a missed call. |
| Busy | CallState reports an active call of this account: `waiting` (category `callWaiting`, no ring sound, no re-alert). |
| Calls not offered | ES 1.4.7's Calls row (CR-W12-74): a ring's Answer and Decline send `m.call.answer`, `m.call.reject` or `m.call.hangup`, which are not `m.room.message`, and `guest_access.md` lets a guest send them only from v1.2. Before a `ring` or `waiting` is presented the ledger asks `LedgerConfiguration.incomingCalls` (`IncomingCallOffer`, read in the ledger's transaction): `AnswerableCalls` for a member, `GuestIncomingCalls` for a guest, which is `answerable` only while the account store's server facts advertise v1.2 or later (`AccessProfile.incomingCalls`, wired by `AccountComposition`). When it answers `notOffered`, nothing rings and no ring row is written: the invite is one silent "Call from <caller>" notification in the messages lane (the `catchUp` row's presentation, category `missedCall`), so no Answer or Decline is ever offered, and the timeline shows the call. |
| Present | Ring lane: `present` with category `ring`, sound `fabric-ring.caf` (always: a ring never shares the sound budget of messages, so a ring in a later segment of a catch-up response rings at once, round 2: R2-INTEGRITY-07), for the remaining lifetime of the Start row (ended by the Deadline row). Every 25 s of awake time from the ring's present decision, while the call is `ringing` and its presented row `delivered`, `LedgerDeadlines` commits a `re-alert` decision (1.8.2) as a `notify.deadlinesDue` job; the reconciler adds it after reading the delivered list, so a re-add replaces the one notification, a ring the user closed is recorded `dismissed` and re-alerts stop (the call keeps ringing elsewhere and in the app), and a ring withdrawn by a hangup is never re-added (round 3: R3-NOTIFICATIONS-05). |
| Stop | Any `RingOutcome`: `withdraw` the ring. `callerEnded` and `expired` add a `missedCall` present (exempt from catch-up limits); `answeredElsewhere`, `declinedElsewhere`, `answeredHere`, `declinedHere` add nothing (V3). |
| Deadline | `LedgerDeadlines` (owner, lease-scoped) holds a `ContinuousClock` deadline per ring and commits `notify.deadlinesDue` at the deadline, which ends the ring as `expired`. The ring row also persists its end as a `ServerInstant` (`ends_at`): the `Date` header of the response that carried the invite plus remaining (backbone 3.7); no sending-server clock enters it. Sync keeps its normal long poll during rings (V10). |
| Owner change | The new owner's `LedgerDeadlines` waits for its first committed segment (spec: signal only after a completed sync), takes that response's `Date` header as homeserver now, and either continues with `ends_at − now` (at least 10 s left, re-alerting 25 s later) or ends the ring as `expired`. A row with `end_basis = unknown` (the response had no `Date` header) ends as `expired`: no ghost rings, and no refetch whose age would carry skew. |
| Encrypted DM | An undecryptable event's type is unknown, so it cannot be recognised as a call before decryption. It follows 1.7.6: within 8 s a key turns it into a ring; after 8 s the DM placeholder (sound by `.m.rule.encrypted_room_one_to_one`) alerts at once and is replaced by the ring when the key arrives inside the lifetime. The ring's remaining lifetime is the Start row's, counted from the invite's receipt, never from the key's: the owner keeps the arrival instant behind the placeholder until the placeholder is replaced, updated or withdrawn (CR-W7-16). |
| Not v1.19 | MatrixRTC notifications (`m.rtc.notification`, `org.matrix.msc4075.*`) are ordinary events: no ring, category `unsupportedCall` when the rules notify. |
| Foreground app | The system ring is the only ringing sound; ES's in-app call panel is silent. |
| Ignored | An incoming invite whose ring the decision suppressed because the room is public (`publicRoom`), the push rules are silent for it (`silentByRules`: `.m.rule.call` off or the room muted) or it names another member as `invitee` (`notForMe`) is recorded in `notify_ring_ignored` with that reason, in the transaction that decided it (CR-W7-21; spec `voip_events.md` "Invitees": a client that suppresses ringing still shows the invite and annotates that it was ignored). The row is written once and never rewritten when the join rule or the rules change later. `ownCall`, `alreadySettled`, `expired`, `unknownAgeOutsideLive` and `catchUpArrival` invites, invites that rang, and invites from history fetched below the horizon have none. ES's timeline reads it for the invite's row (`IgnoredRings.reason`, `CallEventKind.ignored`: "Call from Alice · Silenced", or "Call from Alice to Bob" for another member); `notify.prune` keeps the newest 2,000 rows and a forgotten room's rows go with its events. |

### 1.10 Delivery health and "notifications paused"

#### 1.10.1 The model

```swift
/// Delivery health of one scope (FabricNotify; published in-process, persisted by the agent).
package enum DeliveryHealth: Sendable, Equatable {
    /// Notifications flow.
    case healthy
    /// Sync is making expected progress that has not committed yet; shown as progress, never as a
    /// problem and never as a health notice (1.10.2).
    case catchingUp(CatchUpProgress)
    /// They may not; the single most important problem.
    case degraded(DeliveryProblem)
}

/// Why sync has not committed yet although it is healthy.
package enum CatchUpProgress: Sendable, Equatable {
    /// An answer's bytes have been arriving for 5 s of satisfied time without it completing (1.10.2).
    case slowLink
    /// A computed request (server-side catch-up; never a repeated long poll, 1.10.2) is inside its
    /// first-byte deadline.
    case serverPreparing
}

/// Why notifications may not arrive (backbone 5.5 "Delivery health"; ordered by priority).
package enum DeliveryProblem: Sendable, Equatable {
    /// Agent scope: the login item must be approved in System Settings.
    case loginItemNeedsApproval
    /// Agent scope: registered but no live agent within the registrar's bound (F-PN3 class, step 6 of 1.2.3).
    case agentNotRunning(RegistrationFailure)
    /// Agent scope: an update is installed and the app has not been opened since.
    case agentOutdated
    /// Fabric's one notification permission does not allow posting (both roles, 1.8.1).
    case notificationsNotAuthorized(PresenterAuthorization)
    /// Account scope: the session ended (soft logout, EI).
    case sessionEnded
    /// Account scope: the sealing key cannot be read now (EI, C99).
    case sealingKeyUnavailable(Unavailability)
    /// Account scope: storage health (DC, backbone 5.2).
    case storageUnavailable(StorageHealth)
    /// Account scope: rollback or copy detected (EI, C13).
    case storeIntegrity(StoreIntegrityProblem)
    /// Account scope: no committed batch, completed poll or received byte for 10 minutes of awake
    /// time on a satisfied path, and no computed request inside its first-byte deadline (1.10.2).
    case syncStalled
    /// Account scope (agent): the process died three times in a row while owning the account at the
    /// same sync position, before committing a final segment (a crash loop on one catch-up); the agent
    /// stops acquiring the account until the position or the build changes (1.10.2).
    case catchUpKeepsFailing
    /// Account scope: five identical unparseable responses (backbone 2.7).
    case serverResponsesUnreadable
    /// Account scope: a request of the account was refused with `M_RESOURCE_LIMIT_EXCEEDED`, with the error's
    /// `admin_contact` and message, and whether the sync engine's maintenance retry waits on it (`syncRetrying`, the
    /// card cannot be dismissed) or only the user's requests were refused (`awaitingUser`); codes
    /// `resourceLimited.syncRetrying` and `resourceLimited.awaitingUser` (CR-W6-16).
    case resourceLimited(ResourceLimit, retry: LimitRetry)
    /// Account scope: the agent should own the account but has not acquired it for 2 minutes.
    case ownershipUnavailable
    /// Account scope: pending presented rows made no progress for 5 minutes of awake time.
    case posterStalled
}

/// What the user should understand about one account's notifications (FabricRuntime).
package enum EffectiveNotificationState: Sendable, Equatable {
    /// Notifications arrive while Fabric is open and while it is closed.
    case on
    /// They arrive only while Fabric is open, for this reason.
    case onlyWhileOpen(DeliveryProblem)
    /// The user turned them off.
    case off(OffReason)
    /// They may not arrive at all.
    case degraded(DeliveryProblem)
}

/// User choices that switch notifications off (states, not problems).
package enum OffReason: Sendable, Equatable {
    /// `.m.rule.master` is enabled (possibly by another client, N15).
    case masterRule
    /// "Notifications on this Mac" is off.
    case deviceDeliveryOff
    /// Background delivery is off (agent unregistered by choice).
    case backgroundDeliveryOff
}

/// The app's view of whether the agent can deliver while the app is closed (FabricRuntime),
/// computed from `RegistrationState`, `agent.sqlite` and `RunningProcessProbe`.
package enum AgentAvailability: Sendable, Equatable {
    /// Registered and running this build (the permission is shared, so it is not part of this).
    case available
    /// Not available; the problem is one of the agent-scope cases of `DeliveryProblem`.
    case unavailable(DeliveryProblem)
}
```

#### 1.10.2 Watchdog expectations

`DeliveryWatchdog` runs in both processes on top of the backbone supervisor
(6.4). Awake time is `SuspendingClock`; nothing is measured while the path is
unsatisfied unless stated.

| Check | Process | Threshold | Effect |
|-------|---------|-----------|--------|
| Sync loop progress | owner | no committed segment, completed request or received response byte for twice the current request's deadline (first-byte deadline before the first byte, idle deadline after; ES 1.2.1) of awake time on a satisfied path | loop restarted, `fault` log (backbone 6.4); a response that is still arriving is never cut (attack R1-P2) |
| `syncStalled` | owner | 10 minutes awake on a satisfied path without a committed segment and without received bytes, excluding time in which a computed request (ES 1.2.1 `TimeoutProfile.computed`: skeleton, `timeout = 0`, bootstrap chunk) is inside its first-byte deadline; a run of computed attempts counts as stalled only once their cumulative first-byte waiting exceeds 30 minutes. A long poll repeated with an escalated first-byte deadline after a first-byte timeout is never excluded: it stays a long poll for health (backbone 9.1), because a missed first byte is as likely a dead path as a computing server (round 3: R3-PERFORMANCE-01) | degraded. While an answer's bytes have been arriving for 5 s of satisfied time without the answer completing (`SyncLivenessModel.slowLinkAfter`), the state is `catchingUp(.slowLink)`: a slow link is judged over that window, never from one moment of one answer, so a long poll waiting for news, an answer that completes sooner whatever its size, and bytes counted after their answer completed are progress (counting every answer's last millisecond as a slow link flipped the health hundreds of times an hour on a server answering in a third of a second, 2026-11-13). While a computed request waits within its deadline it is `catchingUp(.serverPreparing)`: both are shown as progress, never as a problem and never as a health notice (round 2: R2-PERFORMANCE-12) |
| `serverResponsesUnreadable` | owner | backbone 2.7 rule | degraded |
| `resourceLimited` | owner | a request of the account refused with `M_RESOURCE_LIMIT_EXCEEDED` (`ResourceLimitWatch`, source `requests`); cleared when a later state-changing request (its endpoint's `EffectClass` is a write, never a `GET` or a query `POST` such as `/keys/query`), or a request of a refused kind (the sync engine's own retry of `/sync`), is answered (CR-W6-16) | degraded |
| `ownershipUnavailable` | agent | `app.lock` free, store initialised, not owning for 2 minutes awake, counted from the first of a run of blocked waits: neither a change that finds the account still blocked nor a retry after a transient failure (1.3.2) restarts it, and a UI role's priority, a stage or scope that rules the account out, or an owned lease ends the run (CR-W13-163) | degraded, holder record logged |
| `posterStalled` | owner | pending presented rows and no reconciler pass that recorded progress for 5 minutes awake (component restarted after 60 s) | degraded |
| `sessionEnded`, `storageUnavailable`, `storeIntegrity`, `sealingKeyUnavailable` (except `locked`) | any | definitive state | degraded at once |
| `sealingKeyUnavailable(.locked)` | any | 10 minutes after login | degraded |
| registration problems | app (agent scope) | 1.2.3 | degraded |
| `notificationsNotAuthorized` | both roles (the permission is shared) | 1.8.1 | degraded at once |
| `agentOutdated` | agent | disk build differs (1.4) | degraded at once |
| `catchUpKeepsFailing` | agent | `agent_account.catch_up_starts` reaches 3 (below) | degraded at once; health notice; the account stays `observing(.blocked)` until the store's position digest or the running build changes (1.3.2) |

No failure state is persisted across restarts (backbone 6.4), with one
exception that is a count, not a state of the process (Law 14 allows counts,
round 3: R3-PERFORMANCE-08): a process that dies on every attempt at one large
catch-up never commits, so nothing in memory can notice the loop, and launchd
restarts it every 10 s, each time recomputing and downloading the response.
The agent therefore counts its ownerships per account in `agent_account`: in
an `agent.sqlite` write right after each acquisition, once the owner is built
and before the first request (a start that fails in the process did not die and
is retried, 1.3.2, so it is never counted; CR-W13-163), it sets
`catch_up_position` to the store's current `SyncPositionDigest` and
`catch_up_build` to its own build, incrementing `catch_up_starts` when both
are unchanged and setting it to 1 otherwise; at the first committed final
segment of that ownership, and at any orderly release (a yield of any reason,
including the `SIGTERM` stop), it clears all three. So only ownerships that
ended by the process dying before a final segment accumulate, and three of
them in a row at one position with one build raise `catchUpKeepsFailing`. A position or build change ends it,
so the app syncing past the response, or an update, resumes background
delivery by itself. Apart from this count, the agent writes the current
health to `agent.sqlite` only so that the app can show it.

```sql
-- agent.sqlite (single writer: the agent singleton)
CREATE TABLE agent_status (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  build_id       BLOB    NOT NULL,      -- running FabricBuildID
  disk_build_id  BLOB    NOT NULL,      -- FabricBuildID found on disk at the last check
  pid            INTEGER NOT NULL,
  instance_id    BLOB    NOT NULL,      -- 16 random bytes per process start
  phase          INTEGER NOT NULL,      -- AgentPhase code (1.2.4), dormant reason included
  authorization  INTEGER NOT NULL       -- PresenterAuthorization the agent last read (the shared permission)
) STRICT;

CREATE TABLE agent_file (
  id       INTEGER PRIMARY KEY CHECK (id = 1),
  file_id  BLOB    NOT NULL             -- 16 random bytes written when this file is created (or recreated)
) STRICT;

CREATE TABLE agent_account (
  account_key            BLOB    PRIMARY KEY,
  ownership              INTEGER NOT NULL,  -- OwnershipState code
  health                 INTEGER NOT NULL,  -- 1 healthy, 2 degraded
  problem                TEXT,              -- DeliveryProblem case encoding
  yield_liveness         INTEGER NOT NULL DEFAULT 0, -- bumped at most once per second while yielding and
                                            --   finishing a response: a response byte or a committed segment (1.3.3)
  catch_up_position      BLOB,              -- SyncPositionDigest at the last ownership that has not yet committed a
                                            --   final segment (crash-loop count, below)
  catch_up_build         BLOB,              -- FabricBuildID of that ownership
  catch_up_starts        INTEGER NOT NULL DEFAULT 0, -- consecutive such ownerships at that position and build
  CHECK ((health = 2) = (problem IS NOT NULL)),
  CHECK ((catch_up_starts = 0) = (catch_up_position IS NULL)),
  CHECK ((catch_up_position IS NULL) = (catch_up_build IS NULL))
) STRICT;

CREATE TABLE health_notice (
  identifier   TEXT    PRIMARY KEY,     -- fab1.h.agent or fab1.h.<AccountKey> (never under an account's reconciler prefix)
  scope        INTEGER NOT NULL,        -- 1 agent, 2 account
  account_key  BLOB,
  problem      TEXT    NOT NULL,
  shown        INTEGER NOT NULL,        -- 1 shown, 2 withdrawn (recovered), 3 set aside while the app holds app.lock (CR-W9-5)
  CHECK ((scope = 2) = (account_key IS NOT NULL))
) STRICT;
```

`agent.sqlite` is `crashSafe` with `checkpoint_fullfsync=1` and
`CorruptionPolicy.recreate` (backbone 2.4, 5.2): a power cut can lose its last
commits, and a file found corrupt is renamed aside by its writer, the agent
singleton (`agent.sqlite.corrupt-<n>`, kept), recreated empty with a new
`agent_file.file_id`, logged at `fault`, and rebuilt without stopping
delivery. Nothing in it is primary data, so the rebuild is a rewrite from the
agent's live state:

| Content | After recreation | After a power cut that moved the file backwards |
|---------|------------------|------------------------------------------------|
| `agent_status`, `agent_account` | rewritten at once from the running process (phase, build IDs, pid, the process's own `instance_id`, which the holder record echoes, the last authorisation read, ownership and health per account; the crash-loop count restarts at 0, which costs at most three more attempts); `agentStatusChanged` is posted | the agent rewrites them at start, as at every start; a stale row is never read as current, because the app trusts only an `instance_id` and pid that `RunningProcessProbe` confirms (1.2.3) |
| `health_notice` | rebuilt by `HealthNoticer` from the delivered list: every delivered `fab1.h.` notification carries its scope and problem code in `userInfo`, so one whose scope still has that problem is recorded `shown` without a second add, one whose problem changed is replaced silently, and one whose scope is healthy is removed | the same rule: the delivered list, read first, decides; a row that says `withdrawn` for a notice still listed, or `shown` for one not listed, is corrected without re-alerting |
| `activation_request` | lost; the new `file_id` resets the UI's consumed position (kept in memory as (`file_id`, `seq`)), so requests of the recreated file are never skipped as already consumed; a UI instance whose `--activation <seq>` names no row opens on its last state (the click still brings the UI forward) | a power cut also ends every UI process and its in-memory position; a request lost with the last commits opens the UI on its last state |
| log-export completion | the agent rewrites it when it finishes the export the app requested in `ui.sqlite` (1.14) | the app's request row is in `ui.sqlite`, so the agent finds it again |

A reader (the app) that finds the file corrupt treats the agent's status as not
yet reported: registration verification keeps waiting within its 10 s window
(1.2.3), and a writer that never comes (no agent running) leads to the
ordinary `notRunning` path. No notification decision depends on this file, so
neither recreation nor a rollback can lose or repeat a message notification
(round 2: R2-INTEGRITY-05).

#### 1.10.3 Where a problem is visible

| Situation | Visible as |
|-----------|-----------|
| App running | A banner naming the cause and its fix (ES), the per-account `EffectiveNotificationState` in Settings. |
| App closed, the agent runs and the permission allows posting | `HealthNoticer` posts one notification per scope ("Fabric can't deliver new messages for @alice:example.org. Open Fabric to fix this.") with an identifier under `fab1.h.`, withdraws it on recovery, re-posts with an alert only for a different problem, and removes all of them as soon as it sees `app.lock` held (the banner takes over), recording them set aside: once the app quits, a notice whose problem is still there returns without an alert, and one the user removed stays removed (CR-W9-5). It reconciles only the `fab1.h.` prefix against `health_notice` with the same read order as 1.8.3 (each notice carries its scope and problem code in `userInfo`, so a recreated or rolled-back `agent.sqlite` never re-alerts, 1.10.2), needs no sealing key and no account store. `catchingUp` states never produce a notice. |
| App closed, the agent is not running, or the permission is denied or lost | Nothing on macOS can show it, so it is prevented at quit where it can be (1.10.4) and shown at the next launch. A permission revoked while the app is closed cannot be announced by any process (summary of residual risks). |

How the agent's notices run (FabricRuntime `Health/`; the planner is
FabricNotify's pure `HealthNoticePlanner`):

- What is wanted: one `HealthNotice` per registry account whose stage still
  concerns the user (`active`, `softLoggedOut`, `retired`; never `creating`,
  `loggingOut` or a stage of a newer build), saying the most important problem
  the account's own sources reported on the process's `HealthBoard`
  (`accountProblem(of:)`, its `DeliveryProblem.code` as the notice's problem
  code). The shared permission is left out: a permission that does not allow
  posting cannot be announced by a notification, it stops every add instead.
- One pass (`HealthNotices.reconcile`): the delivered list, then the
  `health_notice` rows, then the planner; removals always run; adds only when
  the plan has some and the permission read `beforeAdds` (1.8.1) allows
  posting, so a pass without adds never reads the permission; an add that is
  not made leaves its row as it was, so the next pass makes it; only rows whose
  content changed are written, so a pass that confirms what is shown writes
  nothing to `agent.sqlite`.
- When (`HealthNoticer`, run by the agent's `ProcessRuntime` only, as the
  writer of `agent.sqlite`): at start; on every `HealthBoard` change and every
  ownership change; on every cross-process signal, operating-system event and
  safety pass the process runtime handles; when the app quits (a
  `flock(app.lock, LOCK_SH)` wait on a dedicated thread, started when a pass
  finds `app.lock` held and abandoned on cancellation); and 60 s of awake time
  after a pass that could not finish (presenter, store or registry failure),
  never otherwise on a timer. A pass that finds `app.lock` held removes every
  notice and records it set aside (`HealthNoticePlanner.setAside`); until the
  app quits, later passes touch neither the presenter nor `agent.sqlite`. The
  first pass after the quit can still see a problem the ownership coordinator
  is about to clear (a `catchUpKeepsFailing` block the app synced past): the
  notice then returns silently and is withdrawn by the next pass, so the user
  is never alerted twice for one problem. Passes never overlap: one that starts while another runs
  waits for it, so no pass adds on the strength of a delivered list or an
  `app.lock` state another pass has changed. While the app does not run, a
  pass whose wanted notices and held scopes equal those of the last pass that
  settled them (it finished, and no add waited for the permission) reads
  neither the delivered list nor `health_notice` (CR-W11-24): only this
  noticer adds `fab1.h.` notices and writes the rows, and a notice the user
  removed stays removed, so such a pass would plan nothing. The agent's own
  `storeCommitted` signal follows every committed `/sync` response, and the
  delivered list grows with every notification the account has shown, so
  without this an idle agent's CPU grew with its history (1.15).

#### 1.10.4 Quitting while background delivery is unavailable

`applicationShouldTerminate` asks PN for the accounts whose state would become
`onlyWhileOpen` or worse after quitting. If any, ES shows a sheet: "Fabric
won't show notifications while it's closed: <reason>." with Fix and Quit
Anyway, and a per-reason "Don't ask again". A missed message after quitting is
therefore always a consequence the user saw.

### 1.11 Unread counts, badges and read receipts

#### 1.11.1 Counts (DC implements with PN's classifier)

DC's `UnreadCounts` projection (backbone 2.3) computes, per room and thread,
from stored events, stored receipts and `Notability.classify` (1.6.3):

| Quantity | Formula |
|----------|---------|
| Read position `pos(T)` | DC's single function `ReadPosition.effective(room, scope)` (DC 11.3), also used by the ledger (1.7.8): max of the user's `m.read` and `m.read.private` in thread T, the unthreaded receipt (covers every thread), the newest own event in T, and the own join event; never decreases (C43, U2). Receipts whose event is unknown are stored unresolved and count once resolved. |
| `unread(T)` | events of T after `pos(T)` whose `UnreadEffect` is `counts`. |
| `notifications(T)`, `highlights(T)` | the same events whose push decision notifies, respectively highlights. An undecryptable event uses its envelope decision (1.6.3), so it counts as a notification exactly when the ledger would show its placeholder, flagged `undecryptable` (U7, attack R1-B13); it is re-evaluated on decryption. |
| Room | sum over threads (thread roots belong to main, U3). |
| Gaps | a gap between `pos(T)` and the newest event makes the count `atLeast(n, gap)` (backbone 5.5), never decreased because of the gap; gap fill (1.7.7) makes it exact (U6). |
| Server counts | `unread_notifications` and `unread_thread_notifications` are stored as hints: never used for encrypted rooms, never override a local value; only when an unencrypted room has no stored events after `pos` they seed an `atLeast` (C42, U1). |
| Excluded | rooms the user left, invites from ignored users, predecessors in a tombstone chain (folded into the successor; marking the successor read clears the predecessor by receipt if still joined, locally otherwise, U11). |
| Marked unread | `m.marked_unread` stored separately and shown only when set; cleared when the room is opened for display and by any unthreaded receipt from any device (U13). |

Every input change (event, decryption, receipt, redaction, membership, push
rules) re-runs the projection in the same transaction, so counts after a
restart equal counts before it (U5).

#### 1.11.2 Dock badge

This is the one definition of the Dock badge; ES 1.8.10 renders it and
states no formula of its own (round 2: R2-NOTIFICATIONS-14). UI role only,
computed by `DockBadge.value(_:)` (FabricNotify, pure) from one reader snapshot
of every room's counts over all accounts:

`badge = rooms with notifications > 0 or highlights > 0 (an atLeast with n > 0 counts) + pending invites not from ignored users`

Shown as the number, "99+" above 99, hidden at 0, updated at most once per
second (ES 1.8.10 applies it). It counts rooms, not messages, so one busy room
cannot dominate it and it agrees with the room list's unread markers. The
headless role never sets a badge (it has no Dock tile, U8); the UI computes the
badge in its first frame from the stored counts. Space, Home and favourite
aggregates use the same per-room rows with written formulas tested as
properties (U8, owned by DC and ES); PN-T8 tests `DockBadge.value` and ES's
rendering test uses the same function.

#### 1.11.3 When Fabric sends receipts

```swift
/// Evidence that justifies moving the user's read position. Declared in FabricCore beside
/// `DestructiveConsent` so that DC's mark-read command can carry it (PN-B11).
/// Initialisers are callable only from files on the read-evidence allowlist (lint L5):
/// `ReceiptGate.swift`, `NotificationResponseRouter.swift` and the explicit mark-read UI actions.
package struct ReadEvidence: Sendable, Equatable {
    /// Why the event counts as read.
    package let basis: ReadEvidenceBasis
    /// The gate saw the event displayed to an attentive user.
    package init(seen: SeenProof)
    /// The user explicitly asked.
    package init(userAction: UserReadAction)
}

/// The two kinds of read evidence. A struct with labelled initialisers (not a bare enum) lets lint L12 find
/// every construction: case construction such as `.seen(...)` would escape a scan for `ReadEvidence(` and
/// `.init(` (change record BB 10.6, CR-W0-2).
package enum ReadEvidenceBasis: Sendable, Equatable {
    case seen(SeenProof)
    case userAction(UserReadAction)
}

/// Explicit read requests.
package enum UserReadAction: Sendable, Equatable {
    /// Mark as Read on a notification.
    case notificationAction
    /// Mark room as read in the room list.
    case markRoomRead
}

/// Main window state (declared in FabricCore with `AttentionFacts`, backbone 2.3).
package enum WindowAttention: Sendable, Equatable {
    /// App active, window key, not occluded, not miniaturised.
    case keyAndVisible
    /// Any other state.
    case notAttended
}

/// Session state (FabricCore).
package enum SessionAttention: Sendable, Equatable {
    /// Active and unlocked.
    case active
    /// Locked or switched away.
    case inactive
}

/// Whether the newest row of a visible timeline is on screen (FabricCore).
package enum LiveEdgeVisibility: Sendable, Equatable {
    /// The newest row is at least half visible.
    case visible
    /// The timeline is scrolled away from its newest row.
    case scrolledAway
}

/// One visible row (FabricCore).
package struct VisibleRowFact: Sendable, Equatable {
    /// The event.
    package let event: EventKey
    /// When the row became at least 50% visible without interruption (`ContinuousClock`).
    package let visibleSince: ContinuousClock.Instant
    /// Whether the user sent it.
    package let authorship: Authorship
}

/// Turns attention facts into receipt commands; app only, main actor (FabricRuntime).
package final class ReceiptGateDriver {
    /// Re-evaluates on every published fact change and at the next instant at which a predicate can
    /// change without any new fact: `min(visibleSince + 1 s)` over unseen rows, and `lastInput + 120 s`
    /// with `lastInput` refreshed from `InputIdleSource` (1.3.6). While the window is key, visible rows
    /// are unseen only because of idleness, it re-reads the idle time every 5 s, so the first input
    /// anywhere in the session marks the rows read within 5 s. The one-shot timer is a child task of
    /// the driver and is cancelled in its isolated deinit.
    package func factsChanged(_ facts: AttentionFacts)
}
```

The app publishes facts, never conclusions: FabricUI's `AttentionPublisher`
(ES 1.8.12) writes `AttentionFacts` into the process's `Mutex` source on every
change of window, session, last input, visible rows or live-edge state, at most
once per frame. Every predicate is evaluated by its consumer against its own
clock reading, so a fact that stopped changing can never become a stale
conclusion (attack R1-B2): the writer evaluates focus at `BEGIN` (1.7.9), and the
`ReceiptGateDriver` evaluates "seen" at each change and at the timer instants
above, so a message that arrives in an open room is marked read 1 s after it
became visible even if no further frame or event occurs, and an idle user stops
producing receipts at `lastInput + 120 s` exactly. Input recency is
system-wide (1.3.6): a user who reads without touching Fabric but moves the
pointer elsewhere keeps producing receipts; a user who touches nothing for more
than 120 s produces none until the next input, when every row still visible is
receipted at once (round 2: R2-NOTIFICATIONS-06). The focus predicate's longer
5-minute bound (1.7.9) means such a user gets no banners for the room they
have open in the meantime.

| Rule | Detail |
|------|--------|
| Seen | `isSeen(row, at: now)`: `window == .keyAndVisible`, `session == .active`, `now − lastInput < 120 s` (system-wide last input), and `now − row.visibleSince ≥ 1 s`. Thread events count only in the open thread view (a thread behind a disclosure is not displayed). |
| Target | Per (room, thread): the newest seen event not sent by the user. |
| Type | `m.read` or `m.read.private` from `notify_prefs.receipt_visibility` at the moment of reading. If the server advertises no v1.4 support, private receipts are never sent (no public fallback) and threaded receipts become unthreaded. |
| Threads | Main timeline: `thread_id: "main"`; thread view: `thread_id: <root>`; mark room as read: one unthreaded receipt at the newest event of the room, whatever its type, not sent by the user (U3, U4); when there is none after the stored own receipt, no receipt is sent and the marked-unread flag is still reset. |
| Read marker | `m.fully_read` moves to the receipt target when every event from the current marker to the target is stored contiguously (no gap) and was scrolled past; sent in the same `/read_markers` request. Never backwards (U10): DC's import compares every target with the room's stored `m.fully_read` (the server's from sync, or the last echo) and drops a target at or before it, or one it cannot order because the stored marker's event is not placed, so a relaunch or a marker set on another device never moves the server's marker back (DC 11.5, CR-W3-17). |
| Marked unread | Set to false when the room is opened for display and on mark room read (spec). Opening is reported by the `ReceiptGateDriver` (`GateDecision.openedRoom`): a room is opened when its timeline (main or a thread) becomes the one shown in a key, visible window of an active session, once per showing; losing and regaining the window or moving into one of its threads keeps it open, showing another room or no timeline ends the showing. The app's sink submits DC's `setMarkedUnread(room, false)` before that evaluation's receipts; DC imports it as a no-op when the account already holds false (11.5: not after an own unthreaded receipt cleared the flag only locally), so opening a room writes account data only for a room the server may still show as marked unread, applied locally at import and published by whichever process owns the account, like the receipts (PN-S30). Mark room read (the room action, or a notification action that marks the whole room) needs no separate command: DC publishes the reset with any imported unthreaded receipt whose echo clears a set flag (11.5). |
| Durability | DC's receipt intent per (room, thread, type), coalesced to the newest position, never behind the effective position (the import drops a target at or before the stored own receipt of the same type and thread, DC 11.5), applied locally at command import (so the ledger withdraws at once), executed by whichever process owns the account (U9). |
| Rate | At most one command per (room, thread) per second. |
| Agent | Has no attention source (`AttentionFacts.none`) and no allowlisted file that builds `seen`; its only receipts come from Mark as Read (C5). |
| Guest account | The gate decides exactly as above and submits the same commands; DC holds a guest's receipts, fully-read marker and marked-unread flag locally and publishes them only after an upgrade (DC 9.10). The "Send read receipts" choice is not offered to a guest. |

### 1.12 Notification settings

Settings never write catch-all overrides and migrations never change them
(N15). Edits are DC shared-document edits (read latest, minimal patch, PUT,
read back; backbone 4.5, Law 16); `NotificationSettingsEditor` (FabricNotify,
pure) computes the patch from the latest server rules:

| User choice | Push rule edit |
|-------------|----------------|
| Room: all messages | room rule `<room ID>` actions `["notify", {"set_tweak": "sound", "value": "default"}]`; remove the room's mute override |
| Room: mentions and keywords | room rule `<room ID>` actions `[]` (override mention rules still match first) |
| Room: mute | override rule ID `<room ID>`, condition `event_match room_id <room ID>`, actions `[]` |
| Room: default | delete the room rule and the mute override |
| Group rooms: mentions and keywords only | `PUT …/underride/.m.rule.message/enabled false` and `.m.rule.encrypted/enabled false` |
| Direct chats on or off | `enabled` of `.m.rule.room_one_to_one` and `.m.rule.encrypted_room_one_to_one` |
| Keyword added | a content rule whose `pattern` is the keyword exactly as typed, actions notify, sound default, highlight. Its rule ID is the keyword itself when `pushrules.yaml` allows it as a user rule ID (`SharedDocumentKey.RuleID.isUserDefinable`: not empty, no leading `.`, no `/` or `\`), as other clients write it, and no content rule holds that ID; otherwise the unpadded URL-safe base64 of the keyword's UTF-8 bytes (the spec's own content rule examples), with `-2`, `-3`, … while taken, so `.net` or `c/c++` can be added. A content rule of the same pattern under any ID (compared case-insensitively, as the spec matches) is reused instead of adding a second: nothing when it is enabled and notifies, else its actions set and it enabled. Matrix globs have no escape (appendices, "Glob-style matching"), so `*` and `?` in a keyword stay wildcards |
| Keyword removed | every non-dot content rule whose pattern is the keyword (case-insensitively), whatever its ID |
| Keyword list | the patterns, not the rule IDs, of the non-dot content rules that are enabled and notify, once each case-insensitively, in rule order (`NotificationRuleSummary.keywords`) |
| Calls, invites | `enabled` of `.m.rule.call`, `.m.rule.invite_for_me` |
| Notifications on this Mac | local `notify_prefs.device_delivery` only, never a push rule |
| Everything off on every device | shown when `.m.rule.master` is enabled; Fabric offers to disable it, never enables it |
| One room's state (Hide Alerts, Notify for Every Message, the muted marks; DESIGN 3.4, 3.13) | read, not an edit: `NotificationRulesReading.room(_:of:in:)` gives any room's `RoomNotificationState` from the store alone, a room with no rule included: `setting` from `NotificationSettingsEditor.roomSetting`, `alertsHidden` for the mute override or a room rule without `notify` (both are what Hide Alerts writes, by the "Notify me when my name is mentioned" setting at the time), and `defaultLevel` as push evaluation of a plain message in the room reaches it (1.6.2): the underrides in the account's order, disabled rules skipped (they never match), and the first enabled default underride whose spec shape matches the room decides (`.m.rule.encrypted_room_one_to_one` or `.m.rule.room_one_to_one` need exactly two joined members, counted as the ledger counts them; `.m.rule.encrypted` and `.m.rule.message` match any count; the encrypted rules match an encrypted room, the clear ones any other; an unknown count reads as a group, an unknown encryption as clear): every message when that rule notifies, mentions and keywords only when it does not or when no default matches. So with Direct chats off a two-member room still reads every message through `.m.rule.message` or `.m.rule.encrypted` while those are enabled. `.m.rule.call` and user-defined underrides do not decide the level (a message never matches the first; the conditions of the others need the event, and Fabric writes none). Surfaces follow it on `roomInterest` (push rules, membership, room state) and `touches(_:room:)`; the app role's `AccountSurface.notifications` (`RoomNotificationBackend`) reads it and writes the room choices above through the pane's own path (`PushRuleEditSubmitter`) |
| A guest account | the local rows only: "Notifications on this Mac", the privacy choice and background delivery (1.2.3); every push-rule row is left out under the pane's guest line (DESIGN 3.24), because `/pushrules` is not on `guest_access.md`'s list (1.3.7) |

### 1.13 Startup state machines

| Process | Phase | Bound | On failure (visible, typed) |
|---------|-------|-------|------------------------------|
| App | `instanceLock`: activation policy `.accessory` set before `finishLaunching`, then `app.lock` with 500 ms retry; the policy becomes `.regular` only once the lock is held | 500 ms | this instance is a duplicate launch or an `ActivationRelay` activator: still `.accessory`, so no second Dock tile or switcher entry (0.3 W0-3), it yields activation to the running UI (`NSApp.yieldActivation(to:)`, 1.8.7), posts `activationRequested` and exits without a window |
| App | `readers`: registry and account readers; ES's first frame | backbone first-frame budget | storage health banner |
| App | `registration` (1.2.3), concurrent with the first frame | 15 s | registration banner |
| App | `ownership` per account (yield, wait, escalation) | 10 s without agent liveness (2 × 60 s while it finishes a response that is receiving bytes, 1.3.3), then `SIGTERM` | "Waiting for Fabric's background helper" |
| App | `owning`: schema steps, owner components, first sync | backbone 3.8 | health per account |
| Agent | role dispatch in `main.swift`; no `NSApplication`, the main run loop (1.2.4, 1.2.5) | immediate | |
| Agent | `launching`: `agent.lock` | immediate | a second instance logs and exits 0 |
| Agent | `status`: `agent.sqlite`, build IDs, authorisation | 1 s | `fault` log, continue with defaults |
| Agent | `wanted`: preference, account set and registration stamp path (1.2.4) | immediate | `dormant(reason)`: self-unregister only when not wanted; idle when not the registered copy |
| Agent | `accounts`: registry, per-account standby, prefix sweep (1.8.5) | none | per-account health |
| Agent | `owning` (sync and the account's reconciler) | as above | health notices |

No phase needs the network, a keychain prompt or another server to advance
(C81, backbone 6.2).

### 1.14 Log export (PN implements, ES shows the menu item)

- `OSLogExporter` (FabricPlatform) reads `OSLogStore.local()` with the predicate
  `subsystem == <bundle id> AND process IN <the bundle's process names>` (the
  app's and agent's executable, and `fabric-mcp`) for the last 24 hours; for
  admin users this includes the agent and earlier and crashed app instances
  (backbone 7.6). The process names keep out every test executable, which
  shares a test build's subsystem: on 2026-11-15 they wrote 577,000 entries an
  hour against 407 of a test copy, and a test copy's export ran over five
  minutes. The secret scan runs each pattern only on a line one pass over its
  bytes shows could hold that shape, so a line costs about 8 µs to write
  instead of 200 µs.
- Non-admin users (`AppLogExport`, `AgentLogExportResponder`): the app exports
  its own process store to `log-export-app-<id>.log` in the data root, writes
  `log-export-request` (the request's ID and the start of the window), then
  posts `logExportRequested`. The agent writes its own entries since that start
  to `log-export-agent-<id>.partial`, renames it to `log-export-agent-<id>.log`
  once complete, so a file under that name is always whole, and posts
  `logExportWritten`. The app merges whatever of the two files exists, by
  timestamp, after the signal or after 10 seconds on its clock (no agent runs,
  or it is an older build), and removes the exchange's files.
- Entries are streamed to the file (bounded memory, MEM-09) after the
  recovery-key and token scan of backbone 7.6.
- `OSLogExporter` only reads: it maps each store entry to a `LogExportEntry`,
  and `LogExportFile` formats, scans and writes entries in the order given, so
  the writing, the scan and the merge are tested on entries a test hands in and
  no gating test reads the unified log (CR-W13-83). Taking each store entry,
  reading it and writing its line run in one autorelease pool per entry. Entries
  dated before the export's start are left out by the exporter as well as by the
  store position, because the current process's store hands out all of the
  process's entries. The query filter and the level mapping are tested on
  values; the read of the real store runs in the opt-in `LogExportStoreChecks`
  (FabricPlatformChecks).

### 1.15 Budgets and agent resource limits

Each budget is a product target. A deterministic count protects it in the normal suites; the times and footprints
are figures of the non-gating release report (backbone 9.1, Law 22; docs/TESTING.md rules 3 and 4). A count another
run-17 package still owes names that package (BB CR-W13-99).

| Metric | Budget | Protected by (gating count) | Reported by |
|--------|--------|-----------------------------|-------------|
| Event reaches tuwunel → `presenter.add` (the owner posts, always in one process) | p95 500 ms | No commit precedes an add (`ReconcilerWorkTests`); the add happens in the reconciler pass after the commit that placed the event, with no armed timer between them and exactly one sync response between the peer's send and the add (`PresentationChainSystemTests`, `HostRig`) | the release report; signposts `notify.plan`, `notify.post` |
| Receipt from another device reaches tuwunel → `presenter.remove` | p95 700 ms | The removal happens in the pass after the commit that applied the receipt, with no armed timer between them and one sync response carrying the receipt (`PresentationChainSystemTests`, `HostRig`) | the release report |
| Call invite with key present → ring `add` | p95 1 s; key delayed by d: d + 1 s | The ring is added in the pass after its commit, before the batch's earlier messages; a key inside the grace rings at the exact instant of the manual clock (owed by run-17 S-CALLS) | the release report |
| Ledger work per batch, 200 new events in 50 rooms | p95 3 ms | `LedgerReductionWorkTests`: steps at most linear in the marked rooms, and each marked room's open candidates read exactly once (`LedgerMemory.candidateRowsRead`, CR-W13-69) | FabricBench |
| Push evaluation per event, spec defaults plus 50 user rules | p95 20 µs | `GlobMatcherWorkTests`: at most 11 position-set operations per character of a glob's value (CR-W13-69) | FabricBench |
| Reconciler pass with 20 adds (excluding the OS calls) | p95 5 ms: one commit with no sync of its own records them; no commit precedes an add; under the X2 parallel-writer load (BB-A23), where a power-safe commit takes p95 92 ms, the record holds the owner's writer through no sync, so no batch and no pass waits for one of the record's | `ReconcilerWorkTests`: two snapshots and one record transaction per pass, 20 adds (CR-W13-69); BB-A23's poster (`ReconcilerWorkTests/eachPassRecordsWithoutASyncWhileTheBatchThatDecidedItsAddsSyncsTheLog`: each pass's record syncs nothing in the test VFS's ledger while the batch that decided its adds syncs the log once in full; `passStartedWhileARecordIsHeldWaitsForItSoANotificationDismissedMeanwhileIsNeverAddedAgain`, CR-W13-175) | FabricBench; `notify.posterAdds.diskLoad` (`PosterUnderDiskLoadReportTests`: an agent-role host's rounds of 20 messages under the X2 writers, each timed from the sends to its twentieth add as the center's journal reports it, never to the pass's end, which follows the record) |
| Reconciler pass with 500 delivered | p95 20 ms | `ReconcilerWorkTests`: no add, removal, record or transaction, steps at most linear in the live rows (CR-W13-69) | FabricBench |
| Catch-up ranking at a final segment, 2,000 pending candidates in 300 rooms | p95 10 ms | `FinalSegmentRankerCensusTests`: the ranking's held candidates are metered and back at zero after the segment (CR-W13-70); the ranking equals ranking the whole response at once (`FinalSegmentRankerTests`) | FabricBench |
| App launch → `owning`, agent responsive | backbone 9.1: p95 300 ms when the agent has no response receiving bytes; otherwise that response's completion plus 300 ms (1.3.3) | The handover's event trace: a request without a byte is cancelled at the yield and the app owns with generation + 1 and no clock advance (BB-A33 (a), `ByteLessYieldSystemTests/yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance`); a flowing response is delivered once and the app owns only after it (BB-A33 (b), `TakeoverTraceSystemTests/flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce`) | `LargeCatchUpReportTests` (BB-A22) |
| App quit or crash → agent's first committed batch | p95 1 s (tests set `client_sync_timeout_min = 0`, F-PN9) | The same trace for the quit and the halt: the agent standing by owns at exactly the next generation after each (BB-A6, `handoversKeepAtMostOneSyncInFlight`), and replaces a dead app with the next generation and no clock step (`TakeoverTraceSystemTests/deadAppIsReplacedByTheStandingAgentWithTheNextGenerationAndNoClockStep`, CR-W13-141) | the release report |
| Agent idle work | the idle wakeups below and nothing else; a `/sync` response that changes nothing costs work bounded by the owned accounts and the pending candidates, rings and alerts, never by the stored history or the notifications shown (CR-W11-24) | Over simulated hours on the manual clock, exactly the idle-wakeup row's firings and zero other timer firings, transactions or requests (clock sleepers, the census's timers, `MemoryHomeserver`'s request log: `idleHoursLeaveNoResidue`, PN-S28c, and `idleRequestsAreExactlyOneLongPollPerPeriod`, ES-B12); an empty response's statement steps bounded by owned accounts and pending candidates, the same at 1,000 and 10,000 stored notifications (not yet gated: no package owns it after BB CR-W13-129) | idle CPU over 10 minutes against 0.1% (`AgentSoakReportTests`, `AgentSoakGuiReportTests`) |
| Agent memory | backbone 9.1: the census flat, every byte cap exact, no lease survivors; footprint under 40 MB over 1,000,000 events with 200 handovers and a 50 MB catch-up | The resource census (backbone 6.4) equal after N and 2N simulated cycles and across handovers and events at two volumes, zero lease survivors (PN-S28 `handoversLeaveNoResidue`, PN-S28c `idleHoursLeaveNoResidue`); the composition back at its census baseline after a quit (`CompositionCensusTests`); a thousand presenter callbacks leave no Objective-C object alive (`PresenterCallbackCensusTests`, the shipped presenter's part of PN-S28b) | `phys_footprint` and its growth (`AgentSoakReportTests`, `AgentSoakGuiReportTests`; PN-S28b) |
| Headless role of the bundled executable | dirty memory attributed to WebRTC and the UI frameworks under 3 MB; footprint at idle under 25 MB | No instance of a WebRTC, AVFoundation or UI class and no such thread (BB-A28) | platform test PN-P7 (1.2.5) |
| Agent idle wakeups | backbone 9.1: one long poll per owned account per poll period, one safety pass per 5 minutes, and per owned account one `ProactiveRefreshTimer` firing per half token lifetime (EI 1.10, 1.33; every 2.5 minutes with 5-minute OAuth tokens, about every 3.5 days with tuwunel's defaults; the budget scales with the lifetime, PN-B26), EI's verification deadlines only while a flow is open, `LedgerDeadlines` only while a candidate, ring or alert is pending, nothing else | Exact counts on the manual clock: one safety pass per `ProcessRuntime.safetyInterval` (`AgentRuntimesTests.safetyPassOfAStartedEpisodeReachesTheLifecycleFeed`), and one long poll per period with nothing else over simulated hours (`idleRequestsAreExactlyOneLongPollPerPeriod`, `idleHoursLeaveNoResidue`) | `AgentSoakReportTests` (idle requests) |

| Resource in the agent | Limit or mechanism |
|-----------------------|--------------------|
| SQLite | `cache_size = -2048` (2 MB) per connection, `mmap_size = 0`, one reader per account, a writer only per owned account |
| Threads | one lock-wait thread per account for `owner.lock`, one for `app.lock`, one signal queue |
| Allocator | the system allocator's space-efficient mode (`MallocSpaceEfficient = 1` in the plist's `EnvironmentVariables`, 1.2.1; F-PN33): in its default mode, tuned for apps, the allocator keeps the memory a process frees for later allocations of the same size, so the transient structures of a catch-up (network buffers, response indexes, decoded rows, a final segment's ranking, a poster pass's lists) stay in the footprint at their largest; BB-A22's agent peaked at 143.7 MB that way with 12 to 18 MB in use. The app keeps the default mode. |
| Memory | no caches across transactions beyond backbone 3.5 (2 MiB byte cap per account in the agent); the `LedgerDeadlines` set bounded by open candidates (≤ 50 pending per room), rings and open alerts; every run-loop callback inside an `autoreleasepool` (1.2.4); sync bodies above 4 MiB spill to a staging file and are parsed as a stream, applied in bounded segments (backbone 2.1, 2.2) |
| Deferred work | `DrainPolicy.appOnly` for search back-fill and verification, bootstrap, unread prefetch, the projection audit and media prefetch; the agent runs notify pruning, notification gap fill (an intent), re-decryption chunks, commit-count-triggered compaction and data migration jobs (`anyOwner`, chunks under 50 ms within the agent's cache sizes, DC 2.6) |
| Scheduling | batch processing at `.utility`, reconciler passes at `.userInitiated`; activity assertion only around batches and reconciler passes |
| Network | sync, owner intents, by-ID fetches for ring refresh and push context; no media, no previews |

---

## 2. Failure-mode defenses

Test names refer to section 4 (`S…` system tests, `T…` unit tests, `P…` opt-in
platform tests) or to backbone acceptance tests (`A…`).

### 2.1 Critical failure modes in scope

| ID | Failure | Fabric's mechanism (impossible by construction because …) | Element's fix, why it did not hold, why Fabric's will | Test |
|----|---------|-----------------------------------------------------------|------------------------------------------------------|------|
| C1 | Notifications driven by transient triggers | … the only producer of notification decisions is the `NotificationLedger` projection, which runs inside the transaction that places the events; an event is evaluated exactly once, at its first placement after the room's horizon, whichever writer places it (1.7.3), and gaps after the horizon get a durable notification gap fill that any owner executes (1.7.7), bounded by what can still notify rather than by an event count; the owner's reconciler makes the OS match the presented rows committed with the decisions (1.8.3). No signal, push or callback carries a decision; a lost wakeup costs at most the 5-minute safety pass, a crash re-reads the rows. | Each generation patched the trigger path (foreground service, WorkManager retries, NSE trimming) while the trigger stayed the unit of work; element-x-ios#5055 proposed a local ledger only in 2026. Fabric has no trigger-driven path to patch, and no "first writer" that could consume an event's notification: placement is unique per event. | PN-S4, PN-S5, PN-S3, PN-S45, PN-S46, PN-S7 |
| C2 | Background sync stops or latches with no signal | … every loop is a backbone `SupervisedLoop` that cannot end without a typed exit and persists no failure state; `DeliveryWatchdog` turns missing progress into `DeliveryHealth.degraded` (a repeated long poll is never mistaken for server work, and a process that dies on every attempt at one catch-up is caught by a persisted count of ownerships, 1.10.2), which the app renders as a banner, the agent as one health notification, and the quit sheet before the user loses background delivery (1.10). One malformed item never fails a batch (backbone 8.2). | element-android merged the previous failure into the next run; fixes were per incident and no client had a watchdog or a "paused" state. Fabric's health is a typed value every surface must render, produced from awake-time expectations, so a stall cannot be silent. | PN-S14, PN-S15, PN-S59, BB-A21 |
| C3 | App and agent share sync and crypto: stale caches, wedged sessions, lost to-device, refresh races | … `OwnershipCoordinator` builds owner components (sync, intents, crypto, refresher, ring and grace timers) only from a `FencedWriter` that consumed a lease; they die with it (1.3.5); every transaction re-checks the generation; a cancelled long poll acknowledges nothing; non-owners act only through the command inbox (notification Reply, Mark as Read, Decline). | rust-sdk added a lease lock, cache clearing on acquisition (#3338) and a refresh lock (#2440); each new process type (NSE, share extension) needed its own retrofit and the logout race reopened in 2026. In Fabric the agent is not a special process: it is the same executable in another role, running the same runtime, and can only mutate through the same consumed lease. | PN-S3, PN-S34, PN-S37, BB-A1 to BB-A7 |
| C4 | Push decisions in encrypted rooms made by a server that cannot read the event; incomplete local context | … `PushEvaluator` runs on the decrypted clear event with context from the full local store; conditions are three-valued and an undetermined decision waits for DC's state fetch (30 s grace, then the provisional decision that prefers notifying); server push decisions and counts are never inputs (1.6, 1.7.6). | MSC4028 and SDK required-state fixes; the notification client never had a complete room view (sliding sync windows, missing `m.room.create`). Fabric's owner syncs every room with classic `/sync`, and missing context is a typed state, never "no match". | PN-S25, PN-S26 |
| C5 | Read receipts sent when the user did not see the message | … a receipt command needs a `ReadEvidence` value whose initialisers are allowlisted to the attention gate and explicit user actions (lint L12); the gate evaluates raw attention facts against the clock (key window, active and awake session, system-wide input within 120 s, 1 s at 50% visibility) at fact changes and at timer instants, so it neither acts on stale facts nor misses a dwell that completes without a frame; the agent has no attention source (1.11.3). | Receipts fired from view callbacks and mouse movement; element-android detached adapters on pause, web fixed idle windows several times, Electron hidden windows still leak. Fabric's receipt cannot be expressed without evidence, and evidence cannot be stale because recency is never published. | PN-S29, PN-S44, PN-S44b, PN-T7 |
| C6 | Store-encryption key lost, locked or overwritten (process side) | … the agent reads the sealing key only with interaction not allowed; it holds only EI's `SealingKeyMaintainer` capability (custody watermark mirror, pending-logout item, journal deletion) and no API that creates or replaces a sealing key (`SealingKeyCreator` exists only in the app's login flow, EI 1.6); `unavailable` makes it neither owner nor poster for that account and raises `sealingKeyUnavailable`; the app triggers EI's interactive read in the agent while the user is present (5.2). | Element read a locked keyring as absent and overwrote it (fixed 2026). Fabric's agent cannot reach a creating or overwriting path, and unavailability is a distinct, visible state. | PN-S38 |
| C7 | Migrations corrupt or brick the store (process side) | … only a lease holder migrates; the app replaces an old agent before acquiring (1.2.3, 1.4); an old build that acquires fails `schemaTooNew` or `min_reader_build` before writing; readers stop on modules they cannot read. | Migrations ran at launch while an older process lingered (element-web#32336); downgrade wiped. Fabric orders replacement before migration and fences every writer, so no old process can write a migrated store. | PN-S35 |
| C8 | Several processes mutate crypto state | … as C3: the crypto APIs take `inout WriteTransaction` (backbone 3.4); actions from notifications become owner intents; the reconciler never encrypts or sends. | Element removed its share extension and notification replies (element-ios#7618). Fabric keeps notification replies because they are owner commands. | PN-S3, BB-A1, BB-A12 |
| C9 | Credentials survive while the store is lost (agent side) | … the agent loads only stores with `lifecycle = initialized`, never logs in, never creates an Olm account; a missing store is `storeNotInitialized` and a health problem (EI owns binding). | Stores in `Caches` were purged and SDKs recreated accounts under the old device ID. Fabric's agent has no creation path. | PN-S39 |
| C10 | Ratchet state and position not atomic and durable | … backbone 2.3, 2.4, 2.6; the ledger's decisions and presented rows commit in the batch transaction; every add follows the commit of its row (commit before act) in the same power-safe store. | Per-store ordering patches. One transaction per input. | PN-S4, BB-A4 |
| C11 | Lease locks fail under suspension | … ownership is `flock` released only by the kernel; PN's escalation sends `SIGTERM`, which a stopped agent handles only when continued; no timer ever transfers ownership; awake time comes from `SuspendingClock`. | rust-sdk lease rows renewed by timers let a suspended holder resume after expiry (#6404). There is no expiry here. | PN-S34, BB-A2, BB-A3 |
| C12 | Two sync consumers or two instances for one device | … `app.lock` admits one app per channel root; `agent.lock` admits one agent; channels have separate roots; the app re-registers exactly one agent from its own bundle; old builds cannot write. | Single-tab lock in 2023; lingering old processes after updates. Fabric's locks cover every copy of the bundle and every build of a channel. | PN-S33, PN-S35 |
| C13 | Restored or copied store rolls back Olm (process side) | … EI's detection yields `storeIntegrity`; the runtime builds no owner components for that account and raises the problem in both processes: the process whose custody check retires the account reports it at once, and every process shows each account in stage `retired(reason)` as `storeIntegrity(.retired(reason))` from the registry, since a process started later runs no ownership loop and no check for it (CR-W9-8); a registry read that fails keeps every retirement shown until a read succeeds, never clearing it as "no retirement" (`RetirementDisplay`, CR-W9-14), and a transient failure is read again after backbone 4.6's backoff (`AccountSetRetry`, CR-W9-17). | No rollback detection in Element. | PN-S42 (integrity variant), `failedRegistryReadsInLaterSafetyPassesKeepTheRetirementShown`, `aRegistryBusyAtLaunchIsReadAgainAfterTwoSecondsAndShowsTheRetirement` (UT, through `ProcessRuntime`) |
| C14 | Caches stale after another process writes | … PN holds no cache across transactions; lease-scoped timers are rebuilt from the store; readers are keyed by `StoreVersion` (backbone 3.5). | Cache clears on specific events (foreground, regeneration). Validity here is structural. | PN-S37, BB-A7 |
| C15 | Broken store kept running or transient errors treated as permanent | … each `StoreFailure` class has a fixed policy (backbone 5.2) and maps to a `DeliveryProblem`; posting waits instead of dropping; nothing is deleted. | Store errors unclassified. One classification point, one health model. | PN-S42, BB-A10 |
| C42 | Server counts trusted though wrong for E2EE | … counts come from DC's projection over stored events and receipts with PN's single classifier; server counts are hints never used for encrypted rooms; the Dock badge is computed by the app from those rows (1.11). | Element X switched its badge to local counts in Sept 2026 after three years of server-driven badges. Local computation from the start. | PN-S31 |
| C43 | No persisted event order, ambiguous receipts | … DC's persisted order keys; receipts resolve to positions (unresolved until the event is stored); `pos(T)` is a monotonic max; ledger coverage compares positions (1.7.8, 1.11.1). | Heuristic orderings, in-memory sync order (rust-sdk#2978). Persisted order from the start. | PN-S32 |
| C99 | OS secret-store failures read as "no secret" (agent side) | … as C6, plus the agent's launch path needs no keychain prompt, no UI and no network; a locked keychain is reported only after 10 minutes. | keytar and safeStorage paths treated failures as absence. | PN-S38 |
| C100 | Single-instance and ownership locks hang, race or corrupt (agent side) | … every lock is `flock` on a dedicated file outside the hot database; staleness is process death; a process that receives a notification response without owning the account touches only the inbox and `agent.sqlite`; no wall clock anywhere. | Wall-clock staleness (element-web#28168), lock rows in the hot database (rust-sdk#5554). | PN-S33, PN-S34 |
| C101 | Credentials and crypto state split by updates or reinstalls (agent side) | … re-registration replaces only the agent process, never credentials or stores; the agent never reuses a device ID or logs in. | Desktop updates changed identity keys. | PN-S39, PN-S35 |
| C106 | Incoming call ring missed or late (ringing side) | … ring decisions happen in the placing transaction after decryption, in a separate posting lane; a malformed item cannot drop the segment; a live invite rings for its lifetime from receipt less an age bounded at 10 s, so a skewed federated clock cannot shorten or extend it beyond the cap; the persisted end is on the homeserver's clock; an undecryptable DM event alerts as a DM placeholder at 8 s and upgrades to a ring when the key arrives (1.9). | Element X fetched call events behind other events, filtered them with incomplete push context, and dropped batches on one bad event; EXA#4390 is still open; every client trusted `age`, which federation skews. Fabric's ring cannot wait behind messages or context fetches, and no remote clock sets its deadline. | PN-S16 to PN-S20 (PN-S16 to PN-S18 also under the `skewed-age` proxy profile) |

### 2.2 Laws

| Law | What PN guarantees | Test |
|-----|-------------------|------|
| 1 | The agent shares the classic stream and position; its filter only omits presence and typing; a cancelled poll acknowledges nothing; handovers happen between requests, and a yield to the app never abandons a response that is receiving bytes (a request without a byte is cancelled and acknowledges nothing, 1.3.2). | PN-S3, BB-A33, BB-A5, BB-A6 |
| 2 | Ownership choreography over `flock` and fencing (1.3); no wall-clock leases; nothing persisted about a release. | PN-S34, BB-A2 |
| 3 | Presentation decisions are committed rows the reconciler converges on; notification gap fill and notification actions are intents; context, grace, ring and alert expiries are job transactions; nothing lives only in memory. | PN-S4, PN-S7, PN-S6a |
| 4 | Notifications are a projection with a decision journal and an outbox (1.7). | PN-S4, BB-A9 |
| 5 | Eligibility is a position relative to a persisted horizon in the one room order; gaps after the horizon are filled by a durable intent any owner runs; counts are `atLeast` across gaps. | PN-S6, PN-S6a, PN-S7, PN-T14 |
| 7 | The ledger runs after the whole batch (receipts, redactions, hangups, leaves applied). | PN-S6, PN-S17 |
| 8 | `Knowledge` for age, context and authorisation; typed health and eligibility; nothing destructive. | PN-S38, PN-S42 |
| 9 | Per-item decode; one bad event or rule never blocks others. | PN-S15, PN-S26 |
| 11 | Ledger cost O(new events + open candidates of dirty rooms); agent memory independent of room count. | PN-S28, FabricBench |
| 12 | `UserNotificationPresenter`, registration and `flock` waits run off the main thread. | the structural fences of backbone 6.2: the presenter is an actor and `flock` waits run on a dedicated thread of their own (`RoleLock`), so a main-actor caller can only `await` them; a main-thread interval is a signpost and report figure that fails no test (backbone 6.2, CR-W13-141) |
| 13 | PN issues no HTTP request of its own: sync and fetches go through DC and the coordinator. | lint L4 |
| 14 | `SuspendingClock` for watchdog, escalation, re-alerts; `ContinuousClock` for observation windows and ring timers; event age only as clamped evidence; persisted ring ends on the homeserver clock; no persisted local instants. | PN-S17 (skewed-age), PN-S34, PN-T15 |
| 15 | Watchdog, health, banner, notice, quit sheet. | PN-S13, PN-S14 |
| 16 | Notification settings are shared-document edits through DC. | PN-S27 |
| 17 | Local counts and local push decisions only. | PN-S25, PN-S31 |
| 18 | One evaluator, one classifier, one ledger, one poster per account (its owner), one bundle identifier, one permission, one badge formula. | PN-T1 to PN-T4, PN-T8 |
| 20 | Every timer, lock thread and subscription belongs to a lease-scoped or process-scoped owner; agent budgets. | PN-S28 |
| 21 | Reconciler passes of at most 64 adds, coalesced; one message sound per response, one catch-up sound per episode. | PN-S6, PN-S6b, PN-S24 |
| 22 | Budgets of 1.15 protected by counted tests (work counts and the resource census of backbone 6.4); FabricBench and the report suites measure the figures and fail no run. | PN-S28, PN-S28c |
| 23 | Logs carry nids, op sequence numbers and identifiers, never text; `UserText` cannot be logged. | BB-A17 |
| 24 | Typed notification text with positional localisation and a base fallback. | PN-T9 |

### 2.3 Major modes of the domain reports

| Mode | Mechanism | Test |
|------|-----------|------|
| N1 transient triggers | C1 | PN-S4 |
| N2 sync latches | C2 | PN-S14 |
| N3 shared sync and crypto | C3 | PN-S3 |
| N4 not withdrawn when read elsewhere | Receipt coverage rules (1.7.8) plus the owner's reconciliation over the bundle's one delivered list with delivered-first reads (1.8.3, 1.8.4); any owner withdraws any Fabric notification | PN-S10, PN-S12, PN-T13 |
| N5 receipts without seeing | C5 | PN-S29 |
| N6 encrypted push | C4 | PN-S25 |
| N7 late keys | Grace, placeholder, in-place update (1.7.6) | PN-S8, PN-S9 |
| N8 re-notifying old events | Only first placements after the horizon; horizons at login, join and eviction (1.7.3) | PN-S4, PN-S35 (restart, handover, pagination, backup import), PN-S47 |
| N9 duplicates | One candidate per event (unique placement), one presented row per subject, one add per revision, identifiers replace, dismissed rows never re-presented or updated, generations for recurring subjects | PN-S3, PN-S4, PN-S12a |
| N10 invites and requests while closed | Own invite transitions evaluated from stripped state; verification-request alerts (one notification per in-room request, withdrawn at expiry) and not-sent alerts (1.7.3) | PN-S21, PN-S49, PN-S50 |
| N11 evaluator divergence | One spec-tested evaluator; malformed rules skipped; same-batch rules applied | PN-S26, PN-T1 |
| N12 wrong sound | Per-event sound tweak, one sound per commit, silent updates | PN-S24 |
| N13 sleep floods and gaps | Measured arrival classification, catch-up episodes ranked over the whole response with one budget and one sound shared by its gap-fill pages, notification gap fill by any owner bounded by age (1.3.4, 1.7.5, 1.7.7) | PN-S6, PN-S6a, PN-S6b, PN-S6c, PN-S43, PN-S48, PN-S54, PN-S55 |
| N14 agent cost | Budgets and limits of 1.15 | PN-S28 |
| N15 silently disabled | `EffectiveNotificationState`, master rule shown, device switch local | PN-S27, PN-S13 |
| N16 redactions and edits | Withdraw on redaction, update on edit only while still delivered (never re-adds a dismissed one) | PN-S22, PN-S12a |
| N17 click opens wrong place | Event committed before the op; `ActivationURL` resolved from the store offline | PN-S40 |
| N18 focused room | `AttentionFacts` evaluated at commit against the writer's clock with system-wide input idle and a 5-minute bound (1.7.9) | PN-S11, PN-S44, PN-S44b |
| N19 threads | Thread in identifier and group; reply carries `m.thread` | PN-S23 |
| N20 pusher drift | No pusher is registered; if APNs is added, pushes only wake the owner and the ledger stays the decision maker | none (no pusher) |
| U1 server counts | C42 | PN-S31 |
| U2 order | C43 | PN-S32 |
| U3 threads | Thread assignment per event (DC), threaded receipts, unthreaded mark-read | PN-S10, PN-S30 |
| U4 definitions of unread | `Notability` | PN-T3 |
| U5 atomic with token | Counts are a projection in the batch transaction | BB-A4, PN-S4 |
| U6 gaps | `atLeast` and gap fill | PN-S6 |
| U7 decryption | `decryption` input; UTDs unread but not notifications | PN-S8 |
| U8 contradictory aggregates | One snapshot, written formulas; one badge formula (1.11.2) referenced by ES; badge UI-role only | PN-T8 |
| U9 receipts lost | Durable coalesced receipt intents; owner flushes | PN-S30 |
| U10 read marker | Rules of 1.11.3 | PN-T7 |
| U11 lifecycle phantom counts | Exclusions and tombstone folding (DC) | DC tests |
| U12 slow receipts | O(changes) projection off the main actor | FabricBench |
| U13 marked unread | Separate flag, cleared by unthreaded receipts and reset when the room is opened (1.11.3) | PN-S30 |
| MP1 to MP9, MP11 | C8, C11, C14, C10, C9, C6, C7, C12, C13, C15 | as above |
| MP10 SQLite BUSY | One writer per store per process; cross-process exclusion by the lock; BUSY on a writer is a fault | backbone |
| MP12 undecodable stored value | Unknown enum codes are `corruptRow`; every PN payload is versioned JSON with unknown cases | PN-T5 |
| MP13 agent effects invisible to the app | Everything the agent learns is committed; the app reads via its watcher and `ChangeFeed` | PN-S37 |
| MP14 agent leaks | Budgets, an autorelease pool around every run-loop callback, lease-scoped teardown checked by weak references, and exact resource censuses over simulated hours and handovers (backbone 6.4); the shipped agent role's footprint over hours with real presenter calls is a report (PN-S28b) | PN-S28, PN-S28c, `PresenterCallbackCensusTests` |
| V1 ring missed or late | C106 | PN-S16 |
| V2 ghost rings | Batch reduction, server age, unknown age never zero | PN-S17 |
| V3 ringing does not stop | Stop on every outcome; deadline; long poll unchanged | PN-S18 |
| V4 call lifetime tied to UI | ES (session registry); PN's rings never depend on views | ES tests |
| V5 alert is a UI widget | System notification from the owner's ledger with Answer and Decline | PN-S19 |
| V6 glare and busy | ES resolves glare; PN shows `callWaiting` while busy | PN-S18 variant |
| V7, V8, V9 | ES (capture, TURN, MatrixRTC is not v1.19) | ES tests |
| V10 sync hot during calls | Rings never change sync timeouts; PN holds no power assertion | PN-S18 |
| V11 signalling variants | Normalised versions; unstable notify types never dropped | PN-S20 |
| DESKTOP-01 secret-store failures | C99 | PN-S38 |
| DESKTOP-02 locks | C100 | PN-S33, PN-S34 |
| DESKTOP-03 sleep, wake, network | 1.3.6; catch-up coalescing | PN-S5, PN-S6 |
| DESKTOP-09 login item silent failure | Registration verified by liveness, banner with fix, quit sheet, update notice; one permission shared by both roles | PN-S13, PN-S36, PN-P1, PN-P2, PN-P5 |
| DESKTOP-10 notification activation | Router in both roles, `ActivationRelay` cold and warm, `ActivationURL` (F-PN5) | PN-S40, PN-S57, PN-P3, PN-M1, PN-M2 |
| DESKTOP-12 credentials and store split | C101 | PN-S39 |

---

## 3. Spec coverage

Endpoints are implemented in FabricAPI by ES (backbone 1.1); this table maps
each relevant OpenAPI file and module to the PN component that gives it
meaning and to the owner that executes requests.

### 3.1 OpenAPI files (`data/api/client-server/`)

| File | Operations | PN component | Executed by | Use |
|------|-----------|--------------|-------------|-----|
| `pushrules.yaml` | `GET /pushrules/`, `GET /pushrules/global/`, `GET`/`PUT`/`DELETE /pushrules/global/{kind}/{ruleId}`, `GET`/`PUT …/enabled`, `GET`/`PUT …/actions` | `PushRuleset` decoding, `PushEvaluator`, `NotificationSettingsEditor` | DC (shared-document edits, bootstrap read) | Evaluation input; settings edits of 1.12 (`before`/`after` only for keyword ordering). |
| `pusher.yaml` | `GET /pushers`, `POST /pushers/set` | none at runtime | DC (removal intent), ES (settings list) | Fabric registers no pusher (no APNs, requirement); Settings lists the account's pushers and can delete one (`kind: null`). |
| `notifications.yaml` | `GET /notifications` | none at runtime (Law 17) | tests only | tuwunel's own evaluation as a differential oracle for unencrypted twin rooms (4.1). |
| `receipts.yaml` | `POST /rooms/{roomId}/receipt/{receiptType}/{eventId}` (body `thread_id`) | `ReceiptGate`, `ReadEvidence`, ledger receipt coverage | DC receipt intent | `m.read`, `m.read.private`, threaded and unthreaded (1.11.3). |
| `read_markers.yaml` | `POST /rooms/{roomId}/read_markers` | `ReceiptGate` | DC | `m.fully_read` with the receipt in one request. |
| `sync.yaml` | `GET /sync` | `ArrivalClassifier` (observation window per response), ledger sources | DC sync engine | `set_presence` per role, agent filter without presence and typing, `invite_state` for invites, ephemeral `m.receipt`, account data (`m.push_rules`, `m.fully_read`, `m.marked_unread`, `m.ignored_user_list`), `unsigned.age` persisted as age at receipt, `unread_notifications` stored as hints. |
| `rooms.yaml` | `GET /rooms/{roomId}/event/{eventId}`, `GET /rooms/{roomId}/state/{eventType}/{stateKey}` | context fetch for undetermined evaluations | DC by-ID loader, DC state fetch intent | 1.9, 1.7.6. |
| `account-data.yaml` | `PUT /user/{userId}/rooms/{roomId}/account_data/{type}` | `m.marked_unread` clearing rule | DC | 1.11.1, 1.11.3. |
| `message_pagination.yaml` | `GET /rooms/{roomId}/messages` | gap evaluation | DC `sync.notificationGapFill` intent and every other pagination | 1.7.7. |
| `versions.yaml` | `GET /_matrix/client/versions` | `ReceiptGate` | ES capability cache | Threaded and private receipt support (v1.4). |
| `event_context.yaml`, `relations.yaml`, `threads_list.yaml`, `search.yaml`, `room_event_by_timestamp.yaml`, `key_backup.yaml` | | ledger source rule | DC, EI | Events stored through these become candidates only if and when they are first placed in the main sequence after the room's horizon (1.7.3), classified by age; storing alone never consumes anything. |
| `to_device.yaml` | `PUT /sendToDevice/{eventType}/{txnId}` | none | EI | Keys arriving by to-device trigger re-evaluation through the `decryption` input. |
| `voip.yaml` | `GET /voip/turnServer` | none | ES | Call media only. |

### 3.2 Modules (`content/client-server-api/modules/`)

| Module | PN component | What PN implements |
|--------|--------------|--------------------|
| `push.md` | FabricPush, ledger, settings editor | Kinds and order, actions and tweaks (historical actions stripped), all condition kinds, unknown conditions never match, v1.19 predefined rules (generated), client-side evaluation after decryption, receipts clearing notifications (`m.read` and `m.read.private`, the more advanced wins), threaded counts, 3-hop thread rule (via DC's assignment). |
| `receipts.md` | `ReceiptGate`, ledger | Send only after display; never for own events; threaded receipts in thread context; private receipts; replace receipts per (user, type, thread). |
| `read_markers.md` | `ReceiptGate` | `m.fully_read` via `/read_markers`; `m.marked_unread` set and reset rules. |
| `threading.md` | ledger, gate | Thread of each event (DC), thread roots in main, thread-scoped identifiers and receipts. |
| `voip_events.md` | `RingDecider`, `LedgerDeadlines` (ring end and re-alert decisions) | Liveness by the observation window and plausibility-bounded `age`, signal only after the whole sync response and decryption attempts, startup rule (only after a completed sync), minimum lifetime, `invitee`, public-room recommendation, version tolerance. |
| `mentions.md` | evaluator | `m.mentions` drives `.m.rule.is_user_mention` and `.m.rule.is_room_mention`; decrypt first. |
| `instant_messaging.md` | content builder, classifier | `m.notice` (suppressed by default rules, counts as unread), msgtype previews, spoilers hidden in previews. |
| `rich_replies.md` | content builder (via FabricRichText) | Fallback stripped from notification bodies. |
| `event_replacements.md` | ledger | Edits update in place, never re-notify (`.m.rule.suppress_edits`; `m.new_content` mentions do not re-notify). |
| `end_to_end_encryption.md` | ledger | Evaluation after decryption; envelope evaluation for undecryptable events. |
| `room_upgrades.md` | evaluator, counts (DC) | `.m.rule.tombstone`; predecessor counts folded. |
| `ignore_users.md` | classifier, ledger | Ignored senders never notify or count; existing notifications withdrawn. |
| `server_notices.md` | ledger | Notices in the server-notices room are ordinary candidates; `m.server_notice` outside it is ignored through DC's `ServerNoticeRoom` (DC 9.9): the candidate is `suppressed(.serverNoticeOutsideNoticeRoom)` whether it is placed clear, decrypts later or decrypts before its catch-up ranking, an edit into one never changes a notification, and counts leave it uncounted, so the two still agree (CR-W7-14). |
| Core spec, stripped state (`_index.md`) | ledger | Invite notifications from `invite_state` only. |
| `presence.md`, `typing_notifications.md` | process model | The agent's filter omits them and it syncs with `set_presence=offline`. |
| `dm.md` | content builder | Titles: sender for two-member rooms (member count, not `m.direct`, matches the default rules). |
| `guest_access.md` | runtime, ledger, receipt gate | A guest account is owned, handed over and notified in both roles from the guest profile (1.3.7); reading withdraws its notifications locally; its access change re-composes the owner (1.3.2). |
| Appendices (glob matching, dot-separated paths, canonical JSON scalars, `matrix:` URI) | evaluator | Glob and path grammar; scalar comparison; activation uses a private URL, not `matrix:`, because it carries store nids and the account. |

---

## 4. Test strategy

### 4.1 Counterparts per component

| Component | Counterpart (third party) | What it checks | Labelled weaker oracle |
|-----------|---------------------------|----------------|------------------------|
| `PushEvaluator` | tuwunel (ruma's evaluator) on unencrypted twin rooms: same members, power levels and rules; compare Fabric's decision per event with tuwunel's `GET /notifications` and `highlight_count` | All spec condition kinds and default rules | Spec examples in `push.md` and the appendix as vectors (PN-T1); matrix-nio's `PushRuleset.matching_rule` for `event_match`, `contains_display_name`, `room_member_count`, `sender_notification_permission` (nio lacks the v1.7 kinds) |
| Encrypted-room evaluation (C4) | tuwunel on the plaintext twin of each encrypted event (the decision Fabric makes on the decrypted event must equal tuwunel's on the twin) plus nio and vodozemac producing the Megolm traffic | Decrypt-then-evaluate | |
| Ledger and reconciler (all R9 scenarios) | tuwunel, nio peers (sender, plus a second session logged in as Fabric's user for read-elsewhere, answers and rejects), vodozemac via nio, the fault proxy | What is posted and withdrawn, observed at the `NotificationPresenter` boundary: one `RecordingPresenter` per `FabricHost` over one shared notification-center file per test root, which models the single bundle identifier (every host lists and removes the same notifications) | The presenter boundary is an observation point, not an oracle; the expected set is computed from nio's sent list and the second session's reads |
| Unread counts and receipts | tuwunel (stores and returns receipts; unencrypted twin counts as a cross-check), nio second session | Counts against the oracle of sends and reads; receipts reaching the server | |
| Ringing | nio sending `m.call.*` (all version variants) and its second session answering or rejecting | Ring, stop, missed call | aiortc is not needed for ringing (ES uses it for media) |
| Ownership and handover | 2 to 3 `FabricHost` processes on one root, tuwunel, nio, the fault proxy counting concurrent `/sync` per token | One owner, no lost or duplicated work | |
| Registration, launchd, activation, permission, Keychain continuity, delivered-list sharing, headless footprint | macOS itself in the opt-in platform suite (PN-P1 to PN-P7) on the scratch identifier `app.fabric.mac.platformtest`, whose permission prompt `FabricTestDriver` answers | F-PN1 to F-PN6 and F-PN11 to F-PN15 stay true on each macOS update; the wave 0 checks (0.3) | |
| Real UserNotifications presentation (prompt, click routing, Focus, Notification Center settings, Login Items, Dock and switcher presence) | macOS's own interface, driven through the Accessibility API by `FabricTestDriver` (ES 1.13.7) in the same suite | Which process receives each response, what the user sees and what each setting does (0.3 W0-1 to W0-5, W0-8, W0-10) | The interface is found by text in the Accessibility tree, so a macOS release that renames a control fails the check with the element it could not find rather than passing: banner sightings follow a positive control (PN-M6, PN-M7), a settings row or page counts as absent only in a pane that shows its landmark texts, and a removal answers `removed` only once the entry is verified gone |

### 4.2 Tests

Unit (`FabricPushTests`, `FabricNotifyTests`, `FabricRuntimeTests`, no network):

| # | Test | Asserts |
|---|------|---------|
| PN-T1 | `specExamplesEvaluateAsDocumented` | Every example of `push.md` and the appendix (globs, `ex*ple` word boundaries, escaped dotted keys, scalar non-coercion) gives the documented result. |
| PN-T2 | `unknownContextYieldsUndeterminedWithNotifyingProvisional` | Missing power levels before `.m.rule.is_room_mention` gives `undetermined([.powerLevels])` and a provisional `notify`. |
| PN-T3 | `unreadClassificationTableHolds` | Each event type and state in the table of 1.6.3 has the stated `UnreadEffect`. |
| PN-T4 | `countsAndLedgerShareOneDecisionPerEvent` | Property: for random events (decryptable and undecryptable, live and catch-up), rules and contexts, DC's notify and highlight flags equal the ledger's decision, and once live graces have expired an undecryptable event counts as a notification exactly when the ledger presents it as a placeholder or in a summary (1.6.3; round 2: R2-NOTIFICATIONS-04). |
| PN-T5 | `persistedPayloadsRoundTripUnknownCases` | `PresentationRequest`, `NotificationText` and agent rows decode unknown enum codes as `corruptRow`, unknown JSON cases verbatim. |
| PN-T6 | `catchUpPolicyRespectsEpisodeCapsAgesAndSound` | Property over random episodes (responses split into random segments, followed by random gap-fill pages, with random yields and re-requests from the same `since`): ≤ 3 individual per room per episode, ≤ 20 per episode across segments and pages, gap-fill individuals only for highlights, nothing older than 7 days, at most one catch-up sound per episode and no catch-up sound when a live present of the response sounded, every candidate individual or summarised exactly once, the final ranking equal to ranking the whole response at once, no episode row left after its gap work ends; two since-less responses with different continuity epochs open two episodes with fresh budgets and sounds while a re-request in one epoch continues its episode; gap work whose gap DC marks `unavailable` (definitive rejection, no progress, deterministic merge fault) is deleted in that transaction and its episode ends (round 2: R2-NOTIFICATIONS-03, R2-INTEGRITY-07; round 3: R3-NOTIFICATIONS-07, R3-INTEGRITY-07). |
| PN-T7 | `receiptGateRequiresAttentionAndVisibility` | Table of `AttentionFacts`, system idle readings and clock readings: only key, active and awake, system-wide input within 120 s and 1 s of visibility produce `seen`; the same facts read 121 s after the last input produce nothing; input outside Fabric (idle reading reset, no published fact) restores `seen` within 5 s; a row visible since t yields `seen` at t + 1 s from the driver's timer with no new fact; thread rows only in the thread view; own events never targets; read marker never backwards. |
| PN-T8 | `badgeAndAggregatesFollowFormulas` | Property: `DockBadge.value` equals the formula of 1.11.2 (rooms, not messages; invites; "99+" above 99) for random room states; ES's rendering test calls the same function. |
| PN-T9 | `everyNotificationTextRendersInEveryLocale` | Every `NotificationText` case and `HealthText` case renders non-empty title and body in every shipped locale, falling back to base on a broken key. |
| PN-T10 | `ringDeciderTable` | Each row of 1.9 (own, invitee, public, silent rules, settled, expired, unknown age live and catch-up, busy) gives the stated decision; a ring always carries the ring sound, whatever sound budget the response used. |
| PN-T11 | `arrivalClassifierTable` | Every row of 1.3.4: continuous window ≤ 120 s is live whatever the age (age 70 s, negative age, unknown age); window over 120 s, unobserved or fetched classify by clamped age; negative age clamps to 0; a known age above a continuous span clamps to the span; unknown age outside a short window is catch-up. |
| PN-T12 | `identifiersAndActivationUrlsRoundTrip` | `NotificationIdentifier` (every kind, with subject nids and with generations, health prefix) and `ActivationURL` encode and decode; no Matrix identifier appears in any of them; `accountPrefix` matches exactly one account's identifiers whatever the store tag. |
| PN-T13 | `reconcilerReadsDeliveredBeforeStoreAndNeverRemovesWhatItPosted` | `RecordingPresenter` with an injected delay between the two reads and a decision committing in between: a just-decided present is never removed and is added once; a withdraw committing in between is removed; an inherited pending row listed by the OS is recorded without a second add; an inherited pending row not listed is re-added silently; a row pending for more than 120 s of awake time in this instance is added `.passive` and silent; an update of an unlisted row marks it dismissed and adds nothing; a ring re-alert of a ring the user closed marks it dismissed and adds nothing, and a re-alert committed before a hangup's withdrawal never adds after it (round 3: R3-NOTIFICATIONS-04, R3-NOTIFICATIONS-05). |
| PN-T14 | `horizonEligibilityIsPlacementOnce` | Property over random interleavings of stream segments, bootstrap chunks, visible-gap pages, island merges, fetch-by-ID, eviction and held-sync permalink interleavings (an island fetched by `/context` while a sync response is held, then the response, overlapping the island, applied; DC 7.3) for one room: after every transaction that applies a sync batch or a skeleton event, every event of that batch is in the room's main sequence (the live-end splice of DC 7.3), so the next clause cannot hold vacuously for island-placed events; every event placed after the horizon yields exactly one candidate; events at or before the horizon, unplaced events and re-paginated evicted events yield none (round 2: R2-INTEGRITY-01). Since CR-W13-84 it also replaces PN-S45 and PN-S46's races (deleted) over 40 seeds: its interleavings add quarantined deltas (DC 6.9's quarantine write, some carrying the user's `m.read` on one of their events) whose events come back through the quarantine gap's pages, limited batches whose live-end gap coalesces with a quarantine gap, and repairs; after every step, read in one snapshot, no event has more than one presented row, every gap-work row names a gap of main (at most one per gap, so a closed gap's work is gone), and exactly one quarantine alert is live while the room is quarantined, none after its repair. `WriterOrderTests` applies the writer pairs in fixed orders: `quarantinedMentionIsNotifiedOnceWhicheverPageWriterPlacesIt` (gap fill and visible-gap page in both orders, the fill's intent queued before a limited batch coalesces with the gap), `quarantinedMentionIsNotifiedOnceByAFillBeforeAnyLaterBatch`, `readReceiptInAQuarantinedDeltaSuppressesTheMessagesItCovers` (15 mentions, `m.read` at the 12th: 12 `suppressed(readBeforeShown)`, 3 shown), `mentionsPlacedByARepairAVisibleGapPageAndALiveSegmentInAnyOrderAreNotifiedOnce` (all six orders: five candidates, five presented rows, the audit clean) and `mentionRacingABootstrapChunkIsNotifiedOnce` (a bootstrap chunk and the live segment in both orders, and a chunk overlapping a limited segment). |
| PN-T15 | `ringDurationIgnoresImplausibleAge` | Live invite, lifetime 60 s: age 70 s rings 50 s; age −300 s rings 60 s; age unknown rings 60 s; catch-up invite never rings; persisted `ends_at` uses the response's `Date` and is honoured by a new owner whose first `Date` is 20 s later (rings 30 s more). `keyAfterTheGraceRingsForTheLifetimeLeftSinceTheInvitesReceipt` (CR-W13-84): an encrypted invite received at t0 whose grace expires at t0 + 8 s, presenting its placeholder, and whose key comes at t0 + 20 s rings until exactly 59 s after the invite's response on the homeserver clock, the placeholder withdrawn and the ring pending with the ring sound; every instant is the fixture's, none read from the system clock. |
| PN-T16 | `joinHorizonCoversPostJoinEventsBehindAGap` | Property over joins by every path (incremental segment with the join in the timeline, limited segment with the join behind the gap, locally applied outcome followed by a limited sync, rejoin after old history) and random gap-fill page boundaries: every post-join event yields exactly one candidate; no pre-join event does; the horizon is raised exactly at the transition event, never at a later own profile change; gap work ends at the join (round 2: R2-NOTIFICATIONS-01). |
| PN-T17 | `gapFillContinuesUntilNothingOlderCanNotify` | Continuation rule table (1.7.7): continues past 2 pages; stops at gap closed, own join placed, oldest event older than 7 days, 50 pages; priority becomes `deep` after 2 pages; unknown ages continue to the cap (round 2: R2-NOTIFICATIONS-02). |
| PN-T18 | `recurringSubjectsStartANewGenerationAfterDismissal` | Summary: dismissed, then a later summarised candidate starts generation + 1 with its own count; a shown summary is updated, never re-presented; a withdrawn one starts a new generation. Quarantine alert: dismissed, a new quarantine within the hour presents nothing, one after the hour on the homeserver clock presents generation + 1; withdrawn then quarantined again presents at once. After `notify.prune` has pruned every terminal presented row of the room (windows of 20 decisions and 20 commits, drained in chunks of 3, `prunedInChunksAfterBurstsKeepsExactlyTheRowsInsideBothWindows`, which replaces the 20,000-decision run, CR-W13-84: exactly the rows outside both windows go, the row at a window's first decision stays and the one before it goes), the next summary and alert of the room still take an unused generation and are presented; one chunk is exact at both window edges (`onePruneChunkDeletesTheRowsJustOutsideBothWindowsAndKeepsThoseJustInside`) and `NotifyPruneJob()` keeps PN 1.7.1's 10,000 decisions, 10,000 commits and chunks of 500 (`defaultPruneKeepsTenThousandDecisionsAndCommitsInChunksOfFiveHundred`). A summary dismissed in the OS while candidates join it before the next pass: the pass records the dismissal and presents generation + 1 with exactly the candidates decided after the last add (round 2: R2-NOTIFICATIONS-05, R2-INTEGRITY-06; round 3: R3-NOTIFICATIONS-03, R3-NOTIFICATIONS-08). |
| PN-T19 | `authorizationStatesGovernPosting` | Each `PresenterAuthorization` with pending, delivered and withdrawn rows: only `authorized` adds; under `notDetermined`, `denied` and `alertsOff` a never-added row is rejected once it has waited 120 s of awake time (at once when inherited) and removals continue; a grant 60 s after the first decision adds it with its sound; a grant after two days of `notDetermined` with 300 decisions adds only decisions made after the grant; `notDetermined` requests in the UI role at activation, once per instance in the headless role (round 2: R2-NOTIFICATIONS-09; round 3: R3-NOTIFICATIONS-04). |
| PN-T20 | `verificationRequestHasOneNotificationAndExpires` | An in-room request addressed to the user: candidate `suppressed(.representedByAlert)`, one alert; a deadline at `expires_at` withdraws it through `notify.deadlinesDue` without any EI commit; a request addressed to someone else is an ordinary candidate (round 2: R2-NOTIFICATIONS-13). With `verificationRequestAlertWithdrawnAtThePromptDeadline` (CR-W7-25): a request EI took in the moment it was sent is shown at its receipt plus 119.999 s and withdrawn at plus 120 s, before EI commits the timeout; `alertOfARequestWithoutSupportedMethodCarriesIt` (CR-W7-23): the alert's text carries `supportedMethod`. |
| PN-T21 | `unknownSenderIsPresentedAtOnceAndUpdatedSilently` | A live message whose sender label is `.unknown(.partialData)`: presented in its own transaction with the full user ID; the lookup's state apply then produces one silent `.passive` update with the display name once the OS was given the present, and an update keeping the present's sound and interruption while it was not (`nameArrivingBeforeTheFirstAddKeepsThePresentsSound`, CR-W11-18); the same after a dismissal or withdrawal produces nothing; privacy `hidden` produces no update (1.7.10; round 2: R2-PERFORMANCE-02). |
| PN-T22 | `registrationWritesTheStampBeforeRegisterAndAcceptsOnlyARunningAgent` | `AgentRegistrar` over a fake `ServiceManagementRegistration` and `agent.sqlite`: on a first registration, a moved bundle and a second copy, the stamp names the new path before `register()` is called; an agent reading it is wanted; verification rejects an `agent_status` in `dormant` (any reason), an old `instance_id` and a dead pid, and accepts `running` with a fresh instance of this build; an in-place update (same path, new build) never makes the new agent dormant; an agent of another copy idles and never calls `unregister()` (round 3: R3-NOTIFICATIONS-01, R3-INTEGRITY-09). |
| PN-T23 | `gapWorkFollowsItsIntentThroughCoalescing` | Property over random coalescings of a gap with work (while its intent is queued, and while a page is in flight) with gaps with and without work: the intent finds its row by `intent_id` on every page and fills the merged gap; when both had work exactly one row survives, keeping its own `intent_id`, and the other intent ends; no row without a live intent remains (round 3: R3-INTEGRITY-04). |

System (`FabricSystemTests`; docs/TESTING.md 2 "Processes", BB CR-W13-97). In process first: a `HostRig` composes its members (`.app` and `.agent`, each a production `ProcessRuntime` with in-memory host output and a `RecordingPresenter` over the rig root's one shared notification center, each inside its own crash scope bound to the rig root) against `MemoryHomeserver` and `InProcessPeer`, so every request is a tracked wait. `RigTime` gives each member its own `ManualTimeSource` and owns the server's clock, moving them as one timeline (`ManualTimeline`, BB 3.7, CR-W13-107): `advance(by:)` moves every clock to the earliest deadline across the members and the server, wakes that one sleeper and settles all of them, and repeats, so one sleeper wakes at a time across the rig and every clock reads the woken deadline (a tie goes to the server, then to members in launch order; `.reverse` turns it around); `sleepMachine(for:)` moves the members' continuous clocks only while the server runs on; `advance(member:by:)` moves one member's clocks alone; a member starts its clocks at the rig machine's elapsed time (`--clock-epoch`). `settle()` returns once every member is settled as its `settle` line settles it and the server's activity is quiescent at one moment, after a stimulus (an answer, a peer send, a relayed signal). The self-check: a member request on the wire after `settle` and before the next stimulus fails the rig at once; a crash point reached (every commit passes one), a write outside a member's crash scope or a task that ran is found at the next stimulus, `settle`, advance or the teardown, and from then on every `settle` and advance and the teardown fail with `RigFailure.activityAfterSettle`. The stimuli it sees are the rig's entry points and the server's own (a peer's request, the test's answers, failures, standing answers and updates, the shutdown), which the server reports before each acts (`MemoryHomeserver.observeStimuli`), so work before one is found at it; any other is declared with `rig.time.stimulus()`. `settle()` is a fixpoint (`RigSettle`): a pass repeats when a member or the server ran after its own check, so the work the server hands a member checked earlier in the pass is settled too. A paused member reports stopped to the holder probe and its clocks' wakeups are held until it resumes, as a stopped process's timers fire once it is continued; `SIGTERM` runs the member's stop path. `ProcessRig` (real `FabricHost` processes with `--clock manual --signals relay` and one shared `--clock-epoch`, at most 3 hosts at once (one that quit or was killed no longer counts; CR-W13-159), a `ServerFarm` tenant with one proxy listener per host, virtual clock and virtual long polls, that the host's every request goes through) only for kernel lock semantics, the account store's one real kill (lint L25), lifecycle signals, cross-process visibility and the launch environment: its timeline's `settle` repeats until each running host's `exchangesInFlight` equals the requests its listener holds open and not abandoned by their client (a yield cancels a parked long poll, which the listener keeps until its own timer ends it), every open one parked on the virtual clock, the listener's reading is unchanged across the round and no relayed signal is queued, so a response tuwunel delivers in between is a stimulus the host consumes before any clock moves; `advance(by:)` steps the hosts and the listeners' clocks in one global deadline order (hosts to just before each step's instant, listeners to it, hosts the last millisecond), settling around each move; a stopped host's clocks stand still and its signals wait until it resumes (4.4; ES 1.13.8). Health thresholds are the production constants, which an advance reaches. A row whose test another run-17 package still owes names that package. Every routing-sensitive test runs under both response routings (`ui`, `headless`):

| # | Test | Asserts |
|---|------|---------|
| PN-S1 | `appOwnerPostsThePlainEncryptedMentionAndKeywordMessagesOnceAndNothingOfTheMutedRoom` (`PostingSystemTests`, `HostRig`) | App only: posts for plain, encrypted, mention and keyword messages; none for the muted room; each once. |
| PN-S2 | `agentAlonePostsTheSameNotificationsAsTheAppAlone` (`PostingSystemTests`, `HostRig`) | Agent only, same scenario, identical records. |
| PN-S3 | `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` (`HandoverNotificationSystemTests`, 27 cases) and `ownerDyingInItsLastPassLeavesOneNotificationPerMessage` (2 cases), with C8's `handoverAtEverySendPointNeverReusesAnIndexOrChain` for the send and key-share points | Handovers (yield, fail and abandon, quit) at every enumerated point a delivery reaches: the sync batch (`sync.afterParse`, `e2ee.afterToDevice`, `sync.beforeCommit`, `sync.afterSegment`, `sync.afterCommitBeforePublish`) and the reconciler pass (`notify.afterRemoveBeforePassEnd`, `notify.afterDecisionBeforeAdd`, `center.afterAdd`, `notify.afterAddBeforeRecord`), on a `HostRig`; before, at and after the cut the peer starts a new Megolm session (its key over Olm) and sends an encrypted message and a plain one, through the rig's sync gate: each placed once, zero undecryptable, every expected identifier presented once with at most one alerting add, no `/keys/claim`, at most one `/sync` in flight; the owner also dies in the last pass of its handover (`notify.midLastPass`, after the pass's first add and before its record), the agent while it yields to a launched app and the app after `SIGTERM`, and the member standing by records the add it finds delivered without a second add (1.8.4: every message is added exactly once); `everyPointADeliveryReachesHasHandoverCases` fails when a delivery reaches a point with no cases, and `everyPointAHandoverReachesHasHandoverCases` (a yield and a quit) when a handover does. The mix's mention, keyword and muted-room parts stay with PN-S1's tests (the rig's server has no push-rule routes) (BB CR-W13-93, CR-W13-130). |
| PN-S4 | `NotificationCrashMatrixTests.notificationMatrixPresentsEachMessageOnceAtEveryBoundary(of:)` (in process, one `CrashMatrix` over crash-world incarnations per phase; CR-W13-65) | An owner applies response A (10 messages in 4 rooms, two segments, with the account's read receipt at an earlier delivered message) and runs a regular pass (case `firstResponse`); an owner that takes over after it applies response B (10 more) and yields with its last pass, called directly (no choreography around a running loop; case `secondResponse`, seeded with the first phase done). Each phase's owner is killed at every boundary it reaches, once and again at its successor's first boundary of the same name: every sync point (`afterParse`, `beforeCommit`, `afterSegment(k)`, `afterCommitBeforePublish`), every store commit and lease bump, every `notify.*` point of the passes (`afterDecisionBeforeAdd`, `afterRemoveBeforePassEnd`, `afterAddBeforeRecord(k)`, `midLastPass`) and `center.afterAdd` after each add the shared center recorded. Each last successor (engine from the stored position, passes until quiet) leaves the 20 messages with one candidate and one add each, delivered, each presented row `delivered` with its add recorded at its decided revision, no row `pending`, the earlier notification removed, its row `withdrawn`, never added again, and no other add: the inherited rows recorded without a second add (the oracle reads the rows, so a successor that leaves a row it found listed unrecorded fails). Everything an owner leaves lies under the root (the store and the center's journal; each incarnation has its own server, clocks and keys), so each matrix images the root at every boundary of one run (what a `halt` there would leave) instead of killing one run per boundary, and boundaries with nothing written between them share one image and one successor (CR-W13-65). The ledger's kill points are `LedgerCrashPointTests` (PN-S59) and the poster's `PresentationCrashPointTests` (PN-S7's gap fill, PN-S41's wipe), all in process. The matrix's senders are named before any decision, so each of its messages has exactly one add. Where a repeat is judged with revisions (PN-S42, `PresentOnceOracleTests`), a later silent add that changes the text (the sender's name a lazy server sends after the first add, 1.7.10) is an update of a new revision (1.7.8), not a second add. A revision above 1 whose add went unrecorded (a crash, a quit's cancel or the last pass's bound cut its pass) and that the next pass finds listed and adds again `.passive` and silent, in place, with the same text, is the re-add 1.8.3 step 5 requires (CR-W7-12), not a second add either; revision 1 added again, loudly or quietly, is one. The oracle reads each row's revision from the store after the adds to tell them apart (CR-W13-8), and an add whose text an earlier revision already had, after a newer text, is an older revision added again: a second add (CR-W13-10). |
| PN-S5 | `CatchUpRigTests.awakeOutageResponseSplitsLiveAndCatchUpByAge` (ages reported and omitted; HostRig), `AwakeOutageCatchUpTests.outageWindowClassifiesEachMessageByItsReportedAge` (in process) | A 10-minute outage while awake, crossed by advancing the manual clocks, with 20 messages in one room whose server-scripted ages spread over the window, then the restoring response: its window exceeds 120 s, so the messages older than 120 s at receipt are catch-up (at most 3 individual, the rest in the room summary) and the newer ones are live individual notifications, an exact split by the given ages; every message is notified exactly once, individually or in the summary; at most one message sound (PN-D14, PN-S43; round 2: R2-NOTIFICATIONS-16; BB CR-W13-92). |
| PN-S6 | `CatchUpRigTests.wakeAfterANightInFiveRoomsCapsTheEpisodeAndSkipsTheRoomReadElsewhere` (HostRig: 5 rooms of 24 messages) | Simulated sleep with blackhole, 200 messages in 5 rooms with 2 mentions, room A read by the second session, low timeline limit: nothing for A, both mentions individual, ≤ 3 per room, ≤ 20 total, summaries, one sound, every sent event evaluated after gap fill, counts exact afterwards. |
| PN-S6a | `CatchUpRigTests.agentAloneNotifiesAnOvernightMentionBehindTheGap` (HostRig: 30 messages, the mention behind the gap) | Agent only (the app never runs), lid closed overnight while a group room receives 180 messages with a mention at message 60: the agent's notification gap fill places the mention, which is notified once; no app process exists during the test (attack R1-B1). |
| PN-S6b | `CatchUpRigTests.eightBusyRoomsAndTheirGapFillsShareOneEpisodeCap` (HostRig: 8 rooms of 24 messages) | Overnight 60 unmuted group rooms each receive 40 messages, 5 rooms contain a mention behind their gap: after the response and every gap-fill page, at most 20 individual notifications and at most one message sound in total; the 5 mentions are individual (or summarised with "including mentions" once the cap is reached); no older message is individual beside a summary of newer ones (round 2: R2-NOTIFICATIONS-03). |
| PN-S6c | `CatchUpRigTests.agentAloneContinuesADeepGapPastTwoHundredEventsToItsMention` (HostRig: 330 messages, the mention at message 61) | Agent only, one group room receives 450 messages overnight with a mention at message 100: the gap fill continues past 200 events at `deep` priority and the mention is notified once; no "More messages" remains (round 2: R2-NOTIFICATIONS-02). |
| PN-S7 | `PresentationCrashPointTests.limitedLiveBatchGapIsPresentedOnceWhereverItsFillIsKilled` (in process; CR-W13-65) | A live limited batch shows 20 of 30 messages and its gap hides 10; the owner's reconciler presents the batch's decisions, the owner commits the gap's work and is killed (`halt`) at `afterGapWorkBeforeFill` or at the fill page's commit: the next owner is assigned the same gap, fills it and runs its passes over the same center until they settle. Each of the 30 events has exactly one candidate, every one notified, no gap work is left, and the center holds exactly 30 adds of 30 identifiers (the batch's 20 before the kill, the fill's 10 after it), all 30 alerting: no identifier is added twice, with an alert or without. |
| PN-S8 | `DecryptionRigTests.lateRoomKeyUpgradesThePlaceholderInPlaceAndAQuickKeyShowsNone` (HostRig: the placeholder at 8 s and not 1 ms before) | Key held 20 s: placeholder at 8 s, then one update with the same identifier; key held 5 s: no placeholder, one post. |
| PN-S9 | `DecryptionRigTests.lateKeyAfterAnOwnerChangePostsSilentlyFromTheNewOwner` (HostRig) | Key arrives after a handover: one identifier, every add silent, the last with the text (one silent individual post, or the new owner's silent placeholder updated in place, whichever of the key and the new owner's first deadline transaction comes first; CR-W7-12). |
| PN-S10 | `readElsewhereWithdrawsInEveryRigOwnershipLayout` (`ReadElsewhereSystemTests`, `HostRig`) | App only, agent only, handover between post and receipt in both directions (a notification posted by one role is withdrawn by the other); threaded, unthreaded and private receipts: withdrawn within one batch. |
| PN-S11 | `focusedRoomAtLiveEdgeIsSuppressedOtherwisePosted` | Key and live edge: no post; not key, scrolled up, idle over 5 minutes, displays asleep, other thread: post. |
| PN-S12 | `ReadElsewhereSystemTests` on the `HostRig` (the PN-S12 scenario) | The agent cannot read the sealing key, the app posts five DMs and quits with Quit Anyway; the key becomes readable and the agent owns: the second session reads the DMs and all five are removed while the app stays closed; Bob edits one the user had dismissed: nothing reappears (round 2: R2-NOTIFICATIONS-10). |
| PN-S12a | `dismissedNotificationsStayDismissedThroughEveryStepOnTheRig` (`DismissalRigTests`, `HostRig`; the quarantine is the sync's `events` made a string, its repair reads held 30 s each, so the alert shows before the repair verifies) | 40 notifications, 3 summaries and one quarantine alert posted; 25 individual ones, 2 summaries and the alert dismissed through `RecordingPresenter.dismiss`, then: an edit of a dismissed message, handovers in each direction, an app update (W0-6 primary and `codeIdentityBoundList` modes), the next night's catch-up into the rooms with dismissed summaries, a repeated quarantine an hour later on the homeserver clock, and a run of `notify.prune` with lowered retention between the steps: no dismissed subject is presented again; the rooms with dismissed summaries show a new summary generation with only the new messages; the quarantined room shows a new alert generation; the 15 others are present exactly once after each step; a summary dismissed in the middle of a gap fill (before the next pass) is followed by a new generation carrying the later pages' messages (attacks R1-IC-05, R1-B9; round 2: R2-NOTIFICATIONS-05, R2-INTEGRITY-06; round 3: R3-NOTIFICATIONS-03, R3-NOTIFICATIONS-08). |
| PN-S13 | `missingPermissionStopsPostingInBothRigRolesAndIsVisible` (`HealthSystemTests`, `HostRig`, 3 cases) | Permission `denied`: no adds in either role, never-added rows rejected after 120 s, removals continue, health `notificationsNotAuthorized` in both roles, the quit check reports it; re-granted: new messages post, nothing stale appears. `notDetermined`: the app requests at activation; the headless role requests once and records the problem; 200 messages over a simulated two days, then a grant: no notification for them appears, the next message posts with its sound. A presenter failing for an hour, then recovering: every still-open decision of that hour is added `.passive` and silent, no sound (round 3: R3-NOTIFICATIONS-04). |
| PN-S14 | `stalledSyncRaisesOneNoticeOnTheRigAndWithdrawsItOnRecovery` (`SyncStallSystemTests`, `HostRig`; the faults scripted at the server, the stall a held `/sync`, CR-W13-155) | Proxy 500s, then resets, then every `/sync` swallowed, one fault after another (the proxy applies every matching rule to a request at once): every request after the wake and the resets is `timeout = 0`, a computed request, so `syncStalled` comes after the 10-minute threshold plus the 30 minutes of computed first-byte waiting that 1.10.2 excludes, and the scenario advances 41 minutes of awake time: one notice, withdrawn on recovery, 5 messages sent during the stall posted. A first byte delayed 6 minutes on a computed request (three attempts): `catchingUp(.serverPreparing)`, no notice (round 2: R2-PERFORMANCE-12). |
| PN-S15 | `malformedEventInABatchLeavesItsThreeMessagesPostedOnceAndLogsOneInertItem` (`PushRuleSystemTests`, `HostRig`) | 3 good events and one malformed: 3 posts and an `error` log entry. |
| PN-S16 | `RingLedgerTests.keyInsideTheGraceRingsBeforeTheBatchsMessages`, `ReconcilerOrderTests.pendingRingIsAddedBeforeEarlierPendingMessages` | Encrypted DM: five messages and an invite in one live response observed for 15 s, every key missing; the keys decrypt them together 2 s after the response, inside the 8 s grace, which never fires: nothing presented before the keys, then the ring in the ring lane with the ring sound and each message in the message lane, no placeholder and no grace left. The ring ends on the homeserver's clock exactly at the response's instant plus the 60 s lifetime less the invite's age clamped by the window and bounded at 10 s: 50 s for an age of 12 s and of 82 s (+70 s), 60 s for −288 s (−300 s). Every instant is the test's (BB CR-W13-92). The poster adds a ring decided after pending messages before them, with the ring sound; the messages follow in decision order. |
| PN-S16a | `RingLedgerTests.keyAfterTheGraceRingsForTheLifetimeLeftSinceTheInvitesReceipt` | PN-S16's call with the key 20 s after the receipt, after the grace presented the invite's DM placeholder: the placeholder is withdrawn and the ring follows it, ending 59 s after the invite's response (60 s lifetime, 1 s age), counted from the invite's receipt, not from the key's response (1.9 "Encrypted DM"). |
| PN-S17 | `RingMatrixTests.endedOrExpiredInvitesAddNoRing`, `CallSystemTests.invitesThatEndedOrExpiredWithNoOwnerRunningAddNoRing` | On the ledger and reconciler with the production `LedgerDeadlines` on the manual clock: an invite and its hangup in one live response add nothing; an invite 130 s old (60 s lifetime) in a catch-up response is one silent missed call; a catch-up invite without `unsigned.age` is one silent missed call; nothing is added over two further minutes and no ledger deadline sleeps. Through the host (`HostRig`, ages counted on `MemoryHomeserver`'s clock): calls that ended or expired while no owner ran add one silent missed call and no ring when the next agent catches up. Skewed live rings are PN-S18's. |
| PN-S18 | `RingMatrixTests.ringEndsExactlyOnAnswerCancelOrLifetime`, `CallSystemTests.ringEndsAtOnceOnAnAnswerElsewhereOrAHangup`, `CallSystemTests.skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge` | Exact on the manual clock, one case each: the other own device answers: withdrawn at once, no missed call; the caller hangs up: withdrawn at once, one silent missed call; nobody ends it: still delivered 1 ms before its lifetime less its age and withdrawn at it, one re-alert per 25 s of awake time meanwhile, one missed call; busy gives a silent `callWaiting` that never re-alerts and ends at its lifetime. The caller hangs up 1 ms before the first re-alert deadline (nothing re-added) and at it (the re-alert it brought, then nothing re-added). The user closes the ring banner (`RecordingPresenter.dismiss`): no re-add over 55 s, the ring row `dismissed`, the missed call still follows the hangup (round 3: R3-NOTIFICATIONS-05). Sender skews (C106): +70 s with a 15 s window is cut to the 10 s bound, −300 s clamped at zero. Through the host (`HostRig`, ages scripted by `MemoryHomeserver`): a 65 s live invite at +70 s ends 55 s and at −300 s 65 s after its response, to the millisecond at the presenter, re-alerting at 25 s and 50 s, with one long poll per 30 s period while it rings; an answer on the other device or the hangup ends it at the next pass (BB CR-W13-92). |
| PN-S19 | `declineFromAgentNotificationRejectsWithoutAWindow` | Agent only (`HostRig`), under both routings: Decline produces `m.call.reject` from the owner and no activation; Answer produces the call `ActivationURL` (through `ActivationRelay` when the headless role received it), and the agent settles after it. |
| PN-S20 | `callVersionVariantsAndUnstableNotifyTypes` | `HostRig`: `version: "1"`, `1`, v0 without `party_id` each ring once and their hangups leave one missed call each; the room-mentioning MatrixRTC notify events (`m.rtc.notification` and the unstable type) never ring and are one `unsupportedCall` notification each. |
| PN-S21 | `inviteNotifiesOnceFromStrippedStateWithoutFetch` | Agent only: one post with inviter and room names from stripped state, no `/context` or `/event` in the proxy log; invite plus join in one gappy batch: no invite post. |
| PN-S22 | `redactionWithdrawsAndEditUpdatesInPlace` | Redaction withdraws; send-and-redact while offline: no post; edit: no new post, one silent update. |
| PN-S23 | `threadReplyGroupedAndQuickReplyCarriesThread` | One post grouped under the thread; the reply action sends `rel_type: m.thread`; the notification is withdrawn by the sent reply. |
| PN-S24 | `oneSoundPerBatchAndQuietEventsNeverAlertAgain` | A mention then three plain messages: sound only on the first. |
| PN-S25 | `mentionsOnlyEncryptedRoomPostsTheMentionTheKeywordAndTheCreatorsRoomMention` (`PushRuleSystemTests`, `HostRig`; cases `legacy` and `spec`), `MentionsOnlyIntegrationTests.mentionsOnlyEncryptedRoomMatchesTuwunelOnThePlaintextTwin` (against tuwunel; cases `groupRooms` and `roomRule`) | Rig: an encrypted group room set to mentions and keywords only by its room rule without actions, with `.m.rule.contains_display_name`, `.m.rule.contains_user_name` and `.m.rule.roomnotif` served enabled (`legacy`) and disabled (`spec`): every message is decrypted and decided, and the app posts the intentional mention, the keyword and the moderator's `@room`, nothing for the plain message or the member's `@room`. Integration: the ledger's decisions on the decrypted events equal tuwunel's (`GET /notifications`) on the same clear events in an unencrypted twin with the same members, power levels and rules, set to mentions and keywords only for group rooms and as each room's own rule; the test holds tuwunel's served predefined rules equal, in canonical JSON and order, to the spec's current defaults (the three deprecated rules not served), so tuwunel's run is the spec-defaults run. |
| PN-S26 | `ruleChangeInTheSameBatchAppliesAndMalformedRuleIsSkipped` (`PushRuleSystemTests`, `HostRig`) | The user's other device writes a keyword rule in the same `/sync` batch as a matching message: the message is a highlight. A content rule without `pattern` is then served next to a new keyword: the malformed rule is skipped, the plain message is posted (not a highlight, through the spec's `.m.rule.message`, which Fabric fills) and the new keyword's message is a highlight. tuwunel's default rules are compared with the spec's by PN-S25's integration test, as an equality instead of a printed diff. |
| PN-S27 | `masterRuleAndDeviceSwitchShowOffWithoutWritingRules` | Master enabled by nio: off state, no posts; device switch: no push-rule write in the proxy log. |
| PN-S28 | `HandoverResidueSystemTests/handoversLeaveNoResidue` (BB CR-W13-129, CR-W13-136) | `HostRig` agent and app members on `MemoryHomeserver`, Bob an `InProcessPeer` in an encrypted room: 10 rounds, each touching every owner component (Bob's message synced, decrypted, indexed and notified; Alice's reply queued, encrypted and sent, which reads the room and withdraws the notification; a handover to a newly launched app member and back) with a simulated minute between Bob's message and the reply, so 5 rounds are the process safety pass's period; in round 8 the handover back carries a catch-up of 80 to-device messages of 60 KB that waited behind the app's held long poll, so the agent's next lease starts on a `/sync` body above 4 MiB, which spills (backbone 2.1; the rig's wire collects answers as URL loading does, CR-W13-133). After every handover the lease census (`LeaseCensus`, MP14) holds the one current lease and no ended lease with a component alive and no to-device message waits; the agent's held response bytes pass the spill threshold in round 8 and never by more than one delivery; after round 10 the resource census (backbone 6.4: live tasks, the coordinator's in-flight requests and deadline watches, clock sleepers, SQLite connections and statements, feed subscriptions, open files, cache entries and bytes, ledger deadlines, held bytes), the armed timers and the held locks equal those after round 5, the armed timers are exactly an owner's idle wakeups (1.15), and the store has gained only the rows of the 10 messages in between. Idle requests are PN-S28c's and ES-B12's. The footprint and idle CPU over 10,000 events are the report `AgentSoakReportTests` and over 1,000,000 events and 200 handovers of the bundled agent `AgentSoakGuiReportTests` (backbone 9.1; BB CR-W13-94). |
| PN-S28b | retired to the report `AgentSoakGuiReportTests/bundledAgentIdleFootprintOverTwoHoursReport` (CR-W13-73) | The bundled `Fabric` executable started by launchd in the agent role from the rendered plist, on the system clocks (the accelerated suite timing is retired), owning one account with the real `UserNotificationPresenter` inside `AgentRole`'s run loop and autorelease pools, handed to a `FabricHost --host-role=app` and back every 2 minutes for 2 hours; the footprint sampled every minute is reported against 40 MB and the least-squares growth over the last hour against 1 MB per hour (`gui --opt-in` under `scripts/test.sh report`, scratch identifier, never gating on a number). Gating for the property: the runtime's part is PN-S28c's census (`IdleResidueSystemTests/idleHoursLeaveNoResidue`), the presenter's part `PresenterCallbackCensusTests.aThousandPresenterCallbacksLeaveNoObjectiveCObjectAlive` (FabricPlatformTests: the callback adapter run a thousand times leaves 0 live requests by weak references); whether the adapter's own autorelease pools drain is reported only, since ARC hands those objects back without autoreleasing them (round 2: R2-PERFORMANCE-08; round 3: R3-PERFORMANCE-02). |
| PN-S28c | `IdleResidueSystemTests/idleHoursLeaveNoResidue` (BB CR-W13-129, CR-W13-136) | PN-S28b's schedule in a `HostRig` agent member with `RecordingPresenter` on `MemoryHomeserver`, whose long polls are answered empty at their timeout: every 2 simulated minutes two path changes and 30 s of machine sleep, and every 10 simulated minutes (the last of five such cycles) a handover to a newly launched app member and back first, with the safety passes on their own, over 2 simulated hours (30 cycles and 6 handovers an hour; PN-S28b hands over every 2 minutes, but each handover composes a production app and handover residue is PN-S28's subject). The resource census, the armed timers, the store's rows per table, the held locks and the lease census after hour 2 equal those after hour 1; the armed timers are exactly the idle-wakeup row's (1.15), one current lease and no survivor; hour 2's requests are exactly each acquisition's discovery reads and 11 `/sync` in a cycle with a handover and 9 in one without from the agent, and each app member's discovery and 2 `/sync`. Reintroducing CR-W13-3's timer leak (a deadline watch's cancelled sleep kept until its deadline) fails it. Scope, stated: the runtime, sync, ledger and reconciler logic, never UserNotifications objects or the agent role's run loop and pools, whose part is `PresenterCallbackCensusTests` (PN-S28b). The host's answered control lines leave the census at its baseline and retain no ended line task (`ControlLoopCensusTests`, `ControlLoopTests`; a non-discarding group, CR-W13-14, fails the latter; BB CR-W13-94, CR-W13-105). |
| PN-S29 | `receiptsOnlyAfterAttentiveDisplay` | Window not key for 120 s: no `/receipt` or `/read_markers`, a post exists; key and scrolled: one receipt; locked, displays-asleep and idle variants. |
| PN-S30 | `offlineReadsFlushedByTheAgentMemberAfterQuit` (`ReadElsewhereSystemTests`, `HostRig`) | Read three rooms offline, quit, network back with only the agent: three receipts of the configured type, rooms read for the second session, marked-unread flags cleared. |
| PN-S31 | `localCountsIgnoreInjectedServerCounts` | Proxy rewrites `unread_notifications` to 99/42: per-room counts and badge equal the oracle. |
| PN-S32 | `receiptBeforeEventAndOlderReceiptsNeverMoveBack` | Own receipt delivered before its event: read once the event arrives; older receipt: position unchanged. |
| PN-S33 | `secondAppCopyIsRefusedAndTheAccountKeepsOneLongPollAtATime` (`ProcessRig`, CR-W13-120); the 100 room keys `hundredRoomKeysOverToDeviceOpenEachMegolmSessionsMessageOnceOnTheRig` (`HostRig`) | Two app hosts on one root plus the agent: the second app is refused at its start (`app.lock` held: `failed` with `roleLockHeld`, exit `EX_SOFTWARE`) and owns nothing, one long poll per device (the app's listener never has two of its `/sync` requests in flight over three answered polls, the standing-by agent sends none), each message stored once; 100 to-device room keys applied once, each session's message decrypted once (in process). |
| PN-S34 | `LifecycleSystemTests/escalationSignalsOnlyARunningHolderOnManualTime` (cases `stopped`, `ignoresYields`) | `ProcessRig`: `SIGSTOP` the agent owner once settled and holding no lock (`QuietStop`); the app's clocks advance 2 minutes, then 2 h of awake time, then 2 h of machine sleep, and the timeline settles after each: no acquisition, the app waits, and its escalation probes the stopped holder once per 10 s of awake time (12, then 720, then none in sleep), every probe answering `unconfirmed`, so it never signals it; `SIGCONT`: the agent yields as asked and keeps running, and the app owns with the next generation. A test hook that ignores yields (`--ignore-yields`): after 8 s of the app's awake time nothing is probed and nothing owned; at 10 s the app probes once, finds the headless role and sends `SIGTERM`, the agent's stop path yields (`terminating`) and exits cleanly, and the app owns with the next generation (BB CR-W13-92, CR-W13-120). |
| PN-S35 | `oldAgentIsReplacedBeforeMigration` | Hosts with different build IDs: the old agent yields, is unregistered and exits before migration, migration runs once, an old build that acquires fails before writing, no notification lost or repeated. |
| PN-S36 | `agentNoticesAnUpdateOnDisk`; the report `AgentBundleGuiReportTests/agentRestartOnUpdateReport` | Changing `FabricBuildID` in the bundle copy on disk: `keepRunningUntilAppOpens` gives `agentOutdated` and one notice while delivery continues; `restartOnUpdate` gives an exit 0 at a segment boundary and a new agent of the disk build that owns the account again, no notice; `restartOnUpdate` is primary (F-PN22). The time to the new agent (target 20 s, launchd's 10 s throttle included, F-PN28) is a report figure (BB CR-W13-134). |
| PN-S37 | `newOwnerMemberDecryptsOverTheAgentsOlmSessionAndNotifiesWithoutRestart` (`HostRig`) | Agent receives an Olm session, app takes over, next message decrypts and is posted. |
| PN-S38 | `unavailableSealingKeyInTheAgentNeverWritesAndIsVisible` | Agent's secret store answers `unavailable`: agent neither owns nor posts that account, health notice, no keychain write; app owns while running; switching to `present`: agent resumes. |
| PN-S39 | `agentNeverCreatesAStoreOrADevice` | Registry entry without a store: `storeNotInitialized`, no request with that device's token, health shown. |
| PN-S40 | `notificationClickOpensTheEventOfflineOnColdLaunch` | The built `Fabric` executable launched by `NSWorkspace` with an `ActivationURL`, network blocked: the app reports navigation to the event, rendered from the store. |
| PN-S41 | `logoutRemovesEveryNotificationOfTheAccount` | Notifications posted by both roles; logout with the agent owning and nio sending throughout, the journal run by either role with the network blocked: after `wipingLocal` none of the account's identifiers is delivered, and none appears afterwards (no last pass, no reconciler under the wipe's lease); a crash between the removal and the directory deletion repeats the removal at resume, and a store deleted by a crash is cleaned by the prefix sweep at the next start. A `softLoggedOut` account with delivered notifications survives ten agent restarts and an app launch with every notification still delivered and none recorded `dismissed`; an account whose stage an old agent reads as `unknown` is never swept (round 3: R3-NOTIFICATIONS-10, R3-NOTIFICATIONS-11, R3-INTEGRITY-08). |
| PN-S42 | `storeFailuresBecomeHealthOnManualBackoffAndLoseNothing` (disk full, FabricRuntimeTests; CR-W13-74), `StoreDamageSystemTests/corruptAccountStoreBecomesHealthAndLosesNothing` (account-store corruption), `RolledBackStoreRuntimeTests/rolledBackStoreIsRetiredInBothRolesAndItsNotificationsAreNeverAddedAgain` (the integrity variant, FabricRuntimeTests), `AgentFileDamageTests/aDamagedAgentFileOpensAsItsDamageSaysAndTheShownNoticeStaysDeliveredOnce` (the `agent.sqlite` damage cases, FabricRuntimeTests) | Injected disk full: a TestVFS fault under the agent role's running owner, its sync backoff and its poster's supervised restart on the manual clock with fixed jitter. Health shows `storageUnavailable(full)` and its notice is added once with an alert; while the disk is full the store's files, every Keychain item, the stored events and the position stay unchanged; after recovery every message is stored once, each message sent while full is added to the presenter exactly once, and the notice is withdrawn without a second add. Corruption and integrity problem: health shown, no posts lost or repeated after recovery (a repeat judged as in PN-S4: an update, or the quiet re-add of an unrecorded later revision, is none; CR-W13-8, CR-W13-10). A torn `agent.sqlite` (the header and second page of the file and its log flipped) and one rolled back to an older copy, while the `storageUnavailable(full)` notice is wanted, both while no agent runs: the next agent recreates the torn file with a new identity and opens the rolled-back one as it is (the store's `opening` says which), a health notice already shown is neither touched, repeated nor lost and stays delivered, and the click relayed after the damage is at a position newer than the one a UI holds then: the one it consumed in the old file after a recreation, which a UI outlives, and none after a rollback, since the power cut a rollback stands for ends every UI (a recreated file has a new identity, a rolled-back one keeps it; 1.8.7, 1.10.2; BB-A29). |
| PN-S43 | `CatchUpRigTests.appRelaunchedAfterANightNobodyOwnedPresentsTheNightAsOneCatchUp` (HostRig: nobody owns through a 10-hour sleep, 10 rooms of 4), `AwakeOutageCatchUpTests.shortWindowPlacesEveryMessageLiveWhateverItsAge` (the handover case, in process), and PN-S5 for the awake outage | The app quits while the agent cannot read the account's sealing key (its `EphemeralSecretStore` answers `unavailable`); 300 messages arrive over a simulated night; the app relaunches: catch-up limits, no flood (attacks R1-IC-03, R1-B4). A handover with events seconds old: every event individual. An awake 3-hour blackhole (window over 120 s): events older than 120 s get catch-up limits (attack R1-P14). |
| PN-S44 | `idleUserByTheClockIsNotFocusedWithoutRepublishedFacts` (`FocusReceiptSystemTests`, `HostRig`; the 20 minutes are 5 min 10 s past the idle threshold) | FabricHost publishes facts once (room R at live edge, input at t0) and nothing after, system idle growing with the clock; a mention arrives at t0 + 20 min: posted (not suppressed). A message in R while input is recent: suppressed, and a receipt is sent 1 s after its row became visible with no further fact (attack R1-B2). The same scenario runs through the real `AttentionPublisher` in ES's UI suite (ES 4.1). |
| PN-S44b | `readingALiveConversationWithoutInputStaysFocusedOnTheRig` (`FocusReceiptSystemTests`, `HostRig`) | Room R open at the live edge, key window, no input in Fabric for 3 minutes while system idle stays under 5 minutes, nio posts every 10 s: no notification for R; receipts for rows that became visible within 120 s of the last input; after the first input anywhere (idle reset, no Fabric event), every visible row is receipted within 5 s; after 5 minutes of system-wide idle the next message is posted (round 2: R2-NOTIFICATIONS-06). |
| PN-S45 | `WriterOrderTests.mentionRacingABootstrapChunkIsNotifiedOnce` and PN-T14's interleavings (CR-W13-84) | The bootstrap chunk and the live segment that both carry a room's mention are applied in each fixed order: the mention is presented exactly once, whichever writer placed it (attack R1-IC-01). |
| PN-S46 | `WriterOrderTests.mentionsPlacedByARepairAVisibleGapPageAndALiveSegmentInAnyOrderAreNotifiedOnce` and PN-T14's quarantine, repair and coalescing interleavings (CR-W13-84) | A repair, a visible-gap page and a live segment that place the same mentions are applied in every fixed order: each mention exactly once, at its server position. A quarantined room delta carrying a mention gives one `quarantinedActivity` alert; the quarantine gap's notification gap fill and a visible-gap page into the same gap, and a later limited batch whose live-end gap coalesces with it mid-fill: the mention is notified exactly once, by whichever writer places it; the gap work follows the merged gap ID and ends once; the alert is withdrawn when repair verifies. The gap fill running before any later batch places the quarantined message, notified once (round 3: R3-INTEGRITY-01); a quarantined delta carrying the second session's `m.read` over 12 messages notifies none of them (round 3: R3-INTEGRITY-03). The coalescing is applied both while the gap-fill intent is queued and while its page is in flight (round 3: R3-INTEGRITY-04) (attacks R1-IC-01, R1-B14; round 2: R2-INTEGRITY-02). |
| PN-S47 | `evictedAndRepaginatedHistoryNeverNotifies` | DC evicts a range (store budget lowered); the user paginates it back: no candidate; a notification gap fill pending in another range is never evicted. The user paginates back an old room's history (messages sent before the user joined, behind the join batch's gap), the host's `evict` line (4.3) evicts a range of it while another room's notification gap fill is held in flight, and the user paginates the evicted range back: no candidate; the other room's events and gap work are untouched, and its fill then notifies its mention once (CR-W11-12, CR-W12-11). The unit test `evictionMovesTheNotifyHorizonAndNeverCrossesOpenGapWork` (W12.3) checks the horizon move and the refusal beside open gap work with events placed after the horizon. |
| PN-S48 | `LargeCatchUpNotificationSystemTests.nightOverSixtyLimitedRoomsFillsTheGapsOfTheUnmutedRoomsOnly` (HostRig: 60 limited rooms, 30 muted, each gap-fill page held a second of the server clock) | 300 limited rooms of which 200 are muted by an override rule: gap work is created only for the 100 others, at most 2 gap-fill requests in flight, two-member rooms first; every unmuted mention notified once (attack R1-P4). |
| PN-S49 | `verificationRequestWhileTheAppIsClosedIsNotifiedOnTheRig` (`AlertSystemTests`, `HostRig`, 4 cases) | Agent only; a cross-signed own device of the user requests verification: one `verificationRequest` notification; Verify activates the UI on the flow; the notification is withdrawn when the flow leaves `requested` or, with the server's `Date` header shifted eleven minutes ahead while the agent's clocks stand still (`MemoryHomeserver` shaping `shiftingDate`), by its own deadline on the homeserver clock (`notify_alert.expires_at`). An in-room request in a DM: exactly one notification (the alert), none for the request event; one stamped more than 5 minutes ahead of the homeserver clock (EI S9): no alert and no notification (attack R1-B10; round 2: R2-NOTIFICATIONS-13). |
| PN-S50 | `blockedNotificationReplyRaisesOneNotSentAlertUntilTheChangeIsAcknowledged` (`AlertSystemTests`, `HostRig`) | Agent only; a notification reply into a DM whose peer identity changed parks `blockedByPolicy`: one `responseNotSent` alert; acknowledging in the app sends the reply and withdraws the alert (attack R1-B10). |
| PN-S51 | `streamResetSkeletonNotifiesNewestUnreadOnly` | Agent owns; the proxy answers `M_UNKNOWN_POS`; meanwhile nio sends 3 DMs, the second Fabric session reads two of them: the resync skeleton (with receipts) yields exactly one notification, for the unread DM (attack R1-B3). |
| PN-S52 | `CatchUpRigTests.joinThenANightNotifiesTheMentionAfterTheJoinOnly` (HostRig: both join paths) | The agent shows an invite to #team; the second session accepts it; while the host sleeps 60 messages arrive, message 15 mentions the user; the wake response is limited with the join behind the gap: the mention is notified once, no pre-join event is a candidate, gap work ends at the join; the same with a join made by Fabric's own command (locally applied) followed by a limited sync (round 2: R2-NOTIFICATIONS-01). |
| PN-S53 | `DecryptionRigTests.overnightUndecryptableMessagesAreNotifiedAtTheWakeAndUpdatedSilently` (HostRig: keys withheld at the server) | nio withholds keys from Fabric's device (`m.unverified`) and sends 3 DMs while the host sleeps: at wake the DM is notified (placeholder or summary entry, no "unable to decrypt" text); the badge counts exactly what is shown; a key arriving later updates the placeholder in place (round 2: R2-NOTIFICATIONS-04). |
| PN-S54 | `LargeCatchUpNotificationSystemTests.ringInviteInTheLaterSegmentOfACatchUpRingsAtOnceOnlyWhenItsAgeIsKnown` (HostRig: 150 rooms, so the direct room lies in the second segment of the standard 100-room budget; ages reported and omitted) | Overnight 150 rooms changed (segment budget lowered to 50 rooms), a live `m.call.invite` and a DM mention placed in the last segment: the ring is added with its sound within 1 s of that segment's commit, the mention gets an individual slot by the response-wide ranking, at most one message sound (round 2: R2-INTEGRITY-07). |
| PN-S55 | `catchUpCutByAnOwnerChangeAfterAnySegmentStaysOneEpisode` (`CatchUpPolicyTests`, 40 seeds), beside PN-T6's single-owner property | A random catch-up episode (4 to 12 rooms, 2 to 4 segments, mentions, events too old, a live event, limited rooms with gap-fill pages) is cut after one of its segments by an owner change: the next owner, with fresh memory, takes over the store the first one left (a quit and a kill leave the same store between segments; a kill inside a segment's transaction is `LedgerCrashPointTests`' halt) and re-requests the response from the same `since`: one episode, at most 3 individual notifications per room and 20 overall, at most one catch-up sound and none when a live present sounded, every candidate decided once, the ranking equal to the whole response's, no episode row left once its gap work ended (round 2: R2-INTEGRITY-07; BB CR-W13-130). |
| PN-S56 | `backgroundDeliveryOffLeavesNoSyncingAgent` | Background delivery switched off with agent-posted notifications visible: the agent stops; the app's reconciler withdraws them when read elsewhere; a click on one opens the UI role (never a syncing agent); an agent started by hand while the preference is off stays `dormant` and owns nothing; switched on again, the dormant agent runs within one re-read (round 2: R2-NOTIFICATIONS-11). The bundle moved to another path, and a second copy opened: the app writes the stamp, re-registers, and the new agent owns and posts while the app is closed; the state is `running` only once that agent reports `running` (round 3: R3-NOTIFICATIONS-01). |
| PN-S57 | `notificationResponseIsHandledWhicheverRoleReceivesIt` | For click, reply, Mark as Read and Decline, delivered to the UI role, to the headless role with the UI running (warm relay: `activation_request`, a fresh instance that yields activation and exits, the UI navigates) and to the headless role with no UI (cold relay: a fresh UI-role instance starts with the destination): every command is in the inbox once, the destination is opened once, no headless instance is ever started by an activation. A click relayed while a Dock launch of the UI is starting opens its destination whichever process wins `app.lock`; a UI launched 40 s after a click opens on its last state (round 3: R3-NOTIFICATIONS-09). |
| PN-S58 | (replaced) | Round two's `appLaunchDuringAgentComputeWaitsForResponseNotRestart` is replaced by BB-A33 (part (a) `ByteLessYieldSystemTests/yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance`; part (b), the flowing response, `TakeoverTraceSystemTests/flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce`), listed here with PN's handover tests: an app launch makes the agent cancel a byte-less request at the yield (the app owns with no clock advance and issues its own request) and finish a response that is receiving bytes before it yields, with no `SIGTERM` while the agent shows liveness (1.3.2, 1.3.3; round 3: R3-PERFORMANCE-01, R3-PERFORMANCE-10). |
| PN-S59 | `agentDyingOnOneCatchUpStopsAfterThreeOwnershipsAndAnAppSyncsPastIt` (`CrashLoopSystemTests`, `HostRig`; the crash point is a `halt` at `sync.afterSegment(0)`) | Agent only; a crash point inside the apply of one large catch-up fires on every attempt: after the third ownership at that position the agent stays `observing(.blocked)`, posts one `catchUpKeepsFailing` notice, and the proxy counts exactly three `/sync` requests from that position; the app then launches and syncs past it (crash point disarmed), and the agent owns again after the next handover. Ten quick app launches and quits with no new events (same position) never accumulate a count, because each agent ownership ends by an orderly yield (round 3: R3-PERFORMANCE-08). |

Opt-in platform (`scripts/test.sh platform --opt-in`, scratch identifier `app.fabric.mac.platformtest`, unattended after the one-time Accessibility grant of `FabricTestDriver`, which also answers the scratch identifier's permission prompt; cleaned up, every changed setting restored: no check starts while a setting an earlier check changed cannot be restored, a check that leaves one changed fails, and so does the run, naming it; each check writes its facts as it observes them, so a failing check still leaves what it saw, and `<run>/platform-facts/summary.json` merges them with each check's pass, fail or skip):

| # | Test | Asserts |
|---|------|---------|
| PN-P1 | `registeredHeadlessRoleLaunchesRestartsAndUnregisters` | The plist of 1.2.1 starts the main executable with the agent argument (ppid 1, policy `.prohibited`); F-PN4; unregister stops it; the headless role's own `unregister()` (W0-9) and whether `NSRunningApplication(processIdentifier:)` resolves the headless role with its executable URL and policy (W0-12) are recorded. |
| PN-P2 | `rebuiltExecutableIsStartedOrRefusedAndReRegistrationRecovers` | After a rebuild and re-sign with the Apple Development identity, records whether launchd starts the new executable without re-registration (W0-7, F-PN3 under the stable identity); unregister-register always recovers. |
| PN-P3 | `activationReachesTheUIColdAndWarm` | F-PN5; `openFreshInstance` from the headless role starts a UI-role process with the activation argument, cold and with a UI running (the activator exits without a window) (automated part of W0-3). |
| PN-P4 | `headlessRoleReceivesProcessSignals` | F-PN6 for the headless role. |
| PN-P5 | `headlessRoleSharesPermissionAndKeychainAcrossRebuilds` | The headless role, launchd-spawned, reads `.authorized`, posts, and reads a login-keychain item the UI role created through LaunchServices, silently, before and after a rebuild and re-sign (F-PN12, F-PN13). This is the check EI 5.2 and PLAN cite as "PN-P5" (Keychain continuity for the headless role). |
| PN-P6 | `deliveredListIsSharedByBothRolesAndSurvivesRebuild` | A notification posted by either role is listed and removed by the other; after a rebuild the new build lists the previous build's notifications (W0-6). |
| PN-P7 | `AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp` and `AgentBundleGuiTests/headlessRoleOwnsNoWindowAndIsNoApplication`; the report `AgentBundleGuiReportTests/headlessRoleFootprintReport` | The bundled executable in the headless role, idle and after a 10,000-event catch-up: BB-A28's class and thread censuses find no app-only object or thread (`headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp`, BB CR-W13-94), and it owns no window, is no application LaunchServices knows and is confirmed as the headless role by the production probe (`headlessRoleOwnsNoWindowAndIsNoApplication`); these gate (`gui`). Its footprint (`footprint -j`, target under 25 MB idle and under 40 MB after the catch-up) and the dirty memory attributed to WebRTC and the UI frameworks (target under 3 MB; W0-11, 1.2.5) are figures of the report, which never fails on a number and fails only when the agent never mapped WebRTC (docs/TESTING.md rule 3; BB CR-W13-134, CR-W13-136). |

Former manual checklist, now automated in the same suite (wave 0, then each
release; results recorded as facts F-PN16 onward, the facts recorded by wave-0
checks W0-1 to W0-12, and in REQUIREMENTS). Each interface step is performed by
`FabricTestDriver` (ES 1.13.7) on real banners and real System Settings panes;
outcomes that choose a primary branch are recorded, not asserted (0.3). A
negative sighting is recorded only after a positive control: PN-M6 first
requires a banner for a post under normal settings, and PN-M7 requires the
banner it then watches disappear, so a driver that cannot see banners fails
instead of recording "suppressed". Notification identifiers carry a tag unique
to the run and every check starts by removing the bundle's delivered
notifications, so nothing an earlier run left can be found or clicked.

Exceptions to "every changed setting restored" (owner decision): a notification
permission, once decided, cannot be forgotten through any interface macOS
offers, so two decisions outlive every run. (1) The scratch identifier
`app.fabric.mac.platformtest`: the first run on a Mac finds its permission
undecided and the driver answers the UI role's prompt with Allow, because every
check that posts needs it; its Notifications entry stays, authorised, and later
runs find it so (a run that finds it denied switches "Allow notifications" on
through the journal, which restores it). (2) PN-M8 runs once per machine, on one
fixed scratch identifier of its own, `app.fabric.mac.platformtest.permission2`:
skipped by default, it runs only while its record `~/Library/Application
Support/Fabric Test Driver/platform-facts-PN-M8.json` is absent or names another
identifier, writes that record before its first permission request, and is
skipped from then on by every worktree and clone (`scripts/test.sh` merges the
record into every later summary). PN-M8 finally asks the driver to remove its
identifier's entry (`removeNotificationSettings` presses only a removal button
on that application's confirmed page, confirms it and verifies that the entry is
gone) and records whether macOS allowed it (it offers no way, F-PN20). So at
most two Notifications entries, one per scratch identifier, are added from now
on; a third, `app.fabric.mac.platformtest.permission` (decided `denied`), was
left on the first Mac by PN-M8's first version, which waited for the headless
role's request as if it had to complete and ended the agent while the request
was still pending (whether a prompt was on screen was not observed, F-PN20).
Deleting the record re-enables PN-M8, which then fails its `.notDetermined`
precondition unless the entry is gone.

The settings the driver changes belong to the Mac, so its journal, PN-M8's
record and the run lock live in `~/Library/Application Support/Fabric Test
Driver/`, never in a checkout's `build/`: a run from any worktree or clone
restores what a crashed run elsewhere left changed, and `scripts/test.sh` holds
the machine-wide run lock from before it assembles the driver until the driver
has quit, so a second platform run is refused instead of undoing the first
one's settings mid-check (a lock whose runner is gone is taken over; a platform
check started outside the lock's run does not start).

| # | Test | Asserts and records |
|---|------|---------------------|
| PN-M1 | `responsesWithBothRolesRunningReachARole` | With both roles running, a click, a Reply and "Mark as Read" on a notification posted by each role: some role receives every response, a reply is a text reply, the action carries its identifier; records which role received each, whether the UI role was frontmost afterwards and the most Dock tiles and switcher entries of the bundle while an activator ran (W0-1, W0-3 warm). |
| PN-M2 | `clickWithOnlyTheHeadlessRoleRunningStartsTheInterface` | With only the headless role running, a click starts a UI role in either routing; records whether the headless role received it (relay sequence 1) or macOS launched the UI itself, and whether the UI was frontmost (W0-2, W0-3 cold). |
| PN-M3 | `backgroundItemIsListedAndItsSwitchTurnsOffAndOnAgain`, `headlessRoleStaysInvisibleAndAFinderOpenReachesTheInterface` | "Allow in the Background" lists the job and its switch turns off and on again (name, icon, the status while off and the job's reaction recorded, W0-4); with only the headless role running the bundle has no Dock tile, switcher entry, window or menu bar, and a Finder-style open starts the UI role or reaches the headless role's reopen handler (W0-8). |
| PN-M4 | `replyIsRecordedInEitherRouting` | A typed reply is recorded as a text reply with the UI role running and with only the headless role running. |
| PN-M5 | (deferred) | The ring re-alerts every 25 s without stacking and closing the ring banner stops the re-alerts: built with the ring presenter (PLAN W8.1, W10.1), because the probe posts no ring. |
| PN-M6 | `focusAndQuietDeliveryAreRecordedForBothRoles` | A control post from each role under normal settings shows a banner; then with Do Not Disturb on (Control Center) and with quiet delivery (alert style None, no sound), posts from both roles succeed; whether a banner appeared and whether the delivered list holds them is recorded. A Focus other than Do Not Disturb that is active is the owner's: the driver reads it (`readFocus`) and never switches it, so the Do Not Disturb trials are left out and that is recorded, while the controls and quiet delivery still run. |
| PN-M7 | `deliveredListAfterTheBannerWithNotificationCenterOffIsRecorded` | With "Show in Notification Center" off, the banner must be seen and must go away; whether `deliveredNotifications()` still lists it is recorded (W0-10). |
| PN-M8 | `headlessRoleSharesTheGrantedNotificationPermission` | Once per machine (the exception above), on `app.fabric.mac.platformtest.permission2` while its permission was never decided: whether the headless role's request shows a prompt and how it and a post end are recorded (its answer waited for 20 s, none recorded as such, and a headless request without a prompt must never come back granted); the UI role's request is answered Allow by the driver and the headless role then reads `.authorized` (W0-5); whether the driver could remove the identifier's Notifications entry is recorded. |
| PN-M9 | `permissionLossAndRegainReachBothRolesAlike` | "Allow notifications" switched off and on again in System Settings is read alike by both roles (`denied`, then `.authorized`), and the headless role posts again once it is regained (PN-D11). |

The driver's own behaviour (signature that keeps its grant, the
`accessibilityNotGranted` answer, presence without the grant, the channel) is
checked by `TestDriverChecks` in the same target, which needs no grant and
talks to a private driver on its own channel, sending only commands that read,
because Swift Testing runs it in parallel with the serialized platform checks.

Optional Xcode layer (Xcode is installed; the core suites stay runnable with
`swift test`, and nothing below gates them):

- `scripts/test.sh profile` (dispatching to ES's `scripts/profile.sh`): `xcrun xctrace record` with the Leaks and
  Allocations templates around PN-S28b's bundled agent-role process (the shipped
  code path; PN-S28c's `FabricHost` has no real presenter) and the ledger and
  reconciler FabricBench scenarios; fails on any leak attributed to a Fabric
  image; Time Profiler traces with the `notify.*` signpost intervals are kept as
  artefacts for budget regressions.
- `scripts/test.sh gui-notify` (the `scripts/gui-automation.sh` runner of ES
  1.10.1, restricted to this check): an `xcodebuild`-driven XCUITest runner that
  repeats PN-M1 and PN-M2 against the production bundle once it exists, asserting
  the opened destination from the hosts' logs. The platform suite does not depend
  on it: `FabricTestDriver` already automates PN-M1 to PN-M8 on the scratch
  identifier.

### 4.3 Fault injection

| Fault | Injected by | Used in |
|-------|-------------|---------|
| Process kill at named points (`CrashPoint`, debug only): `afterCommitBeforePublish`, `afterSegment(k)`, `afterDecisionBeforeAdd`, `afterAddBeforeRecord`, `afterRemoveBeforePassEnd`, `midLastPass`, `afterGapWorkBeforeFill`, `ringExpiryBeforeCommit`, `afterActivationRequestBeforeLaunch`, `afterNotificationWipeBeforeDelete`, `everyCatchUpApply` (fires in every process instance until disarmed), and the center double's `center.afterAdd` (after the center recorded an add, before the presenter returns) | in process: a `halt` rule of a crash-world incarnation (`CrashWorld`, `CrashMatrix`; docs/TESTING.md rule 5), which also drops the dead incarnation's later calls to the center double, or, for PN-S4's matrix, whose center journal lies under the root, an `observe` rule that images the root at the point as the `halt` would clone it (CR-W13-65); `FabricHost` `crashAt` for the spawned hosts that remain | PN-S4, PN-S7, PN-S12a, PN-S35, PN-S41, PN-S55, PN-S57, PN-S59 |
| `SIGSTOP`, `SIGCONT`, `SIGTERM` from outside, and the account store's one real `SIGKILL` (lint L25 `store:accountStore`) | test, on `ProcessRig` hosts; a `HostRig` member is paused instead and `SIGTERM` runs its stop path | PN-S34, BB-A2 |
| Blackhole, resets, stalls, 500, HTML 429, malformed JSON, held responses (room keys, bootstrap chunks) released by the test, held first bytes on computed requests, stripped fields (`unsigned.age`, counts), rewritten counts, limited timelines, `M_UNKNOWN_POS`, skewed ages (`unsigned.age`, `origin_server_ts` and optionally the `Date` header shifted), `Date` shifts for homeserver-clock deadlines | `MemoryHomeserver`'s scripted answers and response shaping on its server clock in `HostRig`; against tuwunel the fault proxy's listener, on its virtual clock, whose profiles are `ServerFace` cases of the quirk-dependent tests only (docs/TESTING.md rule 7; BB CR-W13-96) | PN-S5 to PN-S8, PN-S14 to PN-S18, PN-S31, PN-S43, PN-S45, PN-S48, PN-S49, PN-S51 to PN-S55 |
| Sleep and wake, session lock, display sleep, system input idle, attention facts with explicit instants | `FabricHost` control lines driving the same code paths as `NSWorkspace`, `InputIdleSource` and ES; the real publisher is exercised in ES's UI suite | PN-S6, PN-S11, PN-S29, PN-S44, PN-S44b |
| Presenter permission states (with time spent in each), presenter rejection and hour-long presenter failure, user dismissal (also of rings and of summaries between passes), one shared delivered list per test root, the `codeIdentityBoundList` mode (a new build lists nothing of the previous one, W0-6 other outcome), response routing to the UI or the headless role | `RecordingPresenter` controls, `FabricHost --response-routing` | PN-S12, PN-S12a, PN-S13, PN-S18, PN-S19, PN-S57, PN-T13, PN-T19 |
| Application launches from `ActivationRelay` | `ApplicationLauncher` double that starts a UI-role `FabricHost` with the activation argument and records the configuration (`createsNewApplicationInstance`, `activates`) | PN-S57 |
| Secret store `unavailable`, `absent` | `EphemeralSecretStore` (EI) | PN-S38 |
| Different build IDs, disk build change | `FabricHost --build-id`, file edit | PN-S35, PN-S36 |
| Clock advances and jumps (local) | each member's `ManualTimeSource` (`RigTime`), a manual host's `advanceClock` | PN-S5, PN-S16, PN-S18, PN-S28c, PN-S34 |
| Byte flips in a closed `agent.sqlite` | store-damage helper of BB-A29 | PN-S42 |
| A WAL restart over pages no sync covered, a power cut at every durable instant | `PowerCutMatrix` (FabricTestStore, CR-W13-44) | `everyPowerCutLeavesACrashSafeFileOpeningWithAPrefixOfItsCommits` |
| Quarantine of one room's delta | injected ingest fault (backbone 2.7) | PN-S12a, PN-S46 |

### 4.4 `FabricHost` (test only, PN)

```
FabricHost --host-role=app|agent --root <dir> --build-id <hex> --presenter record
           --notification-center <file> --presenter-authorization authorized|denied|alertsOff|notDetermined
           --response-routing ui|headless --clock manual|system --clock-epoch <nanoseconds>
           --signals relay|platform --homeserver <url>
           --ignore-yields true|false --machine-slept <milliseconds>
```

`--clock manual` puts every clock of the host on one `ManualTimeSource`
(backbone 3.7, docs/TESTING.md 2): the coordinator's request deadlines, the
custodian, the idle source, the receipts, every commit context, the receipt
gate, the reconciler and the agent's stop bound move only when a control line
advances them, and the coordinator's real-time backstops are off, so a request
a server holds ends only when an advance reaches its deadline. The backoffs of
its sync engines, intent engines and loop supervisors take a jitter factor of 1
(`HostTime.syncJitter`, `SyncJitter.none`), the full delay of backbone 4.6, so a
retry after a failure goes out exactly when an advance reaches that delay and
never by chance inside a shorter step (CR-W13-144). An app host
takes `app.lock` before it reads any control line, so under `manual` it makes
one attempt and no retry: a second app host beside a running one is refused at
once with `failed`, where under `system` it retries for 5 s (PN-S33). Receipts are stamped with `MachineClock.manual` from
`--clock-epoch` (the machine clock's reading at the source's start, 0 unless
given) plus the continuous clock's offset, so the hosts of one test, which share
the epoch, compare receipts as processes of one machine do (CR-W13-37).
`--clock system` (the default) is the system clocks, which nothing moves: the
one real-time smoke test per role; it refuses `--clock-epoch`,
`--machine-slept`, `advanceClock`, `clock` and `settle`. Every task of the host
but the control reader and the `SIGTERM` wait is a tracked task, so the host's
quiescence covers the runtime, the reporter, the receipt gate, the standing and
the relay. The host is FabricHostKit's `HostMember` on the process's
`HostPlatform` (its own pid and instance, `HostSignals`, the process-table
holder probe, standard input and `SIGTERM` as its lifeline); an in-process rig
composes members on platforms of its own, each with its own pid and instance in
the holder records, stores and signals it writes, whose runs return instead of
exiting (backbone CR-W13-102). `--signals relay` writes each signal the host posts as an event
`{"event": "signal", "data": {"signal": code, "account": key}}` and takes the
other hosts' signals as `signal` lines, which the harness carries between the
hosts of a root, so a signal reaches a host when the test's timeline delivers it;
`--signals platform` (the default) is `DistributedNotificationCenter`, for the
one test of the real channel. `--health-thresholds` and `--timing` are gone: the
thresholds are constants that an advance reaches (CR-W13-87).

Control lines on stdin (JSON): `attention` (a full `AttentionFacts` value whose
instants are offsets from the host's clock; that clock also stamps the
coordinator's receipts, every commit context and the receipt gate's readings,
so `advanceClock` with `asleep` opens an observation window over 120 s without
a real outage, backbone 3.7, CR-W6-4; the answer numbers the publication,
`{"publication": n}`, which the gate's `gate` event names once it has judged
those facts, CR-W11-16), `idle` (system input idle in
seconds, or `growWithClock`), `advanceClock` (`milliseconds`, `asleep`: moves
the manual clocks, waking each due sleeper in deadline order, and answers once
the host is settled with the reading below; every event the advance caused is
written before the answer; with `untilOutside: true` it goes deadline by
deadline, settling after each wake, stops after the first wake that changed the
exchanges on the wire or wrote a `signal` event, finishes the millisecond it
stopped in, and adds `advanced`, the whole milliseconds it moved, to the
reading: how a timeline lets a host advance alone, ES 1.13.8), `clock` (the reading, moving nothing), `settle`
(answers once the host is settled after an outside stimulus; with
`untilExchanges: n`, once the coordinator also has exactly `n` exchanges on the
wire, read while the host stayed settled, so a response a real server delivered
before that read is consumed before any clock moves, and refused when the host
is settled with fewer), `signal` (a
relayed signal: `signal`, `account`), `census` (the host's `ResourceCensus`:
every count by measure, every meter's peak), `sleep`,
`wake`, `displaysAsleep`, `displaysAwake`, `lock`, `unlock`, `quit`,
`crashAt`, `setAuthorization`, `dismiss` (an identifier), `respond` (a typed
`NotificationResponse`, delivered to the host the routing flag names), `status`.
A host is settled when no tracked task is busy and every external wait it is
parked at is one only something outside the process ends
(`Activity.quiescent(waitingOnlyOn:)` with `HostQuiescence.outsideWaits`): a
request on the wire, the agent's standby on an `app.lock` an app holds, or a
lease acquisition waiting for another holder's `owner.lock`, so an agent host
settles while an app host runs. A local external wait (a Keychain lane, a child
process, a lease's SQLite work or first lock attempt) answers on its own and
would make the host busy after it had answered. An exchange's callers count busy
before it leaves the in-flight table, and `settle` reads the in-flight count only
while the host stays settled and answers with that count, so neither a plain
`settle` nor `untilExchanges` answers before a delivered response is used (BB
3.7, CR-W13-87). The reading of `advanceClock`,
`clock` and `settle` is `{"continuous", "suspending"}` in milliseconds,
`nextDeadline` (the awake advance, rounded up to a millisecond, that wakes the
first sleeper, or `null`) with `nextDeadlineClock`, `sleepers`, `running` (the
busy tracked tasks) and `exchangesInFlight`; every answer, refusals included,
states `exchangesInFlight`, which a timeline sums across hosts: `settle`'s is the
count it read while settled, any other the count as the answer was made.
Events carry
`at`, real milliseconds since the host started (a `Stopwatch` reading), for the
transcript only.
Each line runs in its own child task of a discarding task group, so a slow line
never holds back the next and an answered line leaves nothing behind in the
host: a plain task group keeps every ended child until it is awaited, about
2.9 KB of live heap a line, which PN-S28c's former soak read as time-driven
growth (BB CR-W13-14). The control loop counts each line in the host's census
from its read until its answer is about to be written, so the gate is an exact
count: held lines count once each and answered lines leave the census at its
baseline (`ControlLoopCensusTests`, FabricHostTests; BB CR-W13-70). The count
closes before the answer is written, never after, so a census read as the next
line once an answer arrived never counts the line answered: closing it after
the write let a loaded Mac's census see that line, one higher or lower than a
baseline (`AgentAccessConnectionCountTests`, 2026-11-15). The census alone
cannot see a kept child, whose handler has returned, so each line runs as a
tracked child of the caller's activity and `ControlLoopTests` (FabricHostTests)
reads the activity too: after 4,000 answered lines every handler ran as a
`host.controlLine` child, the census counts no line and the activity holds only
the loop, with no ended child retained (BB 3.7); a held line is the one live
line task. A plain task group fails it (its handlers run under the loop's
label), and so does a tracked non-discarding one (4,000 retained). The system
test that read the host's `heapInUse` is deleted (BB CR-W13-105).

Round-four additions (W11.6's requests of W10.3), each standing for a user action
or a platform failure the system suites drive; the lines marked *owner* write
the account's store and need the host to own the account, as the app does
while it runs:

| Line or option | Stands for |
|---|---|
| `provision` with `refreshToken`, `expiresInMilliseconds`, `issuedAt` | a login answer with a refresh token, `expires_in_ms` and its `Date` header; the credentials row schedules the proactive refresh at half the lifetime (EI 1.10); without `issuedAt` the issue instant is unknown and refresh is reactive only, as for an answer without `Date` |
| `provision` with `sharingPolicy` (a `SharingPolicy` name, or `default`) | the account's sharing-policy choice (EI 1.18), written in the creation transaction; without it a provisioned account chooses `crossSignedOrIdentityless`, because the system suites' nio peers never cross-sign (owner decision 15: a test whose peers do not cross-sign chooses the policy), and `default` leaves the account on the spec's default (`crossSignedOnly`) |
| `logout` (`account`) | the user's "Sign out" confirmation: the registry, opened as the app's writer in either role, moves the account to `loggingOut(.stoppingOwners)` through `RegistryJournalRunner.beginLogout`; every host's journal runs the steps (EI 1.11; PN-S41, C66) |
| `notificationSettings` (`account` and `deviceDelivery`, *owner*; or `backgroundDelivery`, app only) | "Notifications on this Mac" as the local `notify_prefs` row, never a push rule (1.12, PN-S27); background delivery as `DevicePreferences` in `registry.sqlite` (1.2.3, PN-S56) |
| `presenterFailure` (`adds`: `unavailable`, `refused`, `none`) | a notification center that fails every add until cleared (4.3 "hour-long presenter failure"; PN-S13); a failed add is the event `presenter` with `call: addFailed` |
| `identity` (`account`, `operation`, `password`; *owner*) | EI 1.28's `bootstrapCrossSigning`, `setupRecovery`, `resetIdentity`, `enableBackup`, `resetBackup` (restore first; after a `consentRequired` end the answer carries `serverOnlyKeys`, the server's key count the consent must name), started in one owner transaction with the sealed material as an import handler does, the identity upload's challenge answered with the password; `status` waits for the account's last operation, answering its challenges with `password` when one is given (a journal resumed after a kill before its identity upload asks again, as the sheet asks the user again after a restart; CR-W11-12). The recovery key a sheet shows is noted with its operation in the root's `host-recovery-keys.jsonl`, as the user writes it down, and is entered as the default key for the backup operations (EI 4.1 system tests) |
| `repair` (`account`, `room`) | "Repair room": DC's `sync.repairRoom` command in the inbox (DC 6.9; PN-S46) |
| `paginate` (`account`, `room`, `pages`, `visibleItems`; *owner*) | `pages` scrolls into the room's newest gap of main, each a `visibleGap` demand of the lease's one `PaginationController` (DC 7.4; PN-S46, PN-S47), which the lease keeps (`leaseScoped`, 1.3.5) so it goes with the lease |
| `prune` (`account`, `retainedDecisions`, `retainedCommits`; *owner*) | `notify.prune` (1.7.1) run until drained at lowered retention (PN-S12a) |
| `evict` (`account`, `budgetBytes`, optional `keptNewestEvents` (5,000), optional `everyRoom` (false); *owner*) | one run of DC 16's `compaction` job with the store budget lowered to `budgetBytes`, the newest `keptNewestEvents` events of a room kept and, with `everyRoom`, rooms opened recently evictable too, built by the runtime's `AccountCompaction` over the real participants; answers `chunks` and `rows` (PN-S47) |
| `storageSettings` (`account`, `budgetBytes`, `keepAllEncryptedHistory`) | the Storage pane's settings (DC 16): `sync.setStorageSettings` in the inbox, imported by the owner; the owner's own compaction trigger then decides when the job runs (its thresholds: `CompactionConstantsTests/fourGigabyteLimitStartsARunPastItAndAgainOnlyFivePercentPastWhereARunStopped`) |
| `signIn` (`homeserver`, `user`, `password`) | the user's password sign-in in the window: the production sign-in model of FabricUI's `SignInComposition` (discovery, `POST /login`, `AccountCreation` with the app's store step, its crash points and `CreationRecovery`), answered with the created account; it works while the runtime is held, as a sign-in started before the runtime (EI 1.9; CR-W12-30) |
| `keychain` (`state`: `locked`, `unlocked`, `awaitingUser`) | a login keychain that is locked, or whose access dialog waits for the user: in `awaitingUser` every read waits on its item's thread (event `keychain` with `waiting`) until the state changes, so a creation is held in its custody check right after its binding transaction (PLAN W12.5 build note a) |
| `sessions`, `signOutSessions` (`devices`, `password`), `answerOldSessions` (`answer`) (*owner*) | Settings › Accounts' sessions through the production `DeviceSessions` (ES 1.8.11, EI 1.12): the list with the old sessions of this Mac marked, a sign-out whose password stage is answered once (a password stage the server asks again after refusing the password is cancelled, so a wrong password ends the sign-out cancelled instead of resubmitting it), and the answer to the old-sessions offer (`edge.deviceManagement`'s `answerOldSessions`) |
| `reconciler` (`account`; *owner*) | nothing a user does: whether the owner's reconciler has nothing to do until a new trigger (`ReconcilerSettlement`): `settled` with `timedPassInMilliseconds`, the awake time to its timed pass (the safety pass or a waiting row's staleness), when its loop waits for a signal, no pass runs, no trigger arrived since the last pass read the signal and the change feed holds no ledger commit for it; `working` otherwise. A test that changes what the next pass would do (PN-S4's `midLastPass` gives the permission back so only the yield's last pass adds) waits for `settled` with the timed pass beyond its next clock jump, since the end of one pass does not show that a trigger landing during it scheduled no other (CR-W13-9) |
| `logCanary` (`text`) | nothing a user does: one `debug` entry with the text as `.private` data, the control canary of backbone 7.6's secrets audit (BB-A17), which the audit must find to show its run persisted debug entries and private data (BB CR-W13-3) |
| `--ignore-yields true\|false` | an owner whose loop never handles `yieldRequested`: the host drops those signals, and its owner never yields at its own boundaries either (the `app.lock` check at every commit and before every sync request, backbone 3.3's stand-in for a lost signal; `RuntimeEnvironment.boundaryYield` `never`, CR-W9-11), so only the requester's escalation ends its ownership however much the owner still commits (1.3.3; PN-S34) |
| `--machine-slept <milliseconds>` (`--clock manual`) | a machine that slept that long before this host started: its continuous clock starts that far ahead, as a night moves the continuous clock of every process, so a host launched after a simulated night sees a window from the receipt the previous owner stored (DC 6.3 step 4) that spans the night (CR-W13-4; PN-S43, PN-S55) |
| `footprint` | the host's own physical footprint (`phys_footprint` and its lifetime maximum from `proc_pid_rusage` on its own pid, read in the host's BB 1.6 island `OwnFootprintIsland.swift`; the kernel moves the lifetime maximum after the footprint it tracks, so one reading can show the current figure above it by a page or a few hundred KB, and the host answers as the maximum the largest of the kernel's mark and every footprint it has read (`FootprintHighWater`), never below `bytes` and never falling between two answers; the app's `AppFootprint` and the test harness's `ProcessFootprint` fold the same way, CR-W13-6), and `heapInUse`, the bytes in use in every malloc zone (`malloc_zone_statistics`, `OwnHeap` in the same island), which follows what the host still references where the footprint absorbs growth in the allocator's free space (CR-W13-14). Only report suites read it (`AgentSoakReportTests`, `LargeCatchUpReportTests`; lint L20), instead of inspecting the host from outside (CR-W11-13, CR-W11-15); gating checks read `census` (BB CR-W13-94) |
| `leases` (W11.1) | the runtime's lease census (`LeaseCensus`): every watched lease's generation, whether it ended, and the names of its owner components still allocated, held through weak references; PN-S28 checks after each handover that nothing of the previous lease is left (MP14). The same census logs a fault at each safety pass for a lease that ended before the previous pass and still has a live component, which is how the bundled agent's report run (`AgentSoakGuiReportTests`) sees it |

The agent host also models 1.2.4's standing with the background-delivery
preference only (a host has no bundle path, so no `notTheRegisteredCopy`, and
it runs without accounts so `provision` can sign one in): started while the
preference is off it is `dormant` (event `dormant`, nothing owned) until a
re-read on `agentStatusChanged` or `accountsChanged` finds it on; switched off
while its runtime runs, it quits, as the agent whose job the app unregisters
ends (F-PN4). Like the agent role on launchd's `SIGTERM` (1.2.4, backbone 3.3),
an agent host that receives `SIGTERM` or is switched off ends at most 5 s
of its continuous clock after it began to quit (on a manual clock, once an
advance reaches it), even when a lease has not ended by then (an account
standing by on `app.lock` waits in a lock call only the app's quit ends); its
`exited` event then carries `bounded: true`. The app host confirms a lock holder
before escalating with `HostHolderProbe`, the host's `RunningProcessProbe`: from
the process table, a running process of the host's own executable started with
`--host-role=agent` is the headless role, another role of it is a UI role, and
a stopped process is never confirmed, so `SIGTERM` is never sent while the
holder is stopped (PN-S34). Every host records its lock holder role as `host`,
so `OwnershipCoordinator`'s escalation leaves a `host` holder, like an `agent`
one, to the probe; no production process records `host` (CR-W10-9). The `identity` line runs only the operation it names; EI 1.12's
`crossSigningReady` item (the silent `bootstrapCrossSigning` of a fresh
account) is driven by the owner itself (CR-W9-9), so the EI system tests wait
until tuwunel lists the identity and this device signed and the `probe` line's
`deviceBootstrap` shows the item done before they run `setupRecovery`, and none
runs a `bootstrapCrossSigning` line on a fresh account. An app host is activated once its runtime
starts, as the UI role is at launch (`ProcessRuntime.activated()`: the
permission is read for the activation and asked for while `notDetermined`,
1.8.1; CR-W11-14).

Events on stdout: presenter calls with role and timestamp, ownership
transitions (`yielding` with its reason included: the account runtime hands
the state to the coordinator as soon as its run sees the teardown request, and
again as `fenced` when the writer turns out fenced, so it is published between
`owning` and the state after the release; CR-W10-9), observation window,
arrival class and episode per response, reconciler passes (`activity`: the
beginning and end of each reconciler pass and each sync batch, the host's
activity assertions of 1.2.4, so a test waits until a pass it caused has ended
instead of a fixed time; CR-W11-18), each answer of the app host's holder probe
(`holderProbe`: the pid and the answer, so a test waits for the escalation that
would have signalled instead of a fixed time; CR-W10-9), the app host's launch-time creation recovery (`creationRecovery`:
each `creating` row with `finished`, `undone`, `leftRunning`, `leftUnreadable`, `notCreating` or `failed`, EI 1.9;
CR-W12-30), each keychain read that waits for the user (`keychain` with `waiting`), activation requests and launches, health changes (starting
with the health the process's `HealthBoard` shows when the reporter starts,
`HealthBoard.follow()`, since the runtime runs beside the reporter and may report
first; CR-W9-10), receipts emitted, and each evaluation of the app host's receipt gate (`gate`: the number
of the publication whose facts it judged, read on the gate's main actor before
any suspension, and how many receipts and marker moves it decided, empty
evaluations included), so a test that shows the gate a state in which it must
send nothing waits for the gate's decision on that state instead of a fixed
time (CR-W11-16). It exits on stdin EOF (lifeline). Every host of one test root shares
the `--notification-center` file, which models the single bundle identifier.
Presenters append to it under an exclusive `flock` and read it without one (an
append writes one whole line and a reader folds only complete lines), so a
listing never waits for an add or makes one wait, as the system's notification
center serves both roles at once; when reads took the lock, the app's first
listing at launch parsed a large catch-up's whole journal under it and the
yielding agent's last adds waited behind it (BB-A22).
Role `agent` opens its stores with the agent's connection sizes and one
reader (DC 2.1, 1.15), and the harness starts a host in that role with the
launch-agent plist's `EnvironmentVariables` (the space-efficient allocator
mode, 1.2.1, F-PN33), so the agent's footprint reported on it
(`LargeCatchUpReportTests`, `AgentSoakReportTests`) is read with the agent's
SQLite caches (CR-W6-5) and allocator (CR-W11-20).
Role `app` runs the same `ProcessRuntime(role: .app)`, `OwnershipCoordinator`,
reconciler and gate as the real UI role, minus views; the real executable's
role dispatch, `applicationShouldTerminate`, `app.lock` activation and URL
handling are covered by PN-S33, PN-S40 and PN-P3 with the built `Fabric` binary started
with `--root` and `--no-agent-registration`.

---

## 5. Interfaces needed from other subsystems

### 5.1 From data-core (DC)

| Interface | Contract |
|-----------|----------|
| `LedgerReadModel` (DC 21.1, the only way the ledger reads DC rows) | Inside the transaction: `placedInMain`, the events first placed in a room's main sequence in this transaction with their order keys, as `PlacedEvent` (below), whatever the writer, islands spliced at the live end included (after a transaction that applies a sync batch or a skeleton event, every event of that batch is in main, DC 7.3; no `/messages` page is ever merged at the live end, and repair places no events, DC 6.9); own membership transitions with stripped-state labels, including transitions applied locally from intent outcomes; for each own `m.room.member` event with membership `join` placed in main, DC's classification `OwnJoinKind` (`transition`: the previous own membership was not `join`, known from `unsigned.prev_content` or the stored previous own member event; `profileChange`; `unclassified`); gaps placed in this transaction with their order keys, including the gap DC records at the live end when own membership enters `joined` with a limited timeline (also for a room whose main sequence is empty) and the `quarantined` gap of a quarantined delta (DC 6.9); gaps deleted by coalescing, as (surviving ID, deleted ID), the survivor always a gap that already existed and keeps its ID (DC 7.3); gaps that became `unavailable` in this transaction (1.7.7 rule 4); whether this transaction advances the sync position (1.7.5); redaction state per event; the sender label per event as `Knowledge<SenderLabel>` (DC 9.3); rooms seen for the first time and whether this transaction is a new store's skeleton. |
| Event age | Each stored event keeps `Knowledge<EventAge>` of `unsigned.age` at receipt, clamped as in backbone 3.7 (a duration, not an instant). |
| Read positions | DC's `ReadPosition.effective(room, scope)` (the own `m.read` and `m.read.private` receipts, the newest own event, the own join), the same function counts use; `m.fully_read` is not a term of it and is read separately (the withdrawal in `RoomReduction`, the timeline's read-marker line, DC `ReadMarkerLine`, CR-W14-37); the own-join term is the join transition event, never a later own profile change (which would cover post-join events); Fabric's own receipt applied locally at command import; a quarantined delta's own receipts, `m.fully_read` and room account data applied in the quarantine transaction, outside the rolled-back room savepoint, so the quarantine gap's fill never presents what was read elsewhere (DC 6.9, round 3: R3-INTEGRITY-03). |
| `PushContextSource` (backbone) | `PushEvaluationContext` with `Knowledge` values; `enqueueStateFetch(room:needs:)` in the transaction for undetermined evaluations. |
| Labels | Room label (summary name, member count), disambiguated sender label as `Knowledge<SenderLabel>` (`.unknown(.partialData)` while a `sync.resolveSenders` lookup is pending, DC 9.3; the lookup's state apply marks `membership` for the room), effective content of an event (latest valid edit), message type and `to` of in-room verification requests, ignored-user set, room join rule. |
| Notification gap fill | `createNotificationGapFill(room:gap:priority:)` in the transaction returns the `sync.notificationGapFill` intent ID (DC 7.4); the intent's payload holds the room only. Its pages commit with `CommitOrigin.pagination(trace, .notificationGapFill)`; a "gap closed" or "gap `unavailable`" mark in the page's transaction. Before each page the intent asks `GapFillWorkSource.assignment(for:)` (declared by DC in FabricSync, implemented by PN in FabricNotify over `notify_gap_work` by `intent_id`), which returns the gap and priority the row carrying its ID names now, or `.ended`; a page whose gap was merged while it was in flight is discarded as stale by DC's record step and the next page follows the row (1.7.7 rule 5). There is no page count in DC (round 3: R3-INTEGRITY-04). The quarantine gap's fill starts from the response's `next_batch` and is bounded by the request's `since` (DC 6.9, round 3: R3-INTEGRITY-01). |
| Evidence | `CommitOrigin.syncBatch(_, SyncBatchKind, BatchSegment, position: SyncPositionDigest)` with the response's `ObservationWindow`, measured by the `SyncEngine` (backbone 2.3), the request's `SyncPositionDigest` (episode key and crash-loop key, 1.7.5, 1.10.2; for a skeleton the digest of the continuity epoch it starts) and `BatchSegment.final`, which is the transaction that advances the position (the same fact `LedgerReadModel` reports); `set_presence` by role. |
| Responses | `CommandOrigin.notificationResponse(identifier)` kept on intents; the `outgoing` mark when such an intent parks or fails. |
| Interned identifiers | Room and event nids never reused or renumbered within a store; nid-to-ID resolution through readers (for `ActivationURL`). |
| Counts | `UnreadCounts` built on `Notability.classify` with the formulas of 1.11.1. |
| Commands | send (with `m.thread` relation), mark read (`ReadEvidence`, receipt type, thread), join, reject invite, `m.marked_unread` clear, push-rule shared-document edits from `NotificationSettingsEditor`, pusher removal. |

```swift
/// One event first placed in a room's main sequence in the current transaction (contract;
/// DC implements, PN reads).
package struct PlacedEvent: Sendable, Equatable {
    /// Interned event nid.
    package let event: EventNid
    /// Room-local order key; compared with the room's notification horizon.
    package let order: OrderKey
    /// Thread assignment (spec rules, 3 hops).
    package let thread: ThreadSelection
    /// Sender.
    package let sender: UserId
    /// Envelope type (`m.room.encrypted` for encrypted events).
    package let envelopeType: EventType
    /// `unsigned.age` at receipt, clamped (backbone 3.7).
    package let age: Knowledge<EventAge>
    /// Relation, when present (`m.replace` target drives updates).
    package let relation: Knowledge<EventRelation>
    /// For an own membership event with membership `join`: DC's classification (1.7.3).
    package let ownJoin: OwnJoinKind?
    /// Which writer placed it (diagnostic only; never decides eligibility).
    package let placement: PlacementSource
}

/// What an own `m.room.member` join event placed in main is (contract; DC classifies).
package enum OwnJoinKind: Sendable, Equatable {
    /// The transition into `join` (the previous own membership was not `join`).
    case transition
    /// A profile change while joined.
    case profileChange
    /// DC cannot tell (no `prev_content`, previous own member event not stored).
    case unclassified
}
```

### 5.2 From e2ee-and-identity (EI)

| Interface | Contract |
|-----------|----------|
| Decrypted payload reader | Inside the transaction: clear event of a decrypted event, or an undecryptable state; `decryption` marks in the key's transaction (backbone 2.3). |
| Sealing key in the agent | `SealingKeyProvider` reads without user interaction, typed `Unavailability`; on `sealingAccessRequested(account)` the agent performs one read with interaction allowed while the user is present; the agent holds only `SealingKeyMaintainer` (EI 1.6). Under the Apple Development identity both roles are one code identity, so the headless role reads the item the UI role created without a prompt, also after rebuilds (F-PN12, F-PN13; platform test PN-P5). |
| Verification flows | A `trust` mark at `.user(own)` when a flow enters or leaves `requested`, and a reader of open requested flows (requester device or user, flow ID, the request's `methods` and `RequestSupport`, request timestamp, receipt, and `expiresAt`, the prompt deadline: the earlier of the timestamp plus 10 minutes and the receipt plus 2 minutes, as a `ServerInstant` on the homeserver clock, CR-W7-25) for the `verificationRequest` alert (EI 1.24); EI commits the flow's `done(.timedOut)` when `expiresAt` passes, so "Verify" never opens a dead flow, while PN withdraws the alert at the same deadline on its own (1.7.3). |
| Custody and identity (EI 5.1; what PN provides in return is EI 5.2 P1) | `StoreCustody.check` before acquisition and `IdentityGate.onAcquire(bootSession:in:)` in the first fenced transaction (1.3.2); `CustodyMirror` (`ensure(atLeast:)`), lease-scoped: the coordinator constructs it with the owner components and tears it down only after its in-flight Keychain watermark write finished, before the writer closes (1.3.2, EI 1.7); `WipeLeaseProvider`, declared by EI and implemented by PN's coordinator as `acquireForWipe(account)` for the logout journal's `wipingLocal` step (1.3.2, EI 1.11). |
| Session and integrity state | Typed `sessionEnded` and store-integrity results per account, mapped by the runtime to `DeliveryProblem`. |
| Logout journal | One order (round 3: R3-NOTIFICATIONS-10): at `stoppingOwners` every process tears the account's runtime down (`YieldReason.loggingOut`: no last reconciler pass, `/sync` cancelled); `wipingLocal` obtains the lease through `acquireForWipe` (1.3.2) and, holding it, calls PN's `NotificationWipe.removeDelivered(account:)`, which removes every delivered notification with the account's prefix and touches no store, before it deletes the directory; whichever role runs the step, nothing else needs to converge (1.8.5; EI 1.11, EI P3). The journal reaches `NotificationWipe` only through EI's `NotificationWiping` protocol (declared in FabricAccount, EI 5.1); FabricRuntime supplies the conformance as an adapter over `NotificationWipe`, so the wave-5 logout journal (PLAN W5.3) never depends on FabricNotify. |

### 5.3 From edge-and-surface (ES)

| Interface | Contract |
|-----------|----------|
| `CallStateReader` | Per (room, call ID) inside the transaction: invite nid, sender, `party_id`, normalised version, lifetime, `invitee`, media kind, answers, select_answer, rejects, hangups (own devices and others), and whether the account has an active call. |
| `AttentionFacts` publisher | Main-actor publication of raw facts with instants (backbone 2.3, ES 1.8.12) through the `Mutex` source the writer and the `ReceiptGateDriver` read; no conclusions published. `session` is `inactive` while the session is locked or switched away or every display sleeps (PN's `SystemEvents`, 1.3.6). `lastInput` from Fabric's windows may still be published, but consumers refresh it from the system-wide `InputIdleSource` (1.3.6), so the focus and receipt predicates never depend on input inside Fabric's windows. |
| App role | `FabricAppRole` (level 10, ES) provides `AppRole.run()` and the app role's composition root, which PN's `Fabric` executable calls from the role dispatch of 1.2.5 (`LaunchRole.select`, backbone 1.4.1, G8, lint L15); the `Fabric` executable depends only on `FabricAppRole` and `FabricAgentRole`. |
| Activation | `application(_:open:)` hands `x-fabric-open` URLs to `ActivationURL`; the launch argument `--activation <seq>` names an `activation_request` row; destinations queued until the store and window are ready; at window-ready, on `activationRequested` and at each activation the UI navigates to the newest request newer than its in-memory consumed position (1.8.7 step 4); the UI role sets activation policy `.accessory` before `finishLaunching` and `.regular` only once it holds `app.lock` (1.13); the second-instance path is the activator of 1.8.7 (still `.accessory`: yield activation to the running UI, exit without a window), replacing "forward its URL". |
| Bundle assembly | PN's `scripts/bundle.sh` (the only script that signs, backbone 1.4; it sources ES's `scripts/bundle-app.sh` for the app-side steps) builds one executable and no agent bundle, signs with the Apple Development identity named in `Identity.plist` (1.2.2), and `bundle-app.sh` checks linkage of the one executable. If the figures platform test PN-P7 reports exceed their targets (its gate is BB-A28's class and thread censuses), `FabricCallMedia` and WebRTC move into a plug-in bundle in `Contents/PlugIns/` loaded with `Bundle.load()` only by the UI role (1.2.5). |
| Dock badge | ES 1.8.10 renders `DockBadge.value(_:)` (1.11.2) and states no formula of its own. |
| UI | Banners for `EffectiveNotificationState` and `DeliveryProblem` (including `notificationsNotAuthorized` with a button that opens Fabric's page in System Settings), `catchingUp` progress, the quit sheet, notification settings, the "waiting for helper" state, Login Items button. |
| Localisation | Tables for `NotificationText`, `HealthText` and category placeholders in the one bundle. |
| Connectivity | The coordinator's connectivity gate consumes the path status from PN's `SystemEvents` (one `NWPathMonitor` per process). |
| VoIP commands | Answer (UI role), reject (any process through the inbox), call start for Call Back. |
| Capabilities | v1.4 receipt support from `/versions` for the gate. |

### 5.4 Sequencing needed from the plan

The wave 0 platform checks of 0.3 run in wave 0, unattended, in the opt-in
platform suite on the scratch identifier (PN-P1 to PN-P6, the W0-11 measurement
on the skeleton executable, with PN-P7 itself after the agent role exists, and
PN-M1 to PN-M9 except the deferred PN-M5, driven by `FabricTestDriver`), before the
ledger's presentation rules and the reconciler are built, and their results are
recorded as facts F-PN16 onward (the facts recorded by wave-0 checks W0-1 to W0-12) and in REQUIREMENTS. No package depends on an
answer: each branch is specified here and tested under both outcomes; the
results only set the primary branch (0.3).

---

## 6. Backbone issues and changes requested

Each request below was decided in the integration revision or in round 2;
the decision and where it lives:

| # | Request | Decision |
|---|---------|----------|
| PN-B2 | `pagination(TraceID, PaginationPurpose)` | Accepted with different purposes (backbone 2.3). Eligibility no longer depends on the purpose; it supplies focus context (`visibleGap`) and gap-fill bookkeeping. |
| PN-B3 | New `ProcessSignal` cases | Accepted (backbone 2.5), append-only; revised by PN-B19. |
| PN-B4 | `LaneKey.ringing(AccountKey)` | Accepted (backbone 4.3); the ring lane is now the reconciler's ring-first ordering (1.8.3), and the lane key is no longer needed by PN. |
| PN-B6 | Release marker and per-event age rule | Rejected: a release marker can go stale (attacks R1-IC-03, R1-B4). Replaced by measured observation windows and clamped ages (backbone 2.3, 3.7; 1.3.4). |
| PN-B7 | Eligibility reads authorisation explicitly; F17 amended | Accepted (backbone 0.3 F17; 3.6); the permission is now one value for both roles (PN-B16, PN-B18). |
| PN-B8 | Handover table additions | Accepted without the marker step (backbone 3.3); revised by PN-B18. |
| PN-B9 | Per-role `set_presence` | Accepted (backbone 2.6). |
| PN-B10 | Ledger journal semantics in the audit | Accepted (backbone 2.3). |
| PN-B11 | `ReadEvidence` in FabricCore with an allowlist | Accepted (backbone 1.1, lint L12). |
| PN-B12 | Signposts | Accepted (backbone 7.5). |
| PN-B14 | Channel roots | Accepted (backbone 1.4, 3.1). |
| PN-B15 | `StoreIntegrityProblem` in FabricStore | Accepted (backbone 10.2 interfaces; EI produces it). |
| PN-B17 | One executable, two roles: the agent role is a library at level 9 (depends on FabricRuntime and FabricPlatform), the `Fabric` executable depends on it; G3 applies to that library's closure; G4 to the `Fabric` executable; lint L15 (`main.swift` holds only the role dispatch); 1.4 layout without `Contents/Library/LoginItems`, launchd plist with `BundleProgram = Contents/MacOS/Fabric` and an agent-role argument; the signing rule becomes the Apple Development identity of REQUIREMENTS with the designated-requirement check of 1.2.2; FabricPlatform may import CoreGraphics for the input-idle call | Accepted. Round two's claim that PN used the backbone's names was wrong (the two edits had crossed, R3-NOTIFICATIONS-02, R3-INTEGRITY-05); round three made backbone 1.4.1 the only specification of role dispatch (`LaunchRole` in FabricCore, `LaunchRole.agentArgument`, the plist template `Packaging/agent.plist.template`, the `main.swift` template, `FabricAgentRole` at level 9, `FabricAppRole` at 10, the strict parser that refuses every other role-like argument, test BB-A32; `FabricHost` uses `--host-role`), and PN cites it without restating the spelling. CoreGraphics for FabricPlatform's input-idle call is accepted too (backbone 1.1). |
| PN-B18 | The poster of an account is its owner (3.6 rewritten): no `poster.sqlite`, no `poster.lock` (3.1, 2.4, 3.8), presented rows in the account store's `notify` module, no transfer at quit and no `poster.lock` released at a crash (3.3); 2.5's example of a cursor-keeping consumer ("the poster") removed; the escalation of 3.3 identifies the headless role by holder record and activation policy `.prohibited`, not by a bundle; the `poster.sqlite` row of 2.4, the `poster store` of 5.2's `recreate` list and of 1.1's FabricNotify row, the `poster.sqlite` part of BB-A29 and the per-account `poster.sqlite` in 3.8's list of non-fenced databases removed (`agent.sqlite` stays `crashSafe` with `recreate`, its recovery in 1.10.2) | Accepted (backbone 2.4, 2.5, 3.1, 3.3, 3.6, 3.8, 5.2, BB-A29). |
| PN-B19 | `ProcessSignal`: remove `posterHandoffRequested`, `posterCommitted`, `agentAuthorizationRequested` and `agentReplacementRequested` (never implemented; nothing sends them in this design); keep `sealingAccessRequested` (5.2); add `activationRequested` (the headless role wrote an `activation_request`, 1.8.7) | Accepted (backbone 2.5: all four cases removed before implementation, `activationRequested` added, `sealingAccessRequested` kept). |
| PN-B20 | `AttentionFacts`: `lastInput` is refreshed by every consumer from a system-wide `InputIdleSource` (declared in FabricCore, implemented in FabricPlatform) before it evaluates; `isFocused` uses 5 minutes and `isSeen` 120 s; `SessionAttention.inactive` also covers sleeping displays | Accepted (backbone 1.1, 2.3). |
| PN-B21 | 2.2 batch-wide limits: the ledger's `notify_episode` is keyed by the digest of the request's `since` (so a re-request after a yield continues it) and lives until its response is applied and its gap work is done, not "removed in the final segment"; catch-up candidates stay pending until the final segment; `CommitOrigin.syncBatch` carries the `since` digest and a final-segment flag | Accepted (backbone 2.2, 2.3: `notify_episode` keyed by `SyncPositionDigest`, `BatchSegment.final` as the final-segment flag; DC's `LedgerReadModel` reports the same position-advancing fact, 5.1). |
| PN-B22 | 6.4: in the headless role every run-loop callback (timers, signals, distributed notifications, safety passes, presenter calls, reconciler passes) runs inside an `autoreleasepool`, not only batches | Accepted (backbone 6.4). |
| PN-B23 | 9.1: remove the "in different processes / 650 ms" delivery row (the owner always posts); add the accelerated idle-soak row (PN-S28b) and the headless-role footprint row (PN-P7) | Accepted (backbone 9.1); since run 17 both are report figures beside gating counts (BB CR-W13-73, CR-W13-99). |
| PN-B24 | Strict role parsing (a malformed role argument never selects the app role) | Accepted (backbone 1.4.1, BB-A32; round 3). |
| PN-B25 | `SyncPositionDigest` for a request without `since` keyed by the continuity epoch | Accepted (backbone 2.2, 2.3: the digest of "skeleton" with the 8-byte `continuity_epoch` the skeleton starts; round 3: R3-NOTIFICATIONS-07, R3-INTEGRITY-07). |
| PN-B26 | 9.1: the conditional app-launch-to-`owning` row, the access-token refresh in the agent idle-wakeup row, and the idle-footprint bound of 1 MB per hour measured on the bundled agent role | Accepted (backbone 9.1; round 3: R3-PERFORMANCE-02, R3-PERFORMANCE-05). |
| PN-B27 | 6.4: the headless role's autorelease-pool list names "`LedgerDeadlines` firings (ring re-alert decisions included)" instead of "ring re-alerts": there is no `RingAlerter`; re-alerts are ledger decisions the reconciler adds (1.8.3, 1.9) | Accepted (backbone 6.4, 3.6; round 3: R3-NOTIFICATIONS-05). |

## Summary of residual risks (accepted, visible)

| Risk | Where it is visible |
|------|---------------------|
| During a handover window (p95 under 1 s) the agent may post for the room the app is showing; the receipt gate withdraws it within a second of attention. | none needed |
| After a handover or a long sleep, a fresh event from a federated server whose clock runs more than 120 s slow is classified catch-up: it is still notified once, individually within the per-room budget of 3, or in the room summary. | none needed |
| A room first seen in a skeleton after a continuity loss notifies only its newest event; events between a join on another device and that event (during the continuity loss) are history. | none needed |
| A gap whose events are all younger than 7 days but longer than 50 pages (5,000 events) is not fully evaluated by the gap fill; later events placed by scrolling still notify once by age. | "More messages" in the room summary; `atLeast` counts |
| Only under the `codeIdentityBoundList` branch (if wave 0 finds that a rebuilt app does not list the previous build's notifications): after an update the previous build's copies stay visible as orphans, beside silent re-presentations that keep withdrawals working. | `notice` log; release note |
| While no process can own an account (agent not running or unable to read the sealing key) and the app is closed, nothing is delivered or withdrawn for it; a notification permission revoked while the app is closed cannot be announced by any process. | quit sheet where foreseeable; banner at next launch |
| Which process receives a notification click varies between runs while both roles run (F-PN16), and macOS activates whichever receives it (F-PN18): both routings are built and tested, the headless role is no application (so macOS no longer activates it, and it hands nothing over), and if no activation path brings the UI to the front (another application the user is working in may keep it), the UI navigates and bounces in the Dock instead. | platform checks PN-M1, PN-M2 (`FabricTestDriver`), re-run on each macOS update |
| A user who touches nothing anywhere in the session for more than 120 s sends no receipts until the next input (then every visible row is receipted); after 5 minutes the open room's messages produce banners again. | none needed |
| dyld maps WebRTC and the UI frameworks into the headless role; PN-P7 gates on the class and thread censuses and reports the cost (footprint and dirty memory), with a plug-in fallback if the reported figures exceed their targets. | platform test PN-P7 and its report `AgentBundleGuiReportTests/headlessRoleFootprintReport` |
| A signing certificate whose leaf common name changes (another Apple ID) changes the designated requirement: the permission must be granted again and Keychain items ask once (EI). | permission prompt; EI's custody states |
| A room whose repair has stopped re-announces new activity at most hourly after each dismissal of its alert. | the `quarantinedActivity` alert; the room's degraded state in the app |
| An owner change in the middle of a ring pauses re-alerts until the new owner's first committed segment (its `LedgerDeadlines` resumes from `notify_ring`, 1.9). | none needed |
| Messages decided while posting is not allowed (prompt unanswered, permission denied or alerts off) and not shown within 120 s are never shown later; a burst after a presenter stall or an owner change is added quietly, without sound or banner (1.8.1, 1.8.3). | health banner and notice; counts and badge show the messages |
| An agent that dies three times in a row on one catch-up stops syncing that account until the app syncs past the position or an update arrives (1.10.2). | `catchUpKeepsFailing` health notice and banner |
| A notification click relayed more than 30 s before a UI process reads it opens the UI on its last state (1.8.7). | the UI still comes forward |

---

## Superseded facts

These rows described the earlier nested-bundle, ad-hoc-signed probe layout or a
design that was replaced. They keep their numbers so references resolve, and
no live table relies on them as evidence; the last column names what replaced
each one.

| Id | What it recorded | Replaced by |
|----|------------------|-------------|
| F-PN1 | `SMAppService.agent` registration from the run executable of the ad-hoc, CLT-built `PNProbe.app` with its nested `PNAgent.app`. | F-PN12 (the main executable as `BundleProgram`), re-checked in wave 0 by PN-P1 (W0-9). |
| F-PN2 | `UNUserNotificationCenter.add(_:)` while `.notDetermined` on the nested layout: it returned without error once and failed with code 1 in another run. | The rule of 1.8.1 (post only under `.authorized` or `.provisional`) and wave-0 check W0-5 (PN-M8). |
| F-PN3 | launchd refused to spawn the registered agent after an in-place ad-hoc re-sign while `SMAppService.status` read `.enabled`. | F-PN13 (designated requirement without a per-build hash) and wave-0 check W0-7 (PN-P2); PN-D2 re-registers per build either way. |
| F-PN4 | `KeepAlive` restarts within 1 s after `SIGKILL` and 2 s after a clean exit; `unregister()` sends `SIGTERM`; measured on the nested probe. | PN-P1 re-measures launchd's behaviour on the one-bundle layout (W0-9, W0-12). |
| F-PN5 | `NSWorkspace.open` delivers a URL of a scheme the target does not declare to `application(_:open:)`, cold and warm, on a probe target. | PN-P3 and wave-0 check W0-3 on the real bundle (`ActivationURL`, 1.8.7). |
| F-PN6 | A launchd-spawned `LSUIElement` accessory process receives `DistributedNotificationCenter` notifications. | PN-P4 for the headless role of the one executable (activation policy `.prohibited`, no `LSUIElement`; W0-8). |
| F-PN7 | The re-signed agent listed none of the notifications its previous ad-hoc build had added. | F-PN13 and wave-0 check W0-6 (PN-P6); 1.8.5 names both branches. |
| F-PN11 | A nested helper bundle with its own bundle identifier can never obtain notification permission. | PN-D1 (one bundle, one identifier) with F-PN12 and F-PN13. |
| PN-B1 | `Liveness.baseline` requested from the backbone. | `SyncBatchKind.skeleton(.initialLogin)` establishes horizons (backbone 2.3; 1.7.3). |
| PN-B5 | Per-account poster store and lock, with the app and the agent as readers. | PN-B18 and PN-D5: the owner's reconciler over the `notify_presented` rows of the account store; `agent.sqlite` stays. |
| PN-B13 | Bundle layout of the two-bundle design. | PN-B17 (one bundle, one executable, `Contents/MacOS/Fabric`). |
| PN-B16 | Backbone F19 (two bundles under one code-signing identifier) and the nested-layout probe facts. | Backbone F23 and F24 with F-PN12 to F-PN15; F19 is withdrawn. |
