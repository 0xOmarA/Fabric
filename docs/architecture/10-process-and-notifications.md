# Fabric architecture 10: process and notifications

Status: subsystem design, builds on `00-backbone.md` (binding). Owner: **PN**
(process-and-notifications). PN owns the targets `FabricPush`, `FabricNotify`,
`FabricRuntime`, `FabricPlatform`, `FabricAgent`, `FabricHost` and
`scripts/bundle.sh` (backbone 1.1, 10.1). Where this document needs the
backbone to change, it says so in section 6; everything else stays inside the
backbone's contracts.

Inputs: `docs/REQUIREMENTS.md`; `docs/research/FAILURE-MODES.md` (Laws 1 to 24,
C1 to C106); the domain reports `notifications-missed-delayed-wrong` (N1 to
N20), `unread-counts-badges-receipts` (U1 to U13),
`e2ee-multi-process-and-store-integrity` (MP1 to MP14, numbered as in that
report), `voip-calls` (V1 to V11), `desktop-native-integration-ui-ux`
(DESKTOP-01 to DESKTOP-12); the Matrix v1.19 source in `.tools/matrix-spec`;
the v1 archive (facts and critic gaps only); experiments run for this document
in `.tools/experiments/pn/`.

Contents

0. Decisions and verified facts
1. Design
2. Failure-mode defenses
3. Spec coverage
4. Test strategy
5. Interfaces needed from other subsystems
6. Backbone issues and changes requested

---

## 0. Decisions and verified facts

### 0.1 The decisions in one table

| # | Decision | Why (section) |
|---|----------|---------------|
| P1 | The agent is a nested, UI-less `NSApplication` bundle registered with `SMAppService.agent`, `RunAtLoad` and `KeepAlive = true`; it is always running while registered, also while the app runs. | Verified to register, launch and restart under CLT and ad-hoc signing (F-PN1, F-PN4). An always-running agent removes every "start the background process in time" race (1.2). |
| P2 | Registration is verified by liveness, never by `SMAppService.status`. The app re-registers (`unregister()` then `register()`) whenever the bundle's build ID or path differs from the last registration. | After a re-sign, launchd refuses to spawn the agent while `status` still says `.enabled` (F-PN3) (1.2.3). |
| P3 | Sync and crypto ownership follow the backbone (kernel `flock` plus fencing generation). No record of how an owner left is kept: each response's events are classified live or catch-up from evidence the receiving process measures itself (its observation window and the events' clamped ages). | A persisted "handover" claim can go stale and disable flood limits (attacks IC-03, B4); measured evidence cannot (1.3.4). |
| P4 | Notifications are a projection (`NotificationLedger`) committed in the same transaction that places their events, with a decision journal (candidates) and an append-only operation outbox. An event becomes a candidate exactly once: when it is first placed in its room's order after the room's notification horizon, whichever writer places it (sync, gap fill, bootstrap chunk, repair, pagination, island merge). | Laws 4, 5 and 7; C1. First placement cannot race: a slot is unique per event (DC 7.3), so no writer can "consume" an event's notification (attacks IC-01, B1) (1.7). |
| P5 | The poster role is per account (`accounts/<AccountKey>/poster.sqlite` plus `poster.lock`): the agent posts whenever it is eligible for that account, otherwise the running app. | Eligibility depends on per-account sealing-key access (EI) and on the agent bundle's own notification authorisation (1.8.1). |
| P6 | Each bundle reconciles its own delivered notifications (bundle-tagged identifiers) against the poster stores, reading the OS's delivered list before the store; rows a bundle no longer shows are recorded as dismissed and never re-presented. Withdrawals across bundles converge without messaging. | macOS lets a bundle remove only its own notifications (N4); the read order and the dismissed state close attacks IC-04, IC-05, B9 (1.8.4, 1.8.5). |
| P7 | Push rules are evaluated locally by one pure evaluator with three-valued conditions; missing context is fetched, never defaulted to "no match". | C4, N11 (1.6). |
| P8 | One function decides what counts toward unread; DC's unread projection and PN's ledger both call it. Counts are never taken from the server. | U4, C42 (1.11). |
| P9 | Read receipts can only be built from typed evidence: `seen` (produced only by the attention gate in the app) or `userAction` (produced only by a notification action or an explicit UI command). The agent has no attention source. Attention is published as raw facts with instants and judged against the clock when used, with timers for the dwell and idle thresholds. | C5; attack B2 (1.11.3). |
| P10 | Ringing is decided by the ledger after the room's whole delta is applied and decrypted; a live invite rings for its lifetime from receipt less a plausibility-bounded age; ring deadlines are persisted on the homeserver's clock; rings live in their own posting lane. | C106, V1 to V3; tuwunel's age carries federation skew (backbone F21, attacks IC-08, B5) (1.9). |
| P11 | "Notifications paused" is a typed `DeliveryHealth` per account and per agent, shown as a banner while the app runs and as one health notification while it is closed; quitting the app while background delivery is unavailable shows the reason first. | C2, Law 15 (1.10). |
| P12 | No XPC. Data moves only through stores; processes wake each other with the backbone's payload-free signals; the agent opens the app on a destination with `NSWorkspace.open(_:withApplicationAt:)`. | Durable data path only (C1); verified URL delivery (F-PN5) (1.5). |

### 0.2 Platform requirements

| Reference | Requirement |
|---|---|
| F-PN1 | The registration path of P1 works without Xcode or a paid identity. |
| F-PN2 | Posting while `.notDetermined` is unreliable both ways: eligibility requires `.authorized` or `.provisional` read explicitly from `notificationSettings()` (1.8.1); read-back verification proves only that the OS accepted the request. |
| F-PN3 | P2: build-stamped re-registration plus liveness verification. With ad-hoc signing every update needs it. |
| F-PN4 | The backbone's escalation (3.3) gets a fresh agent; unregistering stops an old agent deterministically (1.4). |
| F-PN5 | Notification activation uses a private `x-fabric-open:` URL aimed at the containing `Fabric.app`; no scheme registration and no other handler can intercept it (1.8.7). The app must queue a destination that arrives before it is ready. |
| F-PN6 | Signals reach the agent (both sides still use `deliverImmediately`); liveness checks need no `launchctl` (1.2.3). |
| F-PN7 | Delivered notifications are bound to the code identity, not only the bundle ID. Before an agent is replaced, it removes its own notifications and the new agent re-posts the live ones (1.8.5). |
| F-PN8 | Ringing uses UserNotifications (1.9). |
| F-PN9 | Handover latency budgets assume the clamp; system tests set `client_sync_timeout_min = 0`. The agent syncs with `set_presence=offline` (1.3.6). |
| F-PN10 | Fabric's evaluator treats `related_event_match` as unknown (spec: never matches) and lower-cases with Swift `lowercased()` (locale-independent, same mapping as ruma). Differential tests account for the extra rules (4.1). |

## 1. Design

### 1.1 Components and targets

| Target (L) | Component | Isolation | Responsibility |
|-----------|-----------|-----------|----------------|
| FabricPush (3) | `PushRuleset`, `PushEvaluator`, `Notability`, generated `SpecDefaultRules` | pure values | Decode rules per rule; evaluate an event against rules and context with three-valued conditions; classify unread effect. Used by DC (counts) and PN (ledger). |
| FabricNotify (6) | `NotificationLedger` (projection, stage `crossRoom`) | inside the writer transaction | Candidates, decisions, catch-up policy, withdrawals, rings, gap work, operation outbox. |
| FabricNotify | `NotificationContentBuilder` | pure | Typed notification text from summaries, effective content and privacy level. |
| FabricNotify | `PostNotificationKind`, `WithdrawNotificationKind`, `PosterImporter` | intent kinds over the poster store | Exactly-once presentation with commit-before-act. |
| FabricNotify | `NotificationPresenter` (protocol), `PresentationRequest`, `DeliveryHealth` | values, protocol | Boundary to UserNotifications; health model. |
| FabricRuntime (7) | `ProcessRuntime`, `AccountRuntime` (backbone), `OwnershipCoordinator` | actors | Roles, acquisition, yield, escalation. |
| FabricRuntime | `DecryptionGraceTimer`, `ContextGraceTimer`, `RingSupervisor` | lease-scoped actors | In-memory timers whose expiry is committed as job transactions; die with the lease. (Observation windows are measured by DC's `SyncEngine`, backbone 2.3.) |
| FabricRuntime | `PosterCoordinator` (per account), `DeliveredReconciler` (per process), `HealthNoticer` (agent) | actors | Poster lock, transfers, reconciliation, health notices. |
| FabricRuntime | `AgentRegistrar` (app), `DeliveryWatchdog`, `StartupMachine` | actors | Registration state machine, liveness expectations, startup phases. |
| FabricRuntime | `ReceiptGate` and its `ReceiptGateDriver` (one-shot dwell and idle timers), over backbone `AttentionFacts` (and `ReadEvidence`, declared in FabricCore) | values, pure, plus a main-actor driver | When the app may mark events read (C5). |
| FabricRuntime | `ActivationURL` | value codec | `x-fabric-open:` destinations shared by the agent and the app. |
| FabricPlatform (8) | `UserNotificationPresenter`, `ServiceManagementRegistration`, `WorkspaceSystemEvents`, `DistributedProcessSignals`, `RunningProcessProbe`, `ActivationOpener`, `OSLogExporter`, `BundleBuildReader` | actors, adapters | The only code touching UserNotifications, ServiceManagement, `NSWorkspace`, `NSRunningApplication`, `DistributedNotificationCenter`, `OSLogStore`. |
| FabricAgent (10) | `main.swift`, `AgentDelegate` | main run loop | Accessory `NSApplication`, signal handling, `ProcessRuntime(role: .agent)`. |
| FabricHost (10, test) | headless runtime in role `.app` or `.agent` | JSON lines | System tests (4.2). |
| `scripts/bundle.sh` | bundle assembly | script | Layout, plists, build ID, sound, signing (1.2.1, 1.2.2). |

### 1.2 Bundle, registration and the agent process

#### 1.2.1 Layout

```
build/Fabric.app/Contents/
  Info.plist                                     CFBundleIdentifier = <id>; FabricBuildID = <32 hex>
  MacOS/Fabric
  Frameworks/WebRTC.framework                    app only (ES)
  Resources/AppIcon.icns
  Resources/Sounds/fabric-ring.caf               25 s ring clip (app as fallback poster)
  Library/LaunchAgents/<id>.agent.plist
  Library/LoginItems/FabricAgent.app/Contents/
    Info.plist                                   CFBundleIdentifier = <id>.agent; CFBundleDisplayName = Fabric;
                                                 LSUIElement = true; FabricBuildID = <same 32 hex>
    MacOS/FabricAgent
    Resources/AppIcon.icns                       shown in the agent's notifications and in System Settings
    Resources/Sounds/fabric-ring.caf
```

`<id>` is `BuildIdentity.bundleIdentifier` (`app.fabric.mac` for the release
channel, `app.fabric.mac.dev` for the development channel). The channel also
selects the data root (`Fabric` or `Fabric Dev` under Application Support), so
two channels never share stores, keychain items or notifications; two copies of
the same channel share one root and are serialised by `app.lock` (C12).

Launch agent plist (rendered by `bundle.sh` from `Identity.plist`):

| Key | Value | Reason |
|-----|-------|--------|
| `Label` | `<id>.agent` | One job per channel. |
| `BundleProgram` | `Contents/Library/LoginItems/FabricAgent.app/Contents/MacOS/FabricAgent` | Relative to the app bundle (F-PN1). |
| `AssociatedBundleIdentifiers` | `[<id>]` | System Settings shows the item under Fabric. |
| `RunAtLoad` | `true` | Starts at login and at registration. |
| `KeepAlive` | `true` | Restarted after any exit, including `SIGTERM` escalation (F-PN4). |
| `ProcessType` | `Standard` | `Background` throttles I/O, which would slow full-fsync commits and miss the delivery budget (1.15). |
| `LimitLoadToSessionType` | `Aqua` | UserNotifications needs a GUI login session. |

#### 1.2.2 Build identity and signing

- `bundle.sh` generates 16 random bytes per assembly and writes them as
  `FabricBuildID` into both `Info.plist` files before signing. The value
  changes exactly when the code identity can change, so it is the
  registration stamp. It is read at runtime by `BundleBuildReader`
  (`Bundle.main.object(forInfoDictionaryKey:)` for the running build;
  `PropertyListDecoder` over `Contents/Info.plist` read from disk for update
  detection, 1.4).
- Signing follows the backbone's single rule (1.4): WebRTC framework, agent
  bundle, app bundle, all with the stable self-signed identity from
  `.tools/signing/` and one code-signing identifier for app and agent. The
  agent's unattended sealing-key read depends on it (EI K9). Because
  `FabricBuildID` still changes per assembly, the registration stamp still
  detects a new build, and re-registration (F-PN3) runs after every update.
  Notification identifiers carry a bundle tag (1.7.10), so the shared
  designated requirement can never make one bundle act on the other's
  notifications (backbone F19).

#### 1.2.3 Registration state machine (app only)

```swift
/// Whether background delivery should exist at all (stored in `registry.sqlite` table
/// `device_preference`, powerSafe, never in `ui.sqlite`, so a damaged UI database can never turn
/// background syncing back on against the user's choice, attack IC-15; default `.on`).
package enum BackgroundDeliveryPreference: Int, Sendable, Equatable {
    /// Register the agent after the first initialised account.
    case on = 1
    /// The user turned background delivery off; keep the agent unregistered.
    case off = 2
}

/// The app's view of the agent registration (FabricRuntime; published, logged at notice).
package enum RegistrationState: Sendable, Equatable {
    /// No initialised account exists or the preference is off; the agent is unregistered.
    case notWanted(NotWantedReason)
    /// `register()` or the unregister-register pair is in progress.
    case registering
    /// Registered; waiting up to 10 s of awake time for a live agent of this build.
    case verifying(attempt: RegistrationAttempt)
    /// A live agent of this build runs from this bundle.
    case running(AgentInstance)
    /// The user must enable the item in System Settings (`.requiresApproval`).
    case needsApproval
    /// Registered but no live agent of this build after two attempts.
    case notRunning(RegistrationFailure)
}

/// Why registration is not wanted.
package enum NotWantedReason: Sendable, Equatable {
    /// No account store is initialised.
    case noAccounts
    /// `BackgroundDeliveryPreference.off`.
    case userTurnedOff
}

/// Which verification attempt is running.
package enum RegistrationAttempt: Int, Sendable, Equatable {
    /// After the first `register()` or re-registration.
    case first = 1
    /// After one more unregister-register pair.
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
ownership acquisition (1.13), and again when the preference or the account set
changes:

| Step | Action |
|------|--------|
| 1 | No initialised account, or preference `.off`: if `status` is `.enabled` or `.requiresApproval`, `unregister()`; state `notWanted`. |
| 2 | Read the stamp `agent_registration(build_id, app_path)` from `registry.sqlite` (`device_preference` module, PN-owned) and `status`. |
| 3 | `.notRegistered` or `.notFound`: `register()`. |
| 4 | `.enabled` and (stamp build ≠ own build or stamp path ≠ own bundle path): run the agent replacement of 1.8.5 (bounded 5 s; skipped when `RunningProcessProbe` finds no agent process), then `unregister()` and `register()`. |
| 5 | `.requiresApproval`: state `needsApproval`; the banner offers `SMAppService.openSystemSettingsLoginItems()`. Re-checked on activation. |
| 6 | Verify: within 10 s of awake time (`SuspendingClock`), `agent.sqlite` shows `build_id == own` and `RunningProcessProbe` confirms the pid runs from `Contents/Library/LoginItems/FabricAgent.app` of this bundle (F-PN6). On failure: one more unregister-register pair (`attempt: .second`), then `notRunning(.noLiveAgent)`. |
| 7 | On success, write the stamp (build, path) and set `running`. |

`status` is consulted only to choose between register, re-register and
approval; it never proves that delivery works (F-PN3). No automated test
registers a real item (backbone 1.5); the opt-in `scripts/test.sh platform`
suite repeats the F-PN1 to F-PN4 experiments on a scratch identifier.

#### 1.2.4 The agent process

```swift
/// Phases of the agent process (FabricAgent; logged at notice).
package enum AgentPhase: Sendable, Equatable {
    /// Process started; taking `agent.lock`.
    case launching
    /// Another agent instance holds `agent.lock` (LaunchServices started this one for a
    /// notification response): handle responses only, then exit after 10 s without one.
    case responderOnly
    /// Singleton: agent.sqlite open, status written, accounts loaded.
    case running
    /// `SIGTERM` received: stopping owner and poster components, then exit.
    case stopping
}
```

- `main.swift` creates `NSApplication.shared` with activation policy
  `.accessory`, installs `AgentDelegate` (also the
  `UNUserNotificationCenterDelegate`), and runs the run loop. Distributed
  notification observers use `.deliverImmediately`.
- Singleton: `flock(agent.lock, LOCK_EX | LOCK_NB)` at launch. Failure means a
  second instance; it enters `responderOnly`: it handles notification responses
  (1.8.7 needs no lock and no store writes except the command inbox) and exits.
- `SIGTERM`: a `DispatchSource` signal source on a dedicated queue moves to
  `stopping`: owner engines stop at the next commit boundary, writers close
  (releasing `owner.lock` and `poster.lock`), and the process calls `_exit(0)`
  after at most 5 s (backbone 3.3). A stopped (`SIGSTOP`) agent handles the
  signal only when continued, so no timeout ever takes ownership from a live
  holder (C11).
- App Nap: the agent holds no activity assertion while idle. Each sync batch and
  each poster chunk runs between
  `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
  reason:)` and `endActivity(_:)`, inside an `autoreleasepool` (backbone 6.4), so
  commits and posts are not throttled and idle wakeups stay at the long poll.
- The agent never creates stores, never logs in and never creates registry
  rows. It performs exactly these registry transitions (EI 1.8): the logout
  journal steps after `stoppingOwners` (`savingServerLogout`, `wipingLocal`,
  `serverLogout`, run by `RegistryJournalRunner`), and `active →
  retired(reason)` when its own custody check or token refresh produces a
  definitive verdict. It writes the Keychain in exactly three ways, all through
  EI's `SealingKeyMaintainer` capability: the custody epoch after a boot-session
  bump (EI 1.7), the pending-logout item, and deletion of the sealing-key item
  inside `wipingLocal`; it has no API that creates a sealing key (creation is
  `SealingKeyCreator`, constructible only by `LoginFlows` in the app, EI 1.6).
  It loads accounts whose `store_meta.lifecycle` is `initialized` (backbone 2.6)
  and reacts to `accountsChanged`.

### 1.3 Ownership choreography

#### 1.3.1 Files and locks (additions to backbone 3.1)

| Path | Class | Writer | Readers | Guard |
|------|-------|--------|---------|-------|
| `agent.sqlite` | single-writer | the agent singleton (holder of `agent.lock`) | app | `agent.lock` |
| `accounts/<AccountKey>/poster.sqlite` | fenced single-writer (core, work and `poster` modules) | holder of that account's `poster.lock` | app, agent (reconciliation, pruning) | its own `ownership.generation` |
| `accounts/<AccountKey>/poster.lock` | role lock | | | `flock` |
| `agent.lock` | role lock (agent singleton) | | | `flock` |

`poster.sqlite` and `poster.lock` move from the root into each account
directory (section 6, B5). Logout's journal deletes them with the account
directory after the notification wipe step (5.2).

#### 1.3.2 Per-account ownership in one process

The backbone's `OwnershipState` (3.3) is driven by this transition table. Every
transition is logged at `notice` with role, generation and reason.

| From | Event | To | Action |
|------|-------|----|--------|
| `observing(.lowerPriority)` (agent) | `flock(app.lock, LOCK_SH)` returns | `acquiring` | Blocking acquire of `owner.lock` on the account's lock thread. |
| `acquiring` | lease granted | `owning(g)` | Re-check `flock(app.lock, LOCK_SH \| LOCK_NB)` (agent only; on failure release and return to observing), run migrations, run EI's `IdentityGate.onAcquire` in the first fenced transaction (it bumps the custody epoch only when the boot session changed, EI 1.7), build owner components (1.3.5). |
| `acquiring` | `OwnershipFailure.schemaTooNew` | `observing(.blocked)` | `DeliveryProblem.storageUnavailable(.readOnly)`; no retry until the build changes. |
| `acquiring` | `OwnershipFailure.storeNotInitialized` | `observing(.blocked)` | Wait for `accountsChanged`. |
| `observing(.waitingForYield)` (app) | lock free | `acquiring` | |
| `owning(g)` | `yieldRequested` (agent) or app `applicationShouldTerminate` | `yielding(r)` | Cancel the long poll (an idle long poll acknowledges nothing), finish the segment in flight and wait at most 5 s for an in-flight token refresh to commit (EI 1.10), tear down owner components, close the writer. Nothing about the release is recorded. |
| `owning(g)` | segment boundary and `flock(app.lock, LOCK_SH \| LOCK_NB)` fails (agent) | `yielding(.requested)` | Covers a lost `yieldRequested` (backbone 3.3). |
| `owning(g)` | `StoreFailure.fenced` | `observing(.blocked(...))` then `acquiring` | `fault` log with both generations, teardown (the writer is revoked). |
| `yielding(r)` | writer closed | `observing(.lowerPriority)` (agent) or process exit (app) | Post `ownershipReleased(account)`. |

#### 1.3.3 Handover sequences

| Event | Sequence | Budget |
|-------|----------|--------|
| App launches, agent owns | `app.lock`; registration reconcile (1.2.3, never blocks the first frame); per account `LOCK_NB` fails, post `yieldRequested`, wait on the lock thread; the agent yields (1.3.2); the app acquires and issues its first `/sync` from the stored position; that response's window is `unobserved`, so its events are classified by clamped age (1.3.4): a handover of seconds yields live events. | p95 300 ms from launch to `owning` (agent responsive). |
| Agent does not yield within 10 s awake | Backbone 3.3 escalation: holder record, `NSRunningApplication` confirms the pid is this bundle's agent, `SIGTERM`; launchd restarts it (F-PN4); the new instance sees `app.lock` and observes. The app shows "Waiting for Fabric's background helper" meanwhile and keeps accepting commands. | |
| App quits | `applicationShouldTerminate`: if background delivery is unavailable, the quit sheet of 1.10.4 first; then per account: the dismissal sweep and poster transfer to the agent if eligible (1.8.5), yield; then exit. | p95 1 s until the agent's first segment commits. |
| App crashes or is killed | Kernel releases `app.lock`, `owner.lock`, `poster.lock`; the agent acquires within 1 s and classifies its first response by clamped age (1.3.4). | p95 1 s. |
| Agent crashes | launchd restarts it (throttle 10 s); while the app runs nothing changes; otherwise the new agent acquires and classifies by clamped age. | |
| Machine sleeps | `willSleep`: the owner cancels the long poll (acknowledges nothing, backbone 2.6); grace timers pause with `SuspendingClock`; ring deadlines keep running on `ContinuousClock` (a lifetime is real time). | |
| Machine wakes | `didWake`: the coordinator bumps the network epoch (cancels idle requests, never ones receiving bytes, ES 1.3.7), retry attempts reset, sync at once. The first response's window spans the sleep (`ContinuousClock`), so it exceeds 120 s and its events are classified by clamped age (1.3.4). | First segment within 2 s of a satisfied path. |
| Network lost and back | No ownership change. The coordinator's connectivity gate holds requests; on a satisfied path the long poll restarts at once. A short outage keeps the window under 120 s, so its events are live; after a long one (a flight with the lid open) the window exceeds 120 s and events older than 120 s get catch-up limits (attack P14), still each notified once. | |
| Logout of one account | EI journal: PN's notification wipe step (5.2) runs before the local wipe; owner and poster components of that account stop; `accountsChanged`. | |
| macOS logout or shutdown | launchd sends `SIGTERM`; the agent yields. | |

#### 1.3.4 Arrival classification

Every notification candidate is classified `live` (one individual
notification) or `catchUp` (the limits of 1.7.5). The requirement allows flood
limits only for events that waited while nothing observed the account. Wall
clocks cannot decide this (Law 14), a persisted record of how the previous
owner left can go stale (attacks IC-03, B4), and tuwunel's `unsigned.age` is
measured against the sending server's clock (backbone F21). So the classifier
uses only evidence the receiving process measures itself:

- the response's `ObservationWindow` (backbone 2.3), measured by DC's
  `SyncEngine` on `ContinuousClock`: `continuous(span)` when `since` came from a
  response this engine instance received (`span` = time between the two
  receipts, sleep included), `unobserved` otherwise (first response after an
  acquisition, a restart, or a continuity loss);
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
    /// Placed by a pagination page, gap fill, bootstrap chunk, island merge or repair: age only.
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
| Handover app ↔ agent | `unobserved` first response; events seconds old are live; a federated event whose server clock runs slow may be classified catch-up, so it is still notified once, individually within the per-room budget of 3 |
| App crash, agent takes over within 1 s | as handover |
| Sleep of 30 s / overnight | window under / over 120 s: live / overnight events catch-up, fresh events live |
| Awake network outage of 90 s / 3 hours | live / events older than 120 s catch-up (attack P14) |
| Nobody owned the account overnight (agent unavailable, could not read the key, crash-looping) and the app acquires in the morning | `unobserved`: overnight events catch-up, by age (attacks IC-03, B4) |
| Gap filled hours later by notification gap fill or by the user scrolling | `fetched(age)`: old events catch-up or too old (1.7.5) |

The first response of a new store (`SkeletonKind.initialLogin`) establishes
each room's notification horizon (1.7.3) and nothing in it notifies or rings;
it needs no class.

#### 1.3.5 Lease-scoped components and cache invalidation

Built after acquisition from the `FencedWriter`, destroyed before the writer
closes; none can outlive its generation (backbone 3.5):

| Component | State it holds | Rebuilt from |
|-----------|----------------|--------------|
| `DecryptionGraceTimer` | `SuspendingClock` arrival instant per pending candidate | nothing: candidates without an instant (from a previous owner) take the conservative path of 1.7.6 |
| `ContextGraceTimer` | deadline per candidate awaiting context | `notify_candidate` rows in `awaitingContext` (deadline restarts) |
| `RingSupervisor` | ring deadlines | `notify_ring` rows in `ringing`: each row stores its end as a `ServerInstant` (homeserver clock, backbone 3.7), compared with the `Date` header of the new owner's first response (1.9) |
| `SyncEngine`, `IntentEngine`, `TokenRefresher`, crypto services | backbone 3.4 | the store |

Non-owner processes keep only reader caches keyed by `StoreVersion`
(backbone 3.5). PN keeps no cache of push rules, push context, receipts or
candidates: the ledger reads them inside its transaction.

#### 1.3.6 Sleep, wake, network and session events

```swift
/// Operating-system events the runtime reacts to (declared in FabricRuntime, implemented by
/// `WorkspaceSystemEvents` in FabricPlatform over NSWorkspace notifications and one NWPathMonitor).
package protocol SystemEvents: Sendable {
    /// Sleep, wake, session and path changes in arrival order.
    func events() -> AsyncStream<SystemEvent>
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
```

- `didWake` and `path(.satisfied)` after `unsatisfied` reach the coordinator's
  network-epoch logic (ES 1.3.7: debounced, cancels only idle requests) and the
  sync engine restarts its long poll at once; attempts reset at most once per
  60 s (backbone 4.6). Neither event is recorded: the next response's
  observation window carries the elapsed time (1.3.4).
- `sessionInactive`: the published `AttentionFacts.session` becomes `inactive`,
  so nothing is focused (1.7.9) and receipts stop (1.11.3); delivery continues
  (macOS shows them on return).
- The agent's `/sync` requests carry `set_presence=offline`; the app's carry
  `online`, or `unavailable` after 5 minutes without input (F-PN9). An
  always-running agent therefore never makes the user look online.

### 1.4 Version skew and schema migration

App and agent always ship in one bundle with one build ID; skew exists only
while an old process outlives an update.

| Scenario | Behaviour | Why it is safe |
|----------|-----------|----------------|
| Update installed while the app is closed and the old agent runs | The old agent keeps running its loaded code and keeps delivering. Its 5-minute safety pass (and a `DispatchSource` vnode watch on its own `Info.plist`) reads `FabricBuildID` from disk; when it differs from the running build it records `DeliveryProblem.agentOutdated` and the health notice "Fabric was updated. Open Fabric once to keep notifications working when it is closed." | If the old agent exits, launchd cannot start the new code until the app re-registers (F-PN3); the notice is posted while delivery still works, so the user learns of it before silence. |
| New app launches while the old agent owns accounts | Registration reconcile first (1.2.3 step 4): agent replacement (1.8.5; the old agent has yielded because `app.lock` is held), `unregister()` (it exits, F-PN4), `register()`, verify. Only then the app acquires and migrates. | No old process holds a lease when migrations run. |
| Unregister fails | The app still yields the old agent, acquires and migrates; the old agent's next acquisition fails `schemaTooNew` or `min_reader_build` (backbone 3.2 step 3) and it observes; `notRunning` banner. | The fence and the schema check stop an old writer whatever the registration does. |
| Old reader (poster or reconciler of an old build) and a migrated store | Readers check `schema_module.min_reader_build` whenever `data_version` changes; a module they cannot read stops that consumer (`DeliveryProblem.agentOutdated`). The `notify` module raises `min_reader_build` whenever the operation payload format changes. | An old poster never misreads new operations. |
| Downgrade (older app opens a newer store) | `schemaTooNew`: read-only, banner, `DeliveryProblem.storageUnavailable(.readOnly)`; the re-registered older agent observes with the same problem; nothing is written or deleted (backbone 5.4). | |
| The new agent acquires before the new app (app crashed right after re-registration) | The agent is the same build, so it runs schema steps under its lease (backbone 3.8); data transforms are deferred jobs with `DrainPolicy.appOnly` and wait for the app. | |
| Two copies of one channel at different paths | `app.lock` lets one run; at launch it re-registers when the stamp path is not its own (1.2.3 step 4). | One agent, from the bundle the user last opened. |
| Old agent and the new app share the non-fenced databases (`inbox.sqlite`, `registry.sqlite`, `agent.sqlite`, the other bundle's `poster.sqlite`) | Backbone 3.8: those databases evolve additively and carry `min_writer_build`; the old agent decodes unknown registry stages as `AccountStage.unknown` (that account: `agentOutdated`), and if the inbox refuses its write (`writerOutdated`) it keeps a notification response in its own `agent.sqlite` `pending_response` table and posts "Fabric was updated: open Fabric to send your reply"; the new app imports pending responses into the inbox at launch. | An old process never fails an insert, never misreads a new code, and never loses a reply (attack IC-09). |

### 1.5 Communication between the app and the agent

| Need | Mechanism | Durable part |
|------|-----------|--------------|
| Data of any kind | The stores (account store, inbox, poster stores, `agent.sqlite`, `registry.sqlite`, `ui.sqlite`) | everything |
| Wakeups | Backbone `ProcessSignals` over `DistributedNotificationCenter`, payload-free, `deliverImmediately` (F13, F-PN6) plus PN's additions (section 6, B3) | none needed: the 5-minute safety pass, activation and wake re-read every store |
| Ownership requests | `yieldRequested`, `flock`, escalation `SIGTERM` (backbone 3.3) | none needed: the next owner measures its own evidence (1.3.4) |
| Agent status for the app | `agent.sqlite` rows (1.10.2), `agentStatusChanged` | yes |
| User actions from notifications | `CommandSubmitter` into the account's inbox (backbone 4.2) from whichever process received the response | yes |
| Opening the app on a destination | `NSWorkspace.open([x-fabric-open URL], withApplicationAt: <Fabric.app>)` (F-PN5) | the destination is resolved from the store by the app |
| Requests needing the user present (authorisation prompt, keychain approval, log export) | Signal plus a request row (`ui.sqlite` for log export) | yes |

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
P4):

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
`.m.rule.encrypted_room_one_to_one`), the same decision the ledger uses for its
placeholder (1.7.6); counts therefore include it in `notifications` with the
`undecryptable` uncertainty, so a DM showing a placeholder notification is also
badged (attack B13), and both recompute when it decrypts.
State events other than the tombstone, membership and every relation-only event
never count, so a room whose newest events are hidden never stays unread
(U4); marking read targets the newest event of the room whatever its type.

### 1.7 The notification ledger (FabricNotify)

The ledger is the backbone projection `NotificationLedger` (stage `crossRoom`,
inputs timeline, decryption, receipts, redactions, pushRules, membership,
callState, summary, unreadCounts, trust, outgoing; output notificationLedger).
It runs inside the same transaction as the sync segment, pagination page,
decryption chunk or job that changed its inputs, after every earlier stage. It
never awaits, never calls the network and never posts: it writes decisions and
an operation outbox that the poster consumes. What should be visible is
therefore a function of committed state, recomputed after every commit, and
wakeups only make the poster read sooner (C1, N1).

#### 1.7.1 Schema (account store, module `notify`)

Integer codes map to the Swift enums named in the comments; an unknown code
reads as `StoreFailure.corruptRow` (backbone 5.2). `NULL` appears only where a
`CHECK` ties it to an enum case.

```sql
CREATE TABLE notify_state (
  id               INTEGER PRIMARY KEY CHECK (id = 1),
  next_op_seq      INTEGER NOT NULL
) STRICT;

CREATE TABLE notify_prefs (
  id                  INTEGER PRIMARY KEY CHECK (id = 1),
  device_delivery     INTEGER NOT NULL,  -- DeviceDelivery: 1 on, 2 off ("Notifications on this Mac")
  privacy             INTEGER NOT NULL,  -- NotificationPrivacy: 1 full, 2 senderOnly, 3 hidden
  receipt_visibility  INTEGER NOT NULL   -- ReceiptVisibility: 1 public (m.read), 2 private (m.read.private)
) STRICT;

CREATE TABLE notify_horizon (            -- one row per room the ledger has seen (1.7.3)
  room_nid     INTEGER PRIMARY KEY,
  horizon_key  BLOB    NOT NULL,         -- DC OrderKey in the room's main sequence; events placed after it are eligible
  cause        INTEGER NOT NULL,         -- HorizonCause: 1 initialLogin, 2 firstSeenAfterContinuityLoss, 3 joined, 4 eviction
  set_commit   INTEGER NOT NULL
) STRICT;

CREATE TABLE notify_candidate (
  room_nid         INTEGER NOT NULL,
  subject_nid      INTEGER NOT NULL,   -- event nid; for invites, the nid of the own invite member event
  source           INTEGER NOT NULL,   -- CandidateSource: 1 timeline, 2 invite
  placement        INTEGER NOT NULL,   -- PlacementSource: 1 stream, 2 notificationGapFill, 3 pagination, 4 bootstrap,
                                       --   5 islandMerge, 6 repair (diagnostic; never decides eligibility)
  thread_kind      INTEGER NOT NULL,   -- 1 main, 2 thread
  thread_root_nid  INTEGER,
  stream_order     INTEGER NOT NULL,   -- DC room-local order key at placement
  arrival_commit   INTEGER NOT NULL,
  arrival          INTEGER NOT NULL,   -- ArrivalClass: 1 live, 2 catchUp (1.3.4)
  age_known        INTEGER NOT NULL,   -- 1 known, 2 notReportedByServer
  age_ms           INTEGER,            -- clamped EventAge at receipt (backbone 3.7)
  state            INTEGER NOT NULL,   -- CandidateState (1.7.2)
  presentation     INTEGER,            -- Presentation: 1 individual, 2 placeholder, 3 summarised, 4 ring
  reason           INTEGER,            -- SuppressionReason or WithdrawalReason code
  CHECK ((thread_kind = 2) = (thread_root_nid IS NOT NULL)),
  CHECK ((age_known = 1) = (age_ms IS NOT NULL)),
  CHECK ((state IN (3, 4, 5)) = (presentation IS NOT NULL)),
  CHECK ((state IN (6, 7)) = (reason IS NOT NULL)),
  PRIMARY KEY (room_nid, subject_nid)
) STRICT, WITHOUT ROWID;

CREATE INDEX notify_candidate_open
  ON notify_candidate (room_nid, thread_kind, thread_root_nid, stream_order)
  WHERE state IN (1, 2, 3, 4, 5);

CREATE TABLE notify_alert (              -- notifications that are not room events (1.7.3)
  alert_key   BLOB    PRIMARY KEY,       -- AlertKey encoding: verification flow ID, intent ID, or room nid
  kind        INTEGER NOT NULL,          -- AlertKind: 1 verificationRequest, 2 responseNotSent, 3 quarantinedActivity
  room_nid    INTEGER,                   -- present iff kind in (2, 3)
  state       INTEGER NOT NULL,          -- AlertState: 1 shown, 2 withdrawn
  CHECK ((kind IN (2, 3)) = (room_nid IS NOT NULL))
) STRICT, WITHOUT ROWID;

CREATE TABLE notify_summary (
  room_nid             INTEGER PRIMARY KEY,
  counted              INTEGER NOT NULL,   -- events represented
  newest_stream_order  INTEGER NOT NULL,
  highlight            INTEGER NOT NULL,   -- HighlightTweak: 1 highlight, 2 plain
  shown                INTEGER NOT NULL    -- SummaryState: 1 shown, 2 withdrawn
) STRICT;

CREATE TABLE notify_gap_work (           -- one row per gap after the horizon that may hide notifications (1.7.7)
  room_nid         INTEGER NOT NULL,
  gap_id           INTEGER NOT NULL,     -- DC gap row
  intent_id        BLOB    NOT NULL,     -- DC sync.notificationGapFill intent created in the same transaction
  priority         INTEGER NOT NULL,     -- GapPriority: 1 twoMemberRoom, 2 highlightInBatch, 3 other
  origin_commit    INTEGER NOT NULL,
  pages_left       INTEGER NOT NULL,     -- starts at 2 (100 events per page)
  individual_left  INTEGER NOT NULL,     -- the room's catch-up individual budget still unused (1.7.5)
  PRIMARY KEY (room_nid, gap_id)
) STRICT, WITHOUT ROWID;

CREATE TABLE notify_batch (              -- batch-wide limits of one segmented response (backbone 2.2)
  trace            BLOB    PRIMARY KEY,  -- the response's TraceID
  individual_used  INTEGER NOT NULL,     -- catch-up individual notifications granted so far (cap 20)
  sound            INTEGER NOT NULL      -- BatchSound: 1 unused, 2 used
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

CREATE TABLE notify_op (
  op_seq      INTEGER PRIMARY KEY,
  lane        INTEGER NOT NULL,          -- OpLane: 1 messages, 2 ringing
  kind        INTEGER NOT NULL,          -- OpKind: 1 present, 2 update, 3 withdraw
  identifier  TEXT    NOT NULL,          -- NotificationIdentifier without the bundle tag (1.7.10)
  payload     BLOB,                      -- sealed PresentationRequest JSON
  commit_seq  INTEGER NOT NULL,
  CHECK ((kind = 3) = (payload IS NULL))
) STRICT;
```

Retention (deferred job `notify.prune`, owner only, 50 ms chunks): operations
at or below the poster store's `imported_op_seq` are deleted; terminal
candidates, withdrawn alerts and summaries and ended rings older than the
newest 10,000 commits are deleted; `notify_batch` rows whose final segment
committed are deleted in that segment. No row is needed to prevent
re-notification after pruning, because an event is evaluated only at its first
placement after the horizon, placements are permanent, and eviction moves the
horizon past evicted ranges (1.7.3).

#### 1.7.2 Candidate states

```swift
/// Where one notification candidate stands (FabricNotify; persisted as notify_candidate.state).
package enum CandidateState: Sendable, Equatable {
    /// Undecryptable; the decryption grace runs or the envelope decision was silent.
    case awaitingDecryption
    /// Evaluation was undetermined; a context fetch is enqueued.
    case awaitingContext
    /// The envelope decision notified after the grace; a placeholder is shown.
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
    /// The app showed this room and thread at its live edge when it arrived.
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
    /// Never decrypted and pushed out by the per-room pending cap.
    case expiredUndecrypted = 7
    /// The user left the room or ignored the sender first.
    case notApplicable = 8
    /// First placed by a page the user paginated while that room was shown (1.7.9).
    case viewedInTimeline = 9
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
    /// The account is logging out.
    case accountWipe = 8
}
```

#### 1.7.3 Which events can become candidates

The one rule (it replaces every origin-based rule of earlier drafts, attacks
IC-01, B1, B3, B14):

> A timeline event becomes a candidate exactly once: in the transaction that
> first places it in its room's main sequence at an order key greater than the
> room's `notify_horizon.horizon_key`, whatever the writer (sync segment,
> notification gap fill, any pagination page, bootstrap chunk, island merge,
> repair), provided its sender is not the user.

Why it cannot miss and cannot duplicate: DC gives every event at most one slot
in a room's sequences (unique index, DC 7.3) and moves an event into the main
sequence at most once (an island merge re-keys island events into main once).
So "first placement in main" happens exactly once per event, and every writer
reports it through the same `LedgerReadModel.placedInMain` (5.1). A writer
that stores an event without placing it (fetch by ID, a bundled relating event,
a reply target) does not consume anything: the event is evaluated when the
stream, a gap fill or a page later places it. A writer that places it first (a
bootstrap chunk racing the long poll, repair's `fetchLatest`, a visible-gap
page) evaluates it then, with that transaction's evidence (1.3.4). There is no
"first insertion" property that a non-notifying writer could take away.

Horizons:

| Situation | `horizon_key` |
|-----------|---------------|
| Room first seen in the skeleton of a new store (`SkeletonKind.initialLogin`) | the key of the skeleton's latest event (or the sequence start for an empty room): nothing that existed at login notifies |
| Room first seen in a skeleton after a continuity loss (`afterContinuityLoss`) | just below the skeleton's latest event: that event can notify, history before it cannot |
| Own membership enters `joined` in an incremental segment (join, rejoin) | just below the first event placed by the join's segment; pre-join events in that segment are then suppressed by the own join event that follows them (1.7.8 `ownLaterEvent`), history behind the join's gap is never eligible |
| DC evicts a timeline range (DC 16) | moved up to the newest evicted key, so re-paginated evicted events are never candidates again; eviction never removes a range with open `notify_gap_work` |
| Room forgotten | row deleted with the room's events; a later join sets a new horizon |

Other sources:

| Source | Candidate when | Never |
|--------|----------------|-------|
| Own membership transition to `invite` (stripped state) | committed by a sync segment; inviter not ignored | a gappy batch that also carries the user's join (the transition seen is `join`) |
| Pending candidates that decrypt or gain context | re-evaluated, whatever the origin (decryption chunk, key-share batch, state fetch) | |
| `notify_alert` `verificationRequest` | EI records a verification flow in phase `requested` with role responder from an own device (to-device) or addressed to the user in a room (EI 1.24) and marks `trust`; the request is younger than 10 minutes by its timestamp | the flow leaves `requested` or expires: alert withdrawn |
| `notify_alert` `responseNotSent` | an intent whose command came from a notification response (`CommandOrigin.notificationResponse`) parks or fails (DC marks `outgoing`) | the intent succeeds or is cancelled: alert withdrawn |
| `notify_alert` `quarantinedActivity` | a room's segment was quarantined (backbone 2.7) | repair succeeds: alert withdrawn; the re-ingested events are then candidates by the one rule |

#### 1.7.4 Algorithm per transaction

| Step | Work | Notes |
|------|------|-------|
| 1 Horizons | Rooms with no `notify_horizon` row seen in this transaction get one (1.7.3). A skeleton of a new store stops here for those rooms: nothing notifies. | |
| 2 Collect | From `LedgerReadModel.placedInMain` (5.1): events first placed in main after the horizon in this transaction, in order, with thread assignment, sender, relation and clamped age; own invite transitions; new alert sources. Drop own events, ignored senders, already-redacted events. | O(new placements). |
| 3 Classify | `ArrivalClassifier` with the transaction's evidence: a sync segment gives `stream(window, age)`; every other origin gives `fetched(age)` (1.3.4). | |
| 4 Evaluate | `Notability.classify` with rules and context read in the transaction; decrypted payloads through EI's reader; undecryptable events as envelopes; call invites routed to step 7. Pending candidates whose events decrypted (decryption scope) or whose context arrived (roomState scope) are re-evaluated. | Rules delivered in this response already applied (backbone 2.2 step 4). |
| 5 Reduce | For new and open candidates of every dirty room: DC's `ReadPosition` (receipts, read marker, own later events, own join), redaction state, own membership, ignored list, all as they stand after the room's whole delta. | Law 7: read, redacted and left events are never shown. |
| 6 Focus | New `live` candidates for which `AttentionFacts.isFocused(account, room, thread, at: context.now)` holds become `suppressed(.focused)`; candidates first placed by a `.pagination(_, .visibleGap(room))` page while that room is shown become `suppressed(.viewedInTimeline)`. | 1.7.9. |
| 7 Calls | `RingDecider` over the dirty call states (1.9). | Ring lane. |
| 8 Present | `live`: one individual notification each. `catchUp`: `CatchUpPolicy` (1.7.5), with the response's `notify_batch` row carrying the batch cap across segments. Undecryptable `live`: grace (1.7.6). `DeviceDelivery.off`: `suppressed(.deviceDeliveryOff)`. Alerts: present or withdraw. | |
| 9 Sound | At most one sounding notification per response: the highest of ring, highlight with sound, other sound, tracked in `notify_batch.sound` across segments; every other present is silent. Updates are always silent. | N12, N13. |
| 10 Emit | Ring lane first (rings, ring withdrawals, missed calls); then the message lane: withdrawals, updates, presents in ascending stream order. Mark `notificationLedger` dirty. | Rings never wait behind messages (C106). |
| 11 Gaps | For each gap placed after the horizon in this transaction (any cause: limited sync, continuity loss, repair without overlap) in a room whose `notifiability` is `.possible` (1.6.2): insert `notify_gap_work` and create DC's `sync.notificationGapFill` intent in the same transaction (1.7.7). | Same transaction, so durable; muted rooms are skipped (attack P4). |

Cost: O(new placements plus open candidates of dirty rooms), all lookups
indexed; budget in backbone 9.1.

#### 1.7.5 Catch-up policy

```swift
/// Limits for catch-up candidates (FabricNotify; fixed values, tested as properties).
package struct CatchUpPolicy: Sendable, Equatable {
    /// Individual notifications per room, gap fill included (3).
    package let individualPerRoom: Int
    /// Individual notifications per response across rooms and segments (20).
    package let individualPerBatch: Int
    /// Clamped age above which a candidate is summarised only (24 h).
    package let individualMaxAge: Duration
    /// Clamped age above which a candidate is not notified, still unread (7 days).
    package let notifyMaxAge: Duration
}
```

| Rule | Detail |
|------|--------|
| Classification | `ArrivalClass.catchUp` from 1.3.4; `live` candidates are never limited. |
| Too old | Known clamped age > 7 days → `suppressed(.tooOld)`. Unknown age is never "too old". |
| Per room | Candidates ordered by highlight, then newest stream order; the first 3 with age ≤ 24 h (or unknown) are individual, the rest summarised. Gap-fill pages draw on `notify_gap_work.individual_left`. |
| Per response | Rooms ranked by their best candidate (highlight, then two-member rooms, then newest); individual slots granted until 20 across the response's segments (`notify_batch`); the remainder of each room is summarised. Gap-fill pages are their own transactions with their own cap of 20. |
| Summary | One per room, identifier `s.<room>`: "N new messages in <room>", silent, `.passive`; later catch-up transactions update the count; covered by receipts → withdrawn. |
| Exempt | Invites, rings, missed calls and alerts are always individual. |
| Sound | One per response (step 9), summaries never sound. |

#### 1.7.6 Late decryption, placeholders and missing context

- An undecryptable live candidate enters `awaitingDecryption` and the owner's
  `DecryptionGraceTimer` starts 8 s of awake time. Keys normally arrive in the
  same batch (to-device first, backbone 2.2) or within seconds.
- Key within grace: EI marks `decryption` in the key's transaction (backbone
  2.3); the ledger evaluates the clear event and presents it as live, with its
  own sound.
- Grace expires: a job transaction `notify.decryptionGraceExpired` evaluates the
  envelope. If it notifies (`.m.rule.encrypted_room_one_to_one` by default in
  DMs, `.m.rule.encrypted` in groups unless the user chose mentions only), a
  placeholder is presented: room, sender, "New message", never "unable to
  decrypt" (N7). Otherwise the candidate waits silently.
- Decryption later: a placeholder is updated in place (same identifier,
  `.passive`, silent) with the real content, or withdrawn if the clear event
  does not notify. A silent waiting candidate whose clear event notifies is
  presented individually; it sounds only if the owner still holds its arrival
  instant and fewer than 30 minutes of awake time passed, otherwise it is
  presented silently. A catch-up arrival joins its room's summary.
- At most 50 candidates per room wait for decryption; older ones become
  `suppressed(.expiredUndecrypted)` (they still count as unread, U7).
- Candidates inherited from a previous owner have no arrival instant: the new
  owner's first job treats their grace as expired.
- A `catchUp` candidate that is undecryptable waits silently for its key and
  joins its room's summary when it decrypts; it never presents a placeholder
  (the envelope rule applies only to `live` candidates).
- Undetermined evaluation (power levels, create event, member count or display
  name unknown, C4): `awaitingContext`, and DC's state fetch for that room is
  enqueued in the same transaction (5.1). When the state arrives (roomState
  scope) the candidate is re-evaluated. After 30 s of awake time without it
  (`ContextGraceTimer`, job `notify.contextGraceExpired`) the provisional
  decision is used, which treats unknown conditions as matching: an extra
  notification is preferred to a missed one, and the event is logged at
  `notice`.

#### 1.7.7 Gap evaluation

A limited timeline, a continuity loss or a repair without overlap leaves a gap
whose events the transaction did not carry. Events in a gap after the horizon
arrived at the homeserver while Fabric observed or while nothing did; either
way they must be evaluated before the room's notification state is final (N13,
U6).

1. In the transaction that places such a gap (step 11 of 1.7.4), the ledger
   inserts `notify_gap_work` and creates DC's intent `sync.notificationGapFill`
   (DC 7.4: `mustSucceed`, lane `.independent`, executed by whichever process
   owns the account, the agent included, ordered by `priority`, at most 2 in
   flight per account). Both commit with the gap, so a crash, handover or yield
   cannot lose the work (critic gap of v1), and the agent executes it (attack
   B1).
2. The intent paginates backward from the gap with 100-event pages,
   `to`-bounded (DC 7.4). Each page commits with origin
   `.pagination(trace, .notificationGapFill)`; its events are first placements
   after the horizon, so they become candidates by the one rule of 1.7.3 with
   evidence `fetched(age)`, and `pages_left` is decremented in that
   transaction. DC resolves receipts for the placed events in the same
   transaction, so events read elsewhere are suppressed before they can be
   shown.
3. Another writer may fill the same gap first (the user scrolls into it, search
   back-fill, the unread prefetch): its pages place the events, which become
   candidates there by the same rule. The gap-fill intent then finds the gap
   closed and succeeds without a request. No ownership of the gap is needed,
   because eligibility does not depend on who places.
4. When DC reports the gap closed, or `pages_left` reaches 0, the row is
   deleted. An unclosed gap adds "More messages in <room>" to the room summary
   (silent), and DC keeps the room's counts as `atLeast` until the user or the
   unread prefetch paginates the rest; events placed later still notify once,
   limited by their age (1.7.5).

#### 1.7.8 Withdrawal and update rules

| Trigger (as committed by DC or EI) | Effect on candidates of that room |
|-----------------------------------|----------------------------------|
| The effective read position of a scope moves to P (DC's single `ReadPosition` function, DC 11.3: own `m.read` or `m.read.private` from any device, Fabric's own receipt applied locally at command import, the newest own event, the own join) | Unthreaded at order P: every open candidate with stream order ≤ P; threaded `(T, P)`: open candidates of thread T with stream order ≤ P (thread roots belong to main). Shown → `withdrawn(.receipt)` (or `.ownLaterEvent` when an own event moved it), open → `suppressed(.readBeforeShown)`. Unresolved receipts cover nothing until DC resolves them (C43). Counts use the same function, so a notification is withdrawn exactly when its room stops counting it (attack B12). |
| `m.fully_read` moves to P | Main-timeline candidates ≤ P: `withdrawn(.readMarker)`. |
| An own event lands in thread T at order P | Candidates of T ≤ P: `withdrawn(.ownLaterEvent)`. |
| Redaction of a candidate's event | `withdrawn(.redacted)` or `suppressed(.redactedBeforeShown)`; summary count decremented (N16). |
| Valid `m.replace` of a shown event | `update` with the effective content (silent, `.passive`); never a new notification (`.m.rule.suppress_edits`). |
| Own membership leaves `join` or `invite` | Every open candidate of the room withdrawn or suppressed; invite notification withdrawn. |
| Sender added to `m.ignored_user_list` | That sender's open candidates withdrawn. |
| Push rules change | Nothing retroactive: rules apply to events evaluated after them. |
| Account logout | The wipe step of 5.2 withdraws everything (`accountWipe`). |

A summary is withdrawn when every event it represents is covered; partial
coverage updates its count silently.

#### 1.7.9 Focus suppression

`CommitContext.attention` (backbone 2.3) holds the raw `AttentionFacts` read
from the app's `Mutex` source at `BEGIN`, and `CommitContext.now` the writer's
clock reading. The predicate is evaluated then, so recency can never be stale:

`isFocused(account, room, thread, at: now)` holds iff `window ==
.keyAndVisible`, `session == .active`, `lastInput == .last(t)` with `now − t <
60 s`, and `timeline == .showing(v)` with `v.account == account`, `v.room ==
room`, `v.thread == thread` and `v.liveEdge == .visible`.

Anything else is not focused: a room open in a background window, a
scrolled-up timeline, an idle user (60 s without input, judged at commit even
if nothing republished the facts, attack B2), a locked screen (N18), another
account showing the same room (ES F-4). The agent commits with `.none`. During
a handover window the agent owns while the app shows the room, so a
notification can appear for the focused room; the receipt gate marks it read
within a second of attention and the receipt withdraws it. Rings are never
suppressed by focus.

#### 1.7.10 Content, identifiers and privacy

```swift
/// A stable, collision-free identifier of one notification subject (FabricNotify).
/// Format `<AccountKey>.<kind>.<room nid>[.<subject nid>]`; nids are the store's interned
/// integers, so no Matrix identifier reaches the OS notification database.
package struct NotificationIdentifier: Sendable, Hashable, JSONCodable {
    /// The encoded identifier.
    package let rawValue: String
}

/// The identifier handed to UserNotifications: `fab2.<bundle tag>.<NotificationIdentifier>` where the
/// tag is `a` for Fabric.app and `g` for FabricAgent.app. Each bundle adds, lists, reconciles and
/// removes only identifiers with its own tag, so neither bundle can ever touch the other's
/// notifications, whatever the OS does with a shared signing identity (backbone F19).
package struct PresentedIdentifier: Sendable, Hashable {
    /// The subject.
    package let subject: NotificationIdentifier
    /// The posting bundle.
    package let bundle: PostingBundle
}

/// Everything the poster needs to present one notification (sealed in notify_op.payload).
package struct PresentationRequest: Sendable, Equatable, JSONCodable {
    /// Identifier (re-adding it replaces the earlier notification).
    package let identifier: NotificationIdentifier
    /// Grouping: account and room, plus thread root for thread notifications.
    package let group: NotificationGroup
    /// Category, which selects actions.
    package let category: NotificationCategory
    /// Typed text, rendered and localised by the poster.
    package let text: NotificationText
    /// Sound after the one-per-commit rule.
    package let sound: NotificationSound
    /// `.active` for presents and ring re-alerts, `.passive` for updates and summaries.
    package let interruption: Interruption
    /// Where a click goes.
    package let destination: NotificationDestination
    /// For rings: how long the poster may keep re-alerting (remaining lifetime at commit).
    package let alerting: AlertWindow
}

/// The text of a notification, typed so that user content is only ever an argument (C98, C104).
package enum NotificationText: Sendable, Equatable, JSONCodable {
    /// A message: room label, sender label, preview.
    case message(room: RoomLabel, sender: SenderLabel, preview: MessagePreview)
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
    /// Another own device (or a user in a room) asks to verify (1.7.3, EI 1.24).
    case verificationRequest(account: AccountLabel, requester: VerificationRequester)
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

Content is built at commit time by `NotificationContentBuilder` from the room
summary label (DC), the disambiguated sender name (DC), the effective content
(DC relations index over EI's decrypted payload) and FabricRichText's plain
projection; names are wrapped in FSI/PDI. Nothing the privacy level hides is
stored in the operation. The poster renders the typed text with
`String(localized:)` tables compiled into both bundles (ES provides the
tables); every key has a base-language fallback, so a broken translation can
never suppress a notification (C104).

#### 1.7.11 Rebuild and the projection audit

Part of the ledger depends on ambient facts that are not primary data: the
focus at placement, the arrival class from the observation window, grace
expiries, ring outcomes. These are recorded when they happen (candidate
`arrival`, `placement`, `reason`, `notify_ring`, `notify_horizon`), so the
ledger has two layers:

| Layer | Content | `rebuild` |
|-------|---------|-----------|
| Decision journal | horizons, candidate existence (one per placement after the horizon), arrival class, age, focus suppression, grace and ring outcomes | kept as recorded (primary for the ledger); the audit also checks that every event placed in main after the horizon has exactly one candidate row or a pruned-candidate commit older than the retention window (attack IC-01: a missing candidate is now detectable) |
| Derived state | every state reachable from the journal plus receipts, redactions, membership, decryption, ignored list, summaries | recomputed; the audit (backbone A9) requires equality |
| Outbox | `notify_op` | append-only; the audit checks consistency: every shown candidate has one present, every withdrawn one has one later withdraw |

### 1.8 The poster

#### 1.8.1 One poster per account

```swift
/// Which bundle posts (FabricNotify).
package enum PostingBundle: Int, Sendable, Hashable {
    /// Fabric.app.
    case app = 1
    /// FabricAgent.app.
    case agent = 2
}

/// Authorisation of one bundle as UserNotifications reports it (never cached).
package enum PresenterAuthorization: Sendable, Equatable {
    /// Authorised (or provisional) with alerts or Notification Center enabled.
    case authorized
    /// Authorised, but alerts and Notification Center are both off for this bundle.
    case alertsOff
    /// The user denied it.
    case denied
    /// Never asked.
    case notDetermined
}

/// Whether this process may post for one account.
package enum PosterEligibility: Sendable, Equatable {
    /// It may.
    case eligible
    /// It may not, for this reason.
    case ineligible(PosterIneligibility)
}

/// Why a process may not post for an account.
package enum PosterIneligibility: Sendable, Equatable {
    /// This bundle's authorisation (F-PN2: posting would silently go nowhere).
    case notAuthorized(PresenterAuthorization)
    /// The account's sealing key cannot be read by this process now (EI).
    case sealingKeyUnavailable(Unavailability)
    /// The account store cannot be read by this build.
    case storeUnreadable(StorageHealth)
    /// App only: the agent is eligible for this account and has priority.
    case agentHasPriority
}
```

- The agent computes its eligibility per account at start, before each import
  chunk, on wake, after any presenter error and every 5 minutes (one
  `notificationSettings()` call), writes it to `agent.sqlite`, and while
  eligible waits for that account's `poster.lock` on a dedicated lock-wait thread.
- The app takes an account's `poster.lock` only while the agent is ineligible
  for it (from `agent.sqlite` and `AgentAvailability`, 1.10) and the app itself
  is eligible; it releases on `posterHandoffRequested(account)` at the next
  intent boundary, and at quit after the transfer of 1.8.5.
- The app asks for its own authorisation only when it first becomes a poster.
  The agent's authorisation prompt is requested by the app during onboarding
  (signal `agentAuthorizationRequested`), so the prompt appears while the user
  is present.

#### 1.8.2 Poster store (module `poster`)

`poster.sqlite` is `crashSafe` (backbone 2.4): a power cut can at worst
present one notification again; a crash cannot.

```sql
CREATE TABLE poster_cursor (
  id                INTEGER PRIMARY KEY CHECK (id = 1),
  account_store_id  BLOB    NOT NULL,   -- store_meta.store_id of the followed account store
  imported_op_seq   INTEGER NOT NULL,   -- highest notify_op.op_seq turned into intents
  agent_build       BLOB    NOT NULL    -- FabricBuildID of the last agent that held poster.lock
) STRICT;

CREATE TABLE presented (
  identifier   TEXT    PRIMARY KEY,     -- NotificationIdentifier (subject; the bundle tag is added at the OS boundary)
  bundle       INTEGER NOT NULL,        -- PostingBundle that last presented it
  state        INTEGER NOT NULL,        -- PresentedState: 1 posting, 2 delivered, 3 withdrawn, 4 rejected, 5 orphaned,
                                        --   6 dismissed (the user removed it; never re-presented)
  lane         INTEGER NOT NULL,        -- OpLane
  last_op_seq  INTEGER NOT NULL,
  payload      BLOB,                    -- sealed PresentationRequest while it may need re-posting
  CHECK ((state IN (1, 2)) = (payload IS NOT NULL))
) STRICT, WITHOUT ROWID;
```

A `store_id` mismatch (the account store was recreated) resets the cursor to 0
and marks every row withdrawn, so no operation of the new store is skipped and
no old notification stays. Retention: rows in a terminal state (`withdrawn`,
`rejected`, `orphaned`, `dismissed`) whose `last_op_seq` is more than 10,000
operations old are deleted by the poster's `poster.prune` chunk (attack IC-05);
a later operation for the same subject creates a fresh row.

`dismissed` is learned, never guessed: a row is `delivered` for bundle B but
B's own `delivered()` no longer lists its tagged identifier. The dismissal
sweep (one function, `DismissalSweep.run(bundle:)`) reads `delivered()` first,
then the rows in a snapshot taken after that call returned, and marks every
`delivered` row of B that is absent as `dismissed`. It runs in the bundle that
posted, at every point where a stale "delivered" would otherwise be acted on:
before a transfer releases `poster.lock`, before an agent replacement removes
its notifications, before an `update`, and inside reconciliation (1.8.4).

#### 1.8.3 Posting as intents

| Step | Placement | Content |
|------|-----------|---------|
| Import | local (poster store) | `PosterImporter` reads up to 256 `notify_op` rows after the cursor through a reader of the account store, creates one intent per row (idempotency key = `op_seq`; lane `.posting(account)` or `.ringing(account)`) and advances the cursor, in one transaction. Woken by the in-process change feed, `storeCommitted(account)`, and the 5-minute pass. |
| Present: mark | local | If the row is `dismissed` and the operation is a `present` of the same subject (an edit replay, a re-present after transfer), the intent succeeds without presenting. Otherwise upsert `presented(identifier, bundle = self, state = posting, payload)`. |
| Present: add | remote (`Verification.readBack`) | `presenter.add` with the bundle-tagged identifier. Unknown outcome (a crash between add and record): `delivered()` lists it → record; otherwise add again `.passive` and silent, never with sound (a duplicate is impossible unless the user dismissed it in the millisecond between add and crash, and then the copy is silent). |
| Present: record | local | `state = delivered`, `bundle` = the bundle that executed the add. An intent resumed by the other bundle after a transfer re-runs its mark step with its own bundle; the first bundle's reconciler then removes any copy it added. |
| Update | as present | Only if the row is `posting`, or `delivered` and still listed by the presenting bundle's `delivered()` (checked in the same step; absent → `dismissed`, no update, attack B9); re-added `.passive`, silent. Rows of the other bundle that it still shows are re-posted under this bundle (the other bundle's reconciler removes its copy). |
| Withdraw | local, then remote for own rows | `state = withdrawn` (also from `dismissed`); `presenter.remove` when `bundle == self`; otherwise the other bundle's reconciler removes it. |

Profile `mustSucceed` (presenter failures are transient). A request the
presenter rejects records `state = rejected` with an `error` log and the
intent succeeds, so one bad request never blocks its lane (posting lanes are
`automatic`, backbone 4.3). Exactly once follows from: one operation per
decision (journal), one intent per operation (idempotency key), one identifier
per subject (replace, never add), and the dismissed state (never re-add what
the user removed).

#### 1.8.4 Delivered reconciliation

Each process reconciles its own bundle B (the `responderOnly` agent instance
never reconciles). The order of the two reads is the mechanism (attack IC-04):

```
1. D := presenter.delivered()  filtered to identifiers tagged with B ("fab2.<tag>.")
2. after (1) returned, open a reader snapshot of every account's poster store and read
   L := presented rows with bundle B and state ∈ {posting, delivered}
        ∪ (agent) health_notice rows that are shown
3. remove(D − L)
4. mark dismissed: rows of L with state = delivered whose identifier is not in D
```

A present commits its `mark` (state `posting`) before its `add`, so anything
the OS lists in (1) had its row committed before (1) began and is visible to
the snapshot of (2): a notification that was just posted can never be removed.
A withdraw commits `withdrawn` before `remove`; if (2) sees it, (3) removes the
copy, which is the intended effect.

Triggers: process start, `posterCommitted(account)` (coalesced to 100 ms),
`didWake`, app activation, the 5-minute pass, after any transfer. Withdrawals
posted by the other bundle, the logout wipe (the account directory disappears,
so its identifiers are no longer live) and leftovers of a crashed poster all
converge by this one rule (N4).

#### 1.8.5 Poster transfer and agent replacement

| Situation | Sequence |
|-----------|----------|
| Agent becomes eligible while the app posts | Agent posts `posterHandoffRequested(account)`; the app runs `DismissalSweep.run(bundle: .app)` and releases `poster.lock` at the next intent boundary; the agent acquires and runs a transfer job: every `presented` row with `bundle = app` and `state = delivered` (dismissed ones excluded by the sweep) is re-presented under the agent (`.passive`, silent); then `posterCommitted`; the app's reconciler removes its copies. From then on every withdrawal reaches every notification. |
| Agent becomes ineligible while posting | The agent runs its sweep and releases `poster.lock`; a running, eligible app acquires and transfers symmetrically. |
| App quits while posting and the agent is eligible | Sweep and transfer before quitting (1.3.3), so the app leaves no notification only it could withdraw. |
| Agent build changes (F-PN7) | The new app posts `agentReplacementRequested`. The old agent, still holding `poster.lock`, runs its sweep, then removes all its delivered Fabric notifications, writes `replacement_ready` in `agent.sqlite`, and has yielded ownership (the app holds `app.lock`); the app then unregisters it (bounded 5 s) and registers the new build. The new agent, holding `poster.lock`, sees `agent_build` differ and re-presents every row with `bundle = agent` and `state = delivered` (`.passive`, silent), then stores its build. Notifications the user had dismissed stay dismissed (attack IC-05). |
| App build changes while app rows are delivered | The app cannot remove notifications of its previous code identity, and re-posting could duplicate them, so those rows become `orphaned` (not re-posted). This arises only when background delivery was unavailable at quit and an update followed; it is logged at `notice`. |

#### 1.8.6 Presenter mapping to UserNotifications

`UserNotificationPresenter` (FabricPlatform, actor, off the main thread):

| `PresentationRequest` | `UNMutableNotificationContent` / request |
|-----------------------|------------------------------------------|
| `identifier` | request identifier: the bundle-tagged `PresentedIdentifier` |
| `group` | `threadIdentifier` (`fab1.<AccountKey>.g.<room>[.<thread root>]`) |
| `category` | `categoryIdentifier` (table below) |
| `text` | `title`, `subtitle`, `body` rendered by `NotificationTextRenderer` |
| `sound` | `nil`, `.default`, or `UNNotificationSound(named: "fabric-ring.caf")` |
| `interruption` | `.active` or `.passive`. `.timeSensitive` is not used: it needs an entitlement an ad-hoc signature cannot carry |
| `destination` | `userInfo["x-fabric-open"]` = `ActivationURL` string |
| relevance | `relevanceScore`: highlight 1.0, two-member room 0.8, other 0.5, summary 0.3 |
| badge, attachments | never (the Dock badge belongs to the app, 1.11.2; no media leaves the store) |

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
| `responseNotSent` | Open (foreground) | "Message not sent" |
| `quarantinedActivity` | Open (foreground) | "New activity" |
| `health` | Open (foreground) | none |
| `unsupportedCall` | none | "Call" |

When the app is the poster and frontmost, its
`userNotificationCenter(_:willPresent:)` returns `[.banner, .list, .sound]`:
suppression was already decided at commit.

#### 1.8.7 Responses and activation

```swift
/// A user response to a notification, decoded by the bundle that posted it (FabricRuntime).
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
}

/// What a response does; every command is in the inbox before the OS completion handler runs.
package enum ResponseEffect: Sendable, Equatable {
    /// Open the app on the destination.
    case activate(ActivationURL)
    /// Submit a command to the account's inbox (owner executes it).
    case submit(Command)
    /// Both, command first.
    case submitThenActivate(Command, ActivationURL)
}
```

| Response | Effect |
|----------|--------|
| click | `activate` the destination (room, event, thread; or the fix for a health notice) |
| reply | `submit` DC's send command in the room, with an `m.thread` relation when the notification belongs to a thread (N19); the owner encrypts (C34); the sent event withdraws the notification (1.7.8) |
| Mark as Read | `submit` DC's mark-read command at the notified event (unthreaded at the newest event for summaries) with `ReadEvidence.userAction(.notificationAction)` and the user's receipt visibility |
| Accept / Decline invite | `submit` DC's join or leave command |
| Answer call | `activate` the call destination; the app's VoIP answers (media is app-only) |
| Decline call | `submit` ES's reject command (sent through DC's room send) without opening a window (V5) |
| Call Back | `activate` a call-start destination |
| Verify (verification request) | `activate` the verification destination; the app answers the request after it acquires (EI 1.24) |
| Ignore (verification request) | `submit` EI's `cancelVerification` with code `m.user` |

Every command submitted from a response carries `CommandOrigin.notificationResponse(identifier)`;
DC keeps it on the intent, and if that intent parks (`blockedByPolicy`,
`interactiveAuthRequired`, `signedOut`) or fails, the ledger presents a
`responseNotSent` alert (1.7.3) naming the room and the reason, withdrawn when
the intent succeeds or is cancelled, so a reply typed into a notification is
never silently stuck (attack B10). If the inbox refuses the write
(`writerOutdated`, backbone 3.8) the response is kept in `agent.sqlite`
`pending_response` and the alert says to open Fabric.

The agent activates the app with `NSWorkspace.open([url], withApplicationAt:
<agent bundle URL minus four path components>, configuration: activates)`
(F-PN5). The URL is `x-fabric-open://n?v=1&a=<AccountKey>&k=<kind>&r=<room
nid>&e=<event nid>&t=<thread root nid>`; the app resolves nids through a reader,
queues the destination until its store and window are ready (it can arrive
before `applicationDidFinishLaunching`), and renders from the store with no
network (N17). A `responderOnly` agent instance handles responses the same way.

### 1.9 Call ringing

Call signalling and media belong to ES; PN decides when Fabric rings, presents
the ring through the poster and ends it. The decision is part of the ledger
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
| Start | Not own, for me, room not public, push decision notifies (`.m.rule.call` underride, sound `ring`), not settled, the invite is a candidate classified `live` (1.3.4), and remaining ≥ 10 s, where remaining = min(lifetime, 120 s) − min(clamped age, 10 s) − time since receipt on `ContinuousClock` (sleep included). The 10 s plausibility bound exists because tuwunel's age includes the sending server's clock skew (backbone F21): a live candidate reached the homeserver within its observation window, so a larger age is skew, not delay, and a slow federated clock can no longer turn a ringing call into a missed one (attacks IC-08, B5). The 120 s cap bounds a ghost ring when a hangup is lost and the sender's clock runs fast. |
| Unknown age | A `live` invite with unknown age rings for min(lifetime, 60 s) from receipt. A missing age is never read as zero (V2). |
| `catchUp` invite | Never rings. If its clamped age plus time since receipt is under its lifetime and it is not settled, it is shown as an individual `missedCall`-style "Call from <caller>" notification with Call Back; otherwise as a missed call. |
| Busy | CallState reports an active call of this account: `waiting` (category `callWaiting`, no ring sound, no re-alert). |
| Present | Ring lane: `present` with category `ring`, sound `fabric-ring.caf`, `alerting` = remaining. The poster's `RingAlerter` re-adds the same identifier with the ring sound every 25 s of awake time until the window ends or the row is withdrawn; re-adding replaces, so there is one notification. |
| Stop | Any `RingOutcome`: `withdraw` the ring. `callerEnded` and `expired` add a `missedCall` present (exempt from catch-up limits); `answeredElsewhere`, `declinedElsewhere`, `answeredHere`, `declinedHere` add nothing (V3). |
| Deadline | `RingSupervisor` (owner, lease-scoped) holds a `ContinuousClock` deadline per ring and commits `notify.ringExpired` at the deadline. The ring row also persists its end as a `ServerInstant` (`ends_at`): the `Date` header of the response that carried the invite plus remaining (backbone 3.7); no sending-server clock enters it. Sync keeps its normal long poll during rings (V10). |
| Owner change | The new owner's `RingSupervisor` waits for its first committed segment (spec: signal only after a completed sync), takes that response's `Date` header as homeserver now, and either continues with `ends_at − now` (at least 10 s left) or ends the ring as `expired`. A row with `end_basis = unknown` (the response had no `Date` header) ends as `expired`: no ghost rings, and no refetch whose age would carry skew. |
| Encrypted DM | An undecryptable event's type is unknown, so it cannot be recognised as a call before decryption. It follows 1.7.6: within 8 s a key turns it into a ring; after 8 s the DM placeholder (sound by `.m.rule.encrypted_room_one_to_one`) alerts at once and is replaced by the ring when the key arrives inside the lifetime. |
| Not v1.19 | MatrixRTC notifications (`m.rtc.notification`, `org.matrix.msc4075.*`) are ordinary events: no ring, category `unsupportedCall` when the rules notify. |
| Foreground app | The system ring is the only ringing sound; ES's in-app call panel is silent. |

### 1.10 Delivery health and "notifications paused"

#### 1.10.1 The model

```swift
/// Delivery health of one scope (FabricNotify; published in-process, persisted by the agent).
package enum DeliveryHealth: Sendable, Equatable {
    /// Notifications flow.
    case healthy
    /// They may not; the single most important problem.
    case degraded(DeliveryProblem)
}

/// Why notifications may not arrive (backbone 5.5 "Delivery health"; ordered by priority).
package enum DeliveryProblem: Sendable, Equatable {
    /// Agent scope: the login item must be approved in System Settings.
    case loginItemNeedsApproval
    /// Agent scope: registered but not running (F-PN3 class) after two attempts.
    case agentNotRunning(RegistrationFailure)
    /// Agent scope: an update is installed and the app has not been opened since.
    case agentOutdated
    /// The posting bundle may not show notifications.
    case notificationsNotAuthorized(PostingBundle, PresenterAuthorization)
    /// Account scope: the session ended (soft logout, EI).
    case sessionEnded
    /// Account scope: the sealing key cannot be read now (EI, C99).
    case sealingKeyUnavailable(Unavailability)
    /// Account scope: storage health (DC, backbone 5.2).
    case storageUnavailable(StorageHealth)
    /// Account scope: rollback or copy detected (EI, C13).
    case storeIntegrity(StoreIntegrityProblem)
    /// Account scope: no committed batch or completed poll for 10 minutes of awake time on a
    /// satisfied path.
    case syncStalled
    /// Account scope: five identical unparseable responses (backbone 2.7).
    case serverResponsesUnreadable
    /// Account scope: the agent should own the account but has not acquired it for 2 minutes.
    case ownershipUnavailable
    /// Account scope: imported posting intents made no progress for 5 minutes of awake time.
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
    /// Registered, running this build, authorised to post.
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
| Sync loop progress | owner | no committed segment, completed request or received response byte for twice the current request's deadline (first-byte deadline before the first byte, idle deadline after; ES 1.2.1) of awake time on a satisfied path | loop restarted, `fault` log (backbone 6.4); a response that is still arriving is never cut (attack P2) |
| `syncStalled` | owner | 10 minutes awake on a satisfied path without a committed segment and without received bytes | degraded; while bytes flow without a commit for 10 minutes the state is `catchingUp(slowLink)`, shown as progress, not as a problem |
| `serverResponsesUnreadable` | owner | backbone 2.7 rule | degraded |
| `ownershipUnavailable` | agent | `app.lock` free, store initialised, not owning for 2 minutes awake | degraded, holder record logged |
| `posterStalled` | poster | no intent progress for 5 minutes awake (loop restarted after 60 s) | degraded |
| `sessionEnded`, `storageUnavailable`, `storeIntegrity`, `sealingKeyUnavailable` (except `locked`) | any | definitive state | degraded at once |
| `sealingKeyUnavailable(.locked)` | any | 10 minutes after login | degraded |
| registration problems, `notificationsNotAuthorized` | app (agent scope), agent (itself) | 1.2.3, 1.8.1 | degraded |
| `agentOutdated` | agent | disk build differs (1.4) | degraded at once |

No failure state is persisted across restarts (backbone 6.4); the agent writes
the current health to `agent.sqlite` only so that the app can show it.

```sql
-- agent.sqlite (single writer: the agent singleton)
CREATE TABLE agent_status (
  id             INTEGER PRIMARY KEY CHECK (id = 1),
  build_id       BLOB    NOT NULL,      -- running FabricBuildID
  disk_build_id  BLOB    NOT NULL,      -- FabricBuildID found on disk at the last check
  pid            INTEGER NOT NULL,
  instance_id    BLOB    NOT NULL,      -- 16 random bytes per process start
  authorization  INTEGER NOT NULL,      -- PresenterAuthorization of the agent bundle
  replacement    INTEGER NOT NULL       -- ReplacementState: 1 none, 2 ready (1.8.5)
) STRICT;

CREATE TABLE agent_account (
  account_key  BLOB    PRIMARY KEY,
  ownership    INTEGER NOT NULL,        -- OwnershipState code
  poster       INTEGER NOT NULL,        -- PosterEligibility code
  health       INTEGER NOT NULL,        -- 1 healthy, 2 degraded
  problem      TEXT,                    -- DeliveryProblem case encoding
  CHECK ((health = 2) = (problem IS NOT NULL))
) STRICT;

CREATE TABLE health_notice (
  identifier   TEXT    PRIMARY KEY,     -- fab1.agent.h or fab1.<AccountKey>.h
  scope        INTEGER NOT NULL,        -- 1 agent, 2 account
  account_key  BLOB,
  problem      TEXT    NOT NULL,
  shown        INTEGER NOT NULL,        -- 1 shown, 2 withdrawn
  CHECK ((scope = 2) = (account_key IS NOT NULL))
) STRICT;
```

#### 1.10.3 Where a problem is visible

| Situation | Visible as |
|-----------|-----------|
| App running | A banner naming the cause and its fix (ES), the per-account `EffectiveNotificationState` in Settings. |
| App closed, the agent can post | `HealthNoticer` posts one notification per scope ("Fabric can't deliver new messages for @alice:example.org. Open Fabric to fix this.") with identifier `…h`, withdraws it on recovery, re-posts only for a different problem, withdraws it while the app runs (the banner takes over). It needs no sealing key and no account store. |
| App closed, the agent cannot post (not running, not authorised) | Nothing on macOS can show it, so it is prevented at quit (1.10.4) and shown at the next launch. |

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
| `notifications(T)`, `highlights(T)` | the same events whose push decision notifies, respectively highlights. An undecryptable event uses its envelope decision (1.6.3), so it counts as a notification exactly when the ledger would show its placeholder, flagged `undecryptable` (U7, attack B13); it is re-evaluated on decryption. |
| Room | sum over threads (thread roots belong to main, U3). |
| Gaps | a gap between `pos(T)` and the newest event makes the count `atLeast(n, gap)` (backbone 5.5), never decreased because of the gap; gap fill (1.7.7) makes it exact (U6). |
| Server counts | `unread_notifications` and `unread_thread_notifications` are stored as hints: never used for encrypted rooms, never override a local value; only when an unencrypted room has no stored events after `pos` they seed an `atLeast` (C42, U1). |
| Excluded | rooms the user left, invites from ignored users, predecessors in a tombstone chain (folded into the successor; marking the successor read clears the predecessor by receipt if still joined, locally otherwise, U11). |
| Marked unread | `m.marked_unread` stored separately and shown only when set; cleared when the room is opened for display and by any unthreaded receipt from any device (U13). |

Every input change (event, decryption, receipt, redaction, membership, push
rules) re-runs the projection in the same transaction, so counts after a
restart equal counts before it (U5).

#### 1.11.2 Dock badge

App only, computed from one reader snapshot of every room's counts:

`badge = rooms with notifications > 0 or highlights > 0 (an atLeast with n > 0 counts) + pending invites not from ignored users`

Hidden at 0. The agent never sets a badge (its bundle has no Dock tile, U8);
the app computes the badge in its first frame from the stored counts. Space,
Home and favourite aggregates use the same per-room rows with written formulas
tested as properties (U8, owned by DC and ES).

#### 1.11.3 When Fabric sends receipts

```swift
/// Evidence that justifies moving the user's read position. Declared in FabricCore beside
/// `DestructiveConsent` so that DC's mark-read command can carry it (section 6, B11).
/// Initialisers are callable only from files on the read-evidence allowlist (lint L5):
/// `ReceiptGate.swift`, `NotificationResponseRouter.swift` and the explicit mark-read UI actions.
package enum ReadEvidence: Sendable, Equatable {
    /// The gate saw the event displayed to an attentive user.
    case seen(SeenProof)
    /// The user explicitly asked.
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
    /// change without any new fact: `min(visibleSince + 1 s)` over unseen rows, and `lastInput + 60 s`.
    /// The one-shot timer is a child task of the driver and is cancelled in its isolated deinit.
    package func factsChanged(_ facts: AttentionFacts)
}
```

The app publishes facts, never conclusions: FabricUI's `AttentionPublisher`
(ES 1.8.12) writes `AttentionFacts` into the process's `Mutex` source on every
change of window, session, last input, visible rows or live-edge state, at most
once per frame. Every predicate is evaluated by its consumer against its own
clock reading, so a fact that stopped changing can never become a stale
conclusion (attack B2): the writer evaluates focus at `BEGIN` (1.7.9), and the
`ReceiptGateDriver` evaluates "seen" at each change and at the timer instants
above, so a message that arrives in an open room is marked read 1 s after it
became visible even if no further frame or event occurs, and an idle user stops
producing receipts at `lastInput + 60 s` exactly.

| Rule | Detail |
|------|--------|
| Seen | `isSeen(row, at: now)`: `window == .keyAndVisible`, `session == .active`, `now − lastInput < 60 s`, and `now − row.visibleSince ≥ 1 s`. Thread events count only in the open thread view (a thread behind a disclosure is not displayed). |
| Target | Per (room, thread): the newest seen event not sent by the user. |
| Type | `m.read` or `m.read.private` from `notify_prefs.receipt_visibility` at the moment of reading. If the server advertises no v1.4 support, private receipts are never sent (no public fallback) and threaded receipts become unthreaded. |
| Threads | Main timeline: `thread_id: "main"`; thread view: `thread_id: <root>`; mark room as read: one unthreaded receipt at the newest event of the room, whatever its type (U3, U4). |
| Read marker | `m.fully_read` moves to the receipt target when every event from the current marker to the target is stored contiguously (no gap) and was scrolled past; sent in the same `/read_markers` request. Never backwards (U10). |
| Marked unread | Set to false when the room is opened for display and on mark room read (spec). |
| Durability | DC's receipt intent per (room, thread, type), coalesced to the newest position, never behind the effective position, applied locally at command import (so the ledger withdraws at once), executed by whichever process owns the account (U9). |
| Rate | At most one command per (room, thread) per second. |
| Agent | Has no attention source (`AttentionFacts.none`) and no allowlisted file that builds `seen`; its only receipts come from Mark as Read (C5). |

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
| Keywords | content rules with `pattern`, actions notify, sound default, highlight |
| Calls, invites | `enabled` of `.m.rule.call`, `.m.rule.invite_for_me` |
| Notifications on this Mac | local `notify_prefs.device_delivery` only, never a push rule |
| Everything off on every device | shown when `.m.rule.master` is enabled; Fabric offers to disable it, never enables it |

### 1.13 Startup state machines

| Process | Phase | Bound | On failure (visible, typed) |
|---------|-------|-------|------------------------------|
| App | `instanceLock`: `app.lock` with 500 ms retry | 500 ms | activate the running instance and exit |
| App | `readers`: registry and account readers; ES's first frame | backbone first-frame budget | storage health banner |
| App | `registration` (1.2.3), concurrent with the first frame | 15 s | registration banner |
| App | `ownership` per account (yield, wait, escalation) | 10 s, then `SIGTERM` | "Waiting for Fabric's background helper" |
| App | `owning`: schema steps, owner components, first sync | backbone 3.8 | health per account |
| Agent | `launching`: `agent.lock` | immediate | `responderOnly` |
| Agent | `status`: `agent.sqlite`, build IDs, authorisation | 1 s | `fault` log, continue with defaults |
| Agent | `accounts`: registry, per-account standby | none | per-account health |
| Agent | `owning` and `posting` | as above | health notices |

No phase needs the network, a keychain prompt or another server to advance
(C81, backbone 6.2).

### 1.14 Log export (PN implements, ES shows the menu item)

- `OSLogExporter` (FabricPlatform) reads `OSLogStore.local()` with the predicate
  `subsystem == <bundle id>` for the last 24 hours; for admin users this
  includes the agent and earlier and crashed app instances (backbone 7.6).
- Non-admin users: the app exports its own process store and writes a request
  row (target path in the account-independent staging directory) to
  `ui.sqlite`, then posts `logExportRequested`; the agent writes its own entries
  to that path and records completion in `agent.sqlite`; the app merges both
  by timestamp.
- Entries are streamed to the file (bounded memory, MEM-09) after the
  recovery-key and token scan of backbone 7.6.

### 1.15 Budgets and agent resource limits

| Metric | Budget | Measured by |
|--------|--------|-------------|
| Event reaches tuwunel → `presenter.add`, owner and poster in one process | p95 500 ms | system tests (presenter timestamps against nio's send time), signposts `notify.plan`, `notify.post` |
| Same, app owns and the agent posts | p95 650 ms (includes the 100 ms signal coalescing) | system tests |
| Receipt from another device reaches tuwunel → `presenter.remove` | p95 700 ms | system tests |
| Call invite with key present → ring `add` | p95 1 s; key delayed by d: d + 1 s | system tests |
| Ledger work per batch, 200 new events in 50 rooms | p95 3 ms | FabricBench |
| Push evaluation per event, spec defaults plus 50 user rules | p95 20 µs | FabricBench |
| Poster per operation (excluding the OS call) | p95 6 ms (two crash-safe commits), also under the X2 parallel-writer load (backbone A23) | FabricBench |
| Reconciliation with 500 delivered | p95 20 ms | FabricBench |
| App launch → `owning`, agent responsive | p95 300 ms | system tests |
| App quit or crash → agent's first committed batch | p95 1 s (tests set `client_sync_timeout_min = 0`, F-PN9) | system tests |
| Agent idle CPU | < 0.1% over 10 minutes | system soak test |
| Agent physical footprint | backbone 9.1: under 40 MB at every hourly sample of the 1,000,000-event soak with 200 handovers and a 50 MB catch-up; slope bound | soak test S28 |
| Agent idle wakeups | backbone 9.1: one long poll per owned account per poll period, one safety pass per 5 minutes, nothing else | soak test with a counting proxy |

| Resource in the agent | Limit or mechanism |
|-----------------------|--------------------|
| SQLite | `cache_size = -2048` (2 MB) per connection, `mmap_size = 0`, one reader per account, a writer only per owned account |
| Threads | one lock-wait thread per account for `owner.lock`, one per account for `poster.lock`, one for `app.lock`, one signal queue |
| Memory | no caches across transactions beyond backbone 3.5 (2 MiB byte cap per account in the agent); grace and ring maps bounded by open candidates (≤ 50 pending per room); sync bodies above 4 MiB spill to a staging file and are parsed as a stream, applied in bounded segments (backbone 2.1, 2.2) |
| Deferred work | `DrainPolicy.appOnly` for search back-fill and verification, bootstrap, unread prefetch, the projection audit, media prefetch and heavy data migrations; the agent runs notify pruning, notification gap fill (an intent), re-decryption chunks and commit-count-triggered compaction |
| Scheduling | batch processing at `.utility`, posting at `.userInitiated`; activity assertion only around batches and poster chunks |
| Network | sync, owner intents, by-ID fetches for ring refresh and push context; no media, no previews |

---

## 2. Failure-mode defenses

Test names refer to section 4 (`S…` system tests, `T…` unit tests, `P…` opt-in
platform tests) or to backbone acceptance tests (`A…`).

### 2.1 Critical failure modes in scope

| ID | Failure | Fabric's mechanism (impossible by construction because …) | Element's fix, why it did not hold, why Fabric's will | Test |
|----|---------|-----------------------------------------------------------|------------------------------------------------------|------|
| C1 | Notifications driven by transient triggers | … the only producer of notification decisions is the `NotificationLedger` projection, which runs inside the transaction that places the events; an event is evaluated exactly once, at its first placement after the room's horizon, whichever writer places it (1.7.3), and gaps after the horizon get a durable notification gap fill that any owner executes (1.7.7); the poster replays the operation outbox after its durable cursor. No signal, push or callback carries a decision; a lost wakeup costs at most the 5-minute safety pass, a crash re-imports from the cursor. | Each generation patched the trigger path (foreground service, WorkManager retries, NSE trimming) while the trigger stayed the unit of work; element-x-ios#5055 proposed a local ledger only in 2026. Fabric has no trigger-driven path to patch, and no "first writer" that could consume an event's notification: placement is unique per event. | S4, S5, S3, S45, S46, S7 |
| C2 | Background sync stops or latches with no signal | … every loop is a backbone `SupervisedLoop` that cannot end without a typed exit and persists no failure state; `DeliveryWatchdog` turns missing progress into `DeliveryHealth.degraded`, which the app renders as a banner, the agent as one health notification, and the quit sheet before the user loses background delivery (1.10). One malformed item never fails a batch (backbone 8.2). | element-android merged the previous failure into the next run; fixes were per incident and no client had a watchdog or a "paused" state. Fabric's health is a typed value every surface must render, produced from awake-time expectations, so a stall cannot be silent. | S14, S15, A21 |
| C3 | App and agent share sync and crypto: stale caches, wedged sessions, lost to-device, refresh races | … `OwnershipCoordinator` builds owner components (sync, intents, crypto, refresher, ring and grace timers) only from a `FencedWriter` that consumed a lease; they die with it (1.3.5); every transaction re-checks the generation; a cancelled long poll acknowledges nothing; non-owners act only through the command inbox (notification Reply, Mark as Read, Decline). | rust-sdk added a lease lock, cache clearing on acquisition (#3338) and a refresh lock (#2440); each new process type (NSE, share extension) needed its own retrofit and the logout race reopened in 2026. In Fabric the agent is not a special process: both executables run the same runtime and can only mutate through the same consumed lease. | S3, S34, S37, A1 to A7 |
| C4 | Push decisions in encrypted rooms made by a server that cannot read the event; incomplete local context | … `PushEvaluator` runs on the decrypted clear event with context from the full local store; conditions are three-valued and an undetermined decision waits for DC's state fetch (30 s grace, then the provisional decision that prefers notifying); server push decisions and counts are never inputs (1.6, 1.7.6). | MSC4028 and SDK required-state fixes; the notification client never had a complete room view (sliding sync windows, missing `m.room.create`). Fabric's owner syncs every room with classic `/sync`, and missing context is a typed state, never "no match". | S25, S26 |
| C5 | Read receipts sent when the user did not see the message | … a receipt command needs a `ReadEvidence` value whose initialisers are allowlisted to the attention gate and explicit user actions (lint L12); the gate evaluates raw attention facts against the clock (key window, active session, input within 60 s, 1 s at 50% visibility) at fact changes and at timer instants, so it neither acts on stale facts nor misses a dwell that completes without a frame; the agent has no attention source (1.11.3). | Receipts fired from view callbacks and mouse movement; element-android detached adapters on pause, web fixed idle windows several times, Electron hidden windows still leak. Fabric's receipt cannot be expressed without evidence, and evidence cannot be stale because recency is never published. | S29, S44, T7 |
| C6 | Store-encryption key lost, locked or overwritten (process side) | … the agent reads the sealing key only with interaction not allowed; it holds only EI's `SealingKeyMaintainer` capability (epoch update, pending-logout item, journal deletion) and no API that creates or replaces a sealing key (`SealingKeyCreator` exists only in the app's login flow, EI 1.6); `unavailable` makes it neither owner nor poster for that account and raises `sealingKeyUnavailable`; the app triggers EI's interactive read in the agent while the user is present (5.2). | Element read a locked keyring as absent and overwrote it (fixed 2026). Fabric's agent cannot reach a creating or overwriting path, and unavailability is a distinct, visible state. | S38 |
| C7 | Migrations corrupt or brick the store (process side) | … only a lease holder migrates; the app replaces an old agent before acquiring (1.2.3, 1.4); an old build that acquires fails `schemaTooNew` or `min_reader_build` before writing; readers stop on modules they cannot read. | Migrations ran at launch while an older process lingered (element-web#32336); downgrade wiped. Fabric orders replacement before migration and fences every writer, so no old process can write a migrated store. | S35 |
| C8 | Several processes mutate crypto state | … as C3: the crypto APIs take `inout WriteTransaction` (backbone 3.4); actions from notifications become owner intents; the poster never encrypts or sends. | Element removed its share extension and notification replies (element-ios#7618). Fabric keeps notification replies because they are owner commands. | S3, A1, A12 |
| C9 | Credentials survive while the store is lost (agent side) | … the agent loads only stores with `lifecycle = initialized`, never logs in, never creates an Olm account; a missing store is `storeNotInitialized` and a health problem (EI owns binding). | Stores in `Caches` were purged and SDKs recreated accounts under the old device ID. Fabric's agent has no creation path. | S39 |
| C10 | Ratchet state and position not atomic and durable | … backbone 2.3, 2.4, 2.6; the ledger's decisions commit in the batch transaction; posting is commit-before-act on the poster store. | Per-store ordering patches. One transaction per input. | S4, A4 |
| C11 | Lease locks fail under suspension | … ownership is `flock` released only by the kernel; PN's escalation sends `SIGTERM`, which a stopped agent handles only when continued; no timer ever transfers ownership; awake time comes from `SuspendingClock`. | rust-sdk lease rows renewed by timers let a suspended holder resume after expiry (#6404). There is no expiry here. | S34, A2, A3 |
| C12 | Two sync consumers or two instances for one device | … `app.lock` admits one app per channel root; `agent.lock` admits one agent; channels have separate roots; the app re-registers exactly one agent from its own bundle; old builds cannot write. | Single-tab lock in 2023; lingering old processes after updates. Fabric's locks cover every copy of the bundle and every build of a channel. | S33, S35 |
| C13 | Restored or copied store rolls back Olm (process side) | … EI's detection yields `storeIntegrity`; the runtime builds no owner components for that account and raises the problem in both processes. | No rollback detection in Element. | S42 (integrity variant) |
| C14 | Caches stale after another process writes | … PN holds no cache across transactions; lease-scoped timers are rebuilt from the store; readers are keyed by `StoreVersion` (backbone 3.5). | Cache clears on specific events (foreground, regeneration). Validity here is structural. | S37, A7 |
| C15 | Broken store kept running or transient errors treated as permanent | … each `StoreFailure` class has a fixed policy (backbone 5.2) and maps to a `DeliveryProblem`; posting waits instead of dropping; nothing is deleted. | Store errors unclassified. One classification point, one health model. | S42, A10 |
| C42 | Server counts trusted though wrong for E2EE | … counts come from DC's projection over stored events and receipts with PN's single classifier; server counts are hints never used for encrypted rooms; the Dock badge is computed by the app from those rows (1.11). | Element X switched its badge to local counts in Sept 2026 after three years of server-driven badges. Local computation from the start. | S31 |
| C43 | No persisted event order, ambiguous receipts | … DC's persisted order keys; receipts resolve to positions (unresolved until the event is stored); `pos(T)` is a monotonic max; ledger coverage compares positions (1.7.8, 1.11.1). | Heuristic orderings, in-memory sync order (rust-sdk#2978). Persisted order from the start. | S32 |
| C99 | OS secret-store failures read as "no secret" (agent side) | … as C6, plus the agent's launch path needs no keychain prompt, no UI and no network; a locked keychain is reported only after 10 minutes. | keytar and safeStorage paths treated failures as absence. | S38 |
| C100 | Single-instance and ownership locks hang, race or corrupt (agent side) | … every lock is `flock` on a dedicated file outside the hot database; staleness is process death; the `responderOnly` instance touches only the inbox; no wall clock anywhere. | Wall-clock staleness (element-web#28168), lock rows in the hot database (rust-sdk#5554). | S33, S34 |
| C101 | Credentials and crypto state split by updates or reinstalls (agent side) | … re-registration replaces only the agent process, never credentials or stores; the agent never reuses a device ID or logs in. | Desktop updates changed identity keys. | S39, S35 |
| C106 | Incoming call ring missed or late (ringing side) | … ring decisions happen in the placing transaction after decryption, in a separate posting lane; a malformed item cannot drop the segment; a live invite rings for its lifetime from receipt less an age bounded at 10 s, so a skewed federated clock cannot shorten or extend it beyond the cap; the persisted end is on the homeserver's clock; an undecryptable DM event alerts as a DM placeholder at 8 s and upgrades to a ring when the key arrives (1.9). | Element X fetched call events behind other events, filtered them with incomplete push context, and dropped batches on one bad event; EXA#4390 is still open; every client trusted `age`, which federation skews. Fabric's ring cannot wait behind messages or context fetches, and no remote clock sets its deadline. | S16 to S20 (S16 to S18 also under the `skewed-age` proxy profile) |

### 2.2 Laws

| Law | What PN guarantees | Test |
|-----|-------------------|------|
| 1 | The agent shares the classic stream and position; its filter only omits presence and typing; a cancelled poll acknowledges nothing; handovers happen between requests. | S3, A5, A6 |
| 2 | Ownership choreography over `flock` and fencing (1.3); no wall-clock leases; nothing persisted about a release. | S34, A2 |
| 3 | Posting, notification gap fill, context fetches, ring expiry and notification actions are intents or job transactions; nothing lives only in memory. | S4, S7, S6a |
| 4 | Notifications are a projection with a decision journal and an outbox (1.7). | S4, A9 |
| 5 | Eligibility is a position relative to a persisted horizon in the one room order; gaps after the horizon are filled by a durable intent any owner runs; counts are `atLeast` across gaps. | S6, S6a, S7, T14 |
| 7 | The ledger runs after the whole batch (receipts, redactions, hangups, leaves applied). | S6, S17 |
| 8 | `Knowledge` for age, context and authorisation; typed health and eligibility; nothing destructive. | S38, S42 |
| 9 | Per-item decode; one bad event or rule never blocks others. | S15, S26 |
| 11 | Ledger cost O(new events + open candidates of dirty rooms); agent memory independent of room count. | S28, FabricBench |
| 12 | `UserNotificationPresenter`, registration and `flock` waits run off the main thread. | backbone main-thread observer |
| 13 | PN issues no HTTP request of its own: sync and fetches go through DC and the coordinator. | lint L4 |
| 14 | `SuspendingClock` for watchdog, escalation, re-alerts; `ContinuousClock` for observation windows and ring timers; event age only as clamped evidence; persisted ring ends on the homeserver clock; no persisted local instants. | S17 (skewed-age), S34, T15 |
| 15 | Watchdog, health, banner, notice, quit sheet. | S13, S14 |
| 16 | Notification settings are shared-document edits through DC. | S27 |
| 17 | Local counts and local push decisions only. | S25, S31 |
| 18 | One evaluator, one classifier, one ledger, one poster per account, one presenter per bundle. | T1 to T4 |
| 20 | Every timer, lock thread and subscription belongs to a lease-scoped or process-scoped owner; agent budgets. | S28 |
| 21 | Poster imports in chunks; reconciliation coalesced; one sound per batch. | S6, S24 |
| 22 | Budgets of 1.15 in FabricBench and system soak tests. | S28 |
| 23 | Logs carry nids, op sequence numbers and identifiers, never text; `UserText` cannot be logged. | A17 |
| 24 | Typed notification text with positional localisation and a base fallback. | T9 |

### 2.3 Major modes of the domain reports

| Mode | Mechanism | Test |
|------|-----------|------|
| N1 transient triggers | C1 | S4 |
| N2 sync latches | C2 | S14 |
| N3 shared sync and crypto | C3 | S3 |
| N4 not withdrawn when read elsewhere | Receipt coverage rules (1.7.8) plus per-bundle reconciliation with bundle-tagged identifiers and delivered-first reads (1.8.4) | S10, S12, T13 |
| N5 receipts without seeing | C5 | S29 |
| N6 encrypted push | C4 | S25 |
| N7 late keys | Grace, placeholder, in-place update (1.7.6) | S8, S9 |
| N8 re-notifying old events | Only first placements after the horizon; horizons at login, join and eviction (1.7.3) | S4, S35 (restart, handover, pagination, backup import), S47 |
| N9 duplicates | One candidate per event (unique placement), one op per decision, one intent per op, identifiers replace, dismissed rows never re-presented | S3, S4, S12a |
| N10 invites and requests while closed | Own invite transitions evaluated from stripped state; verification-request and not-sent alerts (1.7.3) | S21, S49, S50 |
| N11 evaluator divergence | One spec-tested evaluator; malformed rules skipped; same-batch rules applied | S26, T1 |
| N12 wrong sound | Per-event sound tweak, one sound per commit, silent updates | S24 |
| N13 sleep floods and gaps | Measured arrival classification, catch-up policy, notification gap fill by any owner (1.3.4, 1.7.5, 1.7.7) | S6, S6a, S43, S48 |
| N14 agent cost | Budgets and limits of 1.15 | S28 |
| N15 silently disabled | `EffectiveNotificationState`, master rule shown, device switch local | S27, S13 |
| N16 redactions and edits | Withdraw on redaction, update on edit only while still delivered (never re-adds a dismissed one) | S22, S12a |
| N17 click opens wrong place | Event committed before the op; `ActivationURL` resolved from the store offline | S40 |
| N18 focused room | `AttentionFacts` evaluated at commit against the writer's clock (1.7.9) | S11, S44 |
| N19 threads | Thread in identifier and group; reply carries `m.thread` | S23 |
| N20 pusher drift | No pusher is registered; if APNs is added, pushes only wake the poster and the ledger stays the decision maker | none (no pusher) |
| U1 server counts | C42 | S31 |
| U2 order | C43 | S32 |
| U3 threads | Thread assignment per event (DC), threaded receipts, unthreaded mark-read | S10, S30 |
| U4 definitions of unread | `Notability` | T3 |
| U5 atomic with token | Counts are a projection in the batch transaction | A4, S4 |
| U6 gaps | `atLeast` and gap fill | S6 |
| U7 decryption | `decryption` input; UTDs unread but not notifications | S8 |
| U8 contradictory aggregates | One snapshot, written formulas; badge app-only | T8 |
| U9 receipts lost | Durable coalesced receipt intents; owner flushes | S30 |
| U10 read marker | Rules of 1.11.3 | T7 |
| U11 lifecycle phantom counts | Exclusions and tombstone folding (DC) | DC tests |
| U12 slow receipts | O(changes) projection off the main actor | FabricBench |
| U13 marked unread | Separate flag, cleared by unthreaded receipts | S30 |
| MP1 to MP9, MP11 | C8, C11, C14, C10, C9, C6, C7, C12, C13, C15 | as above |
| MP10 SQLite BUSY | One writer per store per process; cross-process exclusion by the lock; BUSY on a writer is a fault | backbone |
| MP12 undecodable stored value | Unknown enum codes are `corruptRow`; every PN payload is versioned JSON with unknown cases | T5 |
| MP13 agent effects invisible to the app | Everything the agent learns is committed; the app reads via its watcher and `ChangeFeed` | S37 |
| MP14 agent leaks | Budgets, autorelease pools, lease-scoped teardown checked by weak references | S28 |
| V1 ring missed or late | C106 | S16 |
| V2 ghost rings | Batch reduction, server age, unknown age never zero | S17 |
| V3 ringing does not stop | Stop on every outcome; deadline; long poll unchanged | S18 |
| V4 call lifetime tied to UI | ES (session registry); PN's rings never depend on views | ES tests |
| V5 alert is a UI widget | System notification from the owner's ledger with Answer and Decline | S19 |
| V6 glare and busy | ES resolves glare; PN shows `callWaiting` while busy | S18 variant |
| V7, V8, V9 | ES (capture, TURN, MatrixRTC is not v1.19) | ES tests |
| V10 sync hot during calls | Rings never change sync timeouts; PN holds no power assertion | S18 |
| V11 signalling variants | Normalised versions; unstable notify types never dropped | S20 |
| DESKTOP-01 secret-store failures | C99 | S38 |
| DESKTOP-02 locks | C100 | S33, S34 |
| DESKTOP-03 sleep, wake, network | 1.3.6; catch-up coalescing | S5, S6 |
| DESKTOP-09 login item silent failure | Registration verified by liveness, banner with fix, quit sheet, update notice | S13, S36, P1, P2 |
| DESKTOP-10 notification activation | `ActivationURL` cold and warm (F-PN5) | S40, P3 |
| DESKTOP-12 credentials and store split | C101 | S39 |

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
| `rooms.yaml` | `GET /rooms/{roomId}/event/{eventId}`, `GET /rooms/{roomId}/state/{eventType}/{stateKey}` | `RingSupervisor` (fresh `unsigned.age`), context fetch for undetermined evaluations | DC by-ID loader, DC state fetch intent | 1.9, 1.7.6. |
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
| `voip_events.md` | `RingDecider`, `RingSupervisor` | Liveness by the observation window and plausibility-bounded `age`, signal only after the whole sync response and decryption attempts, startup rule (only after a completed sync), minimum lifetime, `invitee`, public-room recommendation, version tolerance. |
| `mentions.md` | evaluator | `m.mentions` drives `.m.rule.is_user_mention` and `.m.rule.is_room_mention`; decrypt first. |
| `instant_messaging.md` | content builder, classifier | `m.notice` (suppressed by default rules, counts as unread), msgtype previews, spoilers hidden in previews. |
| `rich_replies.md` | content builder (via FabricRichText) | Fallback stripped from notification bodies. |
| `event_replacements.md` | ledger | Edits update in place, never re-notify (`.m.rule.suppress_edits`; `m.new_content` mentions do not re-notify). |
| `end_to_end_encryption.md` | ledger | Evaluation after decryption; envelope evaluation for undecryptable events. |
| `room_upgrades.md` | evaluator, counts (DC) | `.m.rule.tombstone`; predecessor counts folded. |
| `ignore_users.md` | classifier, ledger | Ignored senders never notify or count; existing notifications withdrawn. |
| `server_notices.md` | ledger | Notices in the server-notices room are ordinary candidates; `m.server_notice` outside it is ignored (DC). |
| Core spec, stripped state (`_index.md`) | ledger | Invite notifications from `invite_state` only. |
| `presence.md`, `typing_notifications.md` | process model | The agent's filter omits them and it syncs with `set_presence=offline`. |
| `dm.md` | content builder | Titles: sender for two-member rooms (member count, not `m.direct`, matches the default rules). |
| Appendices (glob matching, dot-separated paths, canonical JSON scalars, `matrix:` URI) | evaluator | Glob and path grammar; scalar comparison; activation uses a private URL, not `matrix:`, because it carries store nids and the account. |

---

## 4. Test strategy

### 4.1 Counterparts per component

| Component | Counterpart (third party) | What it checks | Labelled weaker oracle |
|-----------|---------------------------|----------------|------------------------|
| `PushEvaluator` | tuwunel (ruma's evaluator) on unencrypted twin rooms: same members, power levels and rules; compare Fabric's decision per event with tuwunel's `GET /notifications` and `highlight_count` | All spec condition kinds and default rules | Spec examples in `push.md` and the appendix as vectors (T1); matrix-nio's `PushRuleset.matching_rule` for `event_match`, `contains_display_name`, `room_member_count`, `sender_notification_permission` (nio lacks the v1.7 kinds) |
| Encrypted-room evaluation (C4) | tuwunel on the plaintext twin of each encrypted event (the decision Fabric makes on the decrypted event must equal tuwunel's on the twin) plus nio and vodozemac producing the Megolm traffic | Decrypt-then-evaluate | |
| Ledger and poster (all R9 scenarios) | tuwunel, nio peers (sender, plus a second session logged in as Fabric's user for read-elsewhere, answers and rejects), vodozemac via nio, the fault proxy | What is posted and withdrawn, observed at the `NotificationPresenter` boundary (`RecordingPresenter` per bundle in `FabricHost`) | The presenter boundary is an observation point, not an oracle; the expected set is computed from nio's sent list and the second session's reads |
| Unread counts and receipts | tuwunel (stores and returns receipts; unencrypted twin counts as a cross-check), nio second session | Counts against the oracle of sends and reads; receipts reaching the server | |
| Ringing | nio sending `m.call.*` (all version variants) and its second session answering or rejecting | Ring, stop, missed call | aiortc is not needed for ringing (ES uses it for media) |
| Ownership and handover | 2 to 3 `FabricHost` processes on one root, tuwunel, nio, the fault proxy counting concurrent `/sync` per token | One owner, no lost or duplicated work | |
| Registration, launchd, URL activation | macOS itself in the opt-in platform suite (P1 to P4) on a scratch identifier | F-PN1 to F-PN6 stay true on each macOS update | |
| Real UserNotifications presentation (prompt, click, re-alert, Focus) | none automatable without a user | | Manual checklist M1 to M6 |

### 4.2 Tests

Unit (`FabricPushTests`, `FabricNotifyTests`, `FabricRuntimeTests`, no network):

| # | Test | Asserts |
|---|------|---------|
| T1 | `specExamplesEvaluateAsDocumented` | Every example of `push.md` and the appendix (globs, `ex*ple` word boundaries, escaped dotted keys, scalar non-coercion) gives the documented result. |
| T2 | `unknownContextYieldsUndeterminedWithNotifyingProvisional` | Missing power levels before `.m.rule.is_room_mention` gives `undetermined([.powerLevels])` and a provisional `notify`. |
| T3 | `unreadClassificationTableHolds` | Each event type and state in the table of 1.6.3 has the stated `UnreadEffect`. |
| T4 | `countsAndLedgerShareOneDecisionPerEvent` | Property: for random events, rules and contexts, DC's highlight flag equals the ledger's decision. |
| T5 | `persistedPayloadsRoundTripUnknownCases` | `PresentationRequest`, `NotificationText` and agent rows decode unknown enum codes as `corruptRow`, unknown JSON cases verbatim. |
| T6 | `catchUpPolicyRespectsCapsAgesAndSound` | Property over random catch-up batches: ≤ 3 per room, ≤ 20 per batch, nothing older than 7 days, one sound, every candidate individual or summarised exactly once. |
| T7 | `receiptGateRequiresAttentionAndVisibility` | Table of `AttentionFacts` and clock readings: only key, active, input within 60 s and 1 s of visibility produce `seen`; the same facts read 61 s after the last input produce nothing; a row visible since t yields `seen` at t + 1 s from the driver's timer with no new fact; thread rows only in the thread view; own events never targets; read marker never backwards. |
| T8 | `badgeAndAggregatesFollowFormulas` | Property: badge equals its formula for random room states. |
| T9 | `everyNotificationTextRendersInEveryLocale` | Every `NotificationText` case and `HealthText` case renders non-empty title and body in every shipped locale, falling back to base on a broken key. |
| T10 | `ringDeciderTable` | Each row of 1.9 (own, invitee, public, silent rules, settled, expired, unknown age live and catch-up, busy) gives the stated decision. |
| T11 | `arrivalClassifierTable` | Every row of 1.3.4: continuous window ≤ 120 s is live whatever the age (age 70 s, negative age, unknown age); window over 120 s, unobserved or fetched classify by clamped age; negative age clamps to 0; a known age above a continuous span clamps to the span; unknown age outside a short window is catch-up. |
| T12 | `identifiersAndActivationUrlsRoundTrip` | `NotificationIdentifier`, `PresentedIdentifier` (both bundle tags) and `ActivationURL` encode and decode every kind; no Matrix identifier appears in any of them. |
| T13 | `reconciliationReadsDeliveredBeforeStoreAndKeepsJustPostedNotification` | `RecordingPresenter` with an injected delay between the two reads and a present committing in between: the just-posted identifier is never removed; a withdraw committing in between is removed; identifiers with the other bundle's tag are never touched even when the presenter returns them. |
| T14 | `horizonEligibilityIsPlacementOnce` | Property over random interleavings of stream segments, bootstrap chunks, repair merges, visible-gap pages, island merges, fetch-by-ID and eviction for one room: every event placed after the horizon yields exactly one candidate; events at or before the horizon, unplaced events and re-paginated evicted events yield none. |
| T15 | `ringDurationIgnoresImplausibleAge` | Live invite, lifetime 60 s: age 70 s rings 50 s; age −300 s rings 60 s; age unknown rings 60 s; catch-up invite never rings; persisted `ends_at` uses the response's `Date` and is honoured by a new owner whose first `Date` is 20 s later (rings 30 s more). |

System (`FabricSystemTests`: `FabricHost` processes, tuwunel with `client_sync_timeout_min = 0` and fast health thresholds, nio, the fault proxy; presenters record JSON lines per bundle):

| # | Test | Asserts |
|---|------|---------|
| S1 | `appOwnerPostsPlainEncryptedMentionKeywordAndSkipsMutedRoom` | App only: posts for plain, encrypted, mention and keyword messages; none for the muted room; each once. |
| S2 | `agentOnlyPostsTheSameSetAsTheApp` | Agent only, same scenario, identical records. |
| S3 | `handoversEveryThreeSecondsLoseAndDuplicateNothing` | 5 minutes of quit, launch and kill while nio sends the S1 mix (plain, encrypted, mention, keyword, muted room) plus Olm traffic and key requests: zero undecryptable, every expected identifier presented once (replacements counted), no new Olm session from missing keys. |
| S4 | `killAtEveryLedgerAndPosterCrashPointPostsEachMessageOnce` | Crash points `afterCommitBeforePublish`, `afterImportBeforeMark`, `afterMarkBeforeAdd`, `afterAddBeforeRecord`, `afterWithdrawMarkBeforeRemove`, `midTransfer`: 20 messages in 4 rooms give exactly 20 presentations. |
| S5 | `blackholedNetworkWhileAwakeNotifiesEveryEventIndividually` | 10 minutes of blackhole, 20 messages, restore: 20 individual posts, one sound per batch. |
| S6 | `wakeAfterSleepAppliesCatchUpLimitsAndSkipsReadRooms` | Simulated sleep with blackhole, 200 messages in 5 rooms with 2 mentions, room A read by the second session, low timeline limit: nothing for A, both mentions individual, ≤ 3 per room, ≤ 20 total, summaries, one sound, every sent event evaluated after gap fill, counts exact afterwards. |
| S6a | `agentOnlyOvernightGapMentionIsNotifiedWithoutTheApp` | Agent only (the app never runs), lid closed overnight while a group room receives 180 messages with a mention at message 60: the agent's notification gap fill places the mention, which is notified once; no app process exists during the test (attack B1). |
| S7 | `limitedLiveBatchGapIsEvaluatedAfterCrash` | Kill at `afterGapWorkBeforeFill` and mid-fill: each gap event presented exactly once by whichever process finishes. |
| S8 | `lateRoomKeyUpgradesPlaceholderInPlace` | Key held 20 s: placeholder at 8 s, then one update with the same identifier; key held 5 s: no placeholder, one post. |
| S9 | `lateKeyAfterOwnerChangePostsSilently` | Key arrives after a handover: one silent individual post. |
| S10 | `readElsewhereWithdrawsInEveryOwnershipLayout` | App only, agent only, handover between post and receipt, app owner with agent poster; threaded, unthreaded and private receipts: withdrawn within one batch. |
| S11 | `focusedRoomAtLiveEdgeIsSuppressedOtherwisePosted` | Key and live edge: no post; not key, scrolled up, idle, other thread: post. |
| S12 | `posterTransferKeepsWithdrawalsWorking` | Agent authorisation denied then granted: app posts, agent takes over, app's delivered set empties by reconciliation, a later receipt removes the agent's copy. |
| S12a | `dismissedNotificationsAreNeverPresentedAgain` | 40 notifications posted, 25 dismissed through `RecordingPresenter.dismiss`, then: an edit of a dismissed message, a poster transfer in each direction, an agent build change (the presenter models identity-bound delivered lists, so the new build lists none): no dismissed subject is ever presented again; the 15 others are present exactly once after each step (attacks IC-05, B9). |
| S13 | `deniedAgentAuthorisationFallsBackToAppAndIsVisible` | App posts while running; health `notificationsNotAuthorized(agent)`; the quit check reports it. |
| S14 | `stalledSyncRaisesOneHealthNoticeAndWithdrawsIt` | Proxy 500, resets and stalls for 10 minutes: one notice, withdrawn on recovery, 5 messages from the window posted. |
| S15 | `malformedEventDoesNotDropOthersInItsBatch` | 3 good events and one malformed: 3 posts and an `error` log entry. |
| S16 | `incomingCallRingsBeforeQueuedMessagesDespiteDelayedKey` | Encrypted DM, 50 messages then an invite, key held 5 s, a malformed event in the batch: ring within 6 s, before pending message posts, lasting until the lifetime. |
| S17 | `endedOrExpiredCallsNeverRing` | Invite plus hangup while offline: no ring; invite 2 minutes after a 60 s lifetime: missed call only; age stripped from a catch-up invite: no ring. Under the fault proxy's `skewed-age` profile (`unsigned.age` and `origin_server_ts` shifted by +70 s and −300 s, the way a federated sender's clock would shift them on tuwunel): a live invite rings 50 s and 60 s respectively, never less than 10 s and never longer than the 120 s cap. |
| S18 | `ringStopsWhenAnsweredElsewhereCancelledOrExpired` | Second session answers: withdrawn, no missed call; caller hangs up: missed call; network dropped: ends at the lifetime; at most one `/sync` per poll period while ringing; busy gives `callWaiting`. |
| S19 | `declineFromAgentNotificationRejectsWithoutAWindow` | Agent only: Decline produces `m.call.reject` from the owner and no activation; Answer produces the call `ActivationURL`. |
| S20 | `callVersionVariantsAndUnstableNotifyTypes` | `version: "1"`, `1`, v0 without `party_id` each ring once; unstable notify types produce at most an `unsupportedCall` notification. |
| S21 | `inviteNotifiesOnceFromStrippedStateWithoutFetch` | Agent only: one post with inviter and room names from stripped state, no `/context` or `/event` in the proxy log; invite plus join in one gappy batch: no post. |
| S22 | `redactionWithdrawsAndEditUpdatesInPlace` | Redaction withdraws; send-and-redact while offline: no post; edit: no new post, one silent update. |
| S23 | `threadReplyGroupedAndQuickReplyCarriesThread` | One post grouped under the thread; the reply action sends `rel_type: m.thread`; the notification is withdrawn by the sent reply. |
| S24 | `oneSoundPerBatchAndQuietEventsNeverAlertAgain` | A mention then three plain messages: sound only on the first. |
| S25 | `mentionsOnlyEncryptedRoomMatchesTuwunelOnThePlaintextTwin` | Element-style mentions only: posts for intentional mention, keyword, moderator `@room`; none for plain or member `@room`; every decision equals tuwunel's on the twin; run with tuwunel's defaults and with spec defaults. |
| S26 | `ruleChangeInTheSameBatchAppliesAndMalformedRuleIsSkipped` | nio changes a rule in the batch of a matching message: new rule applies; a rule without `pattern`: others keep notifying; tuwunel's default-rule diff is printed. |
| S27 | `masterRuleAndDeviceSwitchShowOffWithoutWritingRules` | Master enabled by nio: off state, no posts; device switch: no push-rule write in the proxy log. |
| S28 | `agentStaysWithinBudgetsOverAMillionEventsAndTwoHundredHandovers` | Long suite: 1,000,000 events (nio driven), 200 handovers and one 50 MB catch-up response; physical footprint under 40 MB at every hourly sample and the second-half slope under 1 MB per 100,000 events (backbone 9.1, attack P8); idle CPU and idle request count of 1.15; previous owner components deallocated after each handover (weak references). A 10,000-event variant runs in `system`. |
| S29 | `receiptsOnlyAfterAttentiveDisplay` | Window not key for 60 s: no `/receipt` or `/read_markers`, a post exists; key and scrolled: one receipt; locked and idle variants. |
| S30 | `offlineReadsAreFlushedByTheAgentAfterQuit` | Read three rooms offline, quit, network back with only the agent: three receipts of the configured type, rooms read for the second session, marked-unread flags cleared. |
| S31 | `localCountsIgnoreInjectedServerCounts` | Proxy rewrites `unread_notifications` to 99/42: per-room counts and badge equal the oracle. |
| S32 | `receiptBeforeEventAndOlderReceiptsNeverMoveBack` | Own receipt delivered before its event: read once the event arrives; older receipt: position unchanged. |
| S33 | `twoAppCopiesAndTheAgentKeepOneSyncPerDevice` | Two app hosts on one root plus the agent: the second app exits, one long poll per device, 100 to-device messages applied once. |
| S34 | `stoppedOwnerKeepsOwnershipAndEscalationOnlySignals` | `SIGSTOP` agent owner for 2 minutes: no acquisition, app waits; clock jumps of ±2 h change nothing; `SIGCONT`: it yields; a test hook that ignores yields: `SIGTERM` after 10 s awake, never while stopped. |
| S35 | `oldAgentIsReplacedBeforeMigration` | Hosts with different build IDs: replacement handshake, old agent exits, migration runs once, an old build that acquires fails before writing, no notification lost or repeated. |
| S36 | `agentNoticesAnUpdateOnDisk` | Changing `FabricBuildID` of the agent's bundle copy on disk: `agentOutdated` and one notice while delivery continues. |
| S37 | `newOwnerDecryptsAndNotifiesWithoutRestart` | Agent receives an Olm session, app takes over, next message decrypts and is posted. |
| S38 | `unavailableSealingKeyInTheAgentNeverWritesAndIsVisible` | Agent's secret store answers `unavailable`: agent neither owns nor posts that account, health notice, no keychain write; app owns while running; switching to `present`: agent resumes. |
| S39 | `agentNeverCreatesAStoreOrADevice` | Registry entry without a store: `storeNotInitialized`, no request with that device's token, health shown. |
| S40 | `notificationClickOpensTheEventOfflineOnColdLaunch` | The built `Fabric` executable launched by `NSWorkspace` with an `ActivationURL`, network blocked: the app reports navigation to the event, rendered from the store. |
| S41 | `logoutWipesNotificationsInBothBundles` | Both bundles' delivered sets empty after the logout journal's wipe step, with the network blocked. |
| S42 | `storeFailuresBecomeHealthAndLoseNothing` | Injected disk full, corruption and integrity problem: health shown, no posts lost or repeated after recovery. |
| S43 | `acquisitionAfterUnobservedNightClassifiesByAge` | The app quits while the agent cannot read the account's sealing key (its `EphemeralSecretStore` answers `unavailable`); 300 messages arrive over a simulated night; the app relaunches: catch-up limits, no flood (attacks IC-03, B4). A handover with events seconds old: every event individual. An awake 3-hour blackhole (window over 120 s): events older than 120 s get catch-up limits (attack P14). |
| S44 | `idleUserIsNotFocusedWithoutRepublishedFacts` | FabricHost publishes facts once (room R at live edge, input at t0) and nothing after; a mention arrives at t0 + 20 min: posted (not suppressed). A message in R while input is recent: suppressed, and a receipt is sent 1 s after its row became visible with no further fact (attack B2). The same scenario runs through the real `AttentionPublisher` in ES's UI suite (ES 4.1). |
| S45 | `mentionRacingBootstrapChunkIsNotifiedOnce` | Fresh login of a 60-room account; while bootstrap chunks run, nio sends mentions into rooms whose chunks are in flight (proxy delays chunk responses until the mention is stored): each mention is presented exactly once, whichever writer placed it (attack IC-01). |
| S46 | `mentionRacingRepairAndVisibleGapIsNotifiedOnce` | Repair triggered by an injected projection mismatch and a visible-gap pagination both race the long poll while nio sends mentions: each mention exactly once; a quarantined segment yields one `quarantinedActivity` alert, then after repair its mention once (attacks IC-01, B14). |
| S47 | `evictedAndRepaginatedHistoryNeverNotifies` | DC evicts a range (store budget lowered); the user paginates it back: no candidate; a notification gap fill pending in another range is never evicted. |
| S48 | `overnightCatchUpOverManyRoomsIsBounded` | 300 limited rooms of which 200 are muted by an override rule: gap work is created only for the 100 others, at most 2 gap-fill requests in flight, two-member rooms first; every unmuted mention notified once (attack P4). |
| S49 | `verificationRequestWhileAppClosedIsNotified` | Agent only; a second Fabric device of the user requests verification: one `verificationRequest` notification; Verify activates the app on the flow; the notification is withdrawn when the flow leaves `requested` or after 10 minutes (attack B10). |
| S50 | `blockedNotificationReplyRaisesNotSentAlert` | Agent only; a notification reply into a DM whose peer identity changed parks `blockedByPolicy`: one `responseNotSent` alert; acknowledging in the app sends the reply and withdraws the alert (attack B10). |
| S51 | `streamResetSkeletonNotifiesNewestUnreadOnly` | Agent owns; the proxy answers `M_UNKNOWN_POS`; meanwhile nio sends 3 DMs, the second Fabric session reads two of them: the resync skeleton (with receipts) yields exactly one notification, for the unread DM (attack B3). |

Opt-in platform (`scripts/test.sh platform`, scratch identifier, cleaned up):

| # | Test | Asserts |
|---|------|---------|
| P1 | `registeredAgentLaunchesRestartsAndUnregisters` | F-PN1 and F-PN4. |
| P2 | `resignedAgentIsRefusedUntilReRegistered` | F-PN3 and the registrar's recovery. |
| P3 | `activationUrlReachesTheAppColdAndWarm` | F-PN5. |
| P4 | `accessoryAgentReceivesProcessSignals` | F-PN6. |

Manual checklist (each release): M1 the agent's authorisation prompt appears
named Fabric; M2 clicking an agent notification opens the app at the event;
M3 inline reply sends; M4 the ring re-alerts every 25 s without stacking;
M5 Focus and "deliver quietly" behaviour per bundle; M6 after an update with
the agent authorised, no notification of the previous build remains orphaned
(F-PN7 under authorisation).

### 4.3 Fault injection

| Fault | Injected by | Used in |
|-------|-------------|---------|
| Process kill at named points (`CrashPoint`, debug only): `afterCommitBeforePublish`, `afterSegment(k)`, `afterImportBeforeMark`, `afterMarkBeforeAdd`, `afterAddBeforeRecord`, `afterWithdrawMarkBeforeRemove`, `midTransfer`, `afterSweepBeforeRelease`, `afterGapWorkBeforeFill`, `ringExpiryBeforeCommit` | `FabricHost` `crashAt` | S4, S7, S12a, S35 |
| `SIGKILL`, `SIGSTOP`, `SIGCONT`, `SIGTERM` from outside | test | S3, S34 |
| Blackhole, resets, stalls, 500, HTML 429, malformed JSON, delayed or held responses (room keys, bootstrap chunks), stripped fields (`unsigned.age`, counts), rewritten counts, limited timelines, `M_UNKNOWN_POS`, the `skewed-age` profile (shifts `unsigned.age`, `origin_server_ts` and optionally the `Date` header) | fault proxy | S5 to S8, S14 to S18, S31, S43, S45, S48, S51 |
| Sleep and wake, session lock, attention facts with explicit instants | `FabricHost` control lines driving the same code paths as `NSWorkspace` and ES; the real publisher is exercised in ES's UI suite | S6, S11, S29, S44 |
| Presenter authorisation, presenter rejection, user dismissal, identity-bound delivered lists (a new build lists nothing), delivered lists that leak the other bundle's identifiers | `RecordingPresenter` controls | S12, S12a, S13, T13 |
| Secret store `unavailable`, `absent` | `EphemeralSecretStore` (EI) | S38 |
| Different build IDs, disk build change | `FabricHost --build-id`, file edit | S35, S36 |
| Clock jumps (local) | `TestTimeSource` | S34 |

### 4.4 `FabricHost` (test only, PN)

```
FabricHost --role app|agent --root <dir> --build-id <hex> --presenter record
           --presenter-authorization authorized|denied|alertsOff|notDetermined
           --health-thresholds production|fast --homeserver <url>
```

Control lines on stdin (JSON): `attention` (a full `AttentionFacts` value whose
instants are offsets from the host's clock), `advanceClock` (test time source),
`sleep`, `wake`, `lock`, `unlock`, `quit`, `crashAt`, `setAuthorization`,
`dismiss` (an identifier), `respond` (a typed `NotificationResponse`), `status`. Events on stdout: presenter calls with bundle
and timestamp, ownership transitions, observation window and arrival class per response, poster cursor, health
changes, receipts emitted. It exits on stdin EOF (lifeline). Role `app` runs the
same `ProcessRuntime(role: .app)`, `OwnershipCoordinator`, poster and gate as the
real app, minus views; the real executable's `applicationShouldTerminate`,
`app.lock` activation and URL handling are covered by S33 and S40 with the
built `Fabric` binary started with `--root` and `--no-agent-registration`.

---

## 5. Interfaces needed from other subsystems

### 5.1 From data-core (DC)

| Interface | Contract |
|-----------|----------|
| `LedgerReadModel` (DC 21.1, the only way the ledger reads DC rows) | Inside the transaction: `placedInMain`, the events first placed in a room's main sequence in this transaction with their order keys, as `PlacedEvent` (below), whatever the writer; own membership transitions with stripped-state labels; gaps placed in this transaction with their order keys; redaction state per event; rooms seen for the first time and whether this transaction is a new store's skeleton. |
| Event age | Each stored event keeps `Knowledge<EventAge>` of `unsigned.age` at receipt, clamped as in backbone 3.7 (a duration, not an instant). |
| Read positions | DC's `ReadPosition.effective(room, scope)` (receipts, `m.fully_read`, newest own event, own join), the same function counts use; Fabric's own receipt applied locally at command import. |
| `PushContextSource` (backbone) | `PushEvaluationContext` with `Knowledge` values; `enqueueStateFetch(room:needs:)` in the transaction for undetermined evaluations. |
| Labels | Room label (summary name, member count), disambiguated sender label, effective content of an event (latest valid edit), ignored-user set, room join rule. |
| Notification gap fill | `createNotificationGapFill(room:gap:priority:)` in the transaction returns the `sync.notificationGapFill` intent ID (DC 7.4); its pages commit with `CommitOrigin.pagination(trace, .notificationGapFill)`; a "gap closed" mark in the page's transaction. |
| Evidence | `CommitOrigin.syncBatch(_, SyncBatchKind, BatchSegment)` with the response's `ObservationWindow`, measured by the `SyncEngine` (backbone 2.3); `set_presence` by role. |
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
    /// Which writer placed it (diagnostic only; never decides eligibility).
    package let placement: PlacementSource
}
```

### 5.2 From e2ee-and-identity (EI)

| Interface | Contract |
|-----------|----------|
| Decrypted payload reader | Inside the transaction: clear event of a decrypted event, or an undecryptable state; `decryption` marks in the key's transaction (backbone 2.3). |
| Sealing key in the agent | `SealingKeyProvider` reads without user interaction, typed `Unavailability`; on `sealingAccessRequested(account)` the agent performs one read with interaction allowed while the user is present; the agent holds only `SealingKeyMaintainer` (EI 1.6). |
| Verification flows | A `trust` mark at `.user(own)` when a flow enters or leaves `requested`, and a reader of open requested flows (requester device or user, flow ID, request timestamp) for the `verificationRequest` alert (EI 1.24). |
| Session and integrity state | Typed `sessionEnded` and store-integrity results per account, mapped by the runtime to `DeliveryProblem`. |
| Logout journal | A step before the local wipe that calls PN's `NotificationWipe.wipe(account:)`: withdraws every open candidate (`accountWipe`), removes this bundle's notifications for the account and posts `posterCommitted`; the other bundle converges by reconciliation (1.8.4). |

### 5.3 From edge-and-surface (ES)

| Interface | Contract |
|-----------|----------|
| `CallStateReader` | Per (room, call ID) inside the transaction: invite nid, sender, `party_id`, normalised version, lifetime, `invitee`, media kind, answers, select_answer, rejects, hangups (own devices and others), and whether the account has an active call. |
| `AttentionFacts` publisher | Main-actor publication of raw facts with instants (backbone 2.3, ES 1.8.12) through the `Mutex` source the writer and the `ReceiptGateDriver` read; no conclusions published. |
| Activation | `application(_:open:)` hands `x-fabric-open` URLs to `ActivationURL`; destinations queued until the store and window are ready. |
| UI | Banners for `EffectiveNotificationState` and `DeliveryProblem`, the quit sheet, notification settings, the "waiting for helper" state, Login Items button. |
| Localisation | Tables for `NotificationText`, `HealthText` and category placeholders, compiled into both bundles. |
| Connectivity | The coordinator's connectivity gate consumes the path status from PN's `SystemEvents` (one `NWPathMonitor` per process). |
| VoIP commands | Answer (app), reject (any process through the inbox), call start for Call Back. |
| Capabilities | v1.4 receipt support from `/versions` for the gate. |

---

## 6. Backbone issues and changes requested

Each request below was decided in the integration revision; the decision and
where it now lives:

| # | Request | Decision |
|---|---------|----------|
| B1 | `Liveness.baseline` | Superseded. `SyncBatchKind.skeleton(.initialLogin)` establishes horizons and nothing in it notifies (backbone 2.3, 1.7.3). |
| B2 | `pagination(TraceID, PaginationPurpose)` | Accepted with different purposes (backbone 2.3). Eligibility no longer depends on the purpose; it supplies focus context (`visibleGap`) and gap-fill bookkeeping. |
| B3 | New `ProcessSignal` cases | Accepted (backbone 2.5), append-only. |
| B4 | `LaneKey.ringing(AccountKey)` | Accepted (backbone 4.3). |
| B5 | Per-account poster store and lock; readers app and agent; `agent.sqlite` | Accepted (backbone 3.1, 3.6). |
| B6 | Release marker and per-event age rule | Rejected: a release marker can go stale (attacks IC-03, B4). Replaced by measured observation windows and clamped ages (backbone 2.3, 3.7; 1.3.4). |
| B7 | Eligibility reads authorisation explicitly; F17 amended | Accepted (backbone 0.3 F17, F19; 3.6). |
| B8 | Handover table additions | Accepted without the marker step (backbone 3.3). |
| B9 | Per-role `set_presence` | Accepted (backbone 2.6). |
| B10 | Ledger journal semantics in the audit | Accepted (backbone 2.3). |
| B11 | `ReadEvidence` in FabricCore with an allowlist | Accepted (backbone 1.1, lint L12). |
| B12 | Signposts | Accepted (backbone 7.5). |
| B13 | Bundle layout | Accepted (backbone 1.4). |
| B14 | Channel roots | Accepted (backbone 1.4, 3.1). |
| B15 | `StoreIntegrityProblem` in FabricStore | Accepted (backbone 10.2 interfaces; EI produces it). |

## Summary of residual risks (accepted, visible)

| Risk | Where it is visible |
|------|---------------------|
| During a handover window (p95 under 1 s) the agent may post for the room the app is showing; the receipt gate withdraws it within a second of attention. | none needed |
| After a handover or a long sleep, a fresh event from a federated server whose clock runs more than 120 s slow is classified catch-up: it is still notified once, individually within the per-room budget of 3, or in the room summary. | none needed |
| A room first seen in a skeleton after a continuity loss notifies only its newest event; events between a join on another device and that event (during the continuity loss) are history. | none needed |
| If background delivery was unavailable at quit and an update followed, the previous app build's notifications cannot be withdrawn (`orphaned`). | quit sheet at the time, `notice` log |
| While the agent is not running or not authorised and the app is closed, nothing can be shown. | quit sheet; banner at next launch |
| A poster restart in the middle of a ring stops re-alerts for that ring (the notification stays until the owner's expiry replaces it with a missed call). | none needed |
